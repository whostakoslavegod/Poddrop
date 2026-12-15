import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import MinpodKit

enum ArtworkProblem: String, Hashable, Sendable {
    case missing, broken, partial
}

struct ArtworkIssue: Identifiable, Sendable {
    var id: UInt32 { songs[0].id }
    let title: String
    let artist: String
    let songs: [Track]
    let affected: [Track]
    fileprivate let reasons: [ArtworkReason]
    var reason: String {
        let detail = reasons.map { tr($0.ru, $0.en) }.joined(separator: " · ")
        guard kind == .partial else { return detail }
        return tr("\(affected.count) из \(songs.count) · \(detail)", "\(affected.count) of \(songs.count) · \(detail)")
    }
    let kind: ArtworkProblem
    let reusable: ClassicImage?
    var recoverable: Bool { source != nil }
    fileprivate let source: CoverSource?
}

private struct AuditAlbum: Hashable {
    let title: String
    let artist: String
    let albumID: UInt32
}

/// File position is always relative to this device's Artwork folder.
/// The digest prevents recovering unrelated pixels after an external sync.
fileprivate struct CoverSource: Sendable {
    let file: String
    let offset: Int64
    let side: Int
    let digest: String
    var rowWidth: Int { side == 55 ? 56 : side }
    var length: Int { rowWidth * side * 2 }
}

// Keep the original grouping and tie-break order. Choose the display language
// when the issue is shown, so switching languages never requires another scan.
fileprivate struct ArtworkReason: Hashable, Sendable {
    let ru, en: String
    init(_ ru: String, _ en: String) {
        self.ru = ru
        self.en = en
    }
}

private struct ImageHealth {
    var failure: ArtworkReason?
    var best: CoverSource?
    var duplicate = false
    var black = Set<UInt32>()
    var seen = Set<UInt32>()
}

private struct ScanSlot {
    let imageID: UInt32
    let thumb: ClassicThumbnail
    let side: Int
}

extension PodStore {
    private var scanDirectory: URL { device.controlDir.appendingPathComponent("Artwork") }

    private func scanDatabase() throws -> [ClassicImage] {
        let file = scanDirectory.appendingPathComponent("ArtworkDB")
        guard fm.fileExists(atPath: scanDirectory.path) else { return [] }
        try directory(scanDirectory)
        guard fm.fileExists(atPath: file.path) else { return [] }
        guard try (12...134_217_728).contains(size(file)) else {
            throw PodError(tr("Размер ArtworkDB не соответствует формату iPod. Запустите проверку после восстановления базы обложек.", "The size of ArtworkDB is invalid for this iPod. Restore the artwork database and run the check again."))
        }
        let data = try Data(contentsOf: file)
        do { return try ClassicArtwork.records(in: data) }
        catch { throw PodError(tr("Не удалось прочитать ArtworkDB. Проверка обложек остановлена, файлы не изменены.", "Couldn’t read ArtworkDB. The artwork check stopped without changing any files.")) }
    }

