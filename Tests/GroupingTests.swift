import Foundation
import MinpodKit

/// All tags, audio bytes, artwork and playback history belong to a temporary Classic.
enum GroupingTests {
    private static let quiet: ProgressText = { _ in }

    private static func check(_ value: @autoclosure () throws -> Bool, line: Int = #line) throws {
        guard try value() else { throw PodError("GroupingTests.swift, строка \(line)") }
    }

    private static func playlists(_ db: ITunesDB) -> [[UInt8]] {
        db.root.descendants("mhyp").filter { $0.u8(at: 0x14) != 1 }.map { ChunkSerializer().serialize($0) }
    }

    static func run() throws {
        for credit in ["Автор feat. Луна", "Автор ft Луна", "Автор, Луна", "Автор;Луна", "Автор & Луна", "Автор (feat. Луна)", "Луна & Автор"] {
            try check(GuestCredits.guest(credit, main: "Автор") == "Луна")
        }
        try check(GuestCredits.guest("Авторский проект", main: "Автор") == nil)
        try check(GuestCredits.guest("Дуэт & Группа, Гость", main: "Дуэт & Группа") == "Гость")
        try check(GuestCredits.creditTitle("Ночь (ft. Луна)", guest: "Луна", explicit: true) == "Ночь (ft. Луна)")
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("Poddrop-Grouping-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let storage = root.appendingPathComponent("Mac")
        let device = try Fixture.make(at: root.appendingPathComponent("Classic"))
        let store = PodStore(device, storage: storage)
        let db = try store.editable(store.load())
        let tracks = db.trackChunks
        try check(tracks.count == 3)
        func publish() throws -> Library {
            db.rebuildIndexes()
            var bytes = db.serialize()
            try ChecksumScheme.hash58.apply(to: &bytes, firewireGUID: device.firewireGUID)
            try Data(bytes).write(to: device.iTunesDBURL)
            return try store.load()
        }

        // Equal release titles and years alone must never establish a common artist.
        for (i, artist) in ["Автор", "Коллектив", "Ансамбль"].enumerated() {
            let item = tracks[i]
            try item.replaceMusicText(3, with: "Начало")
            try item.replaceMusicText(4, with: artist)
            try item.replaceMusicText(22, with: artist)
            item.setU32(at: 0x34, 2022)
            item.setU32(at: 0x2C, 1)
            item.setU32(at: 0x30, 1)
            item.setU32(at: 0x50, UInt32(7 + i))
        }
        try check(try store.splitAlbums(in: publish(), progress: quiet).isEmpty)

        // The compilation flag takes precedence even with a common curator credit.
        for (i, artist) in ["Автор", "Автор feat. Гость", "Автор & Друг"].enumerated() {
            let item = tracks[i]
            try item.replaceMusicText(4, with: artist)
            try item.replaceMusicText(22, with: "Автор")
            item.setU32(at: 0x2C, UInt32(i + 1))
            item.setU32(at: 0x30, 3)
            item.setU8(at: 0x1E, 1)
        }
        try tracks[1].replaceMusicText(1, with: "Отлив (feat. Гость)")
        try check(try store.splitAlbums(in: publish(), progress: quiet).isEmpty)
        for track in tracks { track.setU8(at: 0x1E, 0) }

        let counts = ByteWriter()
        counts.appendMagic("mhdp")
        counts.appendUInt32(96)
        counts.appendUInt32(28)
        counts.appendUInt32(3)
        counts.appendZeros(80)
        for i in 1...3 {
            counts.appendUInt32(UInt32(i))
            counts.appendZeros(24)
        }
        try counts.data.write(to: store.countsFile)
        let initial = try publish()
        let stale = try store.splitAlbums(in: initial, progress: quiet)
        try check(stale.count == 1)

        // Simulate a later sync that updates the third song and installs a shared cover.
        // This is a generated 8 × 8 RGB PNG, decoded by the real thumbnail writer.
        guard let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAgAAAAICAIAAABLbSncAAAAEUlEQVR4nGMwSLuNFTEMLQkA4RVcQQ0GVXgAAAAASUVORK5CYII=")
        else { throw PodError.file }
        let synced = try store.editable(initial)
        try synced.trackChunks[2].replaceMusicText(1, with: "Полюс (Live)")
        synced.rebuildIndexes()
        let covers = Dictionary(uniqueKeysWithValues: initial.songs.map { ($0.dbid, png) })
        try check(try store.commit(synced, to: store.saveOriginal(synced), covers: covers).isEmpty)
        let library = try store.load()
        let original = try store.currentBytes()
        let before = try store.editable(library)
        let links = before.trackChunks.map { $0.u32(at: 0x160) }
        try check(Set(links).count == 1 && links[0] != 0 && !playlists(before).isEmpty)
        func sidecars() throws -> [URL: Data] {
            var files = try fm.contentsOfDirectory(at: store.artDirectory, includingPropertiesForKeys: nil)
            files.append(store.countsFile)
            files += try library.songs.map { try store.songURL($0.ipodPath) }
            return try Dictionary(uniqueKeysWithValues: files.map { ($0, try Data(contentsOf: $0)) })
        }
        let untouched = try sidecars()
        try check(try store.readCounts() == counts.data)
        for source in [initial, library] {
            var refused = false
            do { _ = try store.groupAlbums(stale, in: source, progress: quiet) } catch { refused = true }
            try check(refused && (try store.currentBytes()) == original && (try sidecars()) == untouched)
        }

        let groups = try store.splitAlbums(in: library, progress: quiet)
        guard groups.count == 1, let group = groups.first else { throw PodError.invalid }
        try check(group.artist == "Автор" && group.title == "Начало")
        try check(Set(group.tracks.map(\.id)) == [101,102,103] && group.changes.count == 2)
        try check(try store.currentBytes() == original)
        try check(try store.groupAlbums(groups, in: library, progress: quiet).details.isEmpty)

        let reopened = PodStore(device, storage: storage)
        let grouped = try reopened.load()
        let after = try reopened.editable(grouped)
        try check(grouped.songs.map(\.id) == library.songs.map(\.id))
        try check(grouped.songs.allSatisfy { $0.artist == "Автор" && $0.albumArtist == "Автор" && $0.album == "Начало" })
        let titles = grouped.songs.map(\.title)
        try check(titles[0] == tr("Прилив", "High Tide") && titles[1].contains("Отлив") && titles[2].contains("Полюс (Live)"))
        try check(titles[1].components(separatedBy: "Гость").count == 2)
        try check(titles[2].components(separatedBy: "Друг").count == 2)
        try check(grouped.songs.map(\.playCount) == library.songs.map(\.playCount))
        try check(after.trackChunks.map { $0.u32(at: 0x160) } == links && playlists(after) == playlists(before))
        try check(try sidecars() == untouched && reopened.splitAlbums(in: grouped, progress: quiet).isEmpty)

        try check(try reopened.undo(grouped, progress: quiet).details.isEmpty)
        try check(try reopened.currentBytes() == original && sidecars() == untouched)
        try check(try reopened.load().songs == library.songs)
    }
}
