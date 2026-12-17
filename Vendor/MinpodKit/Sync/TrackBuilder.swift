import Foundation

/// Builds the iTunesDB chunks for a newly added track.
///
/// Use the device header size with fresh music fields, never copying another song’s metadata.
enum TrackBuilder {
    // mhit field offsets (see MhitHeader).
    enum MHIT {
        static let numMhod = 0x0C
        static let trackId = 0x10
        static let visible = 0x14
        static let dateAdded = 0x20
        static let size = 0x24
        static let length = 0x28
        static let trackNumber = 0x2C
        static let trackTotal = 0x30
        static let year = 0x34
        static let bitrate = 0x38
        static let sampleRate32 = 0x3C  // stored as rate << 16
        static let soundCheck = 0x4C
        static let sampleRate2 = 0x88   // 32-bit float, must match sampleRate32
        static let pregap = 0xB8        // 0x184 in libgpod terms (seek+184)
        static let sampleCount = 0xBC   // 64-bit: total audio samples the iPod plays
        static let postgap = 0xC8       // seek+200
        static let gaplessData = 0xF8   // seek+248
        static let gaplessTrackFlag = 0x100
        static let gaplessAlbumFlag = 0x102
        static let playCount = 0x50
        static let playCount2 = 0x54
        static let lastPlayed = 0x58
        static let lastModified = 0x68
        static let bookmarkTime = 0x6C
        static let songId = 0x70        // 8-byte persistent dbid
        static let artworkCount = 0x7C  // i16
        static let artworkSize = 0x80
        static let hasArtwork = 0xA4    // 1 byte: 1 = has artwork
        static let mhiiLink = 0x160     // 4 bytes: references the ArtworkDB mhii image_id
    }
    enum MHIP {
        static let trackId = 0x18
        static let timestamp = 0x1C
    }

    static let macEpochOffset: UInt32 = 2082844800 // seconds between 1904 and 1970

    static func macTimeNow() -> UInt32 {
        UInt32(truncatingIfNeeded: Int64(Date().timeIntervalSince1970) + Int64(macEpochOffset))
    }

    /// Construct a UTF-16LE string data-object (mhod).
    static func makeStringMHOD(type: MHODType, _ string: String) -> Chunk {
        let utf16 = Array(string.utf16).flatMap { [UInt8($0 & 0xff), UInt8($0 >> 8)] }
        let w = ByteWriter()
        w.appendMagic("mhod")
        w.appendUInt32(24)            // header_len
        w.appendUInt32(0)            // total_len (serializer patches)
        w.appendUInt32(type.rawValue)
        w.appendUInt32(0)            // unknown1
        w.appendUInt32(0)            // unknown2
        let header = w.bytes

        let body = ByteWriter()
        body.appendUInt32(1)                      // position
        body.appendUInt32(UInt32(utf16.count))    // string length (bytes)
        body.appendUInt32(1)                      // unknown3 (matches iTunes)
        body.appendUInt32(0)                      // unknown4
        body.append(utf16)

        return Chunk(magic: "mhod", header: header, children: [], trailing: body.bytes, hasTotalLen: true)
    }

