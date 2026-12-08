// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-metadata-image

import Foundation
import SPFKBase

/// Puts a new XMP packet and the touched fields' IIM and EXIF copies into a still's bytes, changing
/// nothing else. A field is set in an IIM block that exists, since ImageIO reads a JPEG's IIM over
/// its XMP, and only in EXIF tags that already hold it; an empty value removes it.
enum ContainerSplice {
    enum SpliceError: Error {
        case itemNotRelocatable
        case noXMPItem
    }

    // MARK: - JPEG

    /// - Parameter extended: the file's extended XMP afterward; `nil` removes any.
    static func jpeg(_ data: Data, packet: Data?, extended: ImageXMP.ExtendedPacket?, mirrored: [XMPField: [String]]) throws -> Data {
        var file = try JPEGSegments(data)

        file.segments.removeAll { $0.marker == JPEGSegments.app1 && $0.payload.starts(with: JPEGSegments.extendedXMPPrefix) }

        let xmpIndex = file.index(of: JPEGSegments.app1, prefix: JPEGSegments.xmpPrefix)
        var position: Int?

        if let packet {
            let payload = JPEGSegments.xmpPrefix + packet
            guard payload.count <= JPEGSegments.maximumPayload else { throw ImageXMP.ContainerWriteError.packetTooLarge }

            if let xmpIndex {
                file.segments[xmpIndex].payload = payload
                position = xmpIndex + 1
            } else {
                // After the EXIF segment, or after JFIF's APP0, as ImageIO and Adobe's apps place it.
                let index = file.index(of: JPEGSegments.app1, prefix: JPEGSegments.exifPrefix).map { $0 + 1 }
                    ?? file.segments.firstIndex { $0.marker != 0xE0 }
                    ?? file.segments.count
                file.segments.insert(JPEGSegments.Segment(marker: JPEGSegments.app1, payload: payload), at: index)
                position = index + 1
            }
        } else if let xmpIndex {
            file.segments.remove(at: xmpIndex)
        }

        if let extended, let position {
            file.segments.insert(contentsOf: extendedSegments(extended), at: position)
        }

        if let exifIndex = file.index(of: JPEGSegments.app1, prefix: JPEGSegments.exifPrefix) {
            let blob = file.segments[exifIndex].payload

            if var edited = try TIFFDirectoryEdit.editingIFD0Entries(exifChanges(blob, mirrored: mirrored), in: blob) {
                if edited.count > JPEGSegments.maximumPayload {
                    edited = try TIFFDirectoryEdit.editingIFD0Entries(exifChanges(blob, mirrored: fitting(mirrored)), in: blob) ?? blob
                }
                file.segments[exifIndex].payload = edited
            }
        }

        let photoshop = file.segments.indices.filter {
            file.segments[$0].marker == JPEGSegments.app13 && file.segments[$0].payload.starts(with: JPEGSegments.photoshopPrefix)
        }

        if let first = photoshop.first {
            var resources = try PhotoshopResources(photoshop.reduce(into: Data()) {
                $0.append(file.segments[$1].payload.dropFirst(JPEGSegments.photoshopPrefix.count))
            })

            if let original = resources.iim, var iim = try editedIIM(original, mirrored: mirrored) {
                resources.set(iim: iim)
                if JPEGSegments.photoshopPrefix.count + resources.encoded.count > JPEGSegments.maximumPayload {
                    iim = try editedIIM(original, mirrored: fitting(mirrored)) ?? original
                    resources.set(iim: iim)
                }

                file.segments[first].payload = JPEGSegments.photoshopPrefix + resources.encoded
                for index in photoshop.dropFirst().reversed() { file.segments.remove(at: index) }
            }
        }

        return try file.file(scanFrom: data)
    }

    /// The longest text a JPEG's EXIF or IIM copy is given: IIM's own limit for a caption. A longer
    /// value is removed from that copy rather than cut, when it would not fit the segment.
    private static let longestLegacyText = 2000

    private static func fitting(_ mirrored: [XMPField: [String]]) -> [XMPField: [String]] {
        mirrored.mapValues { values in
            values.contains { $0.utf8.count > longestLegacyText } ? [] : values
        }
    }

