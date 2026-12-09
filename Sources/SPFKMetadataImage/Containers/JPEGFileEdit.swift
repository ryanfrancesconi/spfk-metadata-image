// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-metadata-image

import Foundation

/// Edits a JPEG by rewriting its marker segments. Every other byte, the scan data included, is
/// copied as found, so Photoshop's resources survive where an ImageIO rewrite drops a pad byte.
public enum JPEGFileEdit {
    public enum EditError: Error, Equatable {
        case invalidResolution(Double)
        case invalidOrientation(Int)
    }

    /// `data` at `ppi` pixels per inch: in EXIF IFD0, a JFIF density and Photoshop's resolution
    /// record, each where present. A JPEG with neither EXIF nor JFIF gains a minimal EXIF segment.
    public static func settingResolution(_ ppi: Double, in data: Data) throws -> Data {
        // Photoshop's record holds 16.16 fixed point; JFIF holds a whole density of at least 1.
        guard ppi >= 1, ppi < 32768 else { throw EditError.invalidResolution(ppi) }

        var file = try JPEGSegments(data)
        let jfif = file.segments.firstIndex { $0.marker == app0 && $0.payload.starts(with: jfifPrefix) && $0.payload.count >= 12 }

        if let jfif {
            let density = UInt16(max(1, ppi.rounded()))
            let bytes: [UInt8] = [1, UInt8(density >> 8), UInt8(density & 0xFF), UInt8(density >> 8), UInt8(density & 0xFF)]
            let start = file.segments[jfif].payload.startIndex + 7
            file.segments[jfif].payload.replaceSubrange(start ..< start + 5, with: bytes)
        }

        if jfif == nil || file.index(of: JPEGSegments.app1, prefix: JPEGSegments.exifPrefix) != nil {
            let (numerator, denominator) = rational(ppi)
            try setIFD0([
                xResolutionTag: .rational(numerator: numerator, denominator: denominator),
                yResolutionTag: .rational(numerator: numerator, denominator: denominator),
                resolutionUnitTag: .short(2),
            ], in: &file)
        }

        let fixed = UInt32((ppi * 65536).rounded())
        let fixedBytes = (0 ..< 4).reversed().map { UInt8(truncatingIfNeeded: fixed >> (8 * $0)) }

        for index in photoshopSegments(file) {
            guard var resources = parsedResources(file.segments[index].payload),
                  let info = resources.resources.firstIndex(where: { $0.id == resolutionInfoID }),
                  resources.resources[info].data.count >= 16
            else { continue }

            // Each axis: resolution, then its display unit (1, pixels per inch).
            var record = [UInt8](resources.resources[info].data)
            record.replaceSubrange(0 ..< 6, with: fixedBytes + [0, 1])
            record.replaceSubrange(8 ..< 14, with: fixedBytes + [0, 1])
            resources.resources[info].data = Data(record)

            file.segments[index].payload = JPEGSegments.photoshopPrefix + resources.encoded
        }

        return try file.file(scanFrom: data)
    }

    /// `data` with EXIF orientation `orientation` (1 through 8), adding a minimal EXIF segment when
    /// there is none.
    public static func settingOrientation(_ orientation: Int, in data: Data) throws -> Data {
        guard (1 ... 8).contains(orientation) else { throw EditError.invalidOrientation(orientation) }

        var file = try JPEGSegments(data)
        try setIFD0([orientationTag: .short(UInt16(orientation))], in: &file)
        return try file.file(scanFrom: data)
    }

    /// `data` with every Photoshop resource block re-encoded so each odd-sized resource is padded,
    /// or `nil` when every block already was.
    public static func repairingPhotoshopResources(in data: Data) throws -> Data? {
        var file = try JPEGSegments(data)
        var repaired = false

        for index in photoshopSegments(file) {
            guard let resources = parsedResources(file.segments[index].payload) else { continue }

            let encoded = resources.encoded
            guard !file.segments[index].payload.dropFirst(JPEGSegments.photoshopPrefix.count).starts(with: encoded) else { continue }

            file.segments[index].payload = JPEGSegments.photoshopPrefix + encoded
            repaired = true
        }

        return repaired ? try file.file(scanFrom: data) : nil
    }

    // MARK: - Segments

    private static let app0: UInt8 = 0xE0
    private static let jfifPrefix = Data("JFIF\0".utf8)
    private static let resolutionInfoID: UInt16 = 0x03ED

    private static let orientationTag: UInt16 = 0x0112
    private static let xResolutionTag: UInt16 = 0x011A
    private static let yResolutionTag: UInt16 = 0x011B
    private static let resolutionUnitTag: UInt16 = 0x0128

    /// `Exif\0\0`, a big-endian header and an empty IFD0.
    private static let minimalEXIF = JPEGSegments.exifPrefix + Data([0x4D, 0x4D, 0, 42, 0, 0, 0, 8, 0, 0, 0, 0, 0, 0])

    private static func photoshopSegments(_ file: JPEGSegments) -> [Int] {
        file.segments.indices.filter {
            file.segments[$0].marker == JPEGSegments.app13 && file.segments[$0].payload.starts(with: JPEGSegments.photoshopPrefix)
        }
    }

    /// A block continued in a following segment does not parse alone, and is left as found.
    private static func parsedResources(_ payload: Data) -> PhotoshopResources? {
        do {
            return try PhotoshopResources(payload.dropFirst(JPEGSegments.photoshopPrefix.count))
        } catch {
            return nil
        }
    }

    /// Edits IFD0 of the EXIF segment, inserting a minimal one after any APP0 when there is none.
    private static func setIFD0(_ changes: [UInt16: TIFFDirectoryEdit.Value], in file: inout JPEGSegments) throws {
        let index: Int
        if let exif = file.index(of: JPEGSegments.app1, prefix: JPEGSegments.exifPrefix) {
            index = exif
        } else {
            index = file.segments.firstIndex { $0.marker != app0 } ?? file.segments.count
            file.segments.insert(JPEGSegments.Segment(marker: JPEGSegments.app1, payload: minimalEXIF), at: index)
        }

        if let edited = try TIFFDirectoryEdit.editingIFD0Entries(changes, in: file.segments[index].payload) {
            file.segments[index].payload = edited
        }
    }

    /// `ppi` exactly when whole, else to four decimal places, reduced.
    private static func rational(_ ppi: Double) -> (UInt32, UInt32) {
        var numerator = UInt32((ppi * 10000).rounded())
        var denominator: UInt32 = 10000

        var a = numerator, b = denominator
        while b != 0 { (a, b) = (b, a % b) }
        if a > 1 {
            numerator /= a
            denominator /= a
        }
        return (numerator, denominator)
    }
}
