// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-metadata-image

import Foundation
import SPFKBase

/// A still's XMP packet, IPTC-IIM block and EXIF descriptive tags, each read from its own place in
/// the file. ImageIO merges the three into one view, in which one container's value hides another's,
/// so this parses the file itself. JPEG, TIFF (DNG included) and HEIF only.
public struct StillImageContainers: Sendable, Equatable {
    public enum Container: String, CaseIterable, Sendable {
        case xmp
        case iim
        case exif
    }

    public enum Format: Sendable {
        case jpeg
        case tiff
        case heif
    }

    public enum ReadError: Error {
        case unsupportedFormat
    }

    public let format: Format

    /// The packet as stored, `nil` when the file has none.
    public let xmpPacket: String?

    /// A JPEG's extended XMP, reassembled, for a packet too large for one segment.
    public let extendedXMP: String?

    /// Record 2's text by dataset number, `nil` when the file has no IIM block.
    public let iim: [UInt8: [String]]?

    /// IFD0's descriptive text by tag, `nil` when the file has no EXIF.
    public let exif: [UInt16: String]?

    public init(url: URL) throws {
        try self.init(data: Data(contentsOf: url, options: .alwaysMapped))
    }

    public init(data: Data) throws {
        switch Self.format(of: data) {
        case .jpeg: try self.init(jpeg: data)
        case .tiff: try self.init(tiff: data)
        case .heif: try self.init(heif: data)
        case nil: throw ReadError.unsupportedFormat
        }
    }

    /// The format a file's first bytes name; HEIF by its `ftyp` major brand, so an MPEG-4 movie is not.
    static func format(of data: Data) -> Format? {
        let bytes = [UInt8](data.prefix(12))

        if bytes.starts(with: [0xFF, 0xD8]) { return .jpeg }
        if bytes.starts(with: [0x49, 0x49, 0x2A, 0x00]) || bytes.starts(with: [0x4D, 0x4D, 0x00, 0x2A]) { return .tiff }

        if bytes.count == 12, bytes[4 ..< 8].elementsEqual("ftyp".utf8),
           let brand = String(bytes: bytes[8 ..< 12], encoding: .isoLatin1), heifBrands.contains(brand)
        {
            return .heif
        }

        return nil
    }

    private static let heifBrands: Set<String> = ["heic", "heix", "heim", "heis", "mif1"]

    init(format: Format, xmpPacket: String?, extendedXMP: String? = nil, iim: IIMBlock?, exif: Data?) throws {
        self.format = format
        self.xmpPacket = xmpPacket
        self.extendedXMP = extendedXMP
        self.iim = iim.map(Self.iimValues)
        self.exif = try exif.map(Self.exifValues)
    }

    /// The containers the file holds.
    public var containers: Set<Container> {
        var held: Set<Container> = []
        if xmpPacket != nil { held.insert(.xmp) }
        if iim != nil { held.insert(.iim) }
        if exif != nil { held.insert(.exif) }
        return held
    }

    /// The fields this package models, as the packet holds them.
    public var xmpMetadata: XMPMetadata? {
        guard let xmpPacket, var metadata = ImageXMP.readMetadata(fromPacket: xmpPacket) else { return nil }

        if let extendedXMP, let extended = ImageXMP.readMetadata(fromPacket: extendedXMP) {
            for field in XMPField.allCases where metadata[field].isEmpty {
                metadata[field] = extended[field]
            }
        }

        return metadata
    }

    /// `field`'s value in each container holding one. A list in EXIF text is one string.
    public func values(of field: XMPField) -> [Container: [String]] {
        var result: [Container: [String]] = [:]

        if let values = xmpMetadata?[field], values.isNotEmpty {
            result[.xmp] = values
        }

        if let number = field.iimDataSet, let values = iim?[number], values.isNotEmpty {
            result[.iim] = values
        }

        let exifValues = field.exifTags.compactMap { exif?[$0] }
        if exifValues.isNotEmpty {
            result[.exif] = exifValues
        }

        return result
    }

    // MARK: - Decoding

    private static func iimValues(_ block: IIMBlock) -> [UInt8: [String]] {
        var values: [UInt8: [String]] = [:]
        for number in Set(block.dataSets.filter { $0.record == 2 }.map(\.number)) {
            let strings = block.strings(number)
            if strings.isNotEmpty { values[number] = strings }
        }
        return values
    }

