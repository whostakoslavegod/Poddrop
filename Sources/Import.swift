import Foundation
import AVFoundation
import MinpodKit

private struct Candidate {
    let source: URL
    let folders: [String]
}

private struct Identity: Hashable {
    let title: String, artist: String, album: String
    let duration: UInt32
    init(_ title: String, _ artist: String, _ album: String, _ ms: UInt32) {
        self.title = title.lowercased()
        self.artist = artist.lowercased()
        self.album = album.lowercased()
        duration = (ms / 1000)
    }
}

extension PodStore {
    private func scan(_ urls: [URL], issues: inout [String]) throws -> [Candidate] {
        let playable = Self.audioTypes.union(["flac"])
        let audio = playable.union(["ogg","wma","opus","ape","m4p","wv","m4b","caf"])
        var files = [Candidate]()
        var visited = Set<String>()
        let target = device.mountPoint.resolvingSymlinksInPath().standardizedFileURL.path
        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
        for input in urls where input.isFileURL {
            try Task.checkCancellation()
            let item = input.standardizedFileURL
            let root = item.resolvingSymlinksInPath().path
            guard root != target, !root.hasPrefix(target + "/"), !target.hasPrefix(root + "/"), root != "/" else {
                throw PodError(tr("Для переноса выберите файлы на Mac или другом диске.", "Select files from your Mac or another drive."))
            }
            let values = try item.resourceValues(forKeys: Set(keys))
            if values.isSymbolicLink == true { issues.append(tr("Пропущена ссылка «\(item.lastPathComponent)»", "Skipped symbolic link “\(item.lastPathComponent)”")); continue }
            func add(_ file: URL, folder: [String]) {
                let ext = file.pathExtension.lowercased()
                guard playable.contains(ext) else {
                    if folder.isEmpty || audio.contains(ext) { issues.append(tr("Формат файла «\(file.lastPathComponent)» не поддерживается", "Unsupported file format for “\(file.lastPathComponent)”")) }
                    return
                }
                if visited.insert(file.path).inserted { files.append(Candidate(source: file, folders: folder)) }
            }
            if values.isDirectory == true {
                var failure: Error?
                guard let entries = fm.enumerator(at: item, includingPropertiesForKeys: keys,
                                                  options: [.skipsHiddenFiles,.skipsPackageDescendants],
                                                  errorHandler: { _, error in failure = error; return false }) else { throw PodError.file }
                for case let file as URL in entries {
                    try Task.checkCancellation()
                    let info = try file.resourceValues(forKeys: Set(keys))
                    if info.isSymbolicLink == true { continue }
                    if info.isRegularFile == true {
                        add(file, folder: Array(file.pathComponents.dropLast().suffix(entries.level)))
                    }
                }
                if let failure { throw failure }
            } else if values.isRegularFile == true { add(item, folder: []) }
        }
        return files.sorted { $0.source.path.localizedStandardCompare($1.source.path) == .orderedAscending }
    }

