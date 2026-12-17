import Foundation
import AVFoundation

/// Metadata extracted from a source audio file, used to populate a new track.
public struct AudioMetadata: Sendable {
    public var title: String
    public var artist: String
    public var albumArtist = ""
    public var album: String
    public var genre: String
    public var durationMS: UInt32
    public var trackNumber: UInt32
    public var trackTotal: UInt32
    public var year: UInt32
    public var bitrate: UInt32      // kbps
    public var sampleRate: UInt32   // Hz
    public var fileSize: UInt32
    public var fileExtension: String
    public var isAppleLossless = false // Both AAC and ALAC can be stored in .m4a.
    public var artworkData: Data?   // embedded cover image bytes (JPEG/PNG), if any

    /// Audio extensions an iPod classic / nano / video can play.
    public static let supportedExtensions: Set<String> = ["mp3", "m4a", "aac", "aif", "aiff", "wav", "m4b", "alac"]

    // AVFoundation's asynchronous loaders were added after Mojave. Normalize
    // values once at the boundary so both builds share the exact same tag parser.
    private struct Tag {
        let item: AVMetadataItem
        var text: String?
        var data: Data?
        var number: NSNumber?

        var isPicture: Bool { item.commonKey == .commonKeyArtwork }
        var isTrack: Bool {
            switch item.identifier {
            case .id3MetadataTrackNumber, .iTunesMetadataTrackNumber: return true
            default: return item.identifier?.rawValue.hasPrefix("vorb/") == true
            }
        }
        var needsData: Bool { isPicture || item.identifier == .iTunesMetadataTrackNumber }
    }

    #if PODDROP_LEGACY
    // Called on the serial import worker, never on the AppKit thread.
    public static func read(url: URL) -> AudioMetadata {
        let asset = AVURLAsset(url: url)
        let track = asset.tracks(withMediaType: .audio).first
        let tags = asset.metadata.map { item -> Tag in
            var tag = Tag(item: item)
            if tag.needsData { tag.data = item.dataValue }
            if !tag.isPicture { tag.text = item.stringValue }
            if tag.isTrack && tag.text == nil { tag.number = item.numberValue }
            return tag
        }
        return decode(url: url, duration: asset.duration, tags: tags, rate: track?.estimatedDataRate,
                      format: (track?.formatDescriptions as? [CMFormatDescription])?.first)
    }
    #else
    public static func read(url: URL) async -> AudioMetadata {
        let asset = AVURLAsset(url: url)
        let duration = try? await asset.load(.duration)
        var tags = [Tag]()
        for item in (try? await asset.load(.metadata)) ?? [] {
            var tag = Tag(item: item)
            if tag.needsData { tag.data = try? await item.load(.dataValue) }
            if !tag.isPicture { tag.text = try? await item.load(.stringValue) }
            if tag.isTrack && tag.text == nil { tag.number = try? await item.load(.numberValue) }
            tags.append(tag)
        }
        let track = try? await asset.loadTracks(withMediaType: .audio).first
        let rate = try? await track?.load(.estimatedDataRate)
        let format = try? await track?.load(.formatDescriptions).first
        return decode(url: url, duration: duration, tags: tags, rate: rate, format: format)
    }
    #endif

