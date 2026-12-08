// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-metadata-image

import Foundation

/// A JPEG's marker segments up to its first scan, and where the scan starts. Everything from the
/// scan on is entropy-coded data copied as it is.
struct JPEGSegments {
    struct Segment: Equatable {
        let marker: UInt8
        var payload: Data
    }

    enum ParseError: Error {
        case notJPEG
        case truncated
        case segmentTooLarge
    }

    static let app1: UInt8 = 0xE1
    static let app13: UInt8 = 0xED

    static let exifPrefix = Data("Exif\0\0".utf8)
    static let xmpPrefix = Data("http://ns.adobe.com/xap/1.0/\0".utf8)
    static let extendedXMPPrefix = Data("http://ns.adobe.com/xmp/extension/\0".utf8)
    static let photoshopPrefix = Data("Photoshop 3.0\0".utf8)

    /// The most a segment's payload can hold: its length field counts itself.
    static let maximumPayload = 0xFFFF - 2

    var segments: [Segment]

    /// Offset of the first scan's marker in the file.
    let scanStart: Int

    init(_ data: Data) throws {
        let bytes = [UInt8](data.prefix(2))
        guard bytes == [0xFF, 0xD8] else { throw ParseError.notJPEG }

        var segments: [Segment] = []
        var index = data.startIndex + 2

        while true {
            guard index + 2 <= data.endIndex, data[index] == 0xFF else { throw ParseError.truncated }

            var marker = data[index + 1]
            index += 1
            // Fill bytes before a marker.
            while marker == 0xFF {
                index += 1
                guard index + 1 <= data.endIndex else { throw ParseError.truncated }
                marker = data[index]
            }
            index += 1

            if marker == 0xDA {
                scanStart = index - 2 - data.startIndex
                break
            }

            // Markers that stand alone, with no length.
            if marker == 0x01 || (0xD0 ... 0xD7).contains(marker) { continue }
            guard marker != 0xD9 else { throw ParseError.truncated }

            guard index + 2 <= data.endIndex else { throw ParseError.truncated }
            let length = Int(data[index]) << 8 | Int(data[index + 1])
            guard length >= 2, index + length <= data.endIndex else { throw ParseError.truncated }

            segments.append(Segment(marker: marker, payload: Data(data[index + 2 ..< index + length])))
            index += length
        }

        self.segments = segments
    }

    /// The index of the first segment with `marker` whose payload starts with `prefix`.
    func index(of marker: UInt8, prefix: Data) -> Int? {
        segments.firstIndex { $0.marker == marker && $0.payload.starts(with: prefix) }
    }

    /// The payloads, without `prefix`, of every segment with `marker` that has it.
    func payloads(of marker: UInt8, prefix: Data) -> [Data] {
        segments.filter { $0.marker == marker && $0.payload.starts(with: prefix) }.map { Data($0.payload.dropFirst(prefix.count)) }
    }

    /// The file: these segments, then `data`'s scan and everything after it.
    func file(scanFrom data: Data) throws -> Data {
        var file = Data([0xFF, 0xD8])

        for segment in segments {
            guard segment.payload.count <= Self.maximumPayload else { throw ParseError.segmentTooLarge }

            let length = segment.payload.count + 2
            file.append(contentsOf: [0xFF, segment.marker, UInt8(length >> 8), UInt8(length & 0xFF)])
            file.append(segment.payload)
        }

        file.append(data[(data.startIndex + scanStart)...])
        return file
    }
}
