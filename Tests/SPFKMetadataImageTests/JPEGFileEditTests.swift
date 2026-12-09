// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-metadata-image

import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import SPFKMetadataImage

struct JPEGFileEditTests {
    // MARK: - Fixture

    /// A 64x48 JPEG from ImageIO at 72 ppi: APP0 JFIF (units 0), APP1 EXIF and ImageIO's own APP13.
    private static func imageIOJPEG() throws -> Data {
        let context = try #require(CGContext(
            data: nil, width: 64, height: 48, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        context.setFillColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 48))
        context.setFillColor(red: 0.9, green: 0.3, blue: 0.1, alpha: 1)
        context.fill(CGRect(x: 10, y: 10, width: 20, height: 12))
        let image = try #require(context.makeImage())

        let output = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(output, "public.jpeg" as CFString, 1, nil))
        let tiff: [CFString: Any] = [
            kCGImagePropertyTIFFXResolution: 72, kCGImagePropertyTIFFYResolution: 72, kCGImagePropertyTIFFResolutionUnit: 2,
        ]
        CGImageDestinationAddImage(destination, image, [kCGImagePropertyTIFFDictionary: tiff] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        return output as Data
    }

    /// IPTC records 2:0, 2:25 and 2:120: 39 bytes, an odd size.
    private static let iptc: Data = {
        func record(_ dataset: UInt8, _ value: [UInt8]) -> [UInt8] {
            [0x1C, 2, dataset, UInt8(value.count >> 8), UInt8(value.count & 0xFF)] + value
        }
        return Data(record(0, [0, 4]) + record(25, Array("odd".utf8)) + record(120, Array("A Photoshop caption".utf8)))
    }()

    private static func resource(_ id: UInt16, _ data: Data) -> Data {
        var bytes = Data("8BIM".utf8) + [UInt8(id >> 8), UInt8(id & 0xFF), 0, 0]
        bytes += (0 ..< 4).reversed().map { UInt8(truncatingIfNeeded: data.count >> (8 * $0)) }
        bytes += data
        if data.count % 2 == 1 { bytes.append(0) }
        return bytes
    }

    private static let resolutionInfo72 = Data([0x00, 0x48, 0, 0, 0, 1, 0, 1, 0x00, 0x48, 0, 0, 0, 1, 0, 1])

    /// A valid Photoshop block: odd IPTC, `0x03ED` at 72 ppi, and an unknown odd resource.
    private static let photoshopBlock = resource(0x0404, iptc) + resource(0x03ED, resolutionInfo72) + resource(0x0FA0, Data("abcde".utf8))

    private static func isEXIF(_ segment: JPEGSegments.Segment) -> Bool {
        segment.marker == JPEGSegments.app1 && segment.payload.starts(with: JPEGSegments.exifPrefix)
    }

    private static func isJFIF(_ segment: JPEGSegments.Segment) -> Bool {
        segment.marker == 0xE0 && segment.payload.starts(with: Data("JFIF\0".utf8))
    }

    private static func isPhotoshop(_ segment: JPEGSegments.Segment) -> Bool {
        segment.marker == JPEGSegments.app13 && segment.payload.starts(with: JPEGSegments.photoshopPrefix)
    }

    /// ImageIO's JPEG with its APP13 replaced by `block`.
    private static func photoshopJPEG(block: Data = photoshopBlock) throws -> Data {
        let base = try imageIOJPEG()
        var file = try JPEGSegments(base)
        let position = try #require(file.segments.firstIndex(where: isEXIF)) + 1
        file.segments.removeAll(where: isPhotoshop)
        file.segments.insert(JPEGSegments.Segment(marker: JPEGSegments.app13, payload: JPEGSegments.photoshopPrefix + block), at: position)
        return try file.file(scanFrom: base)
    }

    private static func removingSegments(_ data: Data, where predicate: (JPEGSegments.Segment) -> Bool) throws -> Data {
        var file = try JPEGSegments(data)
        file.segments.removeAll(where: predicate)
        return try file.file(scanFrom: data)
    }

    // MARK: - Reading

    /// Every APP13 block's resources, read the way Adobe's apps read them: odd data must be
    /// followed by a pad byte. `nil` when a block does not walk.
    private static func strictResources(_ data: Data) throws -> [(id: UInt16, data: Data)]? {
        var resources: [(id: UInt16, data: Data)] = []

        for block in try JPEGSegments(data).payloads(of: JPEGSegments.app13, prefix: JPEGSegments.photoshopPrefix) {
            let bytes = [UInt8](block)
            var index = 0

            while index < bytes.count {
                guard index + 12 <= bytes.count, bytes[index ..< index + 4].elementsEqual("8BIM".utf8) else { return nil }
                let id = UInt16(bytes[index + 4]) << 8 | UInt16(bytes[index + 5])
                var nameLength = 1 + Int(bytes[index + 6])
                if nameLength % 2 == 1 { nameLength += 1 }
                let sizeStart = index + 6 + nameLength
                guard sizeStart + 4 <= bytes.count else { return nil }
                let size = bytes[sizeStart ..< sizeStart + 4].reduce(0) { $0 << 8 | Int($1) }
                let dataStart = sizeStart + 4
                guard dataStart + size + size % 2 <= bytes.count else { return nil }
                resources.append((id, Data(bytes[dataStart ..< dataStart + size])))
                index = dataStart + size + size % 2
            }
        }

        return resources
    }

    private static func resolutionInfo(_ data: Data) throws -> Double? {
        guard let info = try strictResources(data)?.first(where: { $0.id == 0x03ED })?.data, info.count >= 16 else { return nil }
        let fixed = { (offset: Int) in info[offset ..< offset + 4].reduce(0) { $0 << 8 | Int($1) } }
        #expect(fixed(0) == fixed(8))
        return Double(fixed(0)) / 65536
    }

    private static func properties(_ data: Data) throws -> [CFString: Any] {
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        return try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    }

    private static func dpi(_ data: Data) throws -> (width: Double?, height: Double?) {
        let properties = try properties(data)
        return (properties[kCGImagePropertyDPIWidth] as? Double, properties[kCGImagePropertyDPIHeight] as? Double)
    }

    private static func scan(_ data: Data) throws -> Data {
        try Data(data[JPEGSegments(data).scanStart...])
    }

    /// ImageIO's lossless copy with the file's own metadata, as an in-place edit through ImageIO writes it.
    private static func imageIOCopy(_ data: Data) throws -> Data {
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let metadata = try #require(CGImageSourceCopyMetadataAtIndex(source, 0, nil))
        let output = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(output, "public.jpeg" as CFString, 1, nil))
        let options: [CFString: Any] = [
            kCGImageDestinationMetadata: try #require(CGImageMetadataCreateMutableCopy(metadata)),
            kCGImageDestinationMergeMetadata: false,
        ]
        var error: Unmanaged<CFError>?
        #expect(CGImageDestinationCopyImageSource(destination, source, options as CFDictionary, &error))
        return output as Data
    }

    // MARK: - ImageIO

    @Test func theFixtureIsAValidPhotoshopJPEG() throws {
        let fixture = try Self.photoshopJPEG()
        let resources = try #require(try Self.strictResources(fixture))

        #expect(resources.map(\.id) == [0x0404, 0x03ED, 0x0FA0])
        #expect(try Self.resolutionInfo(fixture) == 72)
    }

    /// ImageIO drops the pad after the odd IPTC block it rewrites. A failure here means macOS fixed it.
    @Test func imageIOsLosslessCopyBreaksThePhotoshopBlock() throws {
        #expect(try Self.strictResources(Self.imageIOCopy(Self.photoshopJPEG())) == nil)
    }

    // MARK: - Resolution

    @Test func settingResolutionKeepsThePhotoshopBlockValid() throws {
        let fixture = try Self.photoshopJPEG()
        let edited = try JPEGFileEdit.settingResolution(300, in: fixture)

        let original = try #require(try Self.strictResources(fixture))
        let resources = try #require(try Self.strictResources(edited))
        #expect(resources.map(\.id) == original.map(\.id))
        for (old, new) in zip(original, resources) where old.id != 0x03ED {
            #expect(old.data == new.data)
        }
        #expect(try Self.resolutionInfo(edited) == 300)

        let dpi = try Self.dpi(edited)
        #expect(dpi.width == 300)
        #expect(dpi.height == 300)
    }

    @Test func settingResolutionCopiesEverythingElse() throws {
        let fixture = try Self.photoshopJPEG()
        let edited = try JPEGFileEdit.settingResolution(300, in: fixture)

        #expect(try Self.scan(edited) == Self.scan(fixture))

        let untouched = { (data: Data) in
            try JPEGSegments(data).segments.filter { !Self.isEXIF($0) && !Self.isJFIF($0) && !Self.isPhotoshop($0) }
        }
        #expect(try untouched(edited) == untouched(fixture))
    }

    @Test func aStatedResolutionSetsTheJFIFUnitsToInches() throws {
        let fixture = try Self.photoshopJPEG()
        let jfif = try #require(try JPEGSegments(fixture).segments.first(where: Self.isJFIF))
        #expect(jfif.payload[7] == 0)

        let edited = try #require(try JPEGSegments(JPEGFileEdit.settingResolution(300, in: fixture)).segments.first(where: Self.isJFIF))
        #expect(Array(edited.payload[7 ..< 12]) == [1, 0x01, 0x2C, 0x01, 0x2C])
    }

    @Test func aFractionalResolutionReadsBack() throws {
        let edited = try JPEGFileEdit.settingResolution(72.27, in: Self.photoshopJPEG())

        let dpi = try Self.dpi(edited)
        #expect(abs((dpi.width ?? 0) - 72.27) < 0.01)
        #expect(abs((dpi.height ?? 0) - 72.27) < 0.01)
        #expect(abs((try Self.resolutionInfo(edited) ?? 0) - 72.27) < 0.01)
    }

    @Test func aJFIFOnlyJPEGTakesTheResolutionInItsDensity() throws {
        let fixture = try Self.removingSegments(Self.imageIOJPEG()) { Self.isEXIF($0) || Self.isPhotoshop($0) }
        let edited = try JPEGFileEdit.settingResolution(300, in: fixture)

        let segments = try JPEGSegments(edited).segments
        #expect(!segments.contains(where: Self.isEXIF))
        let jfif = try #require(segments.first(where: Self.isJFIF))
        #expect(Array(jfif.payload[7 ..< 12]) == [1, 0x01, 0x2C, 0x01, 0x2C])
        #expect(try Self.dpi(edited).width == 300)
    }

    @Test func aJPEGWithNeitherJFIFNorEXIFGainsAMinimalEXIF() throws {
        let fixture = try Self.removingSegments(Self.imageIOJPEG()) { Self.isEXIF($0) || Self.isPhotoshop($0) || Self.isJFIF($0) }

        let resolution = try JPEGFileEdit.settingResolution(300, in: fixture)
        #expect(try JPEGSegments(resolution).segments.contains(where: Self.isEXIF))
        let dpi = try Self.dpi(resolution)
        #expect(dpi.width == 300)
        #expect(dpi.height == 300)

        let orientation = try JPEGFileEdit.settingOrientation(6, in: fixture)
        #expect(try Self.properties(orientation)[kCGImagePropertyOrientation] as? Int == 6)
        #expect(try Self.scan(orientation) == Self.scan(fixture))
    }

    @Test func anInvalidResolutionThrows() throws {
        let fixture = try Self.photoshopJPEG()
        for ppi in [0, -1, .nan, .infinity] {
            #expect(throws: JPEGFileEdit.EditError.self) { try JPEGFileEdit.settingResolution(ppi, in: fixture) }
        }
    }

    // MARK: - Orientation

    @Test func settingOrientationLeavesThePhotoshopBlockAlone() throws {
        let fixture = try Self.photoshopJPEG()
        let edited = try JPEGFileEdit.settingOrientation(6, in: fixture)

        #expect(try Self.properties(edited)[kCGImagePropertyOrientation] as? Int == 6)
        #expect(try JPEGSegments(edited).segments.filter(Self.isPhotoshop) == JPEGSegments(fixture).segments.filter(Self.isPhotoshop))
        #expect(try Self.scan(edited) == Self.scan(fixture))
    }

    @Test func anInvalidOrientationThrows() throws {
        let fixture = try Self.photoshopJPEG()
        for orientation in [0, 9] {
            #expect(throws: JPEGFileEdit.EditError.invalidOrientation(orientation)) {
                try JPEGFileEdit.settingOrientation(orientation, in: fixture)
            }
        }
    }

    // MARK: - Repair

    @Test func repairRestoresImageIOsBrokenBlock() throws {
        let fixture = try Self.photoshopJPEG()
        let broken = try Self.imageIOCopy(fixture)
        let repaired = try #require(try JPEGFileEdit.repairingPhotoshopResources(in: broken))

        let resources = try #require(try Self.strictResources(repaired))
        let original = try #require(try Self.strictResources(fixture))
        #expect(Set(resources.map(\.id)) == Set(original.map(\.id)))
        for resource in original where resource.id != PhotoshopResources.iimID {
            #expect(resources.first { $0.id == resource.id }?.data == resource.data)
        }

        // The content is ImageIO's, only re-padded.
        let block = { (data: Data) in
            try PhotoshopResources(JPEGSegments(data).payloads(of: JPEGSegments.app13, prefix: JPEGSegments.photoshopPrefix)[0])
        }
        #expect(try block(repaired) == block(broken))
        #expect(try Self.scan(repaired) == Self.scan(broken))
    }

    @Test func aValidFileNeedsNoRepair() throws {
        #expect(try JPEGFileEdit.repairingPhotoshopResources(in: Self.photoshopJPEG()) == nil)
        #expect(try JPEGFileEdit.repairingPhotoshopResources(in: Self.imageIOJPEG()) == nil)
    }

    /// A block that does not parse, such as one continued in a second segment, is left as found.
    @Test func anUnparsableBlockIsLeftAlone() throws {
        let truncated = Self.resource(0x0404, Self.iptc).prefix(20)
        let fixture = try Self.photoshopJPEG(block: truncated)
        let app13 = try JPEGSegments(fixture).segments.filter(Self.isPhotoshop)

        #expect(try JPEGFileEdit.repairingPhotoshopResources(in: fixture) == nil)
        let edited = try JPEGFileEdit.settingResolution(300, in: fixture)
        #expect(try JPEGSegments(edited).segments.filter(Self.isPhotoshop) == app13)
        #expect(try Self.dpi(edited).width == 300)
    }
}