    private static func decode(url: URL, duration: CMTime?, tags: [Tag], rate: Float?,
                               format: CMFormatDescription?) -> AudioMetadata {
        let ext = url.pathExtension.lowercased()
        let fileSize = (try? UInt32(clamping: FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int ?? 0)) ?? 0
        let fallbackTitle = url.deletingPathExtension().lastPathComponent

        var meta = AudioMetadata(
            title: fallbackTitle, artist: "", album: "", genre: "",
            durationMS: 0, trackNumber: 0, trackTotal: 0, year: 0,
            bitrate: 0, sampleRate: 0, fileSize: fileSize, fileExtension: ext,
            artworkData: nil
        )

        if let duration {
            let seconds = CMTimeGetSeconds(duration)
            if seconds.isFinite && seconds > 0 && seconds < 4294967 { meta.durationMS = UInt32(seconds * 1000) }
        }

        for tag in tags {
            guard let common = tag.item.commonKey else { continue }
            if common == .commonKeyArtwork {
                if meta.artworkData == nil, let data = tag.data, !data.isEmpty { meta.artworkData = data }
                continue
            }
            guard let text = tag.text, !text.isEmpty else { continue }
            switch common {
            case .commonKeyTitle: meta.title = text
            case .commonKeyArtist, .commonKeyAuthor:
                if meta.artist.isEmpty { meta.artist = text }
            case .commonKeyAlbumName: meta.album = text
            case .commonKeyType: meta.genre = text
            default: break
            }
        }
        extractExtras(from: tags, into: &meta)

        if let rate, rate > 0 && rate < 4e12 { meta.bitrate = UInt32(rate / 1000.0) }
        if let format, let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee {
            meta.isAppleLossless = asbd.mFormatID == kAudioFormatAppleLossless
            if asbd.mSampleRate > 0 && asbd.mSampleRate < 1e7 { meta.sampleRate = UInt32(asbd.mSampleRate) }
        }

        // Derive bitrate if the container didn't report one.
        if meta.bitrate == 0, meta.durationMS > 0 {
            meta.bitrate = UInt32(clamping: UInt64(Double(fileSize) * 8.0 / Double(meta.durationMS)))
        }
        return meta
    }

    /// Genre / track number / year live under format-specific identifiers.
    private static func extractExtras(from tags: [Tag], into meta: inout AudioMetadata) {
        for tag in tags {
            let item = tag.item
            guard let id = item.identifier else { continue }
            // AVFoundation exposes these FLAC Vorbis comments without iTunes/ID3 keys.
            if id.rawValue.hasPrefix("vorb/"), let key = item.key as? String {
                let name = key.uppercased().filter { $0 != " " && $0 != "_" }
                switch name {
                case "ALBUMARTIST":
                    if meta.albumArtist.isEmpty, let v = tag.text { meta.albumArtist = v }
                case "GENRE":
                    if meta.genre.isEmpty, let v = tag.text { meta.genre = v }
                case "DATE", "YEAR":
                    if meta.year == 0, let v = tag.text { meta.year = UInt32(v.prefix(4)) ?? 0 }
                case "TRACK", "TRACKNUMBER":
                    let (number, total) = parseTrack(tag)
                    meta.trackNumber = number
                    if meta.trackTotal == 0 { meta.trackTotal = total }
                case "TRACKTOTAL", "TOTALTRACKS":
                    if let v = tag.text, let total = UInt32(v), total > 0 { meta.trackTotal = total }
                default: break
                }
                continue
            }
            switch id {
            case .iTunesMetadataAlbumArtist, .id3MetadataBand:
                if let v = tag.text, !v.isEmpty { meta.albumArtist = v }
            case .id3MetadataContentType, .iTunesMetadataUserGenre, .iTunesMetadataPredefinedGenre:
                if meta.genre.isEmpty, let v = tag.text, !v.isEmpty { meta.genre = v }
            case .id3MetadataTrackNumber, .iTunesMetadataTrackNumber:
                let (number, total) = parseTrack(tag)
                meta.trackNumber = number
                if total > 0 { meta.trackTotal = total }
            case .id3MetadataYear, .id3MetadataRecordingTime, .iTunesMetadataReleaseDate:
                if meta.year == 0, let v = tag.text {
                    meta.year = UInt32(v.prefix(4)) ?? 0
                }
            default: break
            }
        }
    }

    private static func parseTrack(_ tag: Tag) -> (UInt32, UInt32) {
        if tag.item.identifier == .iTunesMetadataTrackNumber, let data = tag.data, data.count >= 4 {
            // iTunes "trkn" atom: bytes 2-3 = track, 4-5 = total (big-endian)
            let track = (UInt32(data[2]) << 8) | UInt32(data[3])
            let total = data.count >= 6 ? (UInt32(data[4]) << 8) | UInt32(data[5]) : 0
            if track > 0 { return (track, total) }
        }
        if let s = tag.text {
            let parts = s.split(separator: "/")
            let track = UInt32(parts.first ?? "") ?? 0
            let total = parts.count > 1 ? (UInt32(parts[1]) ?? 0) : 0
            return (track, total)
        }
        if let n = tag.number { return (n.uint32Value, 0) }
        return (0, 0)
    }
}
