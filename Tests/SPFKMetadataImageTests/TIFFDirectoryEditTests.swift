// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-metadata-image

import Foundation
import SPFKTesting
import Testing
@testable import SPFKMetadataImage

struct TIFFDirectoryEditTests {
    private static var exif: Data {
        get throws {
            // Rebased: a chunk payload is a slice whose indices start at its file offset.
            try Data(#require(try WebPContainer(data: Data(contentsOf: TestBundleResources.shared.webp_exif_xmp)).exif))
        }
    }

    @Test func absentTagsLeaveTheBlobAlone() throws {
        #expect(try TIFFDirectoryEdit.removingIFD0Entries([0x9999], from: Self.exif) == nil)
    }

    /// Nothing before the end of the original blob moves except zeroed bytes and the header's
    /// IFD0 offset, so every other offset stays valid.
    @Test func onlyZeroesAndTheHeaderChangeInPlace() throws {
        let original = try Self.exif
        let edited = try #require(try TIFFDirectoryEdit.removingIFD0Entries([0x010E], from: original))

        #expect(edited.count > original.count)
        for index in 8 ..< original.count where edited[index] != original[index] {
            #expect(edited[index] == 0, "byte \(index) changed to a nonzero value")
        }
        #expect(edited.range(of: Data("EXIF description".utf8)) == nil)
        #expect(edited.range(of: Data("EXIF copyright".utf8)) != nil)
    }

    @Test func anEXIFPrefixIsKept() throws {
        let prefix = Data("Exif\0\0".utf8)
        let edited = try #require(try TIFFDirectoryEdit.removingIFD0Entries([0x8298], from: prefix + Self.exif))

        #expect(edited.prefix(6) == prefix)
        #expect(edited.range(of: Data("EXIF copyright".utf8)) == nil)
        #expect(edited.range(of: Data("EXIF description".utf8)) != nil)
    }

    @Test func rejectsANonTIFFBlob() {
        #expect(throws: TIFFDirectoryEdit.ParseError.notTIFF) {
            try TIFFDirectoryEdit.removingIFD0Entries([0x010E], from: Data("not a tiff blob".utf8))
        }
    }

    // MARK: - Numeric values

    /// A header and an empty IFD0, in either byte order.
    private static func emptyTIFF(bigEndian: Bool) -> Data {
        bigEndian
            ? Data([0x4D, 0x4D, 0, 42, 0, 0, 0, 8, 0, 0, 0, 0, 0, 0])
            : Data([0x49, 0x49, 42, 0, 8, 0, 0, 0, 0, 0, 0, 0, 0, 0])
    }

    @Test(arguments: [false, true])
    func rationalAndShortAreWrittenInTheBlobsByteOrder(bigEndian: Bool) throws {
        let edited = try #require(try TIFFDirectoryEdit.editingIFD0Entries([
            0x011A: .rational(numerator: 3001, denominator: 10),
            0x0112: .short(6),
        ], in: Self.emptyTIFF(bigEndian: bigEndian)))

        let layout = try TIFFDirectoryEdit.Layout([UInt8](edited), base: 0)
        let entries = Dictionary(uniqueKeysWithValues: layout.entries.map { (layout.tag(at: $0), $0) })

        let orientation = try #require(entries[0x0112])
        #expect(layout.integer(at: orientation + 2, width: 2) == 3)
        #expect(layout.integer(at: orientation + 4, width: 4) == 1)
        #expect(layout.integer(at: orientation + 8, width: 2) == 6)

        let resolution = try #require(entries[0x011A])
        #expect(layout.integer(at: resolution + 2, width: 2) == 5)
        #expect(layout.integer(at: resolution + 4, width: 4) == 1)
        let value = try #require(layout.value(at: resolution))
        #expect(Array(value) == layout.encode(3001, width: 4) + layout.encode(10, width: 4))

        let expectedShort: [UInt8] = bigEndian ? [0, 6] : [6, 0]
        #expect(Array(edited[orientation + 8 ..< orientation + 10]) == expectedShort)
    }
}
