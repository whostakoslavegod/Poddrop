import Foundation
import MinpodKit

/// Uses only temp fixtures and in-memory search responses. Does not contact MusicBrainz.
enum OptionsTests {
    private static let fm = FileManager.default

    private static func check(_ condition: @autoclosure () throws -> Bool, line: Int = #line) throws {
        if try !condition() { throw PodError("OptionsTests.swift, строка \(line)") }
    }

    static func run() throws {
        let root = fm.temporaryDirectory.appendingPathComponent("Poddrop-options-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }

        func fixture(_ name: String) throws -> PodStore {
            let path = root.appendingPathComponent(name)
            let player = try Fixture.make(at: path.appendingPathComponent("Player"))
            return PodStore(player, storage: path.appendingPathComponent("Mac"))
        }

        try withoutCopies(fixture("Disabled"))
        try switchingModes(fixture("Toggle"))
        try exactAlbumSearch()
        try coverVariants()
    }

    private static func withoutCopies(_ store: PodStore) throws {
        let initial = try store.load()
        let database = try store.currentBytes()
        let paths = try initial.songs.map { try store.songURL($0.ipodPath) }
        let audio = try paths.map { try Data(contentsOf: $0) }
        let report = try store.remove([101,102], from: initial, keepAudio: false) { _ in }
        let result = try store.load()
        try check(report.details.isEmpty && result.readOnly == nil)
        try check(result.songs.map(\.id) == [103] && result.undo == nil)
        try check(!fm.fileExists(atPath: paths[0].path) && !fm.fileExists(atPath: paths[1].path))
        try check(try Data(contentsOf: paths[2]) == audio[2])
        try check(try store.editable(result).userPlaylists.first?.trackIds == [103])

        guard let entries = fm.enumerator(at: store.home, includingPropertiesForKeys: [.isRegularFileKey]) else {
            throw PodError("Не создана папка резервных копий.")
        }
        var foundDatabase = false
        var foundReceipt = false
        for case let file as URL in entries {
            guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
            let data = try Data(contentsOf: file)
            try check(!PodStore.audioTypes.contains(file.pathExtension.lowercased()))
            try check(audio.allSatisfy { data.range(of: $0) == nil })
            if file.lastPathComponent == "iTunesDB" {
                try check(data == database)
                foundDatabase = true
            }
            if file.lastPathComponent == "receipt.json" {
                let receipt = try JSONDecoder().decode(Receipt.self, from: data)
                try check(receipt.irreversible == true && receipt.after == result.fingerprint)
                foundReceipt = true
            }
        }
        try check(foundDatabase && foundReceipt)
        try verifyCannotUndo(store, result)
    }

    private static func switchingModes(_ store: PodStore) throws {
        let first = try store.load()
        let original = try store.currentBytes()
        let files = try first.songs.map { try store.songURL($0.ipodPath) }
        let audio = try files.map { try Data(contentsOf: $0) }
        _ = try store.remove([101,102], from: first, keepAudio: true) { _ in }
        let reversible = try store.load()
        guard let folder = reversible.undo else { throw PodError("Удаление с копией должно поддерживать отмену.") }
        let copies = (0...1).map { folder.appendingPathComponent("\($0).mp3") }
        try check(try copies.map { try Data(contentsOf: $0) } == Array(audio.prefix(2)))
        _ = try store.undo(reversible) { _ in }
        try check(try store.currentBytes() == original)
        try check(try files.map { try Data(contentsOf: $0) } == audio)

        // Recreate the very same database fingerprint. An old undo entry must not reappear.
        _ = try store.remove([101,102], from: store.load(), keepAudio: false) { _ in }
        let irreversible = try store.load()
        try check(irreversible.fingerprint == reversible.fingerprint && irreversible.undo == nil)
        try verifyCannotUndo(store, irreversible)
        try check(try copies.map { try Data(contentsOf: $0) } == Array(audio.prefix(2)))
    }

    private static func verifyCannotUndo(_ store: PodStore, _ library: Library) throws {
        let current = try store.currentBytes()
        do {
            _ = try store.undo(library) { _ in }
        } catch {
            try check(try store.currentBytes() == current)
            try check(try store.load().songs.map(\.id) == [103])
            return
        }
        throw PodError("Удаление без копии ошибочно разрешило отмену.")
    }

    private static func coverVariants() throws {
        func same(_ a: String, _ b: String) -> Bool { CoverText.comparable(a) == CoverText.comparable(b) }
        try check(same("A I A : Alien Observer", "A I A:\u{A0}Alien  Observer"))
        try check(same("APOLLO Atmospheres & Soundtracks", "Apollo: Atmospheres&Soundtracks"))
        try check(same("Multi - Love", "Multi‐Love"))
        try check(same("Can’t", "can't") && same("A [Deluxe Edition]", "A (Deluxe Edition)"))
        try check(!same("Café", "Cafe") && !same("A + B", "A & B"))
        try check(!same("4:44", "4 44") && !same("A B", "AB"))
        try check(!same("A (Live)", "A") && !same("A (Deluxe Edition)", "A"))
        let base = "Journey Through The Secret Life Of Plants"
        for suffix in [" (Disc 1)", " (Disc Two) (1979)", " - CD2", " [Disk 1 of 2]", " (Диск 2)"] {
            let query = CoverQuery(ReleaseKey("Stevie Wonder", base + suffix))
            try check(query.disc && query.searchTitle == base.lowercased())
            try check(query.matches("Stevie Wonder", base) && !query.matches("Another", base))
        }
        for title in ["disc 1", "album (1979)", "a (part 2)", "a vol. 2", "the second disc", "medisc 1"] {
            try check(CoverText.album(title) == title)
        }
        let songs = [CoverSong("A", 111000), CoverSong("B", 222000)]
        let album = UUID(), single = UUID()
        func mb(_ id: UUID, _ title: String, _ kind: String) -> [String:Any] {
            ["id": id.uuidString, "title": title, "primary-type": kind, "artist-credit": [["name":"Test"]]]
        }
        let singleHit = mb(single, "Multi-Love", "Single")
        let albumHit = mb(album, "Multi‐Love", "Album")
        let pair = try JSONSerialization.data(withJSONObject: ["release-groups":[singleHit, albumHit]])
        let key = ReleaseKey("Test", "Multi-Love")
        try check(try CoverSearch.match(pair, key: key, songs: songs) == album)
        try check(try CoverSearch.match(pair, key: key, songs: [songs[0]]) == nil)
        let singleOnly = try JSONSerialization.data(withJSONObject: ["release-groups":[singleHit]])
        try check(try CoverSearch.match(singleOnly, key: key, songs: songs) == nil)
        let tracks: [[String:Any]] = [["title":"B (Take 2)", "title_short":"B", "duration":219], ["title":"A", "duration":114]]
        try check(CoverSong.confirms(songs, tracks: tracks, disc: false))
        try check(!CoverSong.confirms([songs[0],songs[0]], tracks: tracks, disc: false))
        try check(!CoverSong.confirms(songs, tracks: tracks + tracks, disc: false))
        try check(CoverSong.confirms(songs, tracks: tracks + tracks, disc: true))
        try check(!CoverSong.confirms([songs[0], CoverSong("B", 450000)], tracks: tracks, disc: false))

        let edition = CoverQuery(ReleaseKey("Artist", "Ballads [Deluxe Edition]"), songs: songs)
        try check(edition.searchTitle == "ballads")
        var record: [String:Any] = ["id": 123, "title":"Ballads (Deluxe Edition - Rudy Van Gelder Remaster)",
              "artist":["name":"Artist"], "nb_tracks":2, "record_type":"album", "tracks":["data":tracks],
              "cover_big":"https://images.dzcdn.net/images/cover/test/500.jpg"]
        guard let hit = CatalogCover(record, for: edition) else { throw PodError("Deluxe edition not found") }
        try check(hit.canVerify(edition) && CatalogCover.unique([hit], query: edition) == nil)
        try check(try hit.verified(JSONSerialization.data(withJSONObject: record), query: edition))
        record["tracks"] = ["data":[tracks[0], tracks[0]]]
        try check(try !hit.verified(JSONSerialization.data(withJSONObject: record), query: edition))
        record["title"] = "Ballads"
        try check(CatalogCover(record, for: edition) == nil)
        record["title"] = "Ballads (Deluxe Edition - Live)"
        try check(CatalogCover(record, for: edition) == nil)
        try check(CoverSearch.retryDelay("1", attempt: 0) < 2)
        try check(CoverSearch.retryDelay("40", attempt: 1) == 40)
        try check(CoverSearch.retryDelay(nil, attempt: 1) > CoverSearch.retryDelay(nil, attempt: 0))
        try check(CoverSearch.retryDelay("Thu, 01 Jan 1970 00:00:15 GMT", attempt: 0, now: Date(timeIntervalSince1970: 0)) == 15)
    }

    private static func exactAlbumSearch() throws {
        let id = UUID(), otherID = UUID()
        let key = ReleaseKey("  ATLAS\t&  NORD ", "Café! (Deluxe) ")
        let credits: [[String:Any]] = [
            ["name":"Atlas", "artist":["name":"Atlas Band"], "joinphrase":" & "],
            ["artist":["name":"Nord"]]
        ]
        let title = "Cafe\u{301}! (DELUXE)"
        func hit(_ identifier: UUID, _ name: String, _ credited: [[String:Any]]) -> [String:Any] {
            ["id": identifier.uuidString, "title": name, "artist-credit": credited]
        }
        func matched(_ hits: [[String:Any]], _ target: ReleaseKey) throws -> UUID? {
            let data = try JSONSerialization.data(withJSONObject: ["release-groups": hits])
            return try CoverSearch.match(data, key: target)
        }
        let exact = hit(id, title, credits)
        let regular = hit(otherID, "Café!", credits)
        try check(key.searchable && key == ReleaseKey("atlas & nord", title))
        try check(try matched([regular, exact], key) == id)
        try check(try matched([exact, exact], key) == id)
        try check(try matched([exact, hit(otherID, title, credits)], key) == nil)
        try check(try matched([regular], key) == nil)
        try check(try matched([exact], ReleaseKey("Atlas & Nord", "Café!")) == nil)
        try check(try matched([exact], ReleaseKey("Atlas & Nord", "Cafe! (Deluxe)")) == nil)
        try check(try matched([exact], ReleaseKey("Atlas & Nord", "Café (Deluxe)")) == nil)
        try check(try matched([exact], ReleaseKey("Atlas + Nord", title)) == nil)
        try check(try matched([exact], ReleaseKey("Atlas Band & Nord", title)) == nil)
        try check(try matched([exact], ReleaseKey("Nord & Atlas", title)) == nil)
        try check(try matched([], key) == nil)
        try check(!ReleaseKey("", "Север").searchable)
        try check(!ReleaseKey("Без исполнителя", "Север").searchable)
        try check(!ReleaseKey("АТЛАС", "Без альбома").searchable)
        let jpeg = "https://e-cdns-images.dzcdn.net/images/cover/abcd/500x500.jpg"
        func deezer(_ values: [[String:Any]]) throws -> URL? {
            try CoverSearch.deezerMatch(JSONSerialization.data(withJSONObject: ["data": values]), key: key)
        }
        func album(_ title: String, _ url: String, _ artist: String = "Atlas & Nord") -> [String:Any] {
            ["title": title, "artist": ["name": artist], "cover_big": url]
        }
        try check(try deezer([album(title, jpeg)])?.absoluteString == jpeg)
        try check(try deezer([album("Café!", jpeg), album(title, jpeg, "Atlas")]) == nil)
        try check(try deezer([album(title, jpeg), album(title, jpeg.replacingOccurrences(of: "abcd", with: "efgh"))]) == nil)
        try check(try deezer([album(title, "https://other.invalid/images/cover/file.jpg")]) == nil)
        try check(try matched([hit(id, "Север", [["name":"Атлас"]])], ReleaseKey("АТЛАС", " СЕВЕР ")) == id)
    }
}
