// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-metadata-image

import Foundation
import SPFKBase

/// Where each field has a copy outside the XMP packet. Dataset numbers and tags are those IPTC-IIM
/// 4.2 and EXIF 2.3 (with Microsoft's `XP*` tags) assign.
extension XMPField {
    /// The record 2 dataset holding this field, whose IIM and XMP copies Adobe's apps keep in step.
    var iimDataSet: UInt8? {
        switch self {
        case .title: 5
        case .keywords: 25
        case .instructions: 40
        case .creators: 80
        case .jobTitle: 85
        case .city: 90
        case .subLocation: 92
        case .state: 95
        case .countryCode: 100
        case .country: 101
        case .jobID: 103
        case .headline: 105
        case .credit: 110
        case .source: 115
        case .copyright: 116
        case .description: 120
        case .descriptionWriter: 122
        default: nil
        }
    }

    /// The IFD0 tags holding this field: the TIFF text tags, then the Windows `XP*` tags.
    var exifTags: [UInt16] {
        switch self {
        case .title: [Self.xpTitle]
        case .description: [Self.imageDescription]
        case .creators: [Self.artist, Self.xpAuthor]
        case .copyright: [Self.copyrightTag]
        case .keywords: [Self.xpKeywords]
        default: []
        }
    }

    static let imageDescription: UInt16 = 0x010E
    static let artist: UInt16 = 0x013B
    static let copyrightTag: UInt16 = 0x8298
    static let xpTitle: UInt16 = 0x9C9B
    static let xpComment: UInt16 = 0x9C9C
    static let xpAuthor: UInt16 = 0x9C9D
    static let xpKeywords: UInt16 = 0x9C9E
    static let xpSubject: UInt16 = 0x9C9F

    /// IFD0's XMP packet (`XMLPacket`).
    static let xmpTag: UInt16 = 0x02BC

    /// IFD0's IPTC-IIM block (`IPTC-NAA`).
    static let iimTag: UInt16 = 0x83BB

    /// IFD0's Photoshop image resources.
    static let photoshopTag: UInt16 = 0x8649

    /// UTF-16LE text, unlike the ASCII TIFF tags.
    static let windowsEXIFTags: Set<UInt16> = [xpTitle, xpComment, xpAuthor, xpKeywords, xpSubject]

    static let descriptiveEXIFTags: Set<UInt16> = windowsEXIFTags.union([imageDescription, artist, copyrightTag])

    /// The fields with a copy in IIM or EXIF.
    static let mirroredFields: [XMPField] = allCases.filter { $0.iimDataSet != nil || $0.exifTags.isNotEmpty }

    /// How a list field's items are joined in one EXIF string, and split from one.
    static let exifListSeparator = "; "
}
