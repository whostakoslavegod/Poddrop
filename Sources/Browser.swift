import Foundation
import MinpodKit

enum Mode: String, CaseIterable {
    case folders = "Папки"
    case artists = "Артисты"
    case albums = "Альбомы"
    case songs = "Все треки"

    var label: String {
        switch self {
        case .folders: tr(rawValue, "Folders")
        case .artists: tr(rawValue, "Artists")
        case .albums: tr(rawValue, "Albums")
        case .songs: tr(rawValue, "All Songs")
        }
    }
}

struct FolderKey: Hashable {
    let title: String
    var artist: String = ""
}

extension Track {
    var albumKey: FolderKey { FolderKey(title: groupAlbum, artist: groupArtist) }
}

enum RowOrder: String, CaseIterable {
    case library = "Как в медиатеке"
    case name = "По имени (А–Я)"
    case nameReverse = "По имени (Я–А)"
    case largest = "Сначала большие"
    case smallest = "Сначала маленькие"

    var title: String {
        switch self {
        case .library: tr(rawValue, "Library order")
        case .name: tr(rawValue, "Name (A–Z)")
        case .nameReverse: tr(rawValue, "Name (Z–A)")
        case .largest: tr(rawValue, "Largest first")
        case .smallest: tr(rawValue, "Smallest first")
        }
    }

    var icon: String {
        switch self {
        case .library: return "arrow.up.arrow.down"
        case .name, .smallest: return "arrow.up"
        case .nameReverse, .largest: return "arrow.down"
        }
    }

    var label: String {
        switch self {
        case .library: return tr("Порядок", "Sort")
        case .name, .nameReverse: return tr("Имя", "Name")
        case .largest, .smallest: return tr("Размер", "Size")
        }
    }
}

struct SizeRange: Hashable {
    var lower: Int64?
    var upper: Int64?

    var active: Bool { lower != nil || upper != nil }
    func includes(_ bytes: Int64) -> Bool { (lower ?? 0) <= bytes && bytes <= (upper ?? .max) }

    static func parse(_ minimum: String, _ maximum: String) -> SizeRange? {
        let start = minimum.trimmingCharacters(in: .whitespacesAndNewlines)
        let end = maximum.trimmingCharacters(in: .whitespacesAndNewlines)
        func bytes(_ text: String) -> Int64? {
            guard let mb = Double(text.replacingOccurrences(of: ",", with: ".")),
                  mb.isFinite, mb >= 0, mb < 9e12 else { return nil }
            return Int64((mb * 1_000_000).rounded())
        }
        let result = SizeRange(lower: bytes(start), upper: bytes(end))
        guard (start.isEmpty || result.lower != nil), (end.isEmpty || result.upper != nil),
              (result.lower ?? 0) <= (result.upper ?? .max) else { return nil }
        return result
    }

    func display(_ bytes: Int64?) -> String {
        guard let bytes else { return "" }
        #if PODDROP_LEGACY
        let formatter = NumberFormatter()
        formatter.locale = AppLanguage.current.locale
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = false
        formatter.maximumFractionDigits = 6
        return formatter.string(from: NSNumber(value: Double(bytes) / 1e6)) ?? ""
        #else
        return (Double(bytes) / 1e6).formatted(.number.locale(AppLanguage.current.locale)
            .grouping(.never).precision(.fractionLength(0...6)))
        #endif
    }

    var label: String {
        if lower == nil { return tr("До \(display(upper)) МБ", "Up to \(display(upper)) MB") }
        if upper == nil { return tr("От \(display(lower)) МБ", "From \(display(lower)) MB") }
        return "\(display(lower))–\(display(upper)) " + tr("МБ", "MB")
    }
}

struct ListOptions: Hashable {
    var order: RowOrder = .library
    var size = SizeRange()
}

struct BrowserRow: Identifiable {
    enum Key: Hashable { case folder(FolderKey), track(UInt32) }
    enum Kind { case folder, artist, album, track }
    let kind: Kind
    let folder: FolderKey?
    let songs: [Track]
    let bytes: Int64
    private let artistDetail: String?