    /// Build a new track entry by templating an existing mhit.
    static func makeTrack(headerSize: Int, id: UInt32, dbid: UInt64,
                          meta: AudioMetadata, ipodPath: String,
                          artworkSize: UInt32? = nil) -> Chunk {
        // Chunk's bounded setters skip fields from later revisions, e.g.
        // sample count on a 156-byte record and gapless flags on a 244-byte one.
        let mhit = record("mhit", size: headerSize)
        mhit.trailing = []
        // Codec hints from older iTunes catalogs (libgpod itdb_track.c).
        let pcm = ["aif", "aiff", "wav"].contains(meta.fileExtension)
        let aac = !meta.isAppleLossless && ["m4a", "aac"].contains(meta.fileExtension)
        mhit.setU16(at: 0x7E, pcm ? 0 : 0xFFFF)
        mhit.setU16(at: 0x90, pcm ? 0 : (aac ? 0x33 : 0x0C))
        mhit.setU8(at: 0xB2, 1)
        for i in 0..<6 { mhit.setU8(at: 0x134 + i, 0x80) }
        mhit.setU32(at: 0x168, 1)

        var mhods: [Chunk] = [makeStringMHOD(type: .title, meta.title)]
        if !meta.artist.isEmpty { mhods.append(makeStringMHOD(type: .artist, meta.artist)) }
        if !meta.albumArtist.isEmpty { mhods.append(makeStringMHOD(type: .albumArtist, meta.albumArtist)) }
        if !meta.album.isEmpty { mhods.append(makeStringMHOD(type: .album, meta.album)) }
        if !meta.genre.isEmpty { mhods.append(makeStringMHOD(type: .genre, meta.genre)) }
        mhods.append(makeStringMHOD(type: .filetype, fileTypeDescription(meta)))
        mhods.append(makeStringMHOD(type: .location, ipodPath))
        mhit.children = mhods

        let now = macTimeNow()
        mhit.setU32(at: MHIT.numMhod, UInt32(mhods.count))
        mhit.setU32(at: MHIT.trackId, id)
        mhit.setU32(at: MHIT.visible, 1)
        mhit.setU32(at: 0xD0, 1)  // audio
        mhit.setU32(at: 0x12C, meta.fileSize)
        let marker = ["aif": "AIFF", "alac": "M4A", "aac": "M4A"][meta.fileExtension] ?? meta.fileExtension.uppercased()
        let fileType = (marker + "    ").utf8.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        mhit.setU32(at: 0x18, fileType)
        mhit.setU16(at: 0x1C, meta.fileExtension == "mp3" ? 0x0100 : 0)
        mhit.setU32(at: MHIT.dateAdded, now)
        mhit.setU32(at: MHIT.size, meta.fileSize)
        mhit.setU32(at: MHIT.length, meta.durationMS)
        mhit.setU32(at: MHIT.trackNumber, meta.trackNumber)
        mhit.setU32(at: MHIT.trackTotal, meta.trackTotal)
        mhit.setU32(at: MHIT.year, meta.year)
        mhit.setU32(at: MHIT.bitrate, meta.bitrate)
        mhit.setU32(at: MHIT.sampleRate32, meta.sampleRate << 16)
        mhit.setU32(at: MHIT.sampleRate2, Float(meta.sampleRate).bitPattern) // must match
        mhit.setU32(at: MHIT.soundCheck, 0) // no sound-check data of our own
        // Total samples the iPod plays — cloning the template's value made songs
        // stop near the end; compute it and disable gapless trimming.
        let samples = UInt64((Double(meta.durationMS) / 1000.0) * Double(meta.sampleRate))
        mhit.setU64(at: MHIT.sampleCount, samples)
        mhit.setU32(at: MHIT.pregap, 0)
        mhit.setU32(at: MHIT.postgap, 0)
        mhit.setU32(at: MHIT.gaplessData, 0)
        mhit.setU16(at: MHIT.gaplessTrackFlag, 0)
        mhit.setU16(at: MHIT.gaplessAlbumFlag, 0)
        mhit.setU32(at: MHIT.playCount, 0)
        mhit.setU32(at: MHIT.playCount2, 0)
        mhit.setU32(at: MHIT.lastPlayed, 0)
        mhit.setU32(at: MHIT.lastModified, now)
        mhit.setU32(at: MHIT.bookmarkTime, 0)
        if let artSize = artworkSize {
            mhit.setU16(at: MHIT.artworkCount, 1)      // 1 artwork
            mhit.setU32(at: MHIT.artworkSize, artSize) // original cover byte size
            mhit.setU8(at: MHIT.hasArtwork, 1)
            // mhii_link is set after the ArtworkDB assigns the image_id.
        } else {
            mhit.setU16(at: MHIT.artworkCount, 0)
            mhit.setU32(at: MHIT.artworkSize, 0)
            mhit.setU8(at: MHIT.hasArtwork, 0)
            mhit.setU32(at: MHIT.mhiiLink, 0)
        }
        mhit.setU64(at: MHIT.songId, dbid)
        mhit.setU64(at: 0xA8, dbid)
        return mhit
    }

    static func record(_ magic: String, size: Int) -> Chunk {
        let w = ByteWriter()
        w.appendMagic(magic)
        w.appendUInt32(UInt32(size))
        w.appendZeros(size - 8)
        return Chunk(magic: magic, header: w.bytes, children: [], trailing: [], hasTotalLen: true)
    }

    private static func fileTypeDescription(_ meta: AudioMetadata) -> String {
        if meta.isAppleLossless { return "Apple Lossless audio file" }
        let ext = meta.fileExtension
        switch ext.lowercased() {
        case "mp3": return "MPEG audio file"
        case "m4a", "aac", "alac": return "AAC audio file"
        case "m4b": return "AAC audio book file"
        case "wav": return "WAV audio file"
        case "aif", "aiff": return "AIFF audio file"
        default: return "\(ext.uppercased()) audio file"
        }
    }
}