    /// The APP1 segments of an extended packet: its GUID, full length and each chunk's offset, then
    /// the chunk.
    private static func extendedSegments(_ extended: ImageXMP.ExtendedPacket) -> [JPEGSegments.Segment] {
        let packet = Data(extended.packet.utf8)
        let header = JPEGSegments.extendedXMPPrefix + Data(extended.digest.utf8)
        let chunkSize = JPEGSegments.maximumPayload - header.count - 8

        func bigEndian(_ value: Int) -> Data {
            Data((0 ..< 4).reversed().map { UInt8(truncatingIfNeeded: value >> (8 * $0)) })
        }

        return stride(from: 0, to: packet.count, by: chunkSize).map { offset in
            let chunk = packet[packet.startIndex + offset ..< packet.startIndex + min(offset + chunkSize, packet.count)]
            return JPEGSegments.Segment(marker: JPEGSegments.app1, payload: header + bigEndian(packet.count) + bigEndian(offset) + chunk)
        }
    }

    // MARK: - TIFF

    static func tiff(_ data: Data, packet: Data?, mirrored: [XMPField: [String]]) throws -> Data {
        let layout = try TIFFDirectoryEdit.Layout([UInt8](data), base: 0)
        var changes = try exifChanges(data, mirrored: mirrored)

        let entries = Dictionary(layout.entries.map { (layout.tag(at: $0), $0) }, uniquingKeysWith: { first, _ in first })
        func type(of tag: UInt16, default fallback: UInt16) -> UInt16 {
            entries[tag].map { UInt16(layout.integer(at: $0 + 2, width: 2)) } ?? fallback
        }

        let originalPacket = entries[XMPField.xmpTag].flatMap { layout.value(at: $0) }.map { Data($0) }
        if originalPacket != packet {
            changes.updateValue(packet.map { .data($0, type: type(of: XMPField.xmpTag, default: 1)) }, forKey: XMPField.xmpTag)
        }

        var iim: Data?
        if let entry = entries[XMPField.iimTag], let value = layout.value(at: entry),
           let edited = try editedIIM(Data(value), mirrored: mirrored)
        {
            iim = edited
            changes[XMPField.iimTag] = .data(edited, type: type(of: XMPField.iimTag, default: 7))
        }

        if let entry = entries[XMPField.photoshopTag], let value = layout.value(at: entry) {
            var resources = try PhotoshopResources(Data(value))

            if let edited = try iim ?? resources.iim.flatMap({ try editedIIM($0, mirrored: mirrored) }) {
                resources.set(iim: edited)
                changes[XMPField.photoshopTag] = .data(resources.encoded, type: type(of: XMPField.photoshopTag, default: 1))
            }
        }

        // A removal of an absent tag would leave nothing to do.
        changes = changes.filter { $0.value != nil || entries[$0.key] != nil }
        return try TIFFDirectoryEdit.editingIFD0Entries(changes, in: data) ?? data
    }

    // MARK: - HEIF

    /// `data` with its XMP item replaced by `packet` and its EXIF item's touched tags edited. Each
    /// changed item is appended in an `mdat` box of its own and `iloc` repointed at it; the old bytes
    /// are zeroed, or dropped when they are such a box at the end of the file.
    ///
    /// Throws ``SpliceError/noXMPItem`` when `packet` is set and the file has no XMP item to hold it.
    static func heif(_ data: Data, packet: Data?, mirrored: [XMPField: [String]]) throws -> Data {
        let items = try HEIFItems(data)
        var replacements: [(item: HEIFItems.Item, payload: Data)] = []

        if let item = items.xmp {
            let payload = packet ?? emptyPacket
            if items.data(of: item, in: data) != payload { replacements.append((item, payload)) }
        } else if packet != nil {
            throw SpliceError.noXMPItem
        }

        if let item = items.exif {
            let payload = items.data(of: item, in: data)
            let headerOffset = payload.count >= 4 ? 4 + payload.prefix(4).reduce(0) { $0 << 8 | Int($1) } : Int.max

            if headerOffset <= payload.count {
                let blob = Data(payload.dropFirst(headerOffset))
                if let edited = try TIFFDirectoryEdit.editingIFD0Entries(exifChanges(blob, mirrored: mirrored), in: blob) {
                    replacements.append((item, payload.prefix(headerOffset) + edited))
                }
            }
        }

        guard replacements.isNotEmpty else { return data }
        return try relocating(replacements, of: [items.xmp, items.exif].compactMap { $0 }, in: data)
    }

