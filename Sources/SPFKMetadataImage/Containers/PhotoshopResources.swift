// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-metadata-image

import CryptoKit
import Foundation

/// Photoshop image resources (`8BIM` blocks), as a JPEG's APP13 and a TIFF's tag 34377 hold them.
struct PhotoshopResources: Equatable {
    struct Resource: Equatable {
        let signature: Data
        let id: UInt16

        /// The Pascal name with its length byte and even padding, kept as found.
        let name: Data

        var data: Data
    }

    enum ParseError: Error {
        case truncated
    }

    /// The IPTC-IIM block.
    static let iimID: UInt16 = 0x0404

    /// The MD5 of the IIM block, by which Adobe's apps tell whether another app changed it.
    static let iimDigestID: UInt16 = 0x0425

    var resources: [Resource]

    init(_ data: Data) throws {
        let bytes = [UInt8](data)
        var resources: [Resource] = []
        var index = 0

        while index + 12 <= bytes.count, bytes[index] != 0 {
            let signature = Data(bytes[index ..< index + 4])
            let id = UInt16(bytes[index + 4]) << 8 | UInt16(bytes[index + 5])

            var nameLength = 1 + Int(bytes[index + 6])
            if nameLength % 2 == 1 { nameLength += 1 }

            let sizeStart = index + 6 + nameLength
            guard sizeStart + 4 <= bytes.count else { throw ParseError.truncated }

            let size = bytes[sizeStart ..< sizeStart + 4].reduce(0) { $0 << 8 | Int($1) }
            let dataStart = sizeStart + 4
            guard dataStart + size <= bytes.count else { throw ParseError.truncated }

            resources.append(Resource(
                signature: signature, id: id,
                name: Data(bytes[index + 6 ..< sizeStart]),
                data: Data(bytes[dataStart ..< dataStart + size])
            ))

            // Odd data is padded to even, though ImageIO writes the next resource straight after it.
            index = dataStart + size
            if size % 2 == 1, !bytes[index...].starts(with: signature) { index += 1 }
        }

        self.resources = resources
    }

    var encoded: Data {
        var data = Data()

        for resource in resources {
            data.append(resource.signature)
            data.append(contentsOf: [UInt8(resource.id >> 8), UInt8(resource.id & 0xFF)])
            data.append(resource.name)
            data.append(contentsOf: (0 ..< 4).reversed().map { UInt8(truncatingIfNeeded: resource.data.count >> (8 * $0)) })
            data.append(resource.data)
            if resource.data.count % 2 == 1 { data.append(0) }
        }

        return data
    }

    var iim: Data? {
        resources.first { $0.id == Self.iimID }?.data
    }

    /// Replaces the IIM block, and its digest only where the digest was current.
    ///
    /// A digest that matches says IIM was last written with the XMP, and ImageIO then shows the XMP
    /// over IIM; a stale one makes it show IIM. Making a stale digest current would change which
    /// container every field the edit did not touch is shown from.
    mutating func set(iim: Data) {
        guard let index = resources.firstIndex(where: { $0.id == Self.iimID }) else { return }
        let previous = resources[index].data
        resources[index].data = iim

        if let digest = resources.firstIndex(where: { $0.id == Self.iimDigestID }),
           resources[digest].data == Data(Insecure.MD5.hash(data: previous))
        {
            resources[digest].data = Data(Insecure.MD5.hash(data: iim))
        }
    }
}
