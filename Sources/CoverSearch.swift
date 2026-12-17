import Foundation
#if !PODDROP_LEGACY
import CryptoKit
#endif
import MinpodKit

/// Preserve album identity for grouping and displaying the original tags.
struct ReleaseKey: Hashable, Sendable {
    let artist, album: String
    init(_ artist: String, _ album: String) {
        func normalized(_ s: String) -> String {
            s.precomposedStringWithCanonicalMapping.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
        }
        self.artist = normalized(artist)
        self.album = normalized(album)
    }
    var searchable: Bool {
        !artist.isEmpty && !album.isEmpty && artist != "без исполнителя" && album != "без альбома" &&
        artist.count < 250 && album.count < 250
    }
}

/// Short-lived, per-user cache of successful online lookups only. The key must
/// include the songs used as evidence, not just artist and album.
struct CoverCache {
    let folder: URL
    private let fm = FileManager.default
    private let lifetime: TimeInterval = 24 * 60 * 60

    init(folder: URL = FileManager.default.temporaryDirectory.appendingPathComponent("local.poddrop.mac.covers-v1")) {
        self.folder = folder
    }

    func location(_ key: ReleaseKey, songs: [CoverSong]) -> URL {
        let tracks = songs.map { "\($0.seconds) \($0.title)" }.sorted()
        let data = try! JSONEncoder().encode([key.artist, key.album] + tracks)
        let name = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return folder.appendingPathComponent(name + ".cover")
    }

    func read(_ url: URL) -> Data? {
        // URL can reuse old resource values after a file has been replaced.
        guard let date = try? fm.attributesOfItem(atPath: url.path)[.modificationDate] as? Date,
              date.timeIntervalSinceNow > -lifetime else { return nil }
        return LocalCovers.image(url)
    }

    func store(_ image: Data, at url: URL) {
        guard image.count <= 2_000_000, url.deletingLastPathComponent().path == folder.path else { return }
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard (try? fm.attributesOfItem(atPath: folder.path)[.type] as? FileAttributeType) == .typeDirectory else { return }
        try? image.write(to: url, options: .atomic)
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
        guard let files = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys)) else { return }
        let entries = files.compactMap { file -> (URL, Date, Int)? in
            guard file.pathExtension == "cover", let info = try? file.resourceValues(forKeys: keys),
                  info.isRegularFile == true, let date = info.contentModificationDate, let size = info.fileSize else { return nil }
            return (file, date, size)
        }
        var total = 0
        for (file, date, size) in entries.sorted(by: { $0.1 > $1.1 }) {
            total += size
            if date.timeIntervalSinceNow <= -lifetime || total > 32_000_000 { try? fm.removeItem(at: file) }
        }
    }
}

