// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-metadata-image

import Foundation

/// The items a HEIF file's `meta` box lists (`iinf`), where their bytes are (`iloc`), and which
/// images each describes (`iref` `cdsc`). Only what the EXIF and XMP items need: an item stored in
/// one or more extents of the file or of `idat`.
struct HEIFItems {
    struct Item {
        let id: UInt32
        let type: String

        /// For a `mime` item, its content type.
        let contentType: String?

        /// The items a metadata item describes; empty when it names none.
        let describes: [UInt32]

        /// File offsets.
        let extents: [Range<Int>]

        /// Where the single extent's offset and length fields sit in `iloc`, for repointing it. `nil`
        /// when the item cannot be repointed: several extents, data in `idat`, or no offset field.
        let location: Location?
    }

    struct Location {
        let baseOffset: Int
        let offsetField: Int
        let offsetSize: Int
        let lengthField: Int
        let lengthSize: Int
    }

    enum ParseError: Error {
        case notHEIF
        case truncated
        case unsupported
    }

    let items: [Item]

    /// `pitm`, `nil` when the file names no primary item.
    let primaryID: UInt32?

    /// The primary image's EXIF item.
    var exif: Item? {
        primaryMetadata { $0.type == "Exif" }
    }

    /// The primary image's XMP item.
    var xmp: Item? {
        primaryMetadata { $0.type == "mime" && $0.contentType == "application/rdf+xml" }
    }

    /// The first matching item describing the primary image, else the first describing no item. One
    /// describing only other images (a gain map, a depth map) is never chosen.
    private func primaryMetadata(_ matches: (Item) -> Bool) -> Item? {
        let candidates = items.filter(matches)

        if let primaryID, let item = candidates.first(where: { $0.describes.contains(primaryID) }) {
            return item
        }

        return candidates.first { $0.describes.isEmpty }
    }

    init(_ data: Data) throws {
        let reader = Reader(data: data)
        guard reader.type(at: 4) == "ftyp" else { throw ParseError.notHEIF }

        guard let meta = try reader.boxes(in: 0 ..< data.count).first(where: { $0.type == "meta" }) else {
            items = []
            primaryID = nil
            return
        }

        // A FullBox: version and flags before the children.
        let children = try reader.boxes(in: meta.content.lowerBound + 4 ..< meta.content.upperBound)
        let idat = children.first { $0.type == "idat" }?.content

        var types: [UInt32: (type: String, contentType: String?)] = [:]
        if let iinf = children.first(where: { $0.type == "iinf" }) {
            types = try reader.itemTypes(iinf.content)
        }

        primaryID = try children.first { $0.type == "pitm" }.map { try reader.primaryID($0.content) }

        var describes: [UInt32: [UInt32]] = [:]
        if let iref = children.first(where: { $0.type == "iref" }) {
            describes = try reader.references("cdsc", in: iref.content)
        }

        guard let iloc = children.first(where: { $0.type == "iloc" }) else {
            items = []
            return
        }

        items = try reader.locations(iloc.content, idat: idat).compactMap { id, extents, location in
            guard let type = types[id] else { return nil }
            return Item(
                id: id, type: type.type, contentType: type.contentType, describes: describes[id] ?? [],
                extents: extents, location: location
            )
        }
    }

    func data(of item: Item, in data: Data) -> Data {
        item.extents.reduce(into: Data()) { $0.append(data[(data.startIndex + $1.lowerBound) ..< (data.startIndex + $1.upperBound)]) }
    }
}

// MARK: - Reading

extension HEIFItems {
    struct Box {
        let type: String
        let content: Range<Int>
    }

    struct Reader {
        let data: Data

        func integer(at offset: Int, width: Int) throws -> Int {
            guard width > 0 else { return 0 }
            guard offset >= 0, offset + width <= data.count else { throw ParseError.truncated }
            let start = data.startIndex + offset
            return data[start ..< start + width].reduce(0) { $0 << 8 | Int($1) }
        }

        func type(at offset: Int) -> String? {
            guard offset + 4 <= data.count else { return nil }
            let start = data.startIndex + offset
            return String(data: data[start ..< start + 4], encoding: .isoLatin1)
        }

        func boxes(in range: Range<Int>) throws -> [Box] {
            var boxes: [Box] = []
            var offset = range.lowerBound

            while offset + 8 <= range.upperBound {
                var size = try integer(at: offset, width: 4)
                guard let type = type(at: offset + 4) else { throw ParseError.truncated }
                var header = 8

                if size == 1 {
                    size = try integer(at: offset + 8, width: 8)
                    header = 16
                } else if size == 0 {
                    size = range.upperBound - offset
                }

                guard size >= header, offset + size <= range.upperBound else { throw ParseError.truncated }

                boxes.append(Box(type: type, content: offset + header ..< offset + size))
                offset += size
            }

            return boxes
        }

        /// NUL-terminated text starting at `offset`, and the offset after its terminator.
        func string(at offset: Int, end: Int) -> (String, Int) {
            var cursor = offset
            while cursor < end, data[data.startIndex + cursor] != 0 { cursor += 1 }
            let text = String(data: data[(data.startIndex + offset) ..< (data.startIndex + cursor)], encoding: .utf8) ?? ""
            return (text, min(cursor + 1, end))
        }

