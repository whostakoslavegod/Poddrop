import Foundation
import MinpodKit

/// Only fixed companion filenames can enter the transaction. Neither the iPod
/// database nor a backup receipt supplies arbitrary paths.
struct RelatedReceipt: Codable {
    let model: String
    let before: [String:String]
    let after: [String:String]
}

private let nanoFiles = ["Dynamic.itdb","Extras.itdb","Genius.itdb","Library.itdb","Locations.itdb","Locations.itdb.cbk"]
private let shuffleFiles = ["iTunesSD","iTunesStats","iTunesShuffle","iTunesPState"]

extension PodStore {
    private var relatedDir: URL {
        deviceBody.sqliteCatalog ? device.iTunesDir.appendingPathComponent("iTunes Library.itlp") : device.iTunesDir
    }

    private var relatedError: PodError {
        PodError(tr("Не удалось проверить дополнительные файлы iPod. Завершите синхронизацию и обновите список.",
                    "Couldn’t verify the iPod’s additional files. Finish syncing and refresh the library."))
    }

    private func onTheGoNames(_ names:[String]) throws -> [String] {
        let files = names.filter { $0.hasPrefix("OTGPlaylistInfo") }
        let prefix = "OTGPlaylistInfo_"
        guard files.count <= 128, files.allSatisfy({ name in
            if name == "OTGPlaylistInfo" { return true }
            let suffix = name.dropFirst(prefix.count).utf8
            return name.hasPrefix(prefix) && (1...6).contains(suffix.count) && suffix.allSatisfy { (48...57).contains($0) }
        }) else { throw relatedError }
        return files.sorted()
    }

    func requiresCompanions() throws -> Bool { try !relatedNames(relatedDir).isEmpty }

    private func relatedNames(_ dir: URL) throws -> [String] {
        try directory(dir)
        let names = try fm.contentsOfDirectory(atPath:dir.path)
        if deviceBody.sqliteCatalog {
            guard !names.contains(where:{ $0.hasSuffix("-journal") || $0.hasSuffix("-wal") || $0.hasSuffix("-shm") }),
                  nanoFiles.allSatisfy(names.contains) else { throw relatedError }
            return nanoFiles
        }
        if !deviceBody.shadowCatalog { return try onTheGoNames(names) }
        guard names.contains("iTunesSD") else { throw relatedError }
        return shuffleFiles.filter(names.contains)
    }

    private func readRelated(_ dir:URL) throws -> [String:Data] {
        var result = [String:Data]()
        var total:Int64 = 0
        for name in try relatedNames(dir) {
            let url = dir.appendingPathComponent(name)
            let length = try size(url)
            guard length >= 0, length <= 128*1024*1024, total <= 256*1024*1024 - length else { throw relatedError }
            total += length
            let data = try Data(contentsOf:url)
            guard data.count == length else { throw PodError.changed }
            result[name] = data
        }
        return result
    }

    private func validateBook(_ files:[String:Data], db:ITunesDB) throws -> DeviceChecksum {
        guard let locations = files["Locations.itdb"], let book = files["Locations.itdb.cbk"] else { throw relatedError }
        let payload = try DeviceChecksum.bookPayload(locations)
        let ab = deviceBody != .nano5, length = ab ? 57 : 46
        guard book.count == payload.count + length, book.dropFirst(length).elementsEqual(payload) else { throw relatedError }
        let writer = try DeviceChecksum.verifiedSignature(Array(book.prefix(length)),digest:Array(payload.prefix(20)),
                                                          ab:ab,guid:try deviceGUID())
        let owner = try checksum(db)
        // The CDB and locations book can have different public random bytes,
        // but the device-specific IV must agree when both use Hash72.
        if case let .hash72(iv,_) = writer, case let .hash72(other,_) = owner, iv != other {
            throw DeviceChecksum.mismatch
        }
        return writer
    }

    private func validateRelated(_ files:[String:Data], directory:URL, db:ITunesDB) throws {
        if deviceBody.sqliteCatalog {
            _ = try validateBook(files,db:db)
            try NanoSQLite.validate(directory:directory,db:db)
        } else if deviceBody.shadowCatalog {
            guard let sd = files["iTunesSD"] else { throw relatedError }
            try ShuffleCatalog.validate(sd,db:db,body:deviceBody)
            _ = try ShuffleStats.playback(order:files["iTunesShuffle"],state:files["iTunesPState"],
                                          original:db,edited:db,body:deviceBody)
            if let stats = files["iTunesStats"], !stats.isEmpty {
                try ShuffleStats.validate(stats,db:db,body:deviceBody)
            }
        } else {
            for value in files.values { _ = try OnTheGo.update(value,original:db,edited:db) }
        }
    }

    func checkRelated(files:[String],db:ITunesDB) throws {
        let otg = try onTheGoNames(files)
        if !otg.isEmpty && (deviceBody.sqliteCatalog || deviceBody.shadowCatalog) {
            throw PodError(tr("Сначала синхронизируйте плейлист On-The-Go.", "Sync the On-The-Go playlist first."))
        }
        guard !files.contains("iTunesStats") || deviceBody.shadowCatalog,
              !files.contains("iTunesSD") || deviceBody.shadowCatalog,
              !files.contains("iTunes Library.itlp") || deviceBody.sqliteCatalog,
              files.contains("iTunesCDB") == deviceBody.sqliteCatalog else { throw relatedError }
        if files.contains("PlayCounts.plist") {
            // Records are keyed by persistent ID, never by row position.
            // Keep the entire file, including old listens, byte-for-byte.
            guard !files.contains("Play Counts"), !files.contains("iTunesStats") else { throw PlayCounts.conflict }
            try validatePlayPlist(db)
        }
        guard deviceBody.shadowCatalog || deviceBody.sqliteCatalog || !otg.isEmpty else { return }
        if deviceBody.sqliteCatalog {
            guard isCDB, db.sourceBytes.count > 0xa8, db.sourceBytes[0xa8] == 1,
                  try !files.contains("iTunesDB") || size(device.iTunesDBURL) == 0 else { throw relatedError }
        }
        let related = try readRelated(relatedDir)
        try validateRelated(related,directory:relatedDir,db:db)
    }