actor CoverSearch {
    static let shared = CoverSearch()
    #if PODDROP_LEGACY
    // The Legacy build uses a class and waits only on the import worker.
    private let gate = NSLock()
    #endif
    private let cache = CoverCache()
    private var nextRequest = [String: Date]()
    private let session: URLSession

    private final class RedirectPolicy: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(request.url?.scheme == "https" ? request : nil)
        }
    }

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 20
        config.httpAdditionalHeaders = ["User-Agent": "Poddrop/2.0 (macOS; iPod Classic library manager)"]
        session = URLSession(configuration: config, delegate: RedirectPolicy(), delegateQueue: nil)
    }

    static func match(_ data: Data, key: ReleaseKey, songs: [CoverSong] = []) throws -> UUID? {
        let query = CoverQuery(key, songs: songs)
        guard query.searchable else { return nil }
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String:Any],
              let hits = root["release-groups"] as? [[String:Any]] else { throw URLError(.cannotParseResponse) }
        var matches = Set<UUID>()
        results: for item in hits {
            guard let name = item["title"] as? String,
                  let idString = item["id"] as? String, let id = UUID(uuidString: idString),
                  let credits = item["artist-credit"] as? [[String:Any]], !credits.isEmpty else { continue }
            var artist = ""
            for credit in credits {
                let credited = credit["name"] as? String ?? (credit["artist"] as? [String:Any])?["name"] as? String
                guard let credited, !credited.isEmpty else { continue results }
                artist += credited + (credit["joinphrase"] as? String ?? "")
            }
            guard query.matches(artist, name) else { continue }
            // A typographic hyphen can distinguish an album from its title single
            // in the catalog. Never choose a single for a multi-track album.
            if songs.count > 1, (item["primary-type"] as? String)?.lowercased() == "single" { continue }
            matches.insert(id)
        }
        return matches.count == 1 ? matches.first : nil
    }

    static func retryDelay(_ header: String?, attempt: Int, now: Date = Date()) -> TimeInterval {
        var seconds = TimeInterval(header ?? "")
        if seconds == nil, let header {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
            seconds = formatter.date(from: header)?.timeIntervalSince(now)
        }
        return max(seconds ?? 0, pow(2.0, Double(attempt)) * 1.25)
    }

    /// The actor can be reentered while asleep. Reserve the next slot only when
    /// actually starting a request, including retries, across all concurrent scans.
    private func waitForSlot(_ host: String) async throws {
        while let date = nextRequest[host], date > Date() {
            let delay = date.timeIntervalSinceNow
            guard delay <= 12 else { throw URLError(.resourceUnavailable) }
            #if PODDROP_LEGACY
            try legacyPause(delay)
            #else
            try await Task.sleep(nanoseconds: UInt64(max(0, delay) * 1e9))
            #endif
        }
        try Task.checkCancellation()
        if host == "musicbrainz.org" { nextRequest[host] = Date().addingTimeInterval(1.25) }
    }

    // URLSession deletes a download at the end of its completion handler.
    // Check the response and file size before retaining a successful body.
    static func payload(file: URL?, response: URLResponse?, maxBytes: Int) throws -> (HTTPURLResponse, Data?) {
        guard let http = response as? HTTPURLResponse, http.url?.scheme == "https" else {
            throw URLError(.badServerResponse)
        }
        guard http.statusCode == 200 else { return (http, nil) }
        guard let file, let count = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              count <= maxBytes else { throw URLError(.badServerResponse) }
        return (http, try Data(contentsOf: file))
    }

    private func fetch(_ url: URL, maxBytes: Int) async throws -> Data? {
        let host = url.host ?? ""
        for attempt in 0..<3 {
            try await waitForSlot(host)
            let http: HTTPURLResponse, data: Data?
            do {
                #if PODDROP_LEGACY
                (http, data) = try LegacyDownload.run(session: session, url: url, maxBytes: maxBytes)
                #else
                let (file, response) = try await session.download(from: url)
                defer { try? FileManager.default.removeItem(at: file) }
                try Task.checkCancellation()
                (http, data) = try Self.payload(file: file, response: response, maxBytes: maxBytes)
                #endif
            } catch let error as URLError where attempt == 0 && [.timedOut, .networkConnectionLost].contains(error.code) {
                try Task.checkCancellation()
                continue
            }
            try Task.checkCancellation()
            if http.statusCode == 404 { return nil }
            if [429, 502, 503, 504].contains(http.statusCode) {
                let header = http.allHeaderFields.first {
                    ($0.key as? String)?.caseInsensitiveCompare("Retry-After") == .orderedSame
                }?.value as? String
                let delay = Self.retryDelay(header, attempt: attempt)
                nextRequest[host] = Date().addingTimeInterval(delay)
                continue
            }
            guard let data else { throw URLError(.badServerResponse) }
            return data
        }
        throw URLError(.resourceUnavailable)
    }

    private func image(_ url: URL) async throws -> Data? {
        guard let image = try await fetch(url, maxBytes: 12_000_000) else { return nil }
        guard ClassicArtwork.canDecode(image) else { throw URLError(.cannotDecodeContentData) }
        return image
    }

    private func archive(_ key: ReleaseKey, query: CoverQuery) async throws -> Data? {
        func quoted(_ value: String) -> String {
            value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        }
        var address = URLComponents(string: "https://musicbrainz.org/ws/2/release-group/")!
        let term = "artist:\"\(quoted(query.searchArtist))\" AND releasegroup:\"\(quoted(query.searchTitle))\""
        address.queryItems = [URLQueryItem(name: "query", value: term), URLQueryItem(name: "fmt", value: "json"),
                              URLQueryItem(name: "limit", value: "100")]
        address.percentEncodedQuery = address.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = address.url, let data = try await fetch(url, maxBytes: 4_000_000),
              let id = try Self.match(data, key: key, songs: query.songs) else { return nil }
        let front = URL(string: "https://coverartarchive.org/release-group/\(id.uuidString.lowercased())/front-500")!
        return try await image(front)
    }

    static func deezerMatch(_ data: Data, key: ReleaseKey) throws -> URL? {
        let query = CoverQuery(key)
        guard query.searchable else { return nil }
        return try CatalogCover.unique(CatalogCover.parse(data, query: query), query: query)
    }

    private func deezer(_ query: CoverQuery) async throws -> Data? {
        var address = URLComponents(string: "https://api.deezer.com/search/album")!
        address.queryItems = [URLQueryItem(name: "q", value: query.searchArtist + " " + query.searchTitle),
                              URLQueryItem(name: "limit", value: "25")]
        address.percentEncodedQuery = address.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = address.url, let results = try await fetch(url, maxBytes: 4_000_000) else { return nil }
        let hits = try CatalogCover.parse(results, query: query)
        if let url = CatalogCover.unique(hits, query: query) { return try await image(url) }

        // Send only catalog IDs. Song titles and durations never leave this Mac.
        let candidates = Set(hits.filter { $0.canVerify(query) })
        guard candidates.count <= 5 else { return nil }
        var matches = Set<URL>()
        for candidate in candidates {
            guard let id = candidate.id, let detail = URL(string: "https://api.deezer.com/album/\(id)"),
                  let data = try await fetch(detail, maxBytes: 4_000_000),
                  try candidate.verified(data, query: query) else { continue }
            matches.insert(candidate.url)
        }
        guard matches.count == 1, let winner = matches.first else { return nil }
        return try await image(winner)
    }

    func lookup(_ key: ReleaseKey, songs: [CoverSong] = []) async throws -> Data? {
        let query = CoverQuery(key, songs: songs)
        guard key.searchable, query.searchable else { return nil }
        #if PODDROP_LEGACY
        while !gate.try() { try legacyPause(0.05) }
        defer { gate.unlock() }
        #endif
        try Task.checkCancellation()
        let location = cache.location(key, songs: songs)
        if let hit = cache.read(location) { return hit }
        let detailsFirst = query.disc || query.searchTitle != CoverText.album(key.album)
        var unavailable = [String]()
        var sources = [detailsFirst, !detailsFirst]
        // On overload, try the other service before returning to the busy one.
        // A long Retry-After is respected without stalling the entire import.
        var retried = false
        while !sources.isEmpty {
            let useDetails = sources.removeFirst()
            try Task.checkCancellation()
            do {
                let cover = try await (useDetails ? deezer(query) : archive(key, query: query))
                if let cover {
                    try Task.checkCancellation()
                    cache.store(cover, at: location)
                    return cover
                }
            } catch {
                try Task.checkCancellation()
                if !retried, (error as? URLError)?.code == .resourceUnavailable {
                    retried = true
                    sources.append(useDetails)
                    continue
                }
                unavailable.append(useDetails ? "Deezer" : "MusicBrainz / Cover Art Archive")
            }
        }
        if !unavailable.isEmpty {
            throw PodError(tr("Не удалось завершить поиск в \(unavailable.joined(separator: ", ")). Попробуйте позже.", "Couldn’t finish searching \(unavailable.joined(separator: ", ")). Try again later."))
        }
        return nil
    }
}

