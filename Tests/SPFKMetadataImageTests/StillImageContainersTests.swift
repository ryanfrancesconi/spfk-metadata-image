// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-metadata-image

import Foundation
import SPFKTesting
import Testing
@testable import SPFKMetadataImage

/// Each container read apart, on fixtures whose XMP, IIM and EXIF all disagree.
@Suite(.tags(.file))
struct StillImageContainersTests {
    static let drifted = [
        TestBundleResources.shared.containers_drift_jpg,
        TestBundleResources.shared.containers_drift_tif,
        TestBundleResources.shared.containers_drift_dng,
    ]

    @Test(arguments: drifted)
    func eachContainerKeepsItsOwnValue(url: URL) throws {
        let containers = try StillImageContainers(url: url)

        #expect(containers.containers == [.xmp, .iim, .exif])
        #expect(containers.values(of: .title) == [.xmp: ["XMP Title"], .iim: ["IIM Title"], .exif: ["EXIF Title"]])
        #expect(containers.values(of: .description) == [.xmp: ["XMP Description"], .iim: ["IIM Description"], .exif: ["EXIF Description"]])
        #expect(containers.values(of: .creators) == [.xmp: ["XMP Creator"], .iim: ["IIM Byline"], .exif: ["EXIF Artist"]])
        #expect(containers.values(of: .keywords) == [.xmp: ["xmp1", "xmp2"], .iim: ["iim1", "iim2"], .exif: ["exif1;exif2"]])
        #expect(containers.values(of: .copyright) == [.iim: ["IIM Copyright"], .exif: ["EXIF Copyright"]])
        #expect(containers.values(of: .city) == [.xmp: ["XMP City"], .iim: ["IIM City"]])
    }

    @Test func heifHasNoIIM() throws {
        let containers = try StillImageContainers(url: TestBundleResources.shared.containers_drift_heic)

        #expect(containers.format == .heif)
        #expect(containers.containers == [.xmp, .exif])
        #expect(containers.values(of: .title) == [.xmp: ["XMP Title"], .exif: ["EXIF Title"]])
        #expect(containers.values(of: .creators) == [.xmp: ["XMP Creator"], .exif: ["EXIF Artist"]])
    }

    @Test func aStillWithoutDescriptiveMetadataHoldsNoIIM() throws {
        let containers = try StillImageContainers(url: TestBundleResources.shared.sharksandwich)
        #expect(containers.iim == nil)
        #expect(containers.values(of: .title)[.iim] == nil)
    }

    @Test func otherFormatsAreRefused() {
        #expect(throws: StillImageContainers.ReadError.self) {
            try StillImageContainers(data: Data("not an image".utf8))
        }
    }

    // MARK: - IIM

    @Test func iimRoundTripsAndDeclaresUTF8ForNonASCII() throws {
        var block = try IIMBlock(Data([0x1C, 0x02, 0x05, 0x00, 0x02]) + Data("ab".utf8))
        block.set(5, to: ["Café"])
        block.set(25, to: ["one", "two"])

        let read = try IIMBlock(block.encoded)
        #expect(read.isUTF8)
        #expect(read.strings(5) == ["Café"])
        #expect(read.strings(25) == ["one", "two"])

        block.set(25, to: [])
        #expect(try IIMBlock(block.encoded).strings(25).isEmpty)
    }

    @Test func iimReadsAnExtendedLength() throws {
        let text = String(repeating: "x", count: 0x8100)
        var block = try IIMBlock(Data())
        block.set(120, to: [text])

        #expect(try IIMBlock(block.encoded).strings(120) == [text])
    }
}
