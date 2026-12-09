// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-metadata-image

import Foundation
import SPFKBase

/// Edits entries in the first IFD of a TIFF-structured blob, such as an EXIF payload or a whole
/// TIFF file, without moving any other byte: every offset in a TIFF is absolute from its header, so
/// sub-IFDs and maker notes stay valid only if nothing they point at moves.
///
/// The edited IFD and any new out-of-line value are written at the end of the blob and the header
/// repointed at it. The old IFD and each replaced or removed entry's out-of-line value are zeroed,
/// so a removed text does not linger. IFD0's own bytes at the end of the blob, which an earlier edit
/// appended, are dropped and rewritten, so repeated edits do not grow it.
enum TIFFDirectoryEdit {
    enum ParseError: Error, Equatable {
        case notTIFF
        case outOfBounds
    }

    /// An entry's new content: `count` values of `type`, resolved to the blob's byte order when written.
    struct Value: Equatable {
        enum Content: Equatable {
            /// Already in the blob's byte order.
            case bytes([UInt8])

            /// Unsigned integers, each `width` bytes, encoded in the blob's byte order.
            case integers([Int], width: Int)
        }

        let type: UInt16
        let count: Int
        let content: Content

        init(type: UInt16, count: Int, bytes: [UInt8]) {
            self.init(type: type, count: count, content: .bytes(bytes))
        }

        init(type: UInt16, count: Int, content: Content) {
            self.type = type
            self.count = count
            self.content = content
        }

        func bytes(in layout: Layout) -> [UInt8] {
            switch content {
            case let .bytes(bytes): bytes
            case let .integers(values, width): values.flatMap { layout.encode($0, width: width) }
            }
        }

        /// RATIONAL (type 5).
        static func rational(numerator: UInt32, denominator: UInt32) -> Value {
            Value(type: 5, count: 1, content: .integers([Int(numerator), Int(denominator)], width: 4))
        }

        /// SHORT (type 3).
        static func short(_ value: UInt16) -> Value {
            Value(type: 3, count: 1, content: .integers([Int(value)], width: 2))
        }

        /// NUL-terminated ASCII (type 2), as the descriptive IFD0 tags hold their text.
        static func ascii(_ text: String) -> Value {
            let bytes = Array(text.utf8) + [0]
            return Value(type: 2, count: bytes.count, bytes: bytes)
        }

        /// UTF-16LE with a terminating NUL, as BYTE (type 1): the Windows `XP*` tags.
        static func utf16(_ text: String) -> Value {
            let units: [UInt8] = text.utf16.flatMap { [UInt8(truncatingIfNeeded: $0), UInt8(truncatingIfNeeded: $0 >> 8)] }
            let bytes = units + [0, 0]
            return Value(type: 1, count: bytes.count, bytes: bytes)
        }

        /// Opaque bytes as `type`: BYTE, UNDEFINED, or LONG padded to whole values.
        static func data(_ data: Data, type: UInt16) -> Value {
            var bytes = [UInt8](data)
            guard type == 4 else { return Value(type: type, count: bytes.count, bytes: bytes) }

            while bytes.count % 4 != 0 { bytes.append(0) }
            return Value(type: 4, count: bytes.count / 4, bytes: bytes)
        }
    }

    /// `blob` without `tags` in IFD0, or `nil` when IFD0 holds none of them. A leading `Exif\0\0`
    /// is kept.
    static func removingIFD0Entries(_ tags: Set<UInt16>, from blob: Data) throws -> Data? {
        try editingIFD0Entries(Dictionary(uniqueKeysWithValues: tags.map { ($0, nil) }), in: blob)
    }

    /// `blob` with each tag in `changes` set to its value, or removed for `nil`. `nil` when nothing
    /// changes: every removed tag is absent and nothing is set. A leading `Exif\0\0` is kept.
    static func editingIFD0Entries(_ changes: [UInt16: Value?], in blob: Data) throws -> Data? {
        var bytes = [UInt8](blob)
        let base = bytes.starts(with: exifPrefix) ? exifPrefix.count : 0
        let layout = try Layout(bytes, base: base)

        var sets = changes.compactMapValues { $0 }
        let removed = layout.entries.filter { changes.keys.contains(layout.tag(at: $0)) }
        guard sets.isNotEmpty || !removed.isEmpty else { return nil }

        var kept = layout.entries.filter { !removed.contains($0) }

        let keptValues = kept.compactMap(layout.outOfLineValue)
        var freed = removed.compactMap(layout.outOfLineValue).filter { value in !keptValues.contains { $0.overlaps(value) } }
        freed.append(layout.directory ..< layout.entriesEnd + 4)

        for range in freed {
            bytes.replaceSubrange(range, with: repeatElement(0, count: range.count))
        }

        // IFD0's own bytes ending the blob are dropped; a kept value among them is written again.
        let tail = ownedTail(freed + keptValues, in: bytes, base: base)

        for entry in kept {
            guard let range = layout.outOfLineValue(entry), range.lowerBound >= tail else { continue }

            sets[layout.tag(at: entry)] = Value(
                type: UInt16(layout.integer(at: entry + 2, width: 2)),
                count: layout.integer(at: entry + 4, width: 4),
                bytes: Array(layout.bytes[range])
            )
        }

        kept.removeAll { sets.keys.contains(layout.tag(at: $0)) }
        bytes.removeSubrange(tail...)

        var newEntries: [(tag: UInt16, entry: [UInt8])] = kept.map { (layout.tag(at: $0), Array(layout.bytes[$0 ..< $0 + 12])) }

        for (tag, value) in sets.sorted(by: { $0.key < $1.key }) {
            var field = value.bytes(in: layout)
            if field.count <= 4 {
                field += repeatElement(0, count: 4 - field.count)
            } else {
                if (bytes.count - base) % 2 == 1 { bytes.append(0) }
                let offset = bytes.count - base
                bytes += field
                field = layout.encode(offset, width: 4)
            }

            let entry = layout.encode(Int(tag), width: 2) + layout.encode(Int(value.type), width: 2) + layout.encode(value.count, width: 4) + field
            newEntries.append((tag, entry))
        }

        newEntries.sort { $0.tag < $1.tag }

        var replacement = layout.encode(newEntries.count, width: 2)
        newEntries.forEach { replacement += $0.entry }
        replacement += layout.bytes[layout.entriesEnd ..< layout.entriesEnd + 4]

        // An IFD starts on a word boundary.
        if (bytes.count - base) % 2 == 1 { bytes.append(0) }

        bytes.replaceSubrange(base + 4 ..< base + 8, with: layout.encode(bytes.count - base, width: 4))
        bytes += replacement

        return Data(bytes)
    }

