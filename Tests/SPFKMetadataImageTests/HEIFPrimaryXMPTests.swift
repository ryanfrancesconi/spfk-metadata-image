// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-metadata-image

import Foundation
import SPFKBase
import SPFKBaseTesting
import SPFKTesting
import Testing
@testable import SPFKMetadataImage

/// A HEIF's XMP is the item describing its primary image, never another image's (a gain map's).
@Suite(.tags(.file, .xmp))
final class HEIFPrimaryXMPTests: BinTestCase {
    static let edited = #"<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description rdf:about="" xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title><rdf:Alt><rdf:li xml:lang="x-default">Edited</rdf:li></rdf:Alt></dc:title></rdf:Description></rdf:RDF></x:xmpmeta>"#

    /// Every XMP item with its bytes, found by content type alone.
    private func xmpItems(_ data: Data) throws -> [(item: HEIFItems.Item, packet: String)] {
        let items = try HEIFItems(data)
        return items.items
            .filter { $0.type == "mime" && $0.contentType == "application/rdf+xml" }
            .map { ($0, String(decoding: items.data(of: $0, in: data), as: UTF8.self)) }
    }

    private func gainMapPacket(_ data: Data) throws -> String? {
        try xmpItems(data).first { $0.packet.contains("HDRGainMap") }?.packet
    }

    private func copy(_ url: URL) throws -> URL {
        let target = bin.appendingPathComponent(url.lastPathComponent)
        try FileManager.default.copyItem(at: url, to: target)
        return target
    }

    @Test func readsThePrimaryImagesPacket() throws {
        let packet = try #require(try StillImageContainers(url: TestBundleResources.shared.heif_gainmap_xmp).xmpPacket)

        #expect(packet.contains("Primary"))
        #expect(!packet.contains("HDRGainMap"))
    }

    @Test func readsNoPacketWhenOnlyAnotherImageHasOne() throws {
        #expect(try StillImageContainers(url: TestBundleResources.shared.heif_gainmap_xmp_only).xmpPacket == nil)
    }

    /// Only the primary's item moves: its old bytes are zeroed, its `iloc` entry repointed, and its
    /// new bytes appended. Every other byte, the gain map's XMP included, is kept.
    @Test func writeReplacesOnlyThePrimaryImagesItem() throws {
        let url = try copy(TestBundleResources.shared.heif_gainmap_xmp)
        let before = try Data(contentsOf: url)
        let primary = try #require(try xmpItems(before).first { $0.packet.contains("Primary") }?.item)
        let location = try #require(primary.location)

        try ImageXMP.writeContainers(packet: Self.edited, mirrored: [:], url: url)

        let after = try Data(contentsOf: url)
        #expect(try StillImageContainers(url: url).xmpPacket == Self.edited)
        #expect(try gainMapPacket(after) == gainMapPacket(before))

        let allowed = primary.extents + [
            location.offsetField ..< location.offsetField + location.offsetSize,
            location.lengthField ..< location.lengthField + location.lengthSize,
        ]
        let changed = (0 ..< before.count).filter { before[before.startIndex + $0] != after[after.startIndex + $0] }
        #expect(changed.allSatisfy { offset in allowed.contains { $0.contains(offset) } })
        #expect(after.count > before.count)
    }

    @Test func writeAddsAnItemForThePrimaryBesideAnotherImagesPacket() throws {
        let url = try copy(TestBundleResources.shared.heif_gainmap_xmp_only)
        let gainMap = try #require(try gainMapPacket(Data(contentsOf: url)))

        try ImageXMP.writeContainers(packet: Self.edited, mirrored: [:], url: url)

        #expect(try StillImageContainers(url: url).xmpPacket == Self.edited)
        #expect(try gainMapPacket(Data(contentsOf: url)) == gainMap)
    }
}
