import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import MinpodKit

/// Simulate dropping an artist folder with a nested album and a single local cover.
enum ImportCoversTests {
    private static func makeCover(at url: URL) throws {
        guard let ctx = CGContext(data: nil, width: 120, height: 80, bitsPerComponent: 8, bytesPerRow: 480,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw PodError.file }
        ctx.setFillColor(red: 0.1, green: 0.8, blue: 0.5, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 120, height: 80))
        guard let output = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil),
              let image = ctx.makeImage() else { throw PodError.file }
        CGImageDestinationAddImage(output, image, nil)
        guard CGImageDestinationFinalize(output) else { throw PodError.file }
    }

    static func run() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("Poddrop-ImportCovers-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let device = try Fixture.make(at: root.appendingPathComponent("Classic"))
        let store = PodStore(device, storage: root.appendingPathComponent("Mac"))
        let initial = try store.load()
        let original = try store.currentBytes()
        let beforeIssues = try store.auditArtwork(initial) { _ in }
        let band = root.appendingPathComponent("Контур")
        let album = band.appendingPathComponent("Остров")
        try fm.createDirectory(at: album, withIntermediateDirectories: true)
        let sources = ["01 Ветер.wav", "02 Волна.wav", "Cover.PNG"].map { album.appendingPathComponent($0) }
        try Integration.wav(sources[0], scale: 2)
        try Integration.wav(sources[1], scale: 3)
        try makeCover(at: sources[2])
        let sourceBytes = try sources.map { try Data(contentsOf: $0) }
        let artCache = CoverCache(folder: root.appendingPathComponent("Cache"))
        let cacheKey = ReleaseKey("Контур", "Остров")
        let evidence = [CoverSong("Ветер", 124000), CoverSong("Волна", 306000)]
        let location = artCache.location(cacheKey, songs: evidence)
        artCache.store(sourceBytes[2], at: location)
        try Integration.check(artCache.read(location) == sourceBytes[2], "valid cached cover")
        try Integration.check(artCache.location(cacheKey, songs: evidence.reversed()) == location, "cache independent of drop order")
        try Integration.check(artCache.location(cacheKey, songs: [evidence[0]]) != location, "cache excludes title single")
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -90_000)], ofItemAtPath: location.path)
        try Integration.check(artCache.read(location) == nil, "expired image not reused")
        let pictures = root.appendingPathComponent("Pictures")
        try fm.createDirectory(at: pictures, withIntermediateDirectories: false)
        try sourceBytes[2].write(to: pictures.appendingPathComponent("A I A  –  Alien Observer.png"))
        try Integration.check(LocalCovers.inFolder(pictures, album: "A I A-Alien Observer") == sourceBytes[2], "local typography")

        let cancelled = Task {
            try await store.add([band], to: initial, online: false) { text in
                if text.hasPrefix("Подбираю обложки") { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        do {
            _ = try await cancelled.value
            throw PodError("Import ignored cancellation")
        } catch is CancellationError {}
        try Integration.check(try store.currentBytes() == original, "cancelled batch did not edit database")
        try Integration.check(try fm.contentsOfDirectory(atPath: device.musicDir.appendingPathComponent("F00").path).count == initial.songs.count, "cancelled batch cleaned copied audio")

        let report = try await store.add([band], to: initial, online: false) { _ in }
        try Integration.check(report.details.isEmpty, "unexpected import notes: " + report.details.joined())
        let added = try store.load()
        let songs = added.songs.filter { $0.artist == "Контур" && $0.album == "Остров" }
        try Integration.check(added.songs.count == initial.songs.count + 2 && songs.count == 2, "album track count")
        let destinations = try songs.map { try store.songURL($0.ipodPath) }
        try Integration.check(try destinations.map { try Data(contentsOf: $0) } == Array(sourceBytes.prefix(2)), "copied audio")

        let artDir = device.controlDir.appendingPathComponent("Artwork")
        let index = artDir.appendingPathComponent("ArtworkDB")
        let records = try ClassicArtwork.records(in: Data(contentsOf: index))
        try Integration.check(records.count == 1, "one image shared by both tracks")
        let entry = records[0]
        try Integration.check(entry.imageID != 0 && entry.originalSize == sourceBytes[2].count, "source cover size")
        try Integration.check(Set(entry.thumbnails.map(\.formatID)) == [1055,1060,1061], "native Classic formats")
        let files = entry.thumbnails.map { artDir.appendingPathComponent($0.file) }
        for (slot, file) in zip(entry.thumbnails, files) {
            let bytes = try Data(contentsOf: file)
            try Integration.check(slot.offset == 0 && bytes.count == slot.size && bytes.contains { $0 != 0 }, "one nonempty native slot per size")
        }
        let db = try store.editable(added)
        let ids = Set(songs.map(\.id))
        let imported = db.trackChunks.filter { ids.contains($0.u32(at: 16)) }
        try Integration.check(imported.count == 2 && imported.allSatisfy {
            $0.u32(at: 0x160) == entry.imageID && $0.u16(at: 0x7c) == 1 && $0.u8(at: 0xa4) == 1
        }, "both new tracks linked to the shared cover")
        let afterIssues = try store.auditArtwork(added) { _ in }
        try Integration.check(beforeIssues.map(\.id) == afterIssues.map(\.id), "no new album cover issues")

        let undo = try store.undo(added) { _ in }
        try Integration.check(undo.details.isEmpty, "artwork import undo")
        try Integration.check(try store.currentBytes() == original, "byte-exact library after undo")
        try Integration.check((files + destinations + [index]).allSatisfy { !fm.fileExists(atPath: $0.path) }, "no orphan files")
        try Integration.check(try sources.map { try Data(contentsOf: $0) } == sourceBytes, "original album unchanged")
    }
}