    private func validateImages(_ images: [ClassicImage], progress: ProgressText) throws -> [UInt32: ImageHealth] {
        // Classic music covers use the list, full-screen and small now-playing slots.
        // F1068 is an additional video thumbnail, not a required music format.
        let sides: [UInt32: Int] = [1055: 128, 1060: 320, 1061: 55]
        var status = [UInt32: ImageHealth]()
        var files = [String: [ScanSlot]]()
        for image in images {
            if status[image.imageID] != nil {
                status[image.imageID]?.failure = ArtworkReason("Дублируется идентификатор обложки", "Duplicate artwork ID")
                status[image.imageID]?.duplicate = true
                continue
            }
            var state = ImageHealth()
            for thumb in image.thumbnails {
                guard let side = sides[thumb.formatID] else { continue }
                let length = side * (side == 55 ? 56 : side) * 2
                let prefix = "F\(thumb.formatID)_"
                let suffix = ".ithmb"
                let filename = thumb.file
                let index = filename.dropFirst(prefix.count).dropLast(suffix.count)
                guard state.seen.insert(thumb.formatID).inserted,
                      filename.hasPrefix(prefix), filename.hasSuffix(suffix), !index.isEmpty, index.utf8.count <= 6,
                      index.utf8.allSatisfy({ (48...57).contains($0) }),
                      thumb.size == length, thumb.offset >= 0, thumb.offset % Int64(length) == 0,
                      (1...side).contains(thumb.width), (1...side).contains(thumb.height),
                      (0...side-thumb.width).contains(thumb.hpad), (0...side-thumb.height).contains(thumb.vpad)
                else {
                    state.failure = ArtworkReason("Неверные параметры миниатюры \(thumb.formatID)", "Invalid settings for thumbnail \(thumb.formatID)")
                    continue
                }
                files[filename, default: []].append(ScanSlot(imageID: image.imageID, thumb: thumb, side: side))
            }
            if state.seen.count != sides.count {
                state.failure = state.seen.isEmpty ? ArtworkReason("В ArtworkDB нет миниатюр", "No thumbnails in ArtworkDB") : ArtworkReason("Не все размеры обложки записаны", "Some artwork sizes are missing")
            }
            status[image.imageID] = state
        }

        // Read each physical file in ascending order to avoid random seeks on a hard-drive Classic.
        for filename in files.keys.sorted() {
            try Task.checkCancellation()
            guard let entries = files[filename] else { continue }
            let url = scanDirectory.appendingPathComponent(filename)
            guard fm.fileExists(atPath: url.path) else {
                for slot in entries { status[slot.imageID]?.failure = ArtworkReason("Нет файла \(filename)", "Missing file \(filename)") }
                continue
            }
            let length = try size(url)
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            for (i, slot) in entries.sorted(by: { $0.thumb.offset < $1.thumb.offset }).enumerated() {
                if i.isMultiple(of: 32) {
                    try Task.checkCancellation()
                    progress(tr("Проверяю \(filename) · \(i+1) из \(entries.count)", "Checking \(filename) · \(i+1) of \(entries.count)"))
                }
                let thumb = slot.thumb
                guard thumb.offset <= length - Int64(thumb.size) else {
                    status[slot.imageID]?.failure = ArtworkReason("Файл \(filename) обрезан", "File \(filename) is truncated")
                    continue
                }
                try handle.seek(toOffset: UInt64(thumb.offset))
                guard let bytes = try handle.read(upToCount: thumb.size), bytes.count == thumb.size else {
                    status[slot.imageID]?.failure = ArtworkReason("Не удалось прочитать миниатюру \(thumb.formatID)", "Couldn’t read thumbnail \(thumb.formatID)")
                    continue
                }
                if bytes.allSatisfy({ $0 == 0 }) {
                    status[slot.imageID]?.black.insert(thumb.formatID)
                } else if (status[slot.imageID]?.best?.side ?? 0) < slot.side {
                    status[slot.imageID]?.best = CoverSource(file: filename, offset: thumb.offset, side: slot.side, digest: Self.digest(bytes))
                }
            }
        }
        for image in images {
            guard var state = status[image.imageID] else { continue }
            // Completely black cover art is valid. An empty large slot beside a
            // nonempty sibling is suspicious; tiny dark thumbnails can quantize to black.
            if state.failure == nil, state.best != nil, state.black.contains(1060) || state.black.contains(1055) {
                state.failure = ArtworkReason("Одна из крупных миниатюр пустая", "One of the large thumbnails is blank")
            }
            if state.duplicate { state.best = nil }
            status[image.imageID] = state
        }
        return status
    }

