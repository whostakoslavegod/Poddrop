import Foundation
#if !PODDROP_LEGACY
import CryptoKit
#endif
import MinpodKit

/// An artwork-only change must not rewrite iTunesDB or consume the previous music undo.
/// The lookup key includes both fingerprints, so a staged receipt is inert until publication.
private struct LayoutReceipt: Codable {
    let music, before, after: String
    let original, packed: [LayoutFile]
}

extension PodStore {
    private func layoutPointers(_ fingerprint: String) -> URL {
        backups.appendingPathComponent("Layouts").appendingPathComponent(fingerprint)
    }

    func layoutUndo(_ fingerprint: String) -> URL? {
        guard deviceBody.supportsLayout else { return nil }
        let pointers = layoutPointers(fingerprint)
        guard fm.fileExists(atPath: pointers.path), let index = try? readArtworkIndex(),
              let name = try? String(contentsOf: pointers.appendingPathComponent(Self.digest(index)), encoding: .utf8),
              let id = UUID(uuidString: name) else { return nil }
        let folder = backups.appendingPathComponent(id.uuidString)
        return fm.fileExists(atPath: folder.appendingPathComponent("layout.json").path) ? folder : nil
    }

    private func checkLayout(_ music: String, _ index: Data) throws {
        guard try readArtworkIndex() == index, try Self.digest(currentBytes()) == music else { throw artChanged }
    }

    private func verifyLayoutFile(_ item: LayoutFile, at url: URL) throws {
        guard validThumbnailName(item.name), item.size > 0, try size(url) == item.size,
              try fileDigest(url) == item.hash else { throw artChanged }
    }

    /// Build a new, unreferenced generation in sequential writes, reading the scattered
    /// slots only from the verified Mac backup. A partial write never replaces a live file.
    private func writePacked(_ output: LayoutOutput, from folder: URL) throws -> LayoutFile {
        let target = try thumbnailFile(output.name)
        let temp = artDirectory.appendingPathComponent(".Poddrop-" + UUID().uuidString)
        try Data().write(to: temp, options: .withoutOverwriting)
        defer { try? fm.removeItem(at: temp) }
        let dest = try FileHandle(forWritingTo: temp)
        var inputs = [String:FileHandle]()
        defer { try? dest.pdClose(); for f in inputs.values { try? f.pdClose() } }
        var hash = SHA256()
        var buffer = Data()
        for (t, expected) in output.slots {
            try checkPodCancellation()
            if inputs[t.file] == nil {
                inputs[t.file] = try FileHandle(forReadingFrom: folder.appendingPathComponent(t.file))
            }
            guard let input = inputs[t.file] else { throw PodError.file }
            try input.pdSeek(toOffset: UInt64(t.offset))
            guard let raw = try input.pdRead(upToCount: t.size), raw.count == t.size,
                  Data(SHA256.hash(data: raw)) == expected else { throw artChanged }
            hash.update(data: raw)
            buffer.append(raw)
            if buffer.count >= 4_194_304 {
                try dest.pdWrite(contentsOf: buffer)
                buffer.removeAll(keepingCapacity: true)
            }
        }
        try dest.pdWrite(contentsOf: buffer)
        try dest.pdSynchronize()
        let entry = LayoutFile(name: output.name, size: output.size,
                               hash: hash.finalize().map { String(format: "%02x", $0) }.joined())
        try verifyLayoutFile(entry, at: temp)
        try fm.moveItem(at: temp, to: target)
        return entry
    }

    /// Switch all three formats by replacing one index. Keep the old generation intact
    /// through readback. Only remove known, verified files absent in the current index.
    private func publishLayout(_ new: Data, replacing old: Data, music: String,
                               retiring: [LayoutFile], progress: ProgressText) throws -> [String] {
        let inUse = Set(try ClassicArtwork.records(in: new).flatMap { $0.thumbnails.map(\.file) })
        guard retiring.allSatisfy({ !inUse.contains($0.name) }) else { throw artChanged }
        try checkLayout(music, old)
        try checkPodCancellation()
        progress(CoverLayout.writing)
        try new.write(to: artIndex, options: .atomic)
        let file = try FileHandle(forWritingTo: artIndex)
        defer { try? file.pdClose() }
        try file.pdSynchronize()
        try checkLayout(music, new)
        return discardLayout(retiring, with: new)
    }

