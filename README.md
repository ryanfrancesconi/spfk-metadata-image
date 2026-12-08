# SPFKMetadataImage

[![Version](https://img.shields.io/github/v/tag/ryanfrancesconi/spfk-metadata-image)](https://github.com/ryanfrancesconi/spfk-metadata-image/tags)
[![Swift](https://img.shields.io/endpoint?url=https%3A%2F%2Fswiftpackageindex.com%2Fapi%2Fpackages%2Fryanfrancesconi%2Fspfk-metadata-image%2Fbadge%3Ftype%3Dswift-versions)](https://swiftpackageindex.com/ryanfrancesconi/spfk-metadata-image)
[![Platforms](https://img.shields.io/endpoint?url=https%3A%2F%2Fswiftpackageindex.com%2Fapi%2Fpackages%2Fryanfrancesconi%2Fspfk-metadata-image%2Fbadge%3Ftype%3Dplatforms)](https://swiftpackageindex.com/ryanfrancesconi/spfk-metadata-image)

Reads and writes XMP in image files through ImageIO. It covers keywords, creators, title,
description, copyright, location, rating, label and accessibility text. A write replaces the given
fields, keeps all other metadata in the file, and replaces the file atomically.

## Features

- Read and write any format ImageIO can write, including HEIC
- Write WebP, which ImageIO cannot, by replacing its XMP and EXIF chunks directly and leaving the
  image data untouched
- Read XMP packets ImageIO's parser rejects, such as the single-quoted ones exiftool writes
- `XMPField` clears a field, which a `nil` in `XMPMetadata` cannot express
- `StillImageContainers` reads a JPEG's, TIFF's, DNG's or HEIC's XMP, IPTC-IIM and EXIF apart,
  where every ImageIO view merges them
- Store a packet byte for byte in a JPEG, TIFF, DNG or HEIC, setting changed fields in the IIM and
  EXIF copies the file already holds, without re-encoding or moving any other byte
- DNG is not writable through ImageIO; use
  [spfk-metadata-xmp](https://github.com/ryanfrancesconi/spfk-metadata-xmp) for it

## About

[Spongefork](https://spongefork.com) is a small software studio in Portland, Oregon. Founded in [1999](https://spongefork.com/history/) by musician and developer [Ryan Francesconi](https://ryanfrancesconi.com/), Spongefork began as a live audio improvisation instrument of the same name. From 2026, it returns as a home for media tools and experiments for anyone curating collections of sound, photos or video. Alongside the apps, Spongefork shares open source components on [GitHub](https://github.com/ryanfrancesconi).
