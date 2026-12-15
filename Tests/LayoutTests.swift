import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import MinpodKit

/// An isolated Classic with four distinct covers, a shared link and an unused slot.
enum LayoutTests {
    private static let quiet: ProgressText = { _ in }
    private typealias Files = [String: Data]

    private static func check(_ value: @autoclosure () throws -> Bool, line: Int = #line) throws {
        guard try value() else { throw PodError("LayoutTests.swift, строка \(line)") }
    }

    private static func png(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) throws -> Data {
        guard let ctx = CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8,
                                  bytesPerRow: 128, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw PodError.file }
        ctx.setFillColor(red: red, green: green, blue: blue, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        let bytes = NSMutableData()
        guard let output = CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil),
              let image = ctx.makeImage() else { throw PodError.file }
        CGImageDestinationAddImage(output, image, nil)
        guard CGImageDestinationFinalize(output) else { throw PodError.file }
        return bytes as Data
    }

    private static func setText(_ track: Chunk, _ kind: MHODType, _ value: String) throws {
        guard let field = track.children.first(where: { $0.magic == "mhod" && $0.u32(at: 12) == kind.rawValue })
        else { throw PodError.invalid }
        let payload = ByteWriter()
        payload.appendUInt32(1)
        payload.appendUInt32(UInt32(value.utf16.count * 2))
        payload.appendUInt32(1)
        payload.appendUInt32(0)
        for unit in value.utf16 { payload.appendUInt16(unit) }
        field.trailing = payload.bytes
    }

    private static func prepare(_ store: PodStore) throws -> [UInt64: Data] {
        let db = try store.editable(store.load())
        guard let list = db.trackListHeader, let first = db.trackChunks.first else { throw PodError.invalid }
        for (i, name) in ["MNOP.mp3", "QRST.mp3"].enumerated() {
            let id = UInt32(104 + i)
            let dbid = first.u64(at: 0x70) + UInt64(3 + i)
            let track = first.deepCopy()
            track.setU32(at: 16, id)
            track.setU64(at: 0x70, dbid)
            track.setU64(at: 0xA8, dbid)
            let path = ":iPod_Control:Music:F00:" + name
            try setText(track, .location, path)
            try Data(repeating: UInt8(id), count: Int(track.u32(at: 0x24))).write(to: store.songURL(path))
            list.children.append(track)
            for master in db.masterPlaylists {
                guard let item = master.firstChild("mhip")?.deepCopy() else { throw PodError.invalid }
                item.setU32(at: 24, id)
                item.firstChild("mhod")?.trailing[0] = UInt8(3 + i)
                master.children.append(item)
                master.setU32(at: 16, UInt32(4 + i))
            }
        }
        // Physical image order C A D B. In the artist index A B C D none are neighbours.
        let names = ["Charlie", "Alpha", "Delta", "Bravo"]
        let colors = try [png(1,0,0), png(0,1,0), png(0,0,1), png(1,1,0)]
        var covers = [UInt64: Data]()
        for (i, track) in db.trackChunks.enumerated() {
            let slot = [0, 1, 2, 3, 1][i]
            try setText(track, .artist, names[slot])
            try setText(track, .album, "Album \(slot)")
            try setText(track, .title, "Song \(i)")
            covers[track.u64(at: 0x70)] = colors[slot]
        }
        db.rebuildIndexes()
        var bytes = db.serialize()
        try ChecksumScheme.hash58.apply(to: &bytes, firewireGUID: store.device.firewireGUID)
        try Data(bytes).write(to: store.dbFile)
        let counts = ByteWriter()
        counts.appendMagic("mhdp")
        counts.appendUInt32(96)
        counts.appendUInt32(28)
        counts.appendUInt32(5)
        counts.appendZeros(80)
        for i in 1...5 {
            counts.appendUInt32(UInt32(i))
            counts.appendZeros(24)
        }
        try counts.data.write(to: store.countsFile)
        try FileManager.default.createDirectory(at: store.artDirectory, withIntermediateDirectories: false)
        try Data(repeating: 0xA5, count: 32_768).write(to: store.thumbnailFile("F1055_1.ithmb"))
        return covers
    }

    private static func pixels(_ files: Files) throws -> [UInt32: [UInt32: Data]] {
        guard let index = files["ArtworkDB"] else { throw PodError.file }
        var result = [UInt32: [UInt32: Data]]()
        for image in try ClassicArtwork.records(in: index) {
            var slots = [UInt32: Data]()
            for thumb in image.thumbnails {
                let start = Int(thumb.offset)
                guard let bytes = files[thumb.file], start >= 0, thumb.size > 0,
                      start <= bytes.count - thumb.size else { throw PodError.file }
                slots[thumb.formatID] = bytes.subdata(in: start..<(start + thumb.size))
            }
            try check(Set(slots.keys) == [1055, 1060, 1061] && result[image.imageID] == nil)
            result[image.imageID] = slots
        }
        return result
    }

    static func run() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("Poddrop-Layout-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let storage = root.appendingPathComponent("Mac")
        let device = try Fixture.make(at: root.appendingPathComponent("Classic"))
        let store = PodStore(device, storage: storage)
        func snapshot() throws -> Files {
            var files = Files()
            for name in try fm.contentsOfDirectory(atPath: store.artDirectory.path) {
                files[name] = try Data(contentsOf: store.artDirectory.appendingPathComponent(name))
            }
            return files
        }

        let covers = try prepare(store)
        let original = try store.currentBytes()
        let counts = try store.readCounts()
        let originalArt = try snapshot()
        let db = try store.editable(store.load())
        try check(try store.commit(db, to: store.saveOriginal(db), covers: covers).isEmpty)
        let library = try store.load()
        let music = try store.currentBytes()
        let prior = try snapshot()
        let rasters = try pixels(prior)
        let links = try store.editable(library).trackChunks.map { $0.u32(at: 0x160) }
        try check(library.undo != nil && links.count == 5 && links[1] == links[4])
        try check(Set(links) == Set(rasters.keys) && Set(rasters.values.compactMap { $0[1055] }).count == 4)

        func checkMusic() throws {
            try check(try store.currentBytes() == music && store.readCounts() == counts)
        }
        // Simulate an external write without changing the file size or the catalog.
        func rejectChange(_ files: Files, _ action: () throws -> Report) throws {
            guard let index = files["ArtworkDB"],
                  let t = try ClassicArtwork.records(in: index).first?.thumbnails.first(where: { $0.formatID == 1055 }),
                  let data = files[t.file] else { throw PodError.file }
            let url = try store.thumbnailFile(t.file)
            var changed = data
            changed[Int(t.offset)] ^= 1
            try changed.write(to: url)
            let tampered = try snapshot()
            var refused = false
            do { _ = try action() } catch { refused = true }
            try check(refused && (try snapshot()) == tampered)
            try checkMusic()
            try data.write(to: url)
        }

        let stale = try store.previewLayout(library, progress: quiet)
        try check(stale.count == 4 && stale.pairs == 3 && stale.before == 0 && stale.after == 3 && stale.canOptimize)
        try check(try snapshot() == prior)
        try rejectChange(prior) { try store.optimizeLayout(stale, in: library, progress: quiet) }
        try check(try store.load().undo == library.undo)
        let plan = try store.previewLayout(library, progress: quiet)
        let canceled = Task.detached {
            try store.optimizeLayout(plan, in: library) { status in
                if status.hasPrefix("Сверяю файлы") { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        do {
            _ = try await canceled.value
            throw PodError("Перестановка проигнорировала отмену")
        } catch is CancellationError {}
        try check(try snapshot() == prior && store.load().undo == library.undo)
        try checkMusic()
        let report = try store.optimizeLayout(plan, in: library, progress: quiet)
        try check(report.details.isEmpty)
        try checkMusic()
        let packed = try snapshot()
        try check(try pixels(packed) == rasters)
        try check(packed.values.reduce(0) { $0 + $1.count } < prior.values.reduce(0) { $0 + $1.count })

        let reopened = PodStore(device, storage: storage)
        let optimized = try reopened.load()
        let second = try reopened.previewLayout(optimized, progress: quiet)
        try check(second.count == 4 && second.before == 3 && second.after == 3 && !second.canOptimize)
        try rejectChange(packed) { try reopened.undo(optimized, progress: quiet) }
        // A subsequent music operation must expose the same layout receipt after its undo.
        try check(optimized.undoIsLayout)
        _ = try reopened.remove([101], from: optimized, progress: quiet)
        let removed = try reopened.load()
        try check(!removed.undoIsLayout)
        _ = try reopened.undo(removed, progress: quiet)
        try check(try reopened.load().undo == optimized.undo && snapshot() == packed)

        let restored = PodStore(device, storage: storage)
        try check(try restored.undo(restored.load(), progress: quiet).details.isEmpty)
        try check(try snapshot() == prior)
        try checkMusic()
        // The layout operation shares the music DB fingerprint with the previous edit.
        // Its undo must expose the previous receipt again, including its thumbnail tail.
        let previous = try restored.load()
        try check(previous.undo == library.undo)
        try check(try restored.undo(previous, progress: quiet).details.isEmpty)
        try check(try snapshot() == originalArt && restored.currentBytes() == original && restored.readCounts() == counts)
    }
}