    private func prepare(_ item: Candidate, converted: URL, options: FLACOptions,
                         supportsALAC: Bool) async throws -> (URL, AudioMetadata, Bool) {
        let src = item.source
        let length = try size(src)
        guard (1...Int64(UInt32.max)).contains(length) else { throw PodError(tr("файл пуст или больше 4 ГБ", "file is empty or larger than 4 GB")) }
        let asset = AVURLAsset(url: src)
        #if PODDROP_LEGACY
        let protected = asset.hasProtectedContent
        #else
        let protected = (try? await asset.load(.hasProtectedContent)) == true
        #endif
        guard !protected else { throw PodError(tr("защищённый файл", "protected file")) }
        let original = await AudioMetadata.read(url: src)
        var meta = original
        var send = src
        let ext = original.fileExtension
        if !supportsALAC {
            if ext == "flac" && options.format == .alac {
                throw PodError(tr("Этот iPod shuffle не поддерживает ALAC. Выберите MP3 или AAC для FLAC в настройках.",
                                  "This iPod shuffle can’t play ALAC. Choose MP3 or AAC for FLAC in Preferences."))
            }
            if ext == "alac" || original.isAppleLossless {
                throw PodError(tr("Этот iPod shuffle не поддерживает ALAC. Используйте MP3 или AAC.",
                                  "This iPod shuffle can’t play ALAC. Use MP3 or AAC."))
            }
        }
        var needsConversion = ["aac","flac","alac"].contains(ext) || meta.sampleRate > 48_000
        if let config = try? await FLACOptions.stream(in: asset) {
            if config.mChannelsPerFrame > 2 || config.mBitsPerChannel > 16 { needsConversion = true }
            if ext == "m4a" && ![kAudioFormatMPEG4AAC, kAudioFormatAppleLossless].contains(config.mFormatID) { needsConversion = true }
        } else if !needsConversion { throw PodError(tr("не удалось прочитать аудиодорожку", "couldn’t read the audio track")) }
        if needsConversion {
            try await options.convert(src, to: converted, sampleRate: original.sampleRate)
            send = converted
            meta = await AudioMetadata.read(url: send)
            guard try size(send) <= Int64(UInt32.max) else { throw PodError(tr("результат больше 4 ГБ", "output exceeds 4 GB")) }
            meta.title = original.title
            meta.artist = original.artist
            meta.albumArtist = original.albumArtist
            meta.album = original.album
            meta.year = original.year
            meta.genre = original.genre
            meta.trackNumber = original.trackNumber
            meta.trackTotal = original.trackTotal
            meta.artworkData = original.artworkData ?? meta.artworkData
        }
        guard meta.durationMS > 0, (8_000...48_000).contains(meta.sampleRate), meta.fileSize > 0 else {
            throw PodError(tr("не удалось определить длительность или частоту", "couldn’t determine duration or sample rate"))
        }
        if meta.album.isEmpty { meta.album = item.folders.last ?? src.deletingLastPathComponent().lastPathComponent }
        if meta.artist.isEmpty { meta.artist = !meta.albumArtist.isEmpty ? meta.albumArtist : item.folders.dropLast().last ?? "" }
        if meta.trackNumber == 0 {
            let n = src.lastPathComponent.prefix(while: { $0.isNumber })
            if n.count <= 3 { meta.trackNumber = UInt32(n) ?? 0 }
        }
        return (send, meta, needsConversion)
    }

    private func musicFolders() throws -> [String] {
        try directory(device.controlDir)
        if !fm.fileExists(atPath: device.musicDir.path) { try fm.createDirectory(at: device.musicDir, withIntermediateDirectories: false) }
        try directory(device.musicDir)
        let folders = try fm.contentsOfDirectory(atPath: device.musicDir.path).filter(Self.validFolder)
        if !folders.isEmpty { return folders }
        try fm.createDirectory(at: device.musicDir.appendingPathComponent("F00"), withIntermediateDirectories: false)
        return ["F00"]
    }