        func itemTypes(_ iinf: Range<Int>) throws -> [UInt32: (type: String, contentType: String?)] {
            let version = try integer(at: iinf.lowerBound, width: 1)
            let entriesStart = iinf.lowerBound + 4 + (version == 0 ? 2 : 4)
            var types: [UInt32: (type: String, contentType: String?)] = [:]

            for infe in try boxes(in: entriesStart ..< iinf.upperBound) where infe.type == "infe" {
                let infeVersion = try integer(at: infe.content.lowerBound, width: 1)
                guard infeVersion >= 2 else { continue }

                var cursor = infe.content.lowerBound + 4
                let idWidth = infeVersion == 2 ? 2 : 4
                let id = UInt32(try integer(at: cursor, width: idWidth))
                cursor += idWidth + 2

                guard let itemType = type(at: cursor) else { throw ParseError.truncated }
                cursor += 4

                let (_, afterName) = string(at: cursor, end: infe.content.upperBound)
                var contentType: String?
                if itemType == "mime" {
                    contentType = string(at: afterName, end: infe.content.upperBound).0
                }

                types[id] = (itemType, contentType)
            }

            return types
        }

        /// A `pitm` box's item ID.
        func primaryID(_ pitm: Range<Int>) throws -> UInt32 {
            let version = try integer(at: pitm.lowerBound, width: 1)
            return UInt32(try integer(at: pitm.lowerBound + 4, width: version == 0 ? 2 : 4))
        }

        /// The `iref` references of `type`, from each item to the items it names.
        func references(_ type: String, in iref: Range<Int>) throws -> [UInt32: [UInt32]] {
            let version = try integer(at: iref.lowerBound, width: 1)
            let idWidth = version == 0 ? 2 : 4
            var result: [UInt32: [UInt32]] = [:]

            for box in try boxes(in: iref.lowerBound + 4 ..< iref.upperBound) where box.type == type {
                var cursor = box.content.lowerBound
                let from = UInt32(try integer(at: cursor, width: idWidth))
                let count = try integer(at: cursor + idWidth, width: 2)
                cursor += idWidth + 2
                guard cursor + count * idWidth <= box.content.upperBound else { throw ParseError.truncated }

                for _ in 0 ..< count {
                    result[from, default: []].append(UInt32(try integer(at: cursor, width: idWidth)))
                    cursor += idWidth
                }
            }

            return result
        }

        func locations(_ iloc: Range<Int>, idat: Range<Int>?) throws -> [(UInt32, [Range<Int>], Location?)] {
            let version = try integer(at: iloc.lowerBound, width: 1)
            var cursor = iloc.lowerBound + 4

            let sizes = try integer(at: cursor, width: 1)
            let offsetSize = sizes >> 4
            let lengthSize = sizes & 0x0F
            let sizes2 = try integer(at: cursor + 1, width: 1)
            let baseOffsetSize = sizes2 >> 4
            let indexSize = version >= 1 ? sizes2 & 0x0F : 0
            cursor += 2

            let countWidth = version < 2 ? 2 : 4
            let count = try integer(at: cursor, width: countWidth)
            cursor += countWidth

            var result: [(UInt32, [Range<Int>], Location?)] = []

            for _ in 0 ..< count {
                let idWidth = version < 2 ? 2 : 4
                let id = UInt32(try integer(at: cursor, width: idWidth))
                cursor += idWidth

                var constructionMethod = 0
                if version >= 1 {
                    constructionMethod = try integer(at: cursor, width: 2) & 0x0F
                    cursor += 2
                }

                cursor += 2 // data_reference_index
                let baseOffset = try integer(at: cursor, width: baseOffsetSize)
                cursor += baseOffsetSize

                let extentCount = try integer(at: cursor, width: 2)
                cursor += 2

                var extents: [Range<Int>] = []
                var location: Location?

                for _ in 0 ..< extentCount {
                    cursor += indexSize
                    let offsetField = cursor
                    let offset = try integer(at: cursor, width: offsetSize)
                    cursor += offsetSize
                    let lengthField = cursor
                    let length = try integer(at: cursor, width: lengthSize)
                    cursor += lengthSize

                    let origin: Int
                    switch constructionMethod {
                    case 0: origin = 0
                    case 1:
                        guard let idat else { throw ParseError.unsupported }
                        origin = idat.lowerBound
                    default: throw ParseError.unsupported
                    }

                    let start = origin + baseOffset + offset
                    guard start + length <= data.count else { throw ParseError.truncated }
                    extents.append(start ..< start + length)

                    if extentCount == 1, constructionMethod == 0, offsetSize >= 4, lengthSize >= 4 {
                        location = Location(
                            baseOffset: baseOffset, offsetField: offsetField, offsetSize: offsetSize,
                            lengthField: lengthField, lengthSize: lengthSize
                        )
                    }
                }

                result.append((id, extents, location))
            }

            return result
        }
    }
}
