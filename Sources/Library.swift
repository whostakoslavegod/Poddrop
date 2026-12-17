import Foundation
#if !PODDROP_LEGACY
import CryptoKit
#endif
import MinpodKit

#if !PODDROP_LEGACY
// The Mojave build supplies the same throwing operations in Legacy/Compatibility.swift.
extension FileHandle {
    func pdRead(upToCount count: Int) throws -> Data? { try read(upToCount: count) }
    func pdWrite(contentsOf data: Data) throws { try write(contentsOf: data) }
    func pdOffset() throws -> UInt64 { try offset() }
    func pdSeek(toOffset offset: UInt64) throws { try seek(toOffset: offset) }
    func pdSeekToEnd() throws -> UInt64 { try seekToEnd() }
    func pdTruncate(atOffset offset: UInt64) throws { try truncate(atOffset: offset) }
    func pdSynchronize() throws { try synchronize() }
    func pdClose() throws { try close() }
}
#endif

func checkPodCancellation() throws {
    #if PODDROP_LEGACY
    try LegacyCancellation.check()
    #else
    try Task.checkCancellation()
    #endif
}

struct PodError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
    static var changed: PodError { PodError(tr("Медиатека изменилась. Обновите список перед следующей операцией.", "The library has changed. Refresh the list before continuing.")) }
    static var invalid: PodError { PodError(tr("Структура iTunesDB не распознана. Запись отключена.", "Unrecognized iTunesDB structure. Changes are disabled.")) }
    static var file: PodError { PodError(tr("Не удалось проверить файл на iPod. Запись остановлена.", "A file on the iPod could not be verified. Writing stopped.")) }
}

typealias Folders = [String: [String]]
typealias ProgressText = @Sendable (String) -> Void

extension Track {
    var isSong: Bool {
        (mediaType == 1 || mediaType == 0) && PodStore.audioTypes.contains((ipodPath as NSString).pathExtension.lowercased())
    }
    var groupArtist: String { !albumArtist.isEmpty ? albumArtist : artist.isEmpty ? tr("Без исполнителя", "Unknown Artist") : artist }
    var groupAlbum: String { album.isEmpty ? tr("Без альбома", "Unknown Album") : album }
    var folderKey: String { String(dbid) + ipodPath }
    var name: String { title.isEmpty ? ipodPath.split(separator: ":").last.map(String.init) ?? tr("Без названия", "Untitled") : title }
}

struct Library {
    let device: IPodDevice
    let fingerprint: String
    let songs: [Track]
    let folders: Folders
    var readOnly: String?
    let undo: URL?
    let capacity: Int64
    let free: Int64
    var undoIsLayout = false
    func path(_ song: Track) -> [String] {
        folders[song.folderKey] ?? [song.groupArtist, song.groupAlbum]
    }
}

struct FileRecord: Codable {
    let path: String
    let hash: String
}

struct Receipt: Codable {
    let before: String
    let after: String
    let countsBefore: String?
    let countsAfter: String?
    let removed: [FileRecord]
    let added: [FileRecord]
    var artwork: ArtworkReceipt?
    var irreversible: Bool?
    var related: RelatedReceipt?
}

/// Extra files consumed by the device firmware, installed under the catalog lock.
struct CompanionWrite {
    let space: Int64
    let install: () throws -> Void
    let restore: () throws -> Void
}

struct Report {
    var text: String
    var details: [String] = []
}

