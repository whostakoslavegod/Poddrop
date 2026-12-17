import Foundation
import MinpodKit

/// One last-play timestamp per track. Earlier plays in a pending total have
/// no separate timestamps and must not be reconstructed from the counter.
struct ListeningEntry: Sendable {
    let dbid: UInt64
    let artist: String
    let title: String
    let album: String
    let duration: Int
    let count: UInt64
    let playedAt: Int
    var pendingCount: UInt64? = nil
}

struct ListeningSnapshot: Sendable {
    let deviceKey: String
    let entries: [ListeningEntry]
    let source: String
}

private struct PendingPlays {
    let count: UInt32
    let lastPlayed: UInt32
}

/// Disk-based iPods can store changes either in MHIT order or keyed by the
/// persistent database ID. Never add two pending files to the same counters.
/// Format references: libgpod/src/itdb_itunesdb.c, iOpenPod/docs/playback-sidecars.md.
private enum ListeningSource: Equatable {
    case binary(Data)
    case plist(Data)
    case database

    var name: String {
        switch self {
        case .binary: "Play Counts"
        case .plist: "PlayCounts.plist"
        case .database: "iTunesDB"
        }
    }

    static var invalid: PodError {
        PodError(tr("Не удалось проверить историю iPod. Обновите список после синхронизации.",
                    "Couldn’t verify play history. Refresh the list after your iPod finishes syncing."))
    }

    static func read(from store: PodStore) throws -> Self {
        let files = try ListeningFiles(store)
        let counts = try files.data("Play Counts")
        let plist = try files.data("PlayCounts.plist")
        guard counts == nil || plist == nil, try files.data("iTunesStats") == nil else { throw invalid }
        if let counts { return .binary(counts) }
        if let plist { return .plist(plist) }
        return .database
    }

    /// Keep all MHIT records in the positional index. Filtering movies and
    /// podcasts first would assign their plays to unrelated songs.
    func pending(in records: [Chunk]) throws -> [UInt64: PendingPlays] {
        switch self {
        case .database:
            return [:]
        case .binary(let data):
            let file = try PlayCounts(data, tracks: records.count)
            var result = [UInt64: PendingPlays]()
            try data.withUnsafeBytes { bytes in
                func word(_ offset: Int) -> UInt32 {
                    UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
                }
                for (index, record) in records.enumerated() {
                    let offset = file.header + index * file.stride
                    let count = word(offset)
                    guard count > 0 else { continue } // e.g. only a rating or skip changed
                    let id = record.u64(at: 0x70)
                    guard id != 0, result[id] == nil else { throw Self.invalid }
                    result[id] = PendingPlays(count: count, lastPlayed: word(offset + 4))
                }
            }
            return result
        case .plist(let data):
            return try Self.propertyListCounts(data)
        }
    }

    private static func propertyListCounts(_ data: Data) throws -> [UInt64: PendingPlays] {
        func integer(_ value: Any?) -> NSNumber? {
            guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  !["f", "d"].contains(String(cString: number.objCType)) else { return nil }
            return number
        }
        var format = PropertyListSerialization.PropertyListFormat.binary
        guard let root = try? PropertyListSerialization.propertyList(from: data, format: &format) as? [String: Any],
              format == .binary || format == .xml, let rows = root["tracks"] as? [[String: Any]] else { throw invalid }
        var result = [UInt64: PendingPlays]()
        var seen = Set<UInt64>()
        for row in rows {
            // An ID with the high bit set may be serialized as a negative Int64.
            guard let id = integer(row["persistentID"])?.uint64Value, id != 0, seen.insert(id).inserted else { throw invalid }
            guard let value = row["playCount"] else { continue }
            guard let number = integer(value), let count = UInt32(exactly: number.uint64Value) else { throw invalid }
            guard count > 0, let date = integer(row["playMacOSDate"]),
                  let lastPlayed = UInt32(exactly: date.uint64Value) else { continue }
            result[id] = PendingPlays(count: count, lastPlayed: lastPlayed)
        }
        return result
    }
}

/// Keep local aliases above a selected volume (e.g. /var) legal, while
/// refusing symlinks on the volume itself and anywhere below it.
private struct ListeningFiles {
    let root: FileHandle

