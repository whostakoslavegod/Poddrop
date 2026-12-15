import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import MinpodKit

/// Entirely offline. Only the generated fixture and synthetic pixels are used.
enum ArtTests {
    private static let quiet: ProgressText = { _ in }

    private static func check(_ value: @autoclosure () throws -> Bool, line: Int = #line) throws {
        guard try value() else { throw PodError("ArtTests.swift, строка \(line)") }
    }

    private static func png() throws -> Data {
        guard let ctx = CGContext(data: nil, width: 96, height: 96, bitsPerComponent: 8,
                                  bytesPerRow: 96 * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw PodError.file }
        ctx.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 48, width: 96, height: 48))
        ctx.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 96, height: 48))
        let bytes = NSMutableData()
        guard let output = CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil),
              let image = ctx.makeImage() else { throw PodError.file }
        CGImageDestinationAddImage(output, image, nil)
        guard CGImageDestinationFinalize(output) else { throw PodError.file }
        return bytes as Data
    }

    static func run() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("Poddrop-ArtTests-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let device = try Fixture.make(at: root.appendingPathComponent("Classic"))
        let store = PodStore(device, storage: root.appendingPathComponent("Mac"))
        let folder = device.controlDir.appendingPathComponent("Artwork")
        let index = folder.appendingPathComponent("ArtworkDB")
        let photo = root.appendingPathComponent("cover.png")
        let original = try store.currentBytes()
        let library = try store.load()
        let source = try png()
        try source.write(to: photo)
        let audio = try library.songs.map { try store.songURL($0.ipodPath) }
        let audioData = try audio.map { try Data(contentsOf: $0) }
        func artwork() throws -> [String:Data] {
            guard fm.fileExists(atPath: folder.path) else { return [:] }
            var files = [String:Data]()
            for url in try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                files[url.lastPathComponent] = try Data(contentsOf: url)
            }
            return files
        }
        func audit() throws -> [ArtworkIssue] {
            try store.auditArtwork(store.load(), progress: quiet)
        }
        let missing = try audit()
        try check(missing.count == 2 && missing.allSatisfy { $0.kind == .missing && !$0.recoverable })
        guard let album = missing.first(where: { $0.songs.count == 2 }) else { throw PodError.invalid }

        // Two songs share one image. Check all three native RGB565 layouts,
        // including the spare pixel at the end of each 55-pixel row.
        let manual = try await store.repair([album], in: library, online: false, image: photo, progress: quiet)
        try check(manual.details.isEmpty && (try audit()).map(\.id) == [103])
        let updated = try store.load()
        let db = try store.editable(updated)
        let records = try ClassicArtwork.records(in: Data(contentsOf: index))
        try check(records.count == 1 && records[0].thumbnails.count == 3)
        let entry = records[0]
        try check(entry.imageID != 0 && entry.originalSize == source.count)
        for t in db.trackChunks.prefix(2) {
            try check(t.u32(at: 0x160) == entry.imageID && t.u8(at: 0xa4) == 1 && t.u16(at: 0x7c) == 1)
        }
        try check(db.trackChunks[2].u32(at: 0x160) == 0)
        let expected = [1055: (128,128), 1060: (320,320), 1061: (55,56)]
        let before = try artwork()
        for thumb in entry.thumbnails {
            guard let (side, stride) = expected[Int(thumb.formatID)], let bytes = before[thumb.file] else { throw PodError.invalid }
            try check(thumb.width == side && thumb.height == side && thumb.offset == 0)
            try check(thumb.size == side * stride * 2 && bytes.count == thumb.size)
            let top = (side / 4 * stride + side / 2) * 2
            let bottom = (3 * side / 4 * stride + side / 2) * 2
            try check(bytes[top+1] & 0xf8 == 0xf8 && bytes[top] & 0x1f == 0)
            try check(bytes[bottom+1] & 0xf8 == 0 && bytes[bottom] & 0x1f == 0x1f)
            if stride > side { try check(bytes[side*2] == 0 && bytes[side*2+1] == 0) }
        }

        // Editing the tail outside Poddrop must block undo before either DB changes.
        let full = folder.appendingPathComponent("F1060_1.ithmb")
        let pixels = try Data(contentsOf: full)
        var changed = pixels
        changed[changed.count-1] ^= 1
        try changed.write(to: full)
        let afterExternalChange = try artwork()
        let beforeUndo = try store.currentBytes()
        var refused = false
        do { _ = try store.undo(updated, progress: quiet) } catch { refused = true }
        try check(refused && (try artwork()) == afterExternalChange && (try store.currentBytes()) == beforeUndo)
        try pixels.write(to: full)
        let undone = try store.undo(updated, progress: quiet)
        try check(undone.details.isEmpty && (try artwork()).isEmpty && (try store.currentBytes()) == original)

        // Break one track's link but leave the shared picture intact. The
        // repair must re-link without appending a duplicate thumbnail.
        _ = try await store.repair([album], in: store.load(), online: false, image: photo, progress: quiet)
        let good = try store.currentBytes()
        let assets = try artwork()
        let broken = try store.parse(good)
        let track = broken.trackChunks[1]
        track.setU32(at: 0x160, 0)
        var bytes = broken.serialize()
        try ChecksumScheme.hash58.apply(to: &bytes, firewireGUID: device.firewireGUID)
        try Data(bytes).write(to: device.iTunesDBURL)
        guard let partial = try audit().first(where: { $0.kind == .partial }) else { throw PodError.invalid }
        try check(partial.affected.map(\.id) == [102] && partial.reusable != nil)
        let relink = try await store.repair([partial], in: store.load(), online: false, progress: quiet)
        try check(relink.details.isEmpty && (try store.currentBytes()) == good && (try artwork()) == assets)
        try check(try audit().map(\.id) == [103])

        // With the full-screen file truncated the remaining 128px slot is
        // enough to regenerate the set. Undo must leave even that bad file as found.
        try Data(pixels.prefix(24)).write(to: full)
        let truncated = try artwork()
        guard let damaged = try audit().first(where: { $0.kind == .broken }),
              let recovered = try store.recoverArtwork(damaged) else { throw PodError.invalid }
        try check(damaged.reusable == nil && damaged.affected.count == 2 && ClassicArtwork.canDecode(recovered))
        let repaired = try await store.repair([damaged], in: store.load(), online: false, progress: quiet)
        try check(repaired.details.isEmpty && (try audit()).map(\.id) == [103])
        try check(try Data(contentsOf: full) == Data(pixels.prefix(24)))
        _ = try store.undo(store.load(), progress: quiet)
        try check(try artwork() == truncated && store.currentBytes() == good)
        try check(try audio.map { try Data(contentsOf: $0) } == audioData)
    }
}