    /// A packet holding no properties, for an XMP item whose properties were all removed.
    static let emptyPacket = Data(
        #"<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"></rdf:RDF></x:xmpmeta>"#.utf8
    )

    /// Appends each replacement and repoints its item. A box of `owned` items' that ends the file,
    /// which an earlier write appended, is dropped and its item written again.
    private static func relocating(
        _ replacements: [(item: HEIFItems.Item, payload: Data)],
        of owned: [HEIFItems.Item],
        in data: Data
    ) throws -> Data {
        var replacements = replacements
        var bytes = [UInt8](data)
        let reader = HEIFItems.Reader(data: data)
        var extents = replacements.compactMap(\.item.extents.first)

        // Truncation only shortens `bytes`, so the original data still describes what is left.
        while let last = try reader.boxes(in: 0 ..< bytes.count).last, last.type == "mdat",
              let item = owned.first(where: { $0.extents == [last.content] }),
              last.content.lowerBound >= 8,
              try reader.integer(at: last.content.lowerBound - 8, width: 4) == last.content.count + 8
        {
            if let index = extents.firstIndex(of: last.content) {
                extents.remove(at: index)
            } else {
                replacements.append((item, Data(data[data.startIndex + last.content.lowerBound ..< data.startIndex + last.content.upperBound])))
            }
            bytes.removeSubrange((last.content.lowerBound - 8)...)
        }

        guard replacements.allSatisfy({ $0.item.location != nil && $0.item.extents.count == 1 }) else {
            throw SpliceError.itemNotRelocatable
        }

        for extent in extents where extent.upperBound <= bytes.count {
            bytes.replaceSubrange(extent, with: repeatElement(0, count: extent.count))
        }

        func write(_ value: Int, at offset: Int, width: Int) {
            for index in 0 ..< width {
                bytes[offset + index] = UInt8(truncatingIfNeeded: value >> (8 * (width - 1 - index)))
            }
        }

        for (item, payload) in replacements {
            guard let location = item.location else { throw SpliceError.itemNotRelocatable }

            let payloadStart = bytes.count + 8
            guard payloadStart - location.baseOffset < 1 << (8 * min(location.offsetSize, 7)) else {
                throw SpliceError.itemNotRelocatable
            }

            write(payloadStart - location.baseOffset, at: location.offsetField, width: location.offsetSize)
            write(payload.count, at: location.lengthField, width: location.lengthSize)

            let boxSize = 8 + payload.count
            bytes += (0 ..< 4).reversed().map { UInt8(truncatingIfNeeded: boxSize >> (8 * $0)) }
            bytes += Array("mdat".utf8)
            bytes += payload
        }

        return Data(bytes)
    }

    // MARK: - Containers

    /// The IFD0 edits setting each mirrored field in the EXIF tags the blob already holds.
    private static func exifChanges(_ blob: Data, mirrored: [XMPField: [String]]) throws -> [UInt16: TIFFDirectoryEdit.Value?] {
        let held = try StillImageContainers.exifValues(blob)
        var changes: [UInt16: TIFFDirectoryEdit.Value?] = [:]

        for (field, values) in mirrored {
            let text = values.joined(separator: XMPField.exifListSeparator)

            for tag in field.exifTags where held[tag] != nil && held[tag] != text {
                guard !text.isEmpty else {
                    changes.updateValue(nil, forKey: tag)
                    continue
                }

                changes[tag] = XMPField.windowsEXIFTags.contains(tag) ? .utf16(text) : .ascii(text)
            }
        }

        return changes
    }

    /// The IIM block with each mirrored field set in the dataset already holding it, or `nil` when
    /// nothing changes.
    private static func editedIIM(_ data: Data, mirrored: [XMPField: [String]]) throws -> Data? {
        var block = try IIMBlock(data)
        let original = block

        for (field, values) in mirrored {
            guard let number = field.iimDataSet, block.strings(number) != values else { continue }
            block.set(number, to: values)
        }

        return block == original ? nil : block.encoded
    }
}