struct PodStore {
    let device: IPodDevice
    let home: URL
    let deviceBody: PlayerLook.Body
    let fm = FileManager.default
    static let audioTypes: Set<String> = ["mp3","m4a","aac","wav","aif","aiff","alac"]
    static var appHome: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Poddrop")
    }

    init(_ device: IPodDevice, storage: URL = PodStore.appHome) {
        self.device = device
        deviceBody = .diskModel(device,usb:PlayerUSB.productID(for:device.mountPoint))
        let key = Self.digest(Data((device.firewireGUID ?? device.id).utf8))
        home = storage.appendingPathComponent(String(key.prefix(20)))
    }
    var backups: URL { home.appendingPathComponent("Backups") }
    var folderMap: URL { home.appendingPathComponent("Folders.json") }
    var dbFile: URL {
        if isCDB { return cdbURL }
        return device.iTunesDBURL
    }

    func catalogID(_ data:Data) -> String {
        let hash = Self.digest(data)
        if isCDB { return Self.digest(Data(("iTunesCDB/" + hash).utf8)) }
        return hash
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    func directory(_ url: URL) throws {
        guard try fm.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType == .typeDirectory else { throw PodError.file }
    }

    @discardableResult
    func size(_ url: URL) throws -> Int64 {
        let attrs = try fm.attributesOfItem(atPath: url.path)
        guard attrs[.type] as? FileAttributeType == .typeRegular, let bytes = attrs[.size] as? NSNumber else { throw PodError.file }
        return bytes.int64Value
    }

    func fileDigest(_ url: URL) throws -> String {
        try size(url)
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.pdClose() }
        var hash = SHA256()
        while let chunk = try handle.pdRead(upToCount: 1 << 20), !chunk.isEmpty { hash.update(data: chunk) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    func copyVerified(_ source: URL, to target: URL) throws -> String {
        let hash = try fileDigest(source)
        try fm.copyItem(at: source, to: target)
        guard try fileDigest(target) == hash else { throw PodError(tr("Копия не совпала с исходным файлом. Операция остановлена.", "The copy didn’t match the original. The operation has stopped.")) }
        return hash
    }

    static func validFolder(_ name: String) -> Bool {
        name.utf8.count == 3 && name.uppercased().hasPrefix("F") && name.utf8.dropFirst().allSatisfy { (48...57).contains($0) }
    }

    /// The DB contains arbitrary strings. A destructive operation only accepts a music file directly under Fxx.
    func songURL(_ path: String) throws -> URL {
        let parts = path.split(separator: ":", omittingEmptySubsequences: true).map(String.init)
        guard parts.count == 4, parts[0].lowercased() == "ipod_control", parts[1].lowercased() == "music",
              Self.validFolder(parts[2]), !parts[3].hasPrefix("."),
              !parts[3].contains("/"), !parts[3].contains("\\"), !parts[3].contains("\0"),
              Self.audioTypes.contains((parts[3] as NSString).pathExtension.lowercased()) else { throw PodError.file }
        let dir = device.musicDir.appendingPathComponent(parts[2])
        for url in [device.mountPoint, device.controlDir, device.musicDir, dir] { try directory(url) }
        let file = dir.appendingPathComponent(parts[3])
        if fm.fileExists(atPath: file.path) { try size(file) }
        return file
    }

    func currentBytes() throws -> Data {
        for dir in [device.mountPoint, device.controlDir, device.iTunesDir] { try directory(dir) }
        guard fm.fileExists(atPath: dbFile.path) else {
            throw PodError(tr("На диске нет iPod_Control/iTunes/iTunesDB. Выберите сам диск iPod с уже созданной медиатекой.", "No iPod_Control/iTunes/iTunesDB found. Select an iPod drive with an existing library."))
        }
        let limit: Int64 = isCDB ? 64 * 1024 * 1024 : 536_870_912
        guard try (104...limit).contains(size(dbFile)) else { throw PodError.invalid }
        return try Data(contentsOf: dbFile)
    }

    func parse(_ data: Data) throws -> ITunesDB {
        return try parseDeviceCatalog(data)
    }

    func verify(_ db: ITunesDB) throws {
        _ = try checksum(db)
        let minimum = minimumRecord(db)
        let tracks = db.trackChunks
        let ids = Set(tracks.map { $0.u32(at: 16) })
        guard ids.count == tracks.count, !ids.contains(0), !db.masterPlaylists.isEmpty,
              tracks.allSatisfy({ $0.header.count >= minimum }),
              db.masterPlaylists.allSatisfy({ playlist in
                  let members = playlist.children.filter { $0.magic == "mhip" }
                  return members.count == tracks.count && members.count == Int(playlist.u32(at: 16)) &&
                      Set(members.map { $0.u32(at: 24) }) == ids &&
                      members.allSatisfy { $0.header.count >= 28 }
              }) else { throw PodError(tr("Состав треков и главного плейлиста не совпадает или формат записей не поддерживается. Доступен просмотр.", "Songs don’t match the main playlist or the record format is unsupported. The library is read only.")) }
    }

    func editable(_ library: Library) throws -> ITunesDB {
        if let message = library.readOnly { throw PodError(message) }
        let bytes = try currentBytes()
        guard library.device == device, catalogID(bytes) == library.fingerprint else { throw PodError.changed }
        let db = try parse(bytes)
        try verify(db)
        try checkSidecars(db)
        return db
    }

    func load() throws -> Library {
        let data = try currentBytes()
        let fingerprint = catalogID(data)
        let db = try parse(data)
        var problem: String?
        do {
            try verify(db)
            try checkSidecars(db)
            guard fm.isWritableFile(atPath: dbFile.path), fm.isWritableFile(atPath: device.iTunesDir.path) else {
                throw PodError(tr("Диск доступен только для чтения. Проверьте доступ к съёмным томам в настройках macOS.", "The drive is read only. Check access to removable volumes in System Settings."))
            }
        } catch { problem = error.localizedDescription }
        let attributes = try? fm.attributesOfFileSystem(forPath: device.mountPoint.path)
        let mapping = (try? JSONDecoder().decode(Folders.self, from: Data(contentsOf: folderMap))) ?? [:]
        let index = backups.appendingPathComponent(fingerprint)
        let last = (try? String(contentsOf: index, encoding: .utf8)).flatMap(UUID.init(uuidString:))
        let undo = last.map { backups.appendingPathComponent($0.uuidString) }
        let standardUndo = undo.flatMap { fm.fileExists(atPath: $0.appendingPathComponent("receipt.json").path) ? $0 : nil }
        let layout = layoutUndo(fingerprint)
        return Library(device: device, fingerprint: fingerprint, songs: db.tracks.filter(\.isSong), folders: mapping,
                       readOnly: problem, undo: layout ?? standardUndo,
                       capacity: (attributes?[.systemSize] as? NSNumber)?.int64Value ?? 0,
                       free: (attributes?[.systemFreeSize] as? NSNumber)?.int64Value ?? 0, undoIsLayout: layout != nil)
    }

    func reserve(_ bytes: Int64, on url: URL) throws {
        let attributes = try fm.attributesOfFileSystem(forPath: url.path)
        if let free = attributes[.systemFreeSize] as? NSNumber, free.int64Value < bytes + 2_097_152 {
            let whereTo = url == device.mountPoint ? tr("на iPod", "on the iPod") : tr("на Mac для резервной копии", "on this Mac for the backup")
            throw PodError(tr("Недостаточно места \(whereTo). Нужно ещё \(ByteCountFormatter.string(fromByteCount: bytes + 2_097_152 - free.int64Value, countStyle: .file)).", "Not enough space \(whereTo). Free up another \(ByteCountFormatter.string(fromByteCount: bytes + 2_097_152 - free.int64Value, countStyle: .file))."))
        }
    }

    func saveOriginal(_ db: ITunesDB) throws -> URL {
        let folder = backups.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try reserve(Int64(db.sourceBytes.count), on: folder)
        let url = folder.appendingPathComponent("iTunesDB")
        let bytes = Data(db.sourceBytes)
        try bytes.write(to: url, options: .atomic)
        guard try Data(contentsOf: url) == bytes else { throw PodError.file }
        return folder
    }

    func commit(_ db: ITunesDB, to folder: URL, added: [FileRecord] = [], removed: [FileRecord] = [], covers: [UInt64:Data] = [:], undoable: Bool = true, edited: Set<UInt32> = []) throws -> [String] {
        let original = try parse(Data(db.sourceBytes))
        let counts = try readCounts()
        var newCounts: Data?
        if let counts {
            let backup = folder.appendingPathComponent("Play Counts")
            try counts.write(to: backup, options: .atomic)
            guard try Data(contentsOf: backup) == counts else { throw PodError.file }
            let previous = try PlayCounts(counts, tracks: original.trackChunks.count)
            newCounts = try previous.mapped(from: original, to: db)
        }
        if !edited.isEmpty {
            guard added.isEmpty, removed.isEmpty, covers.isEmpty,
                  db.trackChunks.count == original.trackChunks.count else { throw PodError.changed }
            try db.refreshEditedIndexes(previous: original, changedTrackIDs: edited)
        } else if db.trackChunks.count != original.trackChunks.count {
            try db.updateBrowseLists()
            try db.preserveBrowseOrder(previous: original)
        }
        let companions: CompanionWrite?
        try verify(original)
        let deleted = removed.isEmpty && db.trackChunks.count >= original.trackChunks.count ? Set<UInt64>() :
            Set(original.tracks.map(\.dbid)).subtracting(db.tracks.map(\.dbid))
        let artwork = try stageArtwork(covers, db: db, backup: folder, removed: deleted)
        let output = try deviceOutput(db,original:original)
        let check = try parse(output)
        try verify(check)
        guard db.tracks == check.tracks else { throw PodError.invalid }
        var receipt = Receipt(before: catalogID(Data(db.sourceBytes)), after: catalogID(output),
                              countsBefore: counts.map(Self.digest), countsAfter: newCounts.map(Self.digest),
                              removed: removed, added: added, artwork: artwork?.receipt, irreversible: !undoable)
        guard receipt.before != receipt.after else { throw PodError(tr("В медиатеке нет изменений для записи.", "There are no library changes to save.")) }
        (receipt.related,companions) = try prepareRelated(original:original,edited:check,folder:folder)
        try JSONEncoder().encode(receipt).write(to: folder.appendingPathComponent("receipt.json"), options: .atomic)
        try Data((undoable ? folder.lastPathComponent : "no-undo").utf8).write(to: backups.appendingPathComponent(receipt.after), options: .atomic)
        try replaceDatabase(expected: receipt.before, newData: output, oldCounts: counts, newCounts: newCounts, artwork: artwork, companions:companions)
        return clean(removed, after: receipt.after)
    }

    func replaceDatabase(expected: String, newData: Data, oldCounts: Data?, newCounts: Data?, artwork: ArtworkWrite? = nil, companions: CompanionWrite? = nil) throws {
        let extraSpace = (companions?.space ?? 0) + (artwork?.space ?? 0)
        try reserve(Int64(newData.count + (newCounts?.count ?? 0)) + extraSpace, on: device.mountPoint)
        let handle = try FileHandle(forReadingFrom: dbFile)
        defer { try? handle.pdClose() }
        guard flock(handle.fileDescriptor, LOCK_EX | LOCK_NB) == 0 else { throw PodError(tr("База занята. Завершите синхронизацию в других программах.", "Library in use. Wait for other apps to finish syncing.")) }
        guard try catalogID(currentBytes()) == expected else { throw PodError.changed }
        guard try readCounts() == oldCounts else { throw PlayCounts.conflict }
        try checkSidecars(parse(currentBytes()))
        guard try requiresCompanions() == (companions != nil) else { throw PodError.changed }
        var hasArtwork = false
        var installingRelated = false
        do {
            if let artwork {
                try installArtwork(artwork)
                hasArtwork = true
                try verifyArtwork(artwork.receipt, prior: artwork.previous)
            }
            if let newCounts, newCounts != oldCounts {
                try newCounts.write(to: countsFile, options: .atomic)
                guard try readCounts() == newCounts else { throw PlayCounts.conflict }
            }
            guard try catalogID(currentBytes()) == expected else { throw PodError.changed }
            if let companions {
                installingRelated = true
                try companions.install()
                guard try catalogID(currentBytes()) == expected else { throw PodError.changed }
            }
            try newData.write(to: dbFile, options: .atomic)
        } catch {
            if installingRelated, let bytes = try? currentBytes(), catalogID(bytes) == expected {
                try companions?.restore()
            }
            if hasArtwork, let artwork, let bytes = try? currentBytes(), catalogID(bytes) == expected {
                try restoreArtwork(artwork.receipt, prior: artwork.previous)
            }
            if let oldCounts, oldCounts != newCounts, let current = try? currentBytes(), catalogID(current) == expected,
               (try? readCounts()) == newCounts {
                try oldCounts.write(to: countsFile, options: .atomic)
            }
            throw error
        }
        guard try currentBytes() == newData else { throw PodError(tr("Не удалось подтвердить запись. Не отключайте диск, обновите список и проверьте резервные копии.", "Couldn’t verify the write. Keep the drive connected, refresh the list and check your backups.")) }
    }

    /// A failed or concurrently modified DB must never trigger deletion of audio.
    func clean(_ files: [FileRecord], after fingerprint: String) -> [String] {
        guard !files.isEmpty else { return [] }
        func stamp() -> String? {
            guard let attrs = try? fm.attributesOfItem(atPath: dbFile.path),
                  let inode = attrs[.systemFileNumber] as? NSNumber, let date = attrs[.modificationDate] as? Date,
                  let length = attrs[.size] as? NSNumber else { return nil }
            return "\(inode)-\(length)-\(date.timeIntervalSince1970)"
        }
        guard let initial = stamp(), let bytes = try? currentBytes(), catalogID(bytes) == fingerprint, let db = try? parse(bytes) else {
            return [tr("База изменилась. Файлы оставлены на диске.", "The library changed. Files were left on the drive.")]
        }
        if deviceBody.sqliteCatalog || deviceBody.shadowCatalog {
            do { try checkSidecars(db) } catch { return [error.localizedDescription] }
        }
        let inUse = Set(db.tracks.map { Self.canonical($0.ipodPath) })
        var issues = [String]()
        for file in files where !inUse.contains(Self.canonical(file.path)) {
            do {
                let url = try songURL(file.path)
                guard try fileDigest(url) == file.hash else { throw PodError.file }
                guard stamp() == initial else { return issues + [tr("База изменилась. Очистка оставшихся файлов остановлена.", "The library changed. Cleanup of remaining files stopped.")] }
                try fm.removeItem(at: url)
            } catch { issues.append(tr("Не удалось освободить место для файла \(file.path).", "Couldn’t free up space for \(file.path).")) }
        }
        return issues
    }

    static func canonical(_ path: String) -> String {
        path.lowercased().split(separator: ":").joined(separator: ":")
    }

    func remove(_ ids: Set<UInt32>, from library: Library, keepAudio: Bool = true, progress: ProgressText) throws -> Report {
        let db = try editable(library)
        let songs = library.songs.filter { ids.contains($0.id) }
        guard !songs.isEmpty, songs.count == ids.count else { throw PodError.changed }
        let kept = Set(db.tracks.filter { !ids.contains($0.id) }.map { Self.canonical($0.ipodPath) })
        var visited = Set<String>()
        let paths = songs.map(\.ipodPath).filter {
            let key = Self.canonical($0)
            return !kept.contains(key) && visited.insert(key).inserted
        }
        let folder = try saveOriginal(db)
        let inputs = try paths.map(songURL)
        if keepAudio { try reserve(try inputs.reduce(Int64(0)) { try $0 + size($1) }, on: folder) }
        var files: [FileRecord] = []
        for (i, url) in inputs.enumerated() {
            let action = keepAudio ? tr("Сохраняю копию на Mac", "Backing up to Mac") : tr("Проверяю файлы на iPod", "Checking files on iPod")
            progress(tr("\(action) (\(i+1) из \(inputs.count))", "\(action) (\(i+1) of \(inputs.count))"))
            let hash = keepAudio ? try copyVerified(url, to: folder.appendingPathComponent("\(i).\(url.pathExtension)")) : try fileDigest(url)
            files.append(FileRecord(path: paths[i], hash: hash))
        }
        progress(tr("Обновляю медиатеку iPod…", "Updating the iPod library…"))
        db.removeMusic(ids: ids)
        let issues = try commit(db, to: folder, removed: files, undoable: keepAudio)
        let count = songCount(ids.count)
        let removed = russianForm(ids.count, "удалён", "удалено")
        let message = tr("С iPod \(removed) \(count)", "Removed \(count) from iPod")
        return Report(text: message + (keepAudio ? "" : tr(" без резервной копии", " without a backup")), details: issues)
    }

    func undo(_ library: Library, progress: ProgressText) throws -> Report {
        let current = try editable(library)
        if let folder = library.undo, fm.fileExists(atPath: folder.appendingPathComponent("layout.json").path) {
            return try undoLayout(library, folder: folder, progress: progress)
        }
        guard layoutUndo(library.fingerprint) == nil else { throw PodError.changed }
        guard let folder = library.undo,
              try String(contentsOf: backups.appendingPathComponent(library.fingerprint), encoding: .utf8) == folder.lastPathComponent else { throw PodError.changed }
        let receipt = try JSONDecoder().decode(Receipt.self, from: Data(contentsOf: folder.appendingPathComponent("receipt.json")))
        guard receipt.irreversible != true else { throw PodError(tr("Для этого удаления копии музыки отключены.", "Audio backups were off for this removal.")) }
        var priorArt: Data?
        if let art = receipt.artwork {
            if art.before != nil { priorArt = try Data(contentsOf: folder.appendingPathComponent("ArtworkDB")) }
            try verifyArtwork(art, prior: priorArt)
        }
        let bytes = try Data(contentsOf: folder.appendingPathComponent("iTunesDB"))
        guard receipt.after == library.fingerprint, catalogID(bytes) == receipt.before else { throw PodError.changed }
        let prior = try parse(bytes)
        try verify(prior)
        let companions = try undoRelated(receipt.related,folder:folder,prior:prior)
        let oldPaths = Set(prior.tracks.map { Self.canonical($0.ipodPath) })
        let newPaths = Set(current.tracks.map { Self.canonical($0.ipodPath) })
        guard Set(receipt.removed.map { Self.canonical($0.path) }) == oldPaths.subtracting(newPaths),
              Set(receipt.added.map { Self.canonical($0.path) }) == newPaths.subtracting(oldPaths) else { throw PodError.changed }
        let counts = try readCounts()
        let previous = try receipt.countsBefore.map { _ in try Data(contentsOf: folder.appendingPathComponent("Play Counts")) }
        guard counts.map(Self.digest) == receipt.countsAfter, previous.map(Self.digest) == receipt.countsBefore else {
            throw PlayCounts.conflict
        }
        var restore = [(source: URL, target: URL, hash: String)]()
        var needed = Int64(bytes.count)
        for (i, record) in receipt.removed.enumerated() {
            progress(tr("Проверяю копии (\(i+1) из \(receipt.removed.count))", "Checking backups (\(i+1) of \(receipt.removed.count))"))
            let url = try songURL(record.path)
            let source = folder.appendingPathComponent("\(i).\(url.pathExtension)")
            guard try fileDigest(source) == record.hash else { throw PodError.file }
            if fm.fileExists(atPath: url.path) {
                guard try fileDigest(url) == record.hash else { throw PodError(tr("На iPod уже есть другой файл с таким именем. Он сохранён.", "A different file with that name already exists on the iPod. It was kept.")) }
            } else {
                needed += try size(source)
                restore.append((source, url, record.hash))
            }
        }
        try reserve(needed, on: device.mountPoint)
        for (i, item) in restore.enumerated() {
            progress(tr("Восстанавливаю музыку (\(i+1) из \(restore.count))", "Restoring music (\(i+1) of \(restore.count))"))
            try fm.copyItem(at: item.source, to: item.target)
            guard try fileDigest(item.target) == item.hash else { throw PodError.file }
        }
        try replaceDatabase(expected: receipt.after, newData: bytes, oldCounts: counts, newCounts: previous, companions:companions)
        var issues = clean(receipt.added, after: receipt.before)
        if let art = receipt.artwork {
            do { try restoreArtwork(art, prior: priorArt) }
            catch { issues.append(tr("Медиатека восстановлена, но не удалось вернуть файлы обложек. ", "The library was restored, but the artwork files could not be recovered. ") + error.localizedDescription) }
        }
        return Report(text: tr("Изменение отменено", "Change undone"), details: issues)
    }
}

func russianForm(_ count: Int, _ one: String, _ few: String, _ many: String? = nil) -> String {
    if !(11...14).contains(count % 100) {
        if count % 10 == 1 { return one }
        if (2...4).contains(count % 10) { return few }
    }
    return many ?? few
}

func albumCount(_ count: Int) -> String {
    let noun = tr(russianForm(count, "альбом", "альбома", "альбомов"), count == 1 ? "album" : "albums")
    return "\(count) \(noun)"
}

func songCount(_ count: Int) -> String {
    let noun = tr(russianForm(count, "трек", "трека", "треков"), count == 1 ? "song" : "songs")
    return "\(count) \(noun)"
}