    static func exifValues(_ blob: Data) throws -> [UInt16: String] {
        let bytes = [UInt8](blob)
        let base = bytes.starts(with: TIFFDirectoryEdit.exifPrefix) ? TIFFDirectoryEdit.exifPrefix.count : 0
        let layout = try TIFFDirectoryEdit.Layout(bytes, base: base)

        var values: [UInt16: String] = [:]
        for entry in layout.entries {
            let tag = layout.tag(at: entry)
            guard XMPField.descriptiveEXIFTags.contains(tag), let value = layout.value(at: entry) else { continue }

            let text = XMPField.windowsEXIFTags.contains(tag) ? utf16Text(value) : asciiText(value)
            if let text, !text.isEmpty { values[tag] = text }
        }

        return values
    }

    /// NUL-separated parts (EXIF Copyright holds photographer and editor) joined with `; `.
    private static func asciiText(_ bytes: ArraySlice<UInt8>) -> String? {
        let parts = bytes.split(separator: 0).compactMap { part -> String? in
            let data = Data(part)
            let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
            return text?.trimmingCharacters(in: .whitespaces)
        }.filter { !$0.isEmpty }

        return parts.isEmpty ? nil : parts.joined(separator: "; ")
    }

    private static func utf16Text(_ bytes: ArraySlice<UInt8>) -> String? {
        var units: [UInt16] = stride(from: bytes.startIndex, to: bytes.endIndex - 1, by: 2).map {
            UInt16(bytes[$0]) | UInt16(bytes[$0 + 1]) << 8
        }
        while units.last == 0 { units.removeLast() }
        return String(decoding: units, as: UTF16.self)
    }
}

// MARK: - Formats

extension StillImageContainers {
    init(jpeg data: Data) throws {
        let segments = try JPEGSegments(data)

        let xmp = segments.payloads(of: JPEGSegments.app1, prefix: JPEGSegments.xmpPrefix).first
        let exif = segments.payloads(of: JPEGSegments.app1, prefix: JPEGSegments.exifPrefix).first

        let resources = segments.payloads(of: JPEGSegments.app13, prefix: JPEGSegments.photoshopPrefix).reduce(Data(), +)
        let iim = try resources.isEmpty ? nil : PhotoshopResources(resources).iim.map(IIMBlock.init)

        try self.init(
            format: .jpeg,
            xmpPacket: xmp.flatMap { String(data: $0, encoding: .utf8) },
            extendedXMP: Self.extendedXMP(segments.payloads(of: JPEGSegments.app1, prefix: JPEGSegments.extendedXMPPrefix)),
            iim: iim,
            exif: exif
        )
    }

    /// Extended XMP chunks reassembled by their offsets: a 32-byte GUID, the full length, the offset.
    private static func extendedXMP(_ chunks: [Data]) -> String? {
        guard chunks.isNotEmpty else { return nil }

        var assembled: [Int: Data] = [:]
        for chunk in chunks where chunk.count > 40 {
            let bytes = [UInt8](chunk)
            let offset = bytes[36 ..< 40].reduce(0) { $0 << 8 | Int($1) }
            assembled[offset] = Data(bytes[40...])
        }

        let data = assembled.keys.sorted().reduce(into: Data()) { $0.append(assembled[$1] ?? Data()) }
        return String(data: data, encoding: .utf8)
    }

    init(tiff data: Data) throws {
        let layout = try TIFFDirectoryEdit.Layout([UInt8](data), base: 0)
        var xmp: Data?
        var iim: IIMBlock?

        for entry in layout.entries {
            guard let value = layout.value(at: entry) else { continue }

            switch layout.tag(at: entry) {
            case XMPField.xmpTag:
                xmp = Data(value)
            case XMPField.iimTag:
                iim = try IIMBlock(Data(value))
            case XMPField.photoshopTag where iim == nil:
                iim = try PhotoshopResources(Data(value)).iim.map(IIMBlock.init)
            default:
                break
            }
        }

        let exif = try Self.exifValues(data)
        self.format = .tiff
        xmpPacket = xmp.flatMap { String(data: $0, encoding: .utf8) }
        extendedXMP = nil
        self.iim = iim.map(Self.iimValues)
        self.exif = exif
    }

    init(heif data: Data) throws {
        let items = try HEIFItems(data)

        // The EXIF item's payload starts with the offset of its TIFF header.
        let exif = items.exif.flatMap { item -> Data? in
            let payload = items.data(of: item, in: data)
            guard payload.count >= 4 else { return nil }
            let offset = payload.prefix(4).reduce(0) { $0 << 8 | Int($1) }
            guard 4 + offset <= payload.count else { return nil }
            return Data(payload.dropFirst(4 + offset))
        }

        try self.init(
            format: .heif,
            xmpPacket: items.xmp.flatMap { String(data: items.data(of: $0, in: data), encoding: .utf8) },
            iim: nil,
            exif: exif
        )
    }
}