enum LocalCovers {
    static func image(_ url: URL) -> Data? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              attrs[.type] as? FileAttributeType == .typeRegular, let size = attrs[.size] as? NSNumber,
              size.int64Value <= 64 * 1024 * 1024, let data = try? Data(contentsOf: url), ClassicArtwork.canDecode(data) else { return nil }
        return data
    }

    static func inFolder(_ directory: URL, album: String) -> Data? {
        let albumTitle = CoverText.comparable(album)
        let titles = ["cover","folder","front","album","albumart","artwork","обложка",albumTitle]
        let extensions = ["jpg","jpeg","png","heic","webp","tif","tiff"]
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil,
                                                                      options: [.skipsHiddenFiles]) else { return nil }
        let pictures = files.filter { extensions.contains($0.pathExtension.lowercased()) }
        let candidates = pictures.compactMap { url -> (Int,URL)? in
            guard let rank = titles.firstIndex(of: CoverText.comparable(url.deletingPathExtension().lastPathComponent)),
                  let ext = extensions.firstIndex(of: url.pathExtension.lowercased()) else { return nil }
            return (rank * 10 + ext, url)
        }
        for (_, url) in candidates.sorted(by: { $0.0 < $1.0 }) {
            if let data = image(url) { return data }
        }
        if pictures.count == 1, let picture = pictures.first,
           !albumTitle.isEmpty, CoverText.comparable(directory.lastPathComponent) == albumTitle,
           !["back","rear","задник","disc","cd"].contains(picture.deletingPathExtension().lastPathComponent.lowercased()) {
            return image(picture)
        }
        return nil
    }

    // Some releases store FLAC METADATA_BLOCK_PICTURE outside AVFoundation's common tags.
    static func flacPicture(_ url: URL) -> Data? {
        guard url.pathExtension.lowercased() == "flac", let f = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? f.pdClose() }
        guard (try? f.pdRead(upToCount: 4)) == Data("fLaC".utf8) else { return nil }
        for _ in 0..<256 {
            guard let header = try? f.pdRead(upToCount: 4), header.count == 4 else { break }
            let n = header.dropFirst().reduce(0) { ($0 << 8) | Int($1) }
            if header[0] & 127 == 6 {
                guard let block = try? f.pdRead(upToCount: n), block.count == n else { break }
                func integer(_ offset: Int) -> Int {
                    guard offset + 4 <= n else { return 0 }
                    return block[offset..<(offset+4)].reduce(0) { ($0 << 8) | Int($1) }
                }
                if [0,3].contains(integer(0)) {
                    var offset = 8 + integer(4)
                    offset += 20 + integer(offset)
                    let length = integer(offset)
                    if length > 0 && offset + 4 + length <= n {
                        let data = block.subdata(in: offset+4..<offset+4+length)
                        if ClassicArtwork.canDecode(data) { return data }
                    }
                }
            } else {
                guard let pos = try? f.pdOffset(), (try? f.pdSeek(toOffset: pos + UInt64(n))) != nil else { break }
            }
            if header[0] & 128 != 0 { break }
        }
        return nil
    }
}

