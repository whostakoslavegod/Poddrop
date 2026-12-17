import Foundation
import MinpodKit

/// All media and paths here are synthetic. No device discovery or file access.
enum ArtistRows {
    static func run() throws {
        func check(_ ok: Bool, line: Int = #line) throws {
            guard ok else { throw PodError("ArtistRows.swift, строка \(line)") }
        }
        let device = IPodDevice(mountPoint: URL(fileURLWithPath: "/private/tmp", isDirectory: true),
                                volumeName: "Пример", firewireGUID: nil, modelNumber: nil,
                                serialNumber: nil, family: .classic6)
        func song(_ id: UInt32, _ artist: String, _ album: String, _ title: String, _ mb: UInt32,
                  credit: String = "", number: UInt32 = 1, year: UInt32 = 0) -> Track {
            var track = Track(id: id, dbid: UInt64(id), title: title, artist: artist, album: album,
                              genre: "", lengthMS: 180_000, sizeBytes: mb * 1_000_000, trackNumber: number,
                              year: year, ipodPath: ":iPod_Control:Music:F00:\(id).mp3")
            track.albumArtist = credit
            return track
        }
        let songs = [
            song(101, "Атлас feat. Луна", "Двойник", "Финал", 3, credit: "Атлас", number: 2, year: 2020),
            song(102, "Атлас", "Двойник", "Эхо", 4),
            song(103, "Атлас", "Архив", "Начало", 9),
            song(104, "Вектор", "Двойник", "Другая песня", 5),
            song(105, "", "", "Безымянная", 1),
            song(106, "", "Сфера", "Номер", 2, credit: "Вектор", year: 2021)
        ]
        let library = Library(device: device, fingerprint: "test", songs: songs,
                              folders: [songs[0].folderKey: ["Входящие", "Подборка"]],
                              readOnly: nil, undo: nil, capacity: 0, free: 0)
        func rows(_ trail: [FolderKey] = [], _ query: String = "", _ order: RowOrder = .library,
                  size: SizeRange = SizeRange()) -> [BrowserRow] {
            library.rows(mode: .artists, trail: trail, search: query, options: ListOptions(order: order, size: size))
        }
        try check(Mode.allCases == [.folders, .artists, .albums, .songs])
        let artists = rows([], "", .largest)
        try check(artists.map(\.name) == ["Атлас", "Вектор", tr("Без исполнителя", "Unknown Artist")])
        try check(artists.map(\.bytes) == [16_000_000, 7_000_000, 1_000_000])
        try check(artists[0].subtitle == tr("2 альбома, 3 трека", "2 albums, 3 songs"))
        try check(artists[2].subtitle == tr("1 альбом, 1 трек", "1 album, 1 song"))
        try check(rows([], " атЛАС ").first?.songs.count == 3 && rows([], "Луна").isEmpty)
        try check(rows([], "Двойник").isEmpty && rows([], "Входящие").isEmpty)
        try check(rows([], "", .smallest, size: SizeRange(lower: 7_000_000)).map(\.name) == ["Вектор", "Атлас"])
        guard let atlas = artists[0].folder, let vector = artists[1].folder, let unknown = artists[2].folder,
              let blank = rows([unknown]).first?.folder else { throw PodError.invalid }
        try check(blank.title == tr("Без альбома", "Unknown Album") && rows([unknown, blank]).map(\.name) == ["Безымянная"])
        let albums = rows([atlas])
        try check(albums.map(\.name) == ["Архив", "Двойник"])
        try check(albums.map(\.subtitle) == [tr("1 трек", "1 song"), tr("2 трека (2020)", "2 songs (2020)")])
        let albumRow = BrowserRow(folder: songs[0].albumKey, songs: Array(songs.prefix(2)), mode: .albums)
        try check(albumRow.subtitle == tr("Атлас (2 трека)", "Атлас (2 songs)"))
        try check(BrowserRow(folder: nil, songs: [songs[0]]).subtitle == "Атлас feat. Луна – Двойник")
        try check(BrowserRow(folder: nil, songs: [songs[5]]).subtitle == "Сфера")
        try check(rows([atlas], "Атлас").isEmpty && rows([atlas], "Финал").isEmpty)
        try check(rows([atlas], "двой", size: SizeRange(lower: 7_000_000, upper: 7_000_000)).first?.songs.count == 2)
        try check(rows([atlas], "", .nameReverse).map(\.name) == ["Двойник", "Архив"])
        guard let album = albums.last?.folder, let other = rows([vector], "двой").first?.folder else { throw PodError.invalid }
        try check(album != other && rows([atlas, other]).isEmpty)
        try check(rows([vector, other]).map(\.name) == ["Другая песня"])
        try check(rows([atlas, album]).map(\.name) == ["Эхо", "Финал"])
        try check(rows([atlas, album], "", .name).map(\.name) == ["Финал", "Эхо"])
        try check(rows([atlas, album], "фин").first?.songs.first?.id == 101)
        try check(rows([atlas, album], "", size: SizeRange(upper: 3_000_000)).map(\.name) == ["Финал"])

        var selection = RowSelection()
        selection.tap(artists[0].id, in: artists, range: false, additive: false)
        selection.tap(artists[1].id, in: artists, range: true, additive: false)
        let request = RemovalRequest(rows: artists.filter { selection.keys.contains($0.id) }, fingerprint: library.fingerprint)
        try check(request.folders == 2 && request.ids == [101, 102, 103, 104, 106] && request.total == 23_000_000)
        for (n, expected) in [(11, "11 альбомов, 11 треков"), (14, "14 альбомов, 14 треков"),
                              (21, "21 альбом, 21 трек"), (22, "22 альбома, 22 трека")] {
            let tracks = (1...n).map { song(UInt32($0), "Атлас", "Том \($0)", "Свет", 1) }
            try check(BrowserRow(folder: atlas, songs: tracks, mode: .artists).subtitle == tr(expected, "\(n) albums, \(n) songs"))
        }
    }
}
