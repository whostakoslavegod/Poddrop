import Foundation
import MinpodKit

enum RemovalTests {
    private static let fm = FileManager.default

    static func run() throws {
        let root = fm.temporaryDirectory.appendingPathComponent("poddrop-removal-\(UUID())")
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        func store(_ name: String) throws -> PodStore {
            let base = root.appendingPathComponent(name)
            let device = try Fixture.make(at: base.appendingPathComponent("Player"))
            return PodStore(device, storage: base.appendingPathComponent("BackupsOnMac"))
        }
        try roundTrip(store("roundTrip"))
        try changedBackup(store("changedBackup"))
        try wrongSignature(store("signature"))
        try unsafePaths(store("unsafePaths"))
        try sharedAudio(store("sharedAudio"))
    }

    private static func check(_ condition: @autoclosure () throws -> Bool, line: Int = #line) throws {
        guard try condition() else { throw PodError("RemovalTests.swift, строка \(line)") }
    }

    private static func expectFailure(line: Int = #line, _ operation: () throws -> Report) throws {
        do { _ = try operation() } catch { return }
        throw PodError("RemovalTests.swift, строка \(line). Операция должна была завершиться отказом.")
    }

    private static func roundTrip(_ store: PodStore) throws {
        let initial = try store.load()
        try check(initial.readOnly == nil && initial.undo == nil && initial.songs.map(\.id) == [101, 102, 103])
        let db = try store.currentBytes()
        let urls = try initial.songs.map { try store.songURL($0.ipodPath) }
        let files = try urls.map { try Data(contentsOf: $0) }
        let sysInfo = try Data(contentsOf: store.device.sysInfoURL)
        let playlists = try userPlaylistBytes(store)
        try check(playlists.count == 2)

        // Song 102 is absent from both mirrors of the user playlist.
        let single = try store.remove([102], from: initial) { _ in }
        try check(single.details.isEmpty && !fm.fileExists(atPath: urls[1].path))
        try check(try userPlaylistBytes(store) == playlists)
        try check(try Data(contentsOf: urls[0]) == files[0] && Data(contentsOf: urls[2]) == files[2])
        _ = try store.undo(store.load()) { _ in }
        try check(try store.currentBytes() == db)

        let report = try store.remove([101, 102], from: store.load()) { _ in }
        let after = try store.load()
        try check(report.details.isEmpty && after.readOnly == nil && after.songs == [initial.songs[2]])
        try check(!fm.fileExists(atPath: urls[0].path) && !fm.fileExists(atPath: urls[1].path))
        try check(try Data(contentsOf: urls[2]) == files[2] && Data(contentsOf: store.device.sysInfoURL) == sysInfo)
        let edited = try ITunesDB.read(from: store.device)
        try check(edited.roundTripsExactly() && edited.masterPlaylists.count == 2)
        try check(edited.userPlaylists.first?.name == tr("В пути", "On the Road") && edited.userPlaylists.first?.id == 502)
        let allLists = edited.root.descendants("mhyp")
        try check(allLists.count == 4 && allLists.allSatisfy {
            $0.u32(at: 16) == 1 && $0.descendants("mhip").map { $0.u32(at: 24) } == [103]
        })

        guard let backup = after.undo else { throw PodError("Не создана резервная копия.") }
        try check(try Data(contentsOf: backup.appendingPathComponent("iTunesDB")) == db)
        let receipt = try JSONDecoder().decode(Receipt.self, from: Data(contentsOf: backup.appendingPathComponent("receipt.json")))
        try check(receipt.before == initial.fingerprint && receipt.after == after.fingerprint && receipt.added.isEmpty)
        try check(receipt.removed.map(\.path) == initial.songs.prefix(2).map(\.ipodPath))
        for i in 0..<2 {
            try check(try Data(contentsOf: backup.appendingPathComponent("\(i).mp3")) == files[i])
            try check(receipt.removed[i].hash == PodStore.digest(files[i]))
        }
        try expectFailure { try store.remove([103], from: initial) { _ in } }
        try check(try store.load().fingerprint == after.fingerprint && Data(contentsOf: urls[2]) == files[2])
        let undo = try store.undo(after) { _ in }
        try check(try undo.details.isEmpty && store.currentBytes() == db)
        try check(try urls.map { try Data(contentsOf: $0) } == files)
        try expectFailure { try store.undo(after) { _ in } }
        try check(try store.currentBytes() == db)
    }

    private static func userPlaylistBytes(_ store: PodStore) throws -> [[UInt8]] {
        try ITunesDB.read(from: store.device).root.descendants("mhyp")
            .filter { $0.u64(at: 0x1C) == 502 }.map { ChunkSerializer().serialize($0) }
    }

