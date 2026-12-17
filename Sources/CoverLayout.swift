import Foundation
#if !PODDROP_LEGACY
import CryptoKit
#endif
import MinpodKit

/// No image decoding. The plan holds locations and hashes, never the whole set of rasters.
struct CoverLayout: Sendable, Identifiable {
    let id = UUID()
    let fingerprint: String
    let original: Data
    let updated: Data
    let sources: [LayoutFile]
    let outputs: [LayoutOutput]
    let count, before, after: Int
    let canOptimize: Bool

    var pairs: Int { max(0, count - 1) }
    var backupBytes: Int64 { sources.reduce(Int64(original.count)) { $0 + $1.size } }
    var requiredBytes: Int64 { outputs.reduce(Int64(updated.count)) { $0 + $1.size } }
    var reclaimed: Int64 { max(0, backupBytes - requiredBytes) }

    static var writing: String { tr("Переключаю индекс обложек…", "Switching to the new artwork index…") }
    static var damaged: PodError { PodError(tr("Не все миниатюры можно безопасно перенести. Сначала проверьте обложки и исправьте повреждения.", "Some thumbnails can’t be moved safely. Check the artwork and repair any damage first.")) }
}

struct LayoutFile: Sendable, Codable {
    let name: String
    let size: Int64
    let hash: String
}

struct LayoutOutput: Sendable {
    let name: String
    var slots: [(thumbnail: ClassicThumbnail, digest: Data)] = []
    var size: Int64 = 0
}

private struct Location: Hashable {
    let file: String
    let offset: Int64
    init(_ t: ClassicThumbnail) { file = t.file; offset = t.offset }
}

extension PodStore {
    /// Hash each occupied slot in ascending order, including all padding. The full-file
    /// hash also covers any gaps, so a stale preview can never authorize a different file.
    private func scanSlots(_ name: String, size stride: Int, fingerprints: inout [Location: Data],
                           slots: [ClassicThumbnail], progress: ProgressText) throws -> LayoutFile {
        let url = try thumbnailFile(name)
        let bytes = try size(url)
        guard bytes > 0, bytes % Int64(stride) == 0,
              slots.allSatisfy({ $0.offset >= 0 && $0.offset <= bytes - Int64(stride) &&
                                  $0.size == stride && $0.offset % Int64(stride) == 0 })
        else { throw CoverLayout.damaged }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.pdClose() }
        var whole = SHA256()
        var offset: Int64 = 0
        let occupied = Dictionary(grouping: slots, by: \.offset)
        let batch = (4_194_304 / stride) * stride
        while offset < bytes {
            try checkPodCancellation()
            let percent = Int(Double(offset) / Double(bytes) * 100)
            progress(tr("Проверяю \(name) (\(percent) %)", "Checking \(name) (\(percent)%)"))
            let length = min(batch, Int(bytes - offset))
            guard let block = try file.pdRead(upToCount: length), block.count == length else { throw artChanged }
            whole.update(data: block)
            for i in Swift.stride(from: 0, to: length, by: stride) {
                if let entry = occupied[offset + Int64(i)]?.first {
                    fingerprints[Location(entry)] = Data(SHA256.hash(data: block[i..<(i + stride)]))
                }
            }
            offset += Int64(length)
        }
        let hash = whole.finalize().map { String(format: "%02x", $0) }.joined()
        return LayoutFile(name: name, size: bytes, hash: hash)
    }

    func previewLayout(_ library: Library, progress: ProgressText) throws -> CoverLayout {
        guard deviceBody.supportsLayout else { throw PodError.invalid }
        progress(tr("Сверяю порядок исполнителей на iPod…", "Checking the artist order on the iPod…"))
        let db = try editable(library)
        let order = try CoverOrder.images(in: db)
        let original = try readArtworkIndex() ?? Data()
        let records = original.isEmpty ? [] : try ClassicArtwork.records(in: original)
        let byID = Dictionary(grouping: records, by: \.imageID)
        guard byID.values.allSatisfy({ $0.count == 1 }) else { throw CoverLayout.damaged }
        let active = order.compactMap { byID[$0]?.first }
        let ids = Set(order)
        // Retain every other record, including indirect DBID references for recovery.
        let sorted = active + records.filter { !ids.contains($0.imageID) }
        let main = active.compactMap { $0.thumbnails.first(where: { $0.formatID == 1055 }) }
        guard main.count > 1 else {
            return CoverLayout(fingerprint: library.fingerprint, original: original, updated: original,
                               sources: [], outputs: [], count: main.count, before: 0, after: 0, canOptimize: false)
        }
        var unavailable = Set(try fm.contentsOfDirectory(atPath: artDirectory.path).map { $0.lowercased() })
        var sources = [LayoutFile](), outputs = [LayoutOutput]()
        var moves = [ClassicThumbnail:ClassicThumbnail]()
        var outOfOrder = false
        for (format, stride) in [(UInt32(1055),32768), (1060,204800), (1061,6160)] {
            let slots = sorted.flatMap { $0.thumbnails.filter { $0.formatID == format } }
            let groups = Dictionary(grouping: slots, by: \.file)
            var hashes = [Location: Data]()
            for name in groups.keys.sorted() {
                guard validThumbnailName(name), name.hasPrefix("F\(format)_"), let entries = groups[name] else { throw CoverLayout.damaged }
                sources.append(try scanSlots(name, size: stride, fingerprints: &hashes, slots: entries, progress: progress))
            }
            var packed = [Data: ClassicThumbnail]()
            var suffix = 0
            var previous: ClassicThumbnail?
            for slot in slots {
                try checkPodCancellation()
                guard let hash = hashes[Location(slot)] else { throw CoverLayout.damaged }
                if let match = packed[hash] {
                    moves[slot] = slot.moved(to: match.file, offset: match.offset)
                    continue
                }
                if suffix == 0 || (outputs.last?.size ?? 0) + Int64(stride) > 256_000_000 {
                    var name: String
                    repeat {
                        suffix += 1
                        guard suffix <= 99999 else { throw CoverLayout.damaged }
                        name = "F\(format)_\(suffix).ithmb"
                    } while !unavailable.insert(name.lowercased()).inserted
                    outputs.append(LayoutOutput(name: name))
                    previous = nil
                }
                let index = outputs.count - 1
                let new = slot.moved(to: outputs[index].name, offset: outputs[index].size)
                if slot.offset != new.offset || (previous != nil && previous?.file != slot.file) { outOfOrder = true }
                previous = slot
                moves[slot] = new
                packed[hash] = new
                outputs[index].slots.append((slot, hash))
                outputs[index].size += Int64(stride)
            }
        }
        func adjacent(_ entries: [ClassicThumbnail]) -> Int {
            zip(entries, entries.dropFirst()).filter { a,b in
                a.file == b.file && abs(b.offset - a.offset) == Int64(a.size)
            }.count
        }
        let before = adjacent(main)
        let projected = main.compactMap { moves[$0] }
        let after = adjacent(projected)
        let compact = sources.reduce(Int64(0)) { $0 + $1.size } > outputs.reduce(Int64(0)) { $0 + $1.size }
        guard projected.count == main.count, try readArtworkIndex() == original,
              try Self.digest(currentBytes()) == library.fingerprint else { throw artChanged }
        let updated = try ClassicArtwork.relocating(original, to: moves)
        guard updated.count <= 128 * 1024 * 1024 else { throw CoverLayout.damaged }
        return CoverLayout(fingerprint: library.fingerprint, original: original, updated: updated,
                           sources: sources, outputs: outputs, count: main.count, before: before, after: after,
                           canOptimize: (outOfOrder || compact) && after >= before)
    }
}