    /// Where the run of `ranges` that ends the blob begins, so a rewrite reuses the space an earlier
    /// one appended. A zero byte at an odd offset between them is alignment padding.
    private static func ownedTail(_ ranges: [Range<Int>], in bytes: [UInt8], base: Int) -> Int {
        var end = bytes.count
        var ranges = ranges

        while let index = ranges.firstIndex(where: { range in
            range.upperBound == end || (range.upperBound == end - 1 && (end - 1 - base) % 2 == 1 && bytes[end - 1] == 0)
        }) {
            end = ranges.remove(at: index).lowerBound
        }

        return max(end, base + 8)
    }

    /// IFD0's entries, as positions in the blob.
    struct Layout {
        let bytes: [UInt8]
        let base: Int
        let bigEndian: Bool
        let directory: Int
        let entriesEnd: Int

        var entries: [Int] { Array(stride(from: directory + 2, to: entriesEnd, by: 12)) }

        init(_ bytes: [UInt8], base: Int) throws {
            self.bytes = bytes
            self.base = base

            guard bytes.count >= base + 8 else { throw ParseError.notTIFF }

            let isBigEndian: Bool
            switch (bytes[base], bytes[base + 1]) {
            case (0x49, 0x49): isBigEndian = false
            case (0x4D, 0x4D): isBigEndian = true
            default: throw ParseError.notTIFF
            }
            bigEndian = isBigEndian

            let read = { (offset: Int, width: Int) -> Int in
                let field = bytes[offset ..< offset + width]
                return (isBigEndian ? Array(field) : field.reversed()).reduce(0) { $0 << 8 | Int($1) }
            }

            guard read(base + 2, 2) == 42 else { throw ParseError.notTIFF }

            directory = base + read(base + 4, 4)
            guard directory >= base + 8, directory + 2 <= bytes.count else { throw ParseError.outOfBounds }

            entriesEnd = directory + 2 + 12 * read(directory, 2)
            guard entriesEnd + 4 <= bytes.count else { throw ParseError.outOfBounds }
        }

        func integer(at offset: Int, width: Int) -> Int {
            let field = bytes[offset ..< offset + width]
            return (bigEndian ? Array(field) : field.reversed()).reduce(0) { $0 << 8 | Int($1) }
        }

        func encode(_ value: Int, width: Int) -> [UInt8] {
            let field = (0 ..< width).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }
            return bigEndian ? field.reversed() : field
        }

        func tag(at entry: Int) -> UInt16 {
            UInt16(integer(at: entry, width: 2))
        }

        /// The bytes of an entry's value, wherever they sit.
        func value(at entry: Int) -> ArraySlice<UInt8>? {
            guard let size = typeSizes[integer(at: entry + 2, width: 2)] else { return nil }

            let length = size * integer(at: entry + 4, width: 4)
            if length <= 4 { return bytes[entry + 8 ..< entry + 8 + length] }

            return outOfLineValue(entry).map { bytes[$0] }
        }

        func outOfLineValue(_ entry: Int) -> Range<Int>? {
            guard let size = typeSizes[integer(at: entry + 2, width: 2)] else { return nil }

            let length = size * integer(at: entry + 4, width: 4)
            let start = base + integer(at: entry + 8, width: 4)
            guard length > 4, start >= base + 8, start + length <= bytes.count else { return nil }

            return start ..< start + length
        }
    }

    static let exifPrefix: [UInt8] = Array("Exif\0\0".utf8)

    /// Bytes per value, by TIFF field type (BYTE through DOUBLE, then IFD).
    private static let typeSizes: [Int: Int] = [
        1: 1, 2: 1, 3: 2, 4: 4, 5: 8, 6: 1, 7: 1, 8: 2, 9: 4, 10: 8, 11: 4, 12: 8, 13: 4,
    ]
}
