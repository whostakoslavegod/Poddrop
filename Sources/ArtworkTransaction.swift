import Foundation
import MinpodKit

/// The only pixel changes allowed are new files or verified appends. Keep the
/// original index for undo, without duplicating hundreds of MB of thumbnails.
struct ArtworkReceipt: Codable {
    struct Tail: Codable {
        let file: String
        let previousSize: Int64?
        let length: Int
        let hash: String
        var start: Int64 { previousSize ?? 0 }
    }
    let before: String?
    let after: String
    let tails: [Tail]
}

struct ArtworkWrite {
    let plan: ClassicArtworkPlan
    let receipt: ArtworkReceipt
    let previous: Data?
    var space: Int64 { receipt.tails.reduce(Int64(plan.database.count)) { $0 + Int64($1.length) } }
}

extension PodStore {
    var artDirectory: URL { device.controlDir.appendingPathComponent("Artwork") }
    var artIndex: URL { artDirectory.appendingPathComponent("ArtworkDB") }
    var artChanged: PodError { PodError(tr("Файлы обложек изменились. Обновите медиатеку и повторите проверку.", "Artwork files have changed. Refresh the library and run the check again.")) }

    func validThumbnailName(_ name: String) -> Bool {
        name.range(of: #"^F(1055|1060|1061)_[1-9][0-9]{0,4}\.ithmb\z"#, options: .regularExpression) != nil
    }

    func readArtworkIndex() throws -> Data? {
        try directory(device.mountPoint)
        try directory(device.controlDir)
        guard fm.fileExists(atPath: artDirectory.path) else { return nil }
        try directory(artDirectory)
        guard fm.fileExists(atPath: artIndex.path) else { return nil }
        guard try size(artIndex) <= 128 * 1024 * 1024 else { throw PodError(tr("Некорректный размер базы обложек.", "The artwork database has an invalid size.")) }
        return try Data(contentsOf: artIndex)
    }

    func thumbnailFile(_ name: String) throws -> URL {
        guard validThumbnailName(name) else { throw PodError.file }
        try directory(device.controlDir)
        try directory(artDirectory)
        let url = artDirectory.appendingPathComponent(name)
        if fm.fileExists(atPath: url.path) { try size(url) }
        return url
    }

    func stageArtwork(_ covers: [UInt64:Data], db: ITunesDB, backup: URL) throws -> ArtworkWrite? {
        guard !covers.isEmpty else { return nil }
        let old = try readArtworkIndex()
        if let old {
            let copy = backup.appendingPathComponent("ArtworkDB")
            try old.write(to: copy, options: .atomic)
            guard try Data(contentsOf: copy) == old else { throw PodError.file }
        }
        var sizes = [String:Int64]()
        if fm.fileExists(atPath: artDirectory.path) {
            for name in try fm.contentsOfDirectory(atPath: artDirectory.path) where validThumbnailName(name) {
                sizes[name] = try size(thumbnailFile(name))
            }
        }
        let plan = try ClassicArtwork.plan(database: old, fileSizes: sizes, covers: covers, tracks: db)
        guard Set(plan.links.keys) == Set(covers.keys) else { throw PodError(tr("Не все обложки удалось привязать к трекам.", "Some artwork couldn’t be linked to its tracks.")) }
        let tails = try plan.appends.keys.sorted().map { name -> ArtworkReceipt.Tail in
            guard validThumbnailName(name), let data = plan.appends[name], !data.isEmpty else { throw PodError.file }
            return ArtworkReceipt.Tail(file: name, previousSize: sizes[name], length: data.count, hash: Self.digest(data))
        }
        let receipt = ArtworkReceipt(before: old.map(Self.digest), after: Self.digest(plan.database), tails: tails)
        return ArtworkWrite(plan: plan, receipt: receipt, previous: old)
    }

    private func checkTail(_ tail: ArtworkReceipt.Tail) throws {
        let url = try thumbnailFile(tail.file)
        guard tail.start >= 0, (1...268_435_456).contains(tail.length),
              try size(url) - tail.start == Int64(tail.length) else { throw artChanged }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        try file.seek(toOffset: UInt64(tail.start))
        guard let data = try file.read(upToCount: tail.length), Self.digest(data) == tail.hash else { throw artChanged }
    }

    private func undoTail(_ tail: ArtworkReceipt.Tail) throws {
        try checkTail(tail)
        let url = try thumbnailFile(tail.file)
        if tail.previousSize == nil {
            try fm.removeItem(at: url)
        } else {
            let file = try FileHandle(forWritingTo: url)
            defer { try? file.close() }
            guard try file.seekToEnd() == UInt64(tail.start) + UInt64(tail.length) else { throw artChanged }
            try file.truncate(atOffset: UInt64(tail.start))
            try file.synchronize()
        }
    }

    func installArtwork(_ change: ArtworkWrite) throws {
        guard try readArtworkIndex() == change.previous else { throw artChanged }
        if !fm.fileExists(atPath: artDirectory.path) { try fm.createDirectory(at: artDirectory, withIntermediateDirectories: false) }
        var completed = [ArtworkReceipt.Tail]()
        do {
            for tail in change.receipt.tails {
                let url = try thumbnailFile(tail.file)
                guard let bytes = change.plan.appends[tail.file] else { throw PodError.file }
                if tail.previousSize == nil { try Data().write(to: url, options: .withoutOverwriting) }
                let handle = try FileHandle(forWritingTo: url)
                defer { try? handle.close() }
                guard try handle.seekToEnd() == UInt64(tail.start) else { throw artChanged }
                do {
                    try handle.write(contentsOf: bytes)
                    try handle.synchronize()
                } catch {
                    // Only roll back a short write while the handle still owns exactly that tail.
                    if let cursor = try? handle.offset(), (try? size(url)) == Int64(cursor), cursor >= UInt64(tail.start) {
                        try? handle.truncate(atOffset: UInt64(tail.start))
                    }
                    throw error
                }
                completed.append(tail)
                try checkTail(tail)
            }
            guard try readArtworkIndex() == change.previous else { throw artChanged }
            try change.plan.database.write(to: artIndex, options: .atomic)
        } catch {
            if (try? readArtworkIndex()) == change.previous {
                for tail in completed.reversed() { try? undoTail(tail) }
            }
            throw error
        }
    }

    func verifyArtwork(_ receipt: ArtworkReceipt, prior: Data?) throws {
        guard prior.map(Self.digest) == receipt.before,
              try readArtworkIndex().map(Self.digest) == receipt.after else { throw artChanged }
        for tail in receipt.tails { try checkTail(tail) }
    }

    func restoreArtwork(_ receipt: ArtworkReceipt, prior: Data?) throws {
        try verifyArtwork(receipt, prior: prior)
        if let prior {
            try prior.write(to: artIndex, options: .atomic)
            guard try readArtworkIndex() == prior else { throw artChanged }
        } else { try fm.removeItem(at: artIndex) }
        for tail in receipt.tails { try undoTail(tail) }
    }
}