    func auditArtwork(_ library: Library, progress: ProgressText) throws -> [ArtworkIssue] {
        progress(tr("Сверяю базу обложек с медиатекой…", "Checking the artwork database against the music library…"))
        let bytes = try currentBytes()
        guard library.device == device, Self.digest(bytes) == library.fingerprint else { throw PodError.changed }
        let db = try parse(bytes)
        var tracks = [UInt32: Chunk]()
        for chunk in db.trackChunks {
            guard tracks.updateValue(chunk, forKey: chunk.u32(at: 16)) == nil else { throw PodError.invalid }
        }
        let images = try scanDatabase()
        let health = try validateImages(images, progress: progress)
        let byDBID = Dictionary(grouping: images.filter { $0.dbid != 0 }, by: \.dbid)
        let byLink = Dictionary(grouping: images.filter { $0.imageID != 0 }, by: \.imageID)
        let albums = Dictionary(grouping: library.songs) { song in
            AuditAlbum(title: song.groupAlbum, artist: song.groupArtist, albumID: tracks[song.id]?.u32(at: 0x120) ?? 0)
        }
        var issues = [ArtworkIssue]()
        for (album, songs) in albums {
            try Task.checkCancellation()
            var affected = [Track]()
            var reasons = [ArtworkReason: Int]()
            var candidates = [String: CoverSource]()
            var reusable = [String: ClassicImage]()
            var absent = 0
            for song in songs {
                guard let track = tracks[song.id] else { throw PodError.changed }
                let link = track.u32(at: 0x160)
                let advertised = track.u8(at: 0xA4) == 1
                let count = track.u16(at: 0x7C)
                let reason: ArtworkReason?
                // Album artwork can be shared. A matching mhii.song_id on each track
                // is not required when mhii_link points to a valid record.
                if link == 0 {
                    if !advertised && count == 0 && track.u32(at: 0x80) == 0 {
                        absent += 1
                        reason = ArtworkReason("Нет обложки", "Missing artwork")
                    } else { reason = ArtworkReason("У трека нет ссылки на обложку", "The track has no artwork link") }
                } else if let record = health[link] {
                    if let failure = record.failure { reason = failure }
                    else if !advertised || count == 0 { reason = ArtworkReason("Ссылка и признаки обложки не совпадают", "The artwork link and flags don’t match") }
                    else { reason = nil }
                } else { reason = ArtworkReason("Ссылка ведёт на отсутствующую запись ArtworkDB", "The artwork link points to a missing entry in ArtworkDB") }
                if let reason {
                    affected.append(song)
                    reasons[reason, default: 0] += 1
                }
                let linked = byLink[link]
                let choices = linked?.count == 1 && health[link]?.best != nil ? linked : byDBID[song.dbid]
                if let choices, choices.count == 1, let match = choices.first, match.imageID != 0,
                   let state = health[match.imageID], let best = state.best {
                    candidates[best.digest] = best
                    if state.failure == nil, match.originalSize > 0 {
                        reusable[best.digest] = match
                    }
                }
            }
            guard !affected.isEmpty else { continue }
            let kind: ArtworkProblem = absent == songs.count ? .missing : affected.count < songs.count ? .partial : .broken
            let detail = reasons.keys.sorted { a,b in
                let x = reasons[a] ?? 0, y = reasons[b] ?? 0
                return x == y ? a.ru < b.ru : x > y
            }
            // If tracks on the same release intentionally have different art, do
            // not automatically propagate a random cover to the affected tracks.
            let source = candidates.count == 1 ? candidates.values.first : nil
            issues.append(ArtworkIssue(title: album.title, artist: album.artist, songs: songs, affected: affected,
                                       reasons: detail, kind: kind, reusable: source.flatMap { reusable[$0.digest] }, source: source))
        }
        guard try Self.digest(currentBytes()) == library.fingerprint else { throw PodError.changed }
        return issues.sorted {
            let comparison = $0.artist.localizedStandardCompare($1.artist)
            if comparison != .orderedSame { return comparison == .orderedAscending }
            let title = $0.title.localizedStandardCompare($1.title)
            return title == .orderedSame ? $0.id < $1.id : title == .orderedAscending
        }
    }

    /// Last-resort recovery from the single unambiguous surviving image in an album.
    func recoverArtwork(_ issue: ArtworkIssue) throws -> Data? {
        guard let source = issue.source else { return nil }
        for path in [device.mountPoint, device.controlDir, scanDirectory] { try directory(path) }
        let url = scanDirectory.appendingPathComponent(source.file)
        guard try size(url) - Int64(source.length) >= source.offset else { throw PodError.changed }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        try file.seek(toOffset: UInt64(source.offset))
        guard let bytes = try file.read(upToCount: source.length), Self.digest(bytes) == source.digest else { throw PodError.changed }
        let png = NSMutableData()
        guard let image = Self.decodeThumbnail(bytes, side: source.side),
              let output = CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(output, image, nil)
        guard CGImageDestinationFinalize(output) else { return nil }
        return png as Data
    }

    /// The small Classic format stores a spare 16-bit pixel after each 55-pixel row.
    /// Both recovery and the album list use the original little-endian RGB565 samples.
    static func decodeThumbnail(_ bytes: Data, side: Int) -> CGImage? {
        guard side == 55 || side == 128 || side == 320 else { return nil }
        let row = (side == 55 ? 56 : side) * 2
        guard bytes.count == row * side else { return nil }
        var rgb = Data(count: side * side * 3)
        rgb.withUnsafeMutableBytes { (output: UnsafeMutableRawBufferPointer) in
            bytes.withUnsafeBytes { (input: UnsafeRawBufferPointer) in
                var j = 0
                for y in 0..<side {
                    for x in 0..<side {
                        let i = y * row + x * 2
                        let pixel = Int(input[i]) | (Int(input[i + 1]) << 8)
                        output[j] = UInt8(((pixel >> 11) & 31) * 255 / 31)
                        output[j + 1] = UInt8(((pixel >> 5) & 63) * 255 / 63)
                        output[j + 2] = UInt8((pixel & 31) * 255 / 31)
                        j += 3
                    }
                }
            }
        }
        guard let provider = CGDataProvider(data: rgb as CFData) else { return nil }
        return CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 24,
                       bytesPerRow: side * 3, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: provider,
                       decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}
