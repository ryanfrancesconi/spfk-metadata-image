// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-metadata-image

import Foundation
import ImageIO
import SPFKBase

/// Writes a JPEG's, TIFF's or HEIF's XMP packet and its IIM and EXIF copies apart, changing no other
/// byte. ``writeMetadata(_:clearing:url:)`` goes through `CGImageDestinationCopyImageSource`, which
/// rewrites IIM and EXIF from one merged view of all three containers.
extension ImageXMP {
    public enum ContainerWriteError: Error {
        /// A JPEG's standard packet does not fit one APP1 segment.
        case packetTooLarge
    }

    /// The part of a JPEG's XMP its standard packet does not hold, and the MD5 digest the standard
    /// packet names it by.
    public struct ExtendedPacket: Sendable, Equatable {
        public let packet: String
        public let digest: String

        public init(packet: String, digest: String) {
            self.packet = packet
            self.digest = digest
        }
    }

    /// The format ``writeContainers(packet:mirrored:url:)`` writes, from the file's first bytes;
    /// `nil` for any other.
    public static func keptContainerFormat(url: URL) -> StillImageContainers.Format? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        return (try? handle.read(upToCount: 12)).flatMap { StillImageContainers.format(of: $0) }
    }

    /// Stores `packet` as the file's XMP, byte for byte, and sets each field in `mirrored` in the IIM
    /// datasets and EXIF tags already holding it; an empty value removes it there. `nil` removes the
    /// packet.
    ///
    /// A HEIF without an XMP item gets one through ImageIO, which keeps the EXIF item as it was.
    ///
    /// - Parameter extended: a JPEG's extended XMP afterward; `nil` removes any.
    /// - Throws: ``ContainerWriteError/packetTooLarge`` for a JPEG packet over one segment.
    public static func writeContainers(
        packet: String?,
        extended: ExtendedPacket? = nil,
        mirrored: [XMPField: [String]],
        url: URL
    ) throws {
        guard let format = keptContainerFormat(url: url) else {
            throw ImageXMPError.writeFailed(url, underlying: nil)
        }

        let packetData = packet.map { Data($0.utf8) }

        do {
            let data = try Data(contentsOf: url, options: .alwaysMapped)
            let output: Data

            switch format {
            case .jpeg:
                output = try ContainerSplice.jpeg(data, packet: packetData, extended: extended, mirrored: mirrored)

            case .tiff:
                output = try ContainerSplice.tiff(data, packet: packetData, mirrored: mirrored)

            case .heif:
                do {
                    output = try ContainerSplice.heif(data, packet: packetData, mirrored: mirrored)
                } catch ContainerSplice.SpliceError.noXMPItem {
                    try addingHEIFPacket(packetData, mirrored: mirrored, url: url)
                    return
                }
            }

            guard output != data else { return }
            try replaceAtomically(url) { try output.write(to: $0) }

        } catch let error as ContainerWriteError {
            throw error
        } catch let error as ImageXMPError {
            throw error
        } catch {
            throw ImageXMPError.writeFailed(url, underlying: error)
        }
    }

    /// ImageIO adds the XMP item, then the item is replaced with `packet`'s own bytes and the EXIF
    /// item edited.
    private static func addingHEIFPacket(_ packet: Data?, mirrored: [XMPField: [String]], url: URL) throws {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let uti = CGImageSourceGetType(source) else {
            throw ImageXMPError.sourceCreationFailed(url)
        }

        guard let packet, let metadata = CGImageMetadataCreateFromXMPData(packet as CFData) else {
            throw ImageXMPError.writeFailed(url, underlying: nil)
        }

        try replaceAtomically(url) { tempURL in
            guard let destination = CGImageDestinationCreateWithURL(tempURL as CFURL, uti, 1, nil) else {
                throw ImageXMPError.destinationCreationFailed(url)
            }

            let options: [CFString: Any] = [
                kCGImageDestinationMetadata: metadata,
                kCGImageDestinationMergeMetadata: false,
            ]

            var copyError: Unmanaged<CFError>?
            guard CGImageDestinationCopyImageSource(destination, source, options as CFDictionary, &copyError) else {
                throw ImageXMPError.writeFailed(url, underlying: copyError?.takeUnretainedValue())
            }

            let written = try Data(contentsOf: tempURL)
            try ContainerSplice.heif(written, packet: packet, mirrored: mirrored).write(to: tempURL)
        }
    }
}
