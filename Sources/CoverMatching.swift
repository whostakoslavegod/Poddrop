import Foundation

/// These keys are only used for cover lookup. Keep the original grouping of
/// imported files, display names and iPod tags independent of these rules.
enum CoverText {
    private static let marks = try! NSRegularExpression(pattern: #"\s*([&+/,\-()\[\]!?;])\s*"#)
    private static let colon = try! NSRegularExpression(pattern: #"(?<!\d):|:(?!\d)"#)
    private static let disc = try! NSRegularExpression(pattern:
        #"\s*(?:[-,:]\s*|[\[(]\s*|\s+)(?:cd|dis[ck]|диск)\s*(?:0*[1-9]\d?|one|two|three|four|five|six|seven|eight|nine|ten|i{1,3}|iv|vi{0,3}|ix|x)(?:\s*(?:of|/|из)\s*\d+)?\s*[\])]?(?:\s*[\[(](?:19|20)\d{2}[\])])?$"#)
    private static let deluxe = try! NSRegularExpression(pattern: #"\s*\(deluxe edition\)$"#)
    private static let remaster = try! NSRegularExpression(pattern: #"\(deluxe edition-[^()]*\bremaster(?:ed)?(?: \d{4})?\)$"#)

    static func typography(_ value: String) -> String {
        var result = ""
        for c in value.precomposedStringWithCanonicalMapping.lowercased() {
            switch c {
            case "’", "‘", "ʼ", "＇": result.append("'")
            case "‐", "‑", "‒", "–", "\u{2014}", "−": result.append("-")
            case "［", "[": result.append("(")
            case "］", "]": result.append(")")
            case "\u{200B}", "\u{FEFF}", "\u{AD}": break
            default: result.append(c)
            }
        }
        return result.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func replace(_ regex: NSRegularExpression, in text: String, with template: String = "") -> String {
        regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
    }

    static func comparable(_ value: String) -> String {
        let text = replace(colon, in: typography(value), with: " ")
        let tightened = replace(marks, in: text, with: "$1")
        return tightened.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func album(_ value: String) -> String {
        let name = typography(value)
        let base = replace(disc, in: name).trimmingCharacters(in: .whitespaces)
        return base.isEmpty ? name : base
    }

    static func baseForSearch(_ album: String) -> String {
        let base = replace(deluxe, in: album)
        return base.isEmpty ? album : base
    }

    /// The same explicitly named edition can include an extra mastering credit.
    /// This is a candidate only. Require a full track list check before use.
    static func deluxeVariant(_ candidate: String, matches album: String) -> Bool {
        guard album.hasSuffix("(deluxe edition)"), candidate != album else { return false }
        return replace(remaster, in: candidate, with: "(deluxe edition)") == album
    }
}

struct CoverSong: Sendable {
    let title: String
    let seconds: Int

    init(_ title: String, _ milliseconds: UInt32) {
        self.title = title
        self.seconds = Int(milliseconds) / 1000
    }

    // Only for corroborating an already matched artist and album.
    private static func words(_ title: String) -> String {
        CoverText.typography(title).split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ")
    }

    /// Match as a multiset because a drop can arrive in any order and track
    /// numbers often start over on the second disc. Never reuse a repeated take.
    static func confirms(_ songs: [CoverSong], tracks: [[String:Any]], disc: Bool) -> Bool {
        guard songs.count >= 2, tracks.count <= 500,
              disc ? songs.count <= tracks.count : songs.count == tracks.count else { return false }
        var remote = tracks.compactMap { track -> (Set<String>, Int)? in
            guard let title = track["title"] as? String else { return nil }
            let titles = [words(title), words(track["title_short"] as? String ?? title)]
            return (Set(titles), track["duration"] as? Int ?? 0)
        }
        guard remote.count == tracks.count else { return false }
        var confirmed = 0
        for song in songs.sorted(by: { $0.seconds < $1.seconds }) {
            let name = words(song.title)
            guard !name.isEmpty else { continue }
            if let index = remote.firstIndex(where: { titles, seconds in
                titles.contains(name) && (song.seconds == 0 || seconds == 0 || abs(Double(seconds) - Double(song.seconds)) <= 8)
            }) {
                remote.remove(at: index)
                confirmed += 1
            }
        }
        return confirmed >= songs.count - songs.count / 8
    }
}

struct CoverQuery: Sendable {
    let artist, album: String
    let searchArtist, searchTitle: String
    let disc: Bool
    let songs: [CoverSong]

    init(_ key: ReleaseKey, songs: [CoverSong] = []) {
        let title = CoverText.album(key.album)
        artist = CoverText.comparable(key.artist)
        album = CoverText.comparable(title)
        disc = title != CoverText.typography(key.album)
        searchArtist = CoverText.typography(key.artist)
        searchTitle = CoverText.baseForSearch(title)
        self.songs = songs
    }

    func matches(_ name: String, _ title: String) -> Bool {
        CoverText.comparable(name) == artist && CoverText.comparable(title) == album
    }

    var searchable: Bool { !artist.isEmpty && !album.isEmpty && ReleaseKey(searchArtist, searchTitle).searchable }
}

struct CatalogCover: Hashable {
    let url: URL
    let id: Int?
    let count: Int?
    let variant: Bool
    let single: Bool

    init?(_ hit: [String:Any], for query: CoverQuery) {
        guard let title = hit["title"] as? String, let credit = hit["artist"] as? [String:Any],
              let name = credit["name"] as? String, CoverText.comparable(name) == query.artist else { return nil }
        let candidate = CoverText.comparable(title)
        variant = candidate != query.album
        guard !variant || CoverText.deluxeVariant(candidate, matches: query.album),
              let raw = hit["cover_big"] as? String, let url = URL(string: raw),
              url.scheme == "https", url.user == nil, url.password == nil, url.port == nil,
              let host = url.host?.lowercased(), host.hasSuffix(".dzcdn.net"),
              url.path.hasPrefix("/images/cover/"), url.pathExtension.lowercased() == "jpg" else { return nil }
        self.url = url
        id = hit["id"] as? Int
        count = hit["nb_tracks"] as? Int
        single = hit["record_type"] as? String == "single"
    }

    static func parse(_ data: Data, query: CoverQuery) throws -> [CatalogCover] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String:Any],
              let hits = root["data"] as? [[String:Any]] else { throw URLError(.cannotParseResponse) }
        return hits.compactMap { CatalogCover($0, for: query) }
    }

    static func unique(_ hits: [CatalogCover], query: CoverQuery) -> URL? {
        let exact = hits.filter { !$0.variant }
        guard let first = exact.first, !query.disc,
              Set(exact.map(\.url)).count == 1,
              query.songs.count < 2 || exact.contains(where: { !$0.single && $0.count != 1 })
        else { return nil }
        return first.url
    }

    func canVerify(_ query: CoverQuery) -> Bool {
        let n = query.songs.count
        guard let id, id > 0, let count, !single, n >= 2 else { return false }
        return query.disc ? count >= n : count == n
    }

    func verified(_ data: Data, query: CoverQuery) throws -> Bool {
        guard let record = try JSONSerialization.jsonObject(with: data) as? [String:Any],
              record["id"] as? Int == id, let detail = CatalogCover(record, for: query),
              detail.url.path == url.path, detail.variant == variant, !detail.single,
              let list = record["tracks"] as? [String:Any],
              let tracks = list["data"] as? [[String:Any]], tracks.count == count else { return false }
        return CoverSong.confirms(query.songs, tracks: tracks, disc: query.disc)
    }
}