    init(_ store: PodStore) throws {
        guard store.device.mountPoint.isFileURL else { throw PodError.changed }
        let fd = open(store.device.mountPoint.path, O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else { throw PodError.changed }
        root = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    private func openFile(_ name: String) throws -> (FileHandle, Int)? {
#if PODDROP_LEGACY
        // Mojave only checks the final component with O_NOFOLLOW.
        guard !name.contains("/"), !name.contains("\0") else { throw ListeningSource.invalid }
        let flags = O_RDONLY | O_CLOEXEC | O_NOFOLLOW
        let control = openat(root.fileDescriptor, "iPod_Control", flags | O_DIRECTORY)
        guard control >= 0 else { throw ListeningSource.invalid }
        defer { close(control) }
        let itunes = openat(control, "iTunes", flags | O_DIRECTORY)
        guard itunes >= 0 else { throw ListeningSource.invalid }
        defer { close(itunes) }
        let fd = openat(itunes, name, flags | O_NONBLOCK)
#else
        let flags = O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK
        let fd = openat(root.fileDescriptor, "iPod_Control/iTunes/" + name, flags)
#endif
        guard fd >= 0 else {
            if errno == ENOENT { return nil }
            throw ListeningSource.invalid
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              let count = Int(exactly: info.st_size), count >= 0 else { throw ListeningSource.invalid }
        return (handle, count)
    }

    func exists(_ name: String) -> Bool { (try? openFile(name)) != nil }

    func data(_ name: String, limit: Int = 64 * 1024 * 1024 - 1) throws -> Data? {
        guard let (file, size) = try openFile(name) else { return nil }
        guard size <= limit else { throw ListeningSource.invalid }
        let bytes = try file.pdRead(upToCount: size + 1) ?? Data()
        try file.pdClose()
        guard bytes.count == size else { throw PodError.changed }
        // Some sync clients leave empty sidecars or an empty catalog stub.
        return bytes.isEmpty ? nil : bytes
    }
}

private struct ListeningIndex {
    let raw: Data
    let isCDB: Bool
    let fingerprint: String

    init(bytes: Data, isCDB: Bool) {
        self.raw = bytes
        self.isCDB = isCDB
        let hash = PodStore.digest(bytes)
        // Bind a compressed snapshot to its source, even if a sync client
        // puts identical uncompressed bytes in both files.
        fingerprint = isCDB ? PodStore.digest(Data(("iTunesCDB/" + hash).utf8)) : hash
    }

    func parse(in store: PodStore) throws -> ITunesDB {
        let bytes = isCDB ? try TouchCatalog.catalogData(raw) : raw
        let db = try store.parse(bytes)
        guard let list = db.trackListHeader, list.u32(at: 8) == list.children.count else { throw PodError.invalid }
        return db
    }
}

extension PodStore {
    var hasMusicIndex: Bool {
        guard let files = try? ListeningFiles(self) else { return false }
        return files.exists("iTunesCDB") || files.exists("iTunesDB")
    }

    private func compressedIndex() throws -> ListeningIndex? {
        let files = try ListeningFiles(self)
        guard let raw = try files.data("iTunesCDB", limit: 64 * 1024 * 1024) else { return nil }
        return ListeningIndex(bytes: raw, isCDB: true)
    }

    private func listeningIndex() throws -> ListeningIndex {
        try compressedIndex() ?? ListeningIndex(bytes: currentBytes(), isCDB: false)
    }

    /// Use the compressed catalog when present. Its matching
    /// iTunesDB may be absent, empty, or a stale copy of a previous sync.
    func listeningLibrary() throws -> Library {
        try checkPodCancellation()
        guard let index = try compressedIndex() else { return try load() }
        if isCDB { return try load() }
        let db = try index.parse(in: self)
        let songs = db.tracks.filter(\.isSong)
        guard Set(songs.map(\.id)).count == songs.count else { throw PodError.invalid }
        let attributes = try? fm.attributesOfFileSystem(forPath: device.mountPoint.path)
        let mapping = (try? JSONDecoder().decode(Folders.self, from: Data(contentsOf: folderMap))) ?? [:]
        let note = tr("Музыка и история прослушиваний доступны только для просмотра.",
                      "Music and play history are read-only.")
        return Library(device: device, fingerprint: index.fingerprint, songs: songs, folders: mapping,
                       readOnly: note, undo: nil,
                       capacity: (attributes?[.systemSize] as? NSNumber)?.int64Value ?? 0,
                       free: (attributes?[.systemFreeSize] as? NSNumber)?.int64Value ?? 0)
    }

    /// This read-only path intentionally never calls editable(), consumes
    /// sidecars or writes backups. It also works on an unsupported signing scheme.
    func listeningSnapshot(_ library: Library) throws -> ListeningSnapshot {
        guard device.mountPoint.isFileURL, library.device == device else { throw PodError.changed }
        try checkPodCancellation()
        let catalog = try listeningIndex()
        guard catalog.fingerprint == library.fingerprint else { throw PodError.changed }
        let db = try catalog.parse(in: self)
        let records = db.trackChunks
        let source = try ListeningSource.read(from: self)
        let pending = try source.pending(in: records)

        // Local Mac epoch dates: use the database's signed UTC offset in
        // seconds, never the computer's current time zone. Missing offsets
        // imply an estimate in UTC. The iPod does not retain historical DST.
        let offset = Int(Int32(bitPattern: db.root.u32(at: 0x6c)))
        let east = (-43_200...50_400).contains(offset) && offset.isMultiple(of: 900) ? offset : 0
        var entries = [ListeningEntry]()
        var seen = Set<UInt64>()
        for (index, song) in db.tracks.enumerated() {
            if index.isMultiple(of: 256) { try checkPodCancellation() }
            guard song.dbid != 0 else { continue }
            guard seen.insert(song.dbid).inserted else { throw ListeningSource.invalid }
            let record = records[index]
            guard song.isSong, !record.children.contains(where: {
                $0.magic == "mhod" && [15,16].contains($0.u32(at: 12)) && !$0.trailing.isEmpty
            }) else { continue }
            let delta = pending[song.dbid]
            guard source == .database || delta != nil else { continue }
            let plays = UInt64(song.playCount) + UInt64(delta?.count ?? 0)
            let date = delta?.lastPlayed ?? record.u32(at: 0x58)
            let time = Int(date) - 2_082_844_800 - east
            // Discard reset clocks, zeroes, 0xffffffff and the Finder
            // placeholder for 2001-01-01. Never reuse an old date for new plays.
            guard plays > 0, delta?.count != UInt32.max, date != UInt32.max, time >= 1_003_795_200 else { continue }
            let title = song.title.trimmingCharacters(in: .whitespacesAndNewlines)
            var artist = song.artist.trimmingCharacters(in: .whitespacesAndNewlines)
            if artist.isEmpty { artist = song.albumArtist.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard !title.isEmpty, !artist.isEmpty, song.lengthMS >= 1000 else { continue }
            entries.append(ListeningEntry(dbid: song.dbid, artist: artist, title: title, album: song.album,
                                          duration: Int(song.lengthMS) / 1000, count: plays, playedAt: time,
                                          pendingCount: delta.map { UInt64($0.count) }))
        }
        try checkPodCancellation()
        guard try ListeningSource.read(from: self) == source,
              try listeningIndex().fingerprint == library.fingerprint else { throw PodError.changed }
        let label = catalog.isCDB && source == .database ? "iTunesCDB" : source.name
        return ListeningSnapshot(deviceKey: try listeningKey(db), entries: entries, source: label)
    }

    private func listeningKey(_ db: ITunesDB) throws -> String {
        let identity: String
        if let serial = device.serialNumber?.trimmingCharacters(in: .whitespacesAndNewlines), !serial.isEmpty {
            identity = "serial/" + serial.uppercased()
        } else if let guid = device.firewireGUID.flatMap(Hash58.guidBytes), guid.contains(where: { $0 != 0 }) {
            identity = "guid/" + guid.map { String(format:"%02x", $0) }.joined()
        } else {
            let databaseID = db.root.u64(at: 0x18)
            if databaseID != 0 {
                identity = "library/" + String(databaseID)
            } else if let masterID = db.masterPlaylist?.u64(at: 0x1c), masterID != 0 {
                identity = "master/" + String(masterID)
            } else { throw ListeningSource.invalid }
        }
        return Self.digest(Data(("Poddrop/listening/" + identity).utf8))
    }
}

extension PodStore {
    func validatePlayPlist(_ db:ITunesDB) throws {
        _ = try ListeningSource.read(from:self).pending(in:db.trackChunks)
    }
}