    func prepareRelated(original:ITunesDB, edited:ITunesDB, folder:URL) throws -> (RelatedReceipt?,CompanionWrite?) {
        guard try requiresCompanions() else { return (nil,nil) }
        let inputs = try readRelated(relatedDir)
        let saved = folder.appendingPathComponent("DeviceFiles")
        let scratch = folder.appendingPathComponent("Staged")
        let size = inputs.values.reduce(Int64(0)) { $0 + Int64($1.count) }
        try reserve(size*2,on:folder)
        try fm.createDirectory(at:saved,withIntermediateDirectories:false)
        for (name,data) in inputs { try data.write(to:saved.appendingPathComponent(name),options:.withoutOverwriting) }
        guard try readRelated(saved) == inputs else { throw PodError.file }
        try validateRelated(inputs,directory:saved,db:original)
        try fm.copyItem(at:saved,to:scratch)
        defer { try? fm.removeItem(at:scratch) }
        func replace(_ name:String,_ data:Data) throws {
            guard inputs[name] != nil else { throw relatedError }
            try data.write(to:scratch.appendingPathComponent(name),options:.atomic)
        }
        if deviceBody.sqliteCatalog {
            let writer = try validateBook(inputs,db:original)
            try NanoSQLite.update(directory:scratch,original:original,edited:edited)
            let locations = try Data(contentsOf:scratch.appendingPathComponent("Locations.itdb"))
            try replace("Locations.itdb.cbk",writer.book(locations))
        } else if deviceBody.shadowCatalog {
            guard let sd = inputs["iTunesSD"] else { throw relatedError }
            try replace("iTunesSD",ShuffleCatalog.update(sd,original:original,edited:edited,body:deviceBody))
            if let stats = inputs["iTunesStats"], !stats.isEmpty {
                try replace("iTunesStats",ShuffleStats.update(stats,original:original,edited:edited,body:deviceBody))
            }
            let playback = try ShuffleStats.playback(order:inputs["iTunesShuffle"],state:inputs["iTunesPState"],
                                                     original:original,edited:edited,body:deviceBody)
            if let order = playback.order { try replace("iTunesShuffle",order) }
            if let state = playback.state { try replace("iTunesPState",state) }
        } else {
            for (name,data) in inputs { try replace(name,OnTheGo.update(data,original:original,edited:edited)) }
        }
        let outputs = try readRelated(scratch)
        try validateRelated(outputs,directory:scratch,db:edited)
        let receipt = RelatedReceipt(model:deviceBody.rawValue,before:inputs.mapValues(Self.digest),after:outputs.mapValues(Self.digest))
        return (receipt,try companionWrite(from:inputs,to:outputs))
    }

    func undoRelated(_ receipt:RelatedReceipt?,folder:URL,prior:ITunesDB) throws -> CompanionWrite? {
        guard try requiresCompanions() else {
            guard receipt == nil else { throw PodError.changed }
            return nil
        }
        guard let receipt, receipt.model == deviceBody.rawValue else { throw PodError.changed }
        let current = try readRelated(relatedDir)
        let saved = folder.appendingPathComponent("DeviceFiles")
        let previous = try readRelated(saved)
        guard previous.mapValues(Self.digest) == receipt.before, current.mapValues(Self.digest) == receipt.after else {
            throw PodError.changed
        }
        try validateRelated(previous,directory:saved,db:prior)
        return try companionWrite(from:current,to:previous)
    }

    private func companionWrite(from old:[String:Data],to new:[String:Data]) throws -> CompanionWrite {
        guard old.keys == new.keys else { throw relatedError }
        let names = try relatedNames(relatedDir).filter { old[$0] != new[$0] }
        let space = names.reduce(Int64(0)) { $0 + Int64(new[$1]?.count ?? 0) }
        var installed = [String]()
        return CompanionWrite(space:space,install:{
            guard try readRelated(relatedDir) == old else { throw PodError.changed }
            for name in names {
                let url = relatedDir.appendingPathComponent(name)
                try directory(relatedDir)
                guard let data = new[name], let expected = old[name], try size(url) == expected.count,
                      try Data(contentsOf:url) == expected else { throw PodError.changed }
                try data.write(to:url,options:.atomic)
                installed.append(name)
            }
            guard try readRelated(relatedDir) == new else { throw PodError.changed }
        },restore:{
            var failed = false
            for name in installed.reversed() {
                do {
                    try directory(relatedDir)
                    let url = relatedDir.appendingPathComponent(name)
                    guard let prior = old[name], let written = new[name], try size(url) == written.count,
                          try Data(contentsOf:url) == written else { throw PodError.changed }
                    try prior.write(to:url,options:.atomic)
                    guard try Data(contentsOf:url) == prior else { throw PodError.file }
                } catch { failed = true }
            }
            if failed {
                throw PodError(tr("Не удалось восстановить все файлы. Оставьте iPod подключённым и откройте резервные копии.",
                                  "Some files couldn’t be restored. Keep the iPod connected and check the backups."))
            }
        })
    }
}