    private static func changedBackup(_ store: PodStore) throws {
        let library = try store.load()
        let urls = try library.songs.map { try store.songURL($0.ipodPath) }
        _ = try store.remove([101, 102], from: library) { _ in }
        let after = try store.load()
        let edited = try store.currentBytes()
        guard let backup = after.undo else { throw PodError("Нет резервной копии для проверки.") }
        // Damage the second file while keeping the same byte count.
        for name in ["iTunesDB", "1.mp3"] {
            let file = backup.appendingPathComponent(name)
            let original = try Data(contentsOf: file)
            var changed = original
            changed[changed.count - 1] ^= 1
            try changed.write(to: file)
            try expectFailure { try store.undo(after) { _ in } }
            try check(try store.currentBytes() == edited)
            try check(!fm.fileExists(atPath: urls[0].path) && !fm.fileExists(atPath: urls[1].path))
            try original.write(to: file)
        }
        let conflict = Data("different audio".utf8)
        try conflict.write(to: urls[1])
        try expectFailure { try store.undo(after) { _ in } }
        try check(try store.currentBytes() == edited && Data(contentsOf: urls[1]) == conflict)
        try check(!fm.fileExists(atPath: urls[0].path))
    }

    private static func wrongSignature(_ store: PodStore) throws {
        var db = try store.currentBytes()
        db[Hash58.offHash58] ^= 1
        try db.write(to: store.dbFile)
        let library = try store.load()
        let file = try store.songURL(library.songs[0].ipodPath)
        let audio = try Data(contentsOf: file)
        try check(library.readOnly != nil && library.songs.count == 3)
        try expectFailure { try store.remove([101], from: library) { _ in } }
        try check(try store.currentBytes() == db && Data(contentsOf: file) == audio)
    }

    /// Keep a valid hash58 so invalid paths exercise the removal checks themselves.
    private static func replaceFirstPath(_ store: PodStore, with path: String) throws {
        let db = try ITunesDB.read(from: store.device)
        guard let field = db.trackChunks[0].children.first(where: { $0.u32(at: 12) == MHODType.location.rawValue })
        else { throw PodError("В тестовой базе отсутствует путь.") }
        let payload = ByteWriter()
        payload.appendUInt32(1)
        payload.appendUInt32(UInt32(path.utf16.count * 2))
        payload.appendUInt32(1)
        payload.appendUInt32(0)
        for unit in path.utf16 { payload.appendUInt16(unit) }
        field.trailing = payload.bytes
        var bytes = db.serialize()
        try ChecksumScheme.hash58.apply(to: &bytes, firewireGUID: store.device.firewireGUID)
        try Data(bytes).write(to: store.dbFile)
    }

    private static func unsafePaths(_ store: PodStore) throws {
        let original = try store.currentBytes()
        let url = try store.songURL(":iPod_Control:Music:F00:ABCD.mp3")
        let folder = url.deletingLastPathComponent()
        let outside = store.device.musicDir.appendingPathComponent("outside.mp3")
        let sentinel = Data("protected".utf8)
        try sentinel.write(to: outside)
        func blocked() throws {
            let snapshot = try store.currentBytes()
            let library = try store.load()
            try check(library.songs.contains { $0.id == 101 })
            try expectFailure { try store.remove([101], from: library) { _ in } }
            try check(try store.currentBytes() == snapshot && Data(contentsOf: outside) == sentinel)
        }
        for path in [":iPod_Control:Music:F00:../outside.mp3", ":iPod_Control:Music:outside.mp3"] {
            try replaceFirstPath(store, with: path)
            try blocked()
        }
        try original.write(to: store.dbFile)
        let saved = store.device.mountPoint.appendingPathComponent("Original")
        try fm.moveItem(at: folder, to: saved)
        try fm.createSymbolicLink(at: folder, withDestinationURL: saved)
        try blocked()
        try check(try Data(contentsOf: saved.appendingPathComponent("ABCD.mp3")) == Data(repeating: 101, count: 1125))
        try fm.removeItem(at: folder)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        try fm.createSymbolicLink(at: url, withDestinationURL: outside)
        try blocked()
        try check(try fm.destinationOfSymbolicLink(atPath: url.path) == outside.path)
    }

    private static func sharedAudio(_ store: PodStore) throws {
        let path = ":iPod_Control:Music:F00:IJKL.mp3"
        try replaceFirstPath(store, with: path)
        let file = try store.songURL(path)
        let audio = try Data(contentsOf: file)
        _ = try store.remove([101], from: store.load()) { _ in }
        try check(try store.load().songs.map(\.id) == [102, 103] && Data(contentsOf: file) == audio)
    }
}