    private func discardLayout(_ files: [LayoutFile], with index: Data) -> [String] {
        var warnings = [String]()
        for item in files {
            do {
                let url = try thumbnailFile(item.name)
                try verifyLayoutFile(item, at: url)
                guard try readArtworkIndex() == index else { throw artChanged }
                try fm.removeItem(at: url)
            } catch {
                warnings.append(tr("Не удалось безопасно удалить прежний файл \(item.name). Он оставлен на диске.", "Couldn’t safely remove the old file \(item.name). It remains on the drive."))
            }
        }
        return warnings
    }

    private func withLayoutLock(_ work: () throws -> Report) throws -> Report {
        let lock = try FileHandle(forReadingFrom: dbFile)
        defer { try? lock.pdClose() }
        guard flock(lock.fileDescriptor, LOCK_EX | LOCK_NB) == 0 else {
            throw PodError(tr("Медиатека занята. Завершите синхронизацию и повторите попытку.", "The library is busy. Wait for syncing to finish and try again."))
        }
        return try work()
    }

    func optimizeLayout(_ plan: CoverLayout, in library: Library, progress: ProgressText) throws -> Report {
        guard deviceBody.supportsLayout else { throw PodError.invalid }
        guard plan.fingerprint == library.fingerprint, device == library.device else { throw PodError.changed }
        guard plan.canOptimize else { return Report(text: tr("Обложки уже по порядку", "The artwork is already in order")) }
        _ = try editable(library)
        return try withLayoutLock {
            try checkLayout(plan.fingerprint, plan.original)
            try reserve(plan.requiredBytes, on: device.mountPoint)
            let folder = backups.appendingPathComponent(UUID().uuidString)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            var staged = [LayoutFile]()
            do {
                try reserve(plan.backupBytes, on: folder)
                let indexBackup = folder.appendingPathComponent("ArtworkDB")
                try plan.original.write(to: indexBackup, options: .withoutOverwriting)
                guard try Data(contentsOf: indexBackup) == plan.original else { throw PodError.file }
                for file in plan.sources {
                    try checkPodCancellation()
                    progress(tr("Копирую \(file.name) на Mac", "Backing up \(file.name) to this Mac"))
                    let copy = folder.appendingPathComponent(file.name)
                    try fm.copyItem(at: thumbnailFile(file.name), to: copy)
                    try verifyLayoutFile(file, at: copy)
                }
                for output in plan.outputs {
                    try checkPodCancellation()
                    progress(tr("Сортирую обложки в \(output.name)", "Ordering thumbnails in \(output.name)"))
                    staged.append(try writePacked(output, from: folder))
                }
                let receipt = LayoutReceipt(music: plan.fingerprint, before: Self.digest(plan.original),
                                            after: Self.digest(plan.updated), original: plan.sources, packed: staged)
                let saved = folder.appendingPathComponent("layout.json")
                let encoded = try JSONEncoder().encode(receipt)
                try encoded.write(to: saved, options: .atomic)
                guard try Data(contentsOf: saved) == encoded else { throw PodError.file }
                let pointers = layoutPointers(plan.fingerprint)
                try fm.createDirectory(at: pointers, withIntermediateDirectories: true)
                let pointer = pointers.appendingPathComponent(receipt.after)
                try Data(folder.lastPathComponent.utf8).write(to: pointer, options: .atomic)
                guard try String(contentsOf: pointer, encoding: .utf8) == folder.lastPathComponent else { throw PodError.file }
                for file in plan.sources + staged {
                    try checkPodCancellation()
                    progress(tr("Сверяю файлы (\(file.name))", "Verifying \(file.name)"))
                    try verifyLayoutFile(file, at: thumbnailFile(file.name))
                }
                let notes = try publishLayout(plan.updated, replacing: plan.original, music: plan.fingerprint,
                                              retiring: plan.sources, progress: progress)
                return Report(text: tr("Для Cover Flow записано подряд \(plan.after) из \(plan.pairs) пар обложек", "Cover Flow now stores \(plan.after) of \(plan.pairs) pairs together"), details: notes)
            } catch {
                // In an uncertain state (e.g. USB disconnected), keep both generations and backup.
                if (try? readArtworkIndex()) == plan.original {
                    _ = discardLayout(staged, with: plan.original)
                    try? fm.removeItem(at: folder)
                }
                throw error
            }
        }
    }