struct PendingCovers {
    struct Group: Hashable {
        let release: ReleaseKey
        let untaggedFolder: URL?
    }
    struct Album {
        var ids = [UInt64]()
        var songs = [CoverSong]()
        var directories = [URL]()
        var embedded: Data?
    }
    var albums = [Group:Album]()
    mutating func collect(_ meta: AudioMetadata, at url: URL, for id: UInt64) {
        let release = ReleaseKey(meta.albumArtist.isEmpty ? meta.artist : meta.albumArtist, meta.album)
        let dir = url.deletingLastPathComponent()
        let key = Group(release: release, untaggedFolder: release.searchable ? nil : dir)
        albums[key, default: Album()].ids.append(id)
        albums[key]?.songs.append(CoverSong(meta.title, meta.durationMS))
        if albums[key]?.directories.contains(dir) != true { albums[key]?.directories.append(dir) }
        if albums[key]?.embedded == nil {
            if let data = meta.artworkData, ClassicArtwork.canDecode(data) { albums[key]?.embedded = data }
            else if let data = LocalCovers.flacPicture(url) { albums[key]?.embedded = data }
        }
    }

    func resolve(online: Bool, progress: ProgressText) async throws -> (covers: [UInt64:Data], missing: [String]) {
        var covers = [UInt64:Data]()
        var missing = [String]()
        for (index, pair) in albums.enumerated() {
            try Task.checkCancellation()
            let key = pair.key.release, album = pair.value
            progress(tr("Подбираю обложки (\(index+1) из \(albums.count))", "Finding artwork (\(index+1) of \(albums.count))"))
            var cover = album.embedded
            for dir in album.directories where cover == nil { cover = LocalCovers.inFolder(dir, album: key.album) }
            for dir in album.directories where cover == nil {
                let parent = dir.deletingLastPathComponent()
                if key.searchable && CoverText.comparable(parent.lastPathComponent) == CoverText.comparable(CoverText.album(key.album)) {
                    cover = LocalCovers.inFolder(parent, album: key.album)
                }
            }
            var reason = tr("нет локальной обложки", "no local artwork")
            if cover == nil && online && key.searchable {
                do {
                    cover = try await CoverSearch.shared.lookup(key, songs: album.songs)
                    reason = tr("нет однозначного совпадения", "no clear match")
                } catch {
                    try Task.checkCancellation()
                    reason = error.localizedDescription
                }
            }
            if let cover { for dbid in album.ids { covers[dbid] = cover } }
            else { missing.append("\(key.artist) – \(key.album) (\(reason))") }
        }
        return (covers, missing)
    }
}
