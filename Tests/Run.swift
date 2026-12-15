import Foundation
import MinpodKit

@main
struct Integration {
    static func check(_ ok: Bool, _ why: String) throws {
        if !ok { throw PodError("TEST FAILED · " + why) }
    }
    static func wav(_ url: URL, scale: Int) throws {
        let w = ByteWriter()
        w.appendMagic("RIFF"); w.appendUInt32(36 + 176400); w.appendMagic("WAVE"); w.appendMagic("fmt ")
        w.appendUInt32(16); w.appendUInt16(1); w.appendUInt16(2); w.appendUInt32(44100)
        w.appendUInt32(176400); w.appendUInt16(4); w.appendUInt16(16); w.appendMagic("data"); w.appendUInt32(176400)
        for i in 0..<44100 {
            let v = UInt16(bitPattern: Int16(sin(Double(i * scale) * 0.03) * 400))
            w.appendUInt16(v); w.appendUInt16(v)
        }
        try w.data.write(to: url)
    }

    static func runImport(in root: URL) async throws {
        let fm = FileManager.default
        let album = root.appendingPathComponent("Луна/День")
        let band = album.deletingLastPathComponent()
        try fm.createDirectory(at: album, withIntermediateDirectories: true)
        let song = album.appendingPathComponent("01 Тёплый свет.wav")
        try wav(song, scale: 1)
        let original = try Data(contentsOf: song)
        let flac = album.appendingPathComponent("02 Облака.flac")
        let job = Process()
        job.executableURL = URL(fileURLWithPath: "/usr/bin/afconvert")
        job.arguments = ["-f","flac","-d","flac",song.path,flac.path]
        try job.run()
        job.waitUntilExit()
        try check(job.terminationStatus == 0, "afconvert flac")
        try Data("bad".utf8).write(to: album.appendingPathComponent("bad.mp3"))
        try Data("text".utf8).write(to: album.appendingPathComponent("about.txt"))
        let classic = root.appendingPathComponent("Classic")
        let device: IPodDevice
        if let source = ProcessInfo.processInfo.environment["PODDROP_TEST_FIXTURE"] {
            try fm.copyItem(at: URL(fileURLWithPath: source), to: classic)
            device = IPodDetector().makeDevice(at: classic)
        } else { device = try Fixture.make(at: classic) }
        let store = PodStore(device, storage: root.appendingPathComponent("Local"))
        let before = try store.currentBytes()
        let library = try store.load()
        try check(library.readOnly == nil && library.songs.count == 3, library.readOnly ?? "library")
        let report = try await store.add([band], to: library, progress: { print($0) })
        print(report.text, report.details)
        try check(report.details.filter { $0.contains("bad.mp3") }.count == 1, "bad file")
        let edited = try store.load()
        try check(edited.songs.count == 5 && edited.readOnly == nil && edited.undo != nil, "insertion")
        let added = edited.songs.filter { $0.artist == "Луна" }
        for song in edited.songs.suffix(2) { print(song.name, song.artist, song.album, song.lengthMS, edited.path(song)) }
        try check(added.count == 2 && added.allSatisfy { $0.album == "День" && $0.lengthMS > 900 && edited.path($0) == ["Луна","День"] }, "folder structure")
        let paths = try added.map { try store.songURL($0.ipodPath) }
        try check(paths[0].pathExtension == "wav" && paths[1].pathExtension == "m4a", "formats")
        try check(try Data(contentsOf: paths[0]) == original, "bytes")
        let duplicate = try await store.add([band], to: edited, progress: { _ in })
        print(duplicate.text)
        try check(try store.load().songs.count == 5, "duplicate detection")
        let ids = Set(library.songs.prefix(2).map(\.id))
        _ = try store.remove(ids, from: edited, progress: { _ in })
        let reduced = try store.load()
        try check(reduced.songs.count == 3 && reduced.readOnly == nil, "removal")
        let db = try store.editable(reduced)
        try check(db.userPlaylists.first?.trackIds == [library.songs[2].id], "playlist")
        if ProcessInfo.processInfo.environment["PODDROP_TEST_FIXTURE"] != nil {
            let target = root.appendingPathComponent("Roundtrip")
            try fm.copyItem(at: classic, to: target)
            print("Independent sample",target.path)
        }
        _ = try store.undo(reduced, progress: { _ in })
        let back = try store.load()
        try check(back.fingerprint == edited.fingerprint, "undo remove")
        _ = try store.undo(back, progress: { _ in })
        try check(try store.currentBytes() == before && paths.allSatisfy { !fm.fileExists(atPath: $0.path) }, "undo import")
        try check(try Data(contentsOf: song) == original, "Mac source unchanged")
        _ = try store.remove(Set(library.songs.map(\.id)), from: library, progress: { _ in })
        let empty = try store.load()
        try check(empty.songs.isEmpty, "empty")
        _ = try await store.add([song], to: empty, progress: { _ in })
        try check(try store.load().songs.count == 1, "import after empty library")
        print("PASS · import, FLAC, folders, duplicates, remove, playlists, undo, empty library")
    }
    static func main() async {
        do {
            let root = URL(fileURLWithPath: "/private/tmp").appendingPathComponent("poddrop-tests-" + UUID().uuidString)
            defer { if ProcessInfo.processInfo.environment["PODDROP_TEST_FIXTURE"] == nil { try? FileManager.default.removeItem(at: root) } }
            try await runImport(in: root)
            try await FLACImportTests.run()
            #if REMOVAL
            try RemovalTests.run()
            try OptionsTests.run()
            try await ArtTests.run()
            try await ImportCoversTests.run()
            try await LayoutTests.run()
            try GroupingTests.run()
            print("PASS · guest credits, album grouping, compilations, stale proposals, exact undo")
            print("PASS · Cover Flow layout, exact rasters, stale files, idempotency, previous undo")
            print("PASS · removal options, exact cover matches, import, native thumbnails, repair and rollback")
            #endif
        } catch { print(error); exit(1) }
    }
}