    func add(_ inputs: [URL], to library: Library, online: Bool = false, flac: FLACOptions = FLACOptions(), progress: ProgressText) async throws -> Report {
        progress(tr("Ищу музыку в папках…", "Looking for music in folders…"))
        var issues = [String]()
        let candidates = try scan(inputs, issues: &issues)
        guard !candidates.isEmpty else { return Report(text: tr("Нет подходящих аудиофайлов", "No supported audio files found"), details: issues) }
        let db = try editable(library)
        let original = db.tracks
        var usedPaths = Set(original.map { Self.canonical($0.ipodPath) })
        var used = Set(original.map(\.dbid))
        let existing = Dictionary(grouping: original) { Identity($0.title, $0.artist, $0.album, $0.lengthMS) }
        var batch = [Identity: Set<String>]()
        var roots = Set(library.songs.compactMap { library.path($0).first?.lowercased() })
        var aliases = [String: String]()
        var art = PendingCovers()
        let collectArtwork = deviceArtworkProfile != nil
        let supportsALAC = ![PlayerLook.Body.shuffle1, .shuffle2].contains(deviceBody)
        var last = original.map(\.id).max() ?? 51
        var files = [FileRecord]()
        var mapping = library.folders
        var duplicates = 0, conversions = [FLACOptions.Format: Int]()
        // Codec delay can change the rounded duration. Compare original hashes
        // independently of the encoded duration, but only for tracks still present.
        var imported = Set(original.compactMap { mapping["hash:" + $0.folderKey]?.first })
        let scratch = fm.temporaryDirectory.appendingPathComponent("Poddrop-" + UUID().uuidString)
        try fm.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: scratch) }
        var folder: URL?
        var targets = [String]()
        do {
            for (i, candidate) in candidates.enumerated() {
                try Task.checkCancellation()
                progress(tr("Переношу \(candidate.source.lastPathComponent) (\(i+1) из \(candidates.count))", "Transferring \(candidate.source.lastPathComponent) (\(i+1) of \(candidates.count))"))
                let isFLAC = candidate.source.pathExtension.lowercased() == "flac"
                let options = isFLAC ? flac : FLACOptions()
                let sourceHash = isFLAC && !imported.isEmpty ? try? fileDigest(candidate.source) : nil
                if let sourceHash, imported.contains(sourceHash) { duplicates += 1; continue }
                let temp = scratch.appendingPathComponent("\(i).\(options.format.ext)")
                defer { if fm.fileExists(atPath: temp.path) { try? fm.removeItem(at: temp) } }
                let source: URL, meta: AudioMetadata, converted: Bool
                do {
                    (source, meta, converted) = try await prepare(candidate, converted: temp, options: options,
                                                                 supportsALAC: supportsALAC)
                }
                catch is CancellationError { throw CancellationError() }
                catch { issues.append("\(candidate.source.lastPathComponent) – \(error.localizedDescription)"); continue }
                let key = Identity(meta.title, meta.artist, meta.album, meta.durationMS)
                try Task.checkCancellation()
                // Identical tags can belong to different mixes. Confirm matching content.
                let srcHash = try sourceHash ?? fileDigest(candidate.source)
                var duplicate = batch[key]?.contains(srcHash) == true
                var candidates = existing[key] ?? []
                // Grouping changes only the iPod's display credit. A second drop of
                // the same source must still check the normalized track for duplicates.
                if !meta.albumArtist.isEmpty, meta.artist != meta.albumArtist {
                    let guest = GuestCredits.guest(meta.artist, main: meta.albumArtist)
                    let title = GuestCredits.creditTitle(meta.title, guest: guest ?? meta.artist, explicit: guest != nil)
                    let grouped = Identity(title, meta.albumArtist, meta.album, meta.durationMS)
                    if grouped != key { candidates += existing[grouped] ?? [] }
                }
                for match in candidates {
                    if mapping["hash:" + match.folderKey]?.first == srcHash {
                        duplicate = true
                    } else if let file = try? songURL(match.ipodPath), (try? fileDigest(file)) == srcHash {
                        duplicate = true
                    }
                    if duplicate { break }
                }
                if duplicate { duplicates += 1; continue }
                batch[key, default: []].insert(srcHash)
                if folder == nil {
                    folder = try saveOriginal(db)
                    targets = try musicFolders()
                }
                guard last < UInt32.max, let target = targets.randomElement() else { throw PodError.invalid }
                last += 1
                try reserve(Int64(meta.fileSize) + Int64(db.sourceBytes.count) + Int64(files.count) * 2048, on: device.mountPoint)
                let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
                var url: URL, path: String
                repeat {
                    let name = String((0..<4).map { _ in alphabet.randomElement()! })
                    path = ":iPod_Control:Music:\(target):\(name).\(meta.fileExtension)"
                    url = try songURL(path)
                } while usedPaths.contains(Self.canonical(path)) || fm.fileExists(atPath: url.path)
                usedPaths.insert(Self.canonical(path))
                var dbid: UInt64
                repeat { dbid = UInt64.random(in: 1...UInt64.max) } while !used.insert(dbid).inserted
                try db.insertTrack(id: last, dbid: dbid, meta: meta, ipodPath: path)
                let hash = try copyVerified(source, to: url)
                files.append(FileRecord(path: path, hash: hash))
                let trackKey = String(dbid) + path
                if converted { mapping["hash:" + trackKey] = [srcHash] }
                if let title = candidate.folders.first {
                    // Distinguish two folders both called, for example, “Greatest Hits”.
                    var root = candidate.source
                    for _ in candidate.folders { root.deleteLastPathComponent() }
                    let sourceKey = "folder:" + Self.digest(Data(root.standardizedFileURL.path.utf8))
                    let alias: String
                    if let saved = aliases[sourceKey] ?? mapping[sourceKey]?.first {
                        alias = saved
                    } else {
                        let parent = root.deletingLastPathComponent().lastPathComponent
                        let base = roots.contains(title.lowercased()) ? "\(title) (\(parent))" : title
                        var unique = base
                        var number = 2
                        while roots.contains(unique.lowercased()) { unique = "\(base) \(number)"; number += 1 }
                        alias = unique
                        aliases[sourceKey] = alias
                        mapping[sourceKey] = [alias]
                    }
                    roots.insert(alias.lowercased())
                    mapping[trackKey] = [alias] + candidate.folders.dropFirst()
                }
                if collectArtwork { art.collect(meta, at: candidate.source, for: dbid) }
                if converted {
                    imported.insert(srcHash)
                    conversions[options.format, default: 0] += 1
                }
            }
            var warnings = issues
            var covered = 0
            if let folder {
                let found = try await art.resolve(online: online, progress: progress)
                warnings += found.missing
                covered = art.albums.count - found.missing.count
                let covers = try compatibleCovers(found.covers, tracks: db)
                if covers.count != found.covers.count {
                    covered = 0
                    warnings.append(tr("Формат обложек на iPod не поддерживается. Музыка добавлена без новых обложек.",
                                       "The iPod’s artwork format is unsupported. Imported music without new artwork."))
                }
                try Task.checkCancellation()
                progress(tr("Обновляю медиатеку iPod…", "Updating the iPod library…"))
                try JSONEncoder().encode(mapping).write(to: folderMap, options: .atomic)
                warnings += try commit(db, to: folder, added: files, covers: covers)
            }
            let added = russianForm(files.count, "Добавлен", "Добавлено")
            let count = songCount(files.count)
            var message = files.isEmpty ? tr("Ничего не добавлено", "Nothing added") : tr("\(added) \(count)", "Added \(count)")
            var notes = [String]()
            if covered > 0 {
                let noun = tr(russianForm(covered, "обложка", "обложки", "обложек"), covered == 1 ? "cover" : "covers")
                notes.append("\(covered) \(noun)")
            }
            for format in FLACOptions.Format.allCases {
                if let count = conversions[format] { notes.append("\(count) \(format.rawValue)") }
            }
            if !notes.isEmpty { message += " (" + notes.joined(separator: ", ") + ")" }
            if duplicates > 0 {
                let skipped = russianForm(duplicates, "Пропущен", "Пропущено")
                let noun = tr(russianForm(duplicates, "дубль", "дубля", "дублей"), duplicates == 1 ? "duplicate" : "duplicates")
                message += tr(". \(skipped) \(duplicates) \(noun)", ". Skipped \(duplicates) \(noun)")
            }
            return Report(text: message, details: warnings)
        } catch {
            // If replacement may already have succeeded, leave all files alone.
            let leftovers = clean(files, after: library.fingerprint)
            if !leftovers.isEmpty {
                throw PodError(error.localizedDescription + "\n" + leftovers.prefix(3).joined(separator: "\n"))
            }
            throw error
        }
    }
}