    init(folder: FolderKey?, songs: [Track], mode: Mode = .folders, albumFolder: Bool = false) {
        self.folder = folder
        self.songs = songs
        if folder == nil { kind = .track }
        else if mode == .artists, folder?.artist.isEmpty == true { kind = .artist }
        else if mode == .albums || mode == .artists || albumFolder { kind = .album }
        else { kind = .folder }
        bytes = songs.reduce(0) { $0 + Int64($1.sizeBytes) }
        // Compute aggregates once per row rather than on every scroll or sort comparison.
        if mode == .artists, let folder {
            let tracks = songCount(songs.count)
            if folder.artist.isEmpty {
                let albums = Set(songs.lazy.map(\.groupAlbum)).count
                artistDetail = "\(albumCount(albums)), \(tracks)"
            } else {
                let years = Set(songs.lazy.map(\.year).filter { $0 != 0 })
                if years.count == 1, let year = years.first { artistDetail = "\(tracks) (\(year))" }
                else { artistDetail = tracks }
            }
        } else { artistDetail = nil }
    }
    var id: Key { folder.map(Key.folder) ?? .track(songs[0].id) }
    var name: String { folder?.title ?? songs[0].name }
    var subtitle: String {
        if let artistDetail { return artistDetail }
        if let folder {
            let count = songCount(songs.count)
            return folder.artist.isEmpty ? count : "\(folder.artist) (\(count))"
        }
        let song = songs[0]
        return [song.artist, song.album].filter { !$0.isEmpty }.joined(separator: " – ")
    }
    func before(_ other: BrowserRow, by order: RowOrder, mode: Mode) -> Bool {
        switch order {
        case .library:
            if (folder == nil) != (other.folder == nil) { return folder != nil }
            if folder == nil, mode != .songs, songs[0].trackNumber != other.songs[0].trackNumber {
                return songs[0].trackNumber < other.songs[0].trackNumber
            }
        case .largest, .smallest:
            if bytes != other.bytes { return order == .largest ? bytes > other.bytes : bytes < other.bytes }
        case .name, .nameReverse: break
        }
        let comparison = name.localizedStandardCompare(other.name)
        if comparison != .orderedSame {
            return order == .nameReverse ? comparison == .orderedDescending : comparison == .orderedAscending
        }
        if subtitle != other.subtitle { return subtitle < other.subtitle }
        return songs[0].id < other.songs[0].id
    }
}

extension Library {
    func rows(mode: Mode, trail: [FolderKey], search: String, options: ListOptions = ListOptions()) -> [BrowserRow] {
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let names = trail.map(\.title)
        var groups = [FolderKey: [Track]]()
        var singles = [Track]()
        for song in songs {
            var key: FolderKey?
            switch mode {
            case .folders:
                let path = path(song)
                guard path.starts(with: names) else { continue }
                if names.count < path.count { key = FolderKey(title: path[names.count]) }
            case .artists where trail.isEmpty:
                key = FolderKey(title: song.groupArtist)
            case .artists, .albums:
                let depth = mode == .artists ? 1 : 0
                if mode == .artists, trail.first != FolderKey(title: song.groupArtist) { continue }
                let album = song.albumKey
                if trail.count == depth { key = album }
                else if trail.count != depth + 1 || trail.last != album { continue }
            case .songs: break
            }
            if let key {
                if term.isEmpty || key.title.localizedStandardContains(term) ||
                    (mode == .albums && key.artist.localizedStandardContains(term)) {
                    groups[key, default: []].append(song)
                }
            } else if term.isEmpty || song.name.localizedStandardContains(term) ||
                        (mode != .artists && (song.artist.localizedStandardContains(term) || song.album.localizedStandardContains(term))) {
                singles.append(song)
            }
        }
        // Filter after grouping. The displayed size and the trash action always cover the whole folder.
        var rows = groups.map { key, tracks in
            // A parent directory can contain a single self-titled album. Only its leaf is an album row.
            let albumFolder = mode == .folders && !key.title.isEmpty && tracks.allSatisfy {
                $0.album == key.title && $0.groupArtist == tracks[0].groupArtist && path($0).count == names.count + 1
            }
            return BrowserRow(folder: key, songs: tracks, mode: mode, albumFolder: albumFolder)
        }
        rows.append(contentsOf: singles.map { BrowserRow(folder: nil, songs: [$0]) })
        if options.size.active { rows.removeAll { !options.size.includes($0.bytes) } }
        rows.sort { $0.before($1, by: options.order, mode: mode) }
        return rows
    }
}

/// Progress notifications should not re-sort every song in a large collection.
final class RowCache {
    private struct Key: Equatable {
        let fingerprint: String, device: String, mode: Mode, trail: [FolderKey], query: String, options: ListOptions
    }
    private var last: Key?
    private var rows = [BrowserRow]()
    func display(_ library: Library, mode: Mode, trail: [FolderKey], query: String, options: ListOptions = ListOptions()) -> [BrowserRow] {
        let key = Key(fingerprint: library.fingerprint, device: library.device.id, mode: mode, trail: trail, query: query, options: options)
        if key != last {
            rows = library.rows(mode: mode, trail: trail, search: query, options: options)
            last = key
        }
        return rows
    }
}

struct RemovalRequest: Identifiable {
    let id = UUID()
    let rows: [BrowserRow]
    let fingerprint: String
    var ids: Set<UInt32> { Set(rows.flatMap { $0.songs.map(\.id) }) }
    var total: Int64 { rows.reduce(0) { $0 + $1.bytes } }
    var folders: Int { rows.filter { $0.folder != nil }.count }
}

struct RowSelection {
    var keys = Set<BrowserRow.Key>()
    private var anchor: BrowserRow.Key?
    var empty: Bool { keys.isEmpty }

    mutating func selectAll(_ rows: [BrowserRow]) {
        keys = Set(rows.map(\.id))
        anchor = rows.first?.id
    }
    mutating func tap(_ key: BrowserRow.Key, in rows: [BrowserRow], range: Bool, additive: Bool) {
        if range, let anchor, let a = rows.firstIndex(where: { $0.id == anchor }),
           let b = rows.firstIndex(where: { $0.id == key }) {
            if !additive { keys.removeAll() }
            keys.formUnion(rows[min(a,b)...max(a,b)].map(\.id))
        } else {
            if !keys.insert(key).inserted { keys.remove(key) }
            anchor = key
        }
    }
}