    func undoLayout(_ library: Library, folder: URL, progress: ProgressText) throws -> Report {
        try withLayoutLock {
            guard layoutUndo(library.fingerprint) == folder, let current = try readArtworkIndex() else { throw artChanged }
            try directory(folder)
            let receipt = try JSONDecoder().decode(LayoutReceipt.self,
                                                  from: Data(contentsOf: folder.appendingPathComponent("layout.json")))
            let prior = try Data(contentsOf: folder.appendingPathComponent("ArtworkDB"))
            guard receipt.music == library.fingerprint, receipt.before == Self.digest(prior),
                  receipt.after == Self.digest(current) else { throw artChanged }
            // Never trust a receipt to authorize deleting arbitrary names, even within Artwork.
            func names(_ bytes: Data) throws -> Set<String> {
                Set(try ClassicArtwork.records(in: bytes).flatMap { $0.thumbnails.map(\.file) }.filter(validThumbnailName))
            }
            let oldNames = try names(prior), newNames = try names(current)
            guard oldNames == Set(receipt.original.map(\.name)), newNames == Set(receipt.packed.map(\.name)),
                  oldNames.isDisjoint(with: newNames) else { throw artChanged }
            var missing = [LayoutFile]()
            for file in receipt.original {
                try verifyLayoutFile(file, at: folder.appendingPathComponent(file.name))
                let target = try thumbnailFile(file.name)
                if fm.fileExists(atPath: target.path) { try verifyLayoutFile(file, at: target) }
                else { missing.append(file) }
            }
            for file in receipt.packed {
                progress(tr("Проверяю \(file.name)", "Checking \(file.name)"))
                try verifyLayoutFile(file, at: thumbnailFile(file.name))
            }
            try reserve(missing.reduce(Int64(prior.count)) { $0 + $1.size }, on: device.mountPoint)
            var restored = [LayoutFile]()
            do {
                for file in missing {
                    progress(tr("Восстанавливаю \(file.name)", "Restoring \(file.name)"))
                    let target = try thumbnailFile(file.name)
                    // A short write during undo must not block the next retry with a
                    // partially restored file in the original slot.
                    let temp = artDirectory.appendingPathComponent(".Poddrop-" + UUID().uuidString)
                    defer { try? fm.removeItem(at: temp) }
                    try fm.copyItem(at: folder.appendingPathComponent(file.name), to: temp)
                    let handle = try FileHandle(forWritingTo: temp)
                    defer { try? handle.pdClose() }
                    try handle.pdSynchronize()
                    try verifyLayoutFile(file, at: temp)
                    try fm.moveItem(at: temp, to: target)
                    restored.append(file)
                }
                let notes = try publishLayout(prior, replacing: current, music: library.fingerprint,
                                              retiring: receipt.packed, progress: progress)
                return Report(text: tr("Прежний порядок обложек восстановлен", "Previous artwork order restored"), details: notes)
            } catch {
                if (try? readArtworkIndex()) == current { _ = discardLayout(restored, with: current) }
                throw error
            }
        }
    }
}
