import Foundation
import MinpodKit

/// The Classic stores pending plays, skips, ratings and bookmarks in MHIT order.
struct PlayCounts {
    let source: Data
    let header: Int, stride: Int, count: Int

    static var conflict: PodError { PodError(tr("На iPod изменилась история прослушивания. Обновите список. Старая история не будет записана поверх новой.", "Listening history has changed on the iPod. Refresh the list. Your new history won’t be overwritten.")) }
    init(_ data: Data, tracks: Int) throws {
        func word(_ offset: Int) -> Int {
            Int(data[offset]) | Int(data[offset+1]) << 8 | Int(data[offset+2]) << 16 | Int(data[offset+3]) << 24
        }
        guard data.count >= 16, data.starts(with: "mhdp".utf8) else { throw Self.conflict }
        source = data
        header = word(4)
        stride = word(8)
        count = word(12)
        guard header >= 16 && header <= 4096, [12,16,20,28].contains(stride),
              count == tracks, header + stride * count == data.count else { throw Self.conflict }
    }

    func mapped(from original: ITunesDB, to edited: ITunesDB) throws -> Data {
        guard original.trackChunks.count == count else { throw Self.conflict }
        let positions = Dictionary(uniqueKeysWithValues: original.trackChunks.enumerated().map { ($1.u32(at: 16), $0) })
        var result = Data(source.prefix(header))
        let updated = edited.trackChunks
        for i in 0..<4 { result[12+i] = UInt8(truncatingIfNeeded: updated.count >> (8*i)) }
        for item in updated {
            if let position = positions[item.u32(at: 16)] {
                let offset = header + stride * position
                result.append(source[offset..<(offset+stride)])
            } else {
                var row = Data(repeating: 0, count: stride)
                if stride >= 16 { for index in 12...15 { row[index] = 0xff } }
                if stride >= 20 { row[17] = item.u8(at: 0xb2) }
                result.append(row)
            }
        }
        return result
    }
}

extension PodStore {
    var countsFile: URL { device.iTunesDir.appendingPathComponent("Play Counts") }

    func readCounts() throws -> Data? {
        guard fm.fileExists(atPath: countsFile.path) else { return nil }
        guard try size(countsFile) < 64 * 1024 * 1024 else { throw PlayCounts.conflict }
        return try Data(contentsOf: countsFile)
    }

    func checkSidecars(_ db: ITunesDB) throws {
        if let counts = try readCounts() { _ = try PlayCounts(counts, tracks: db.trackChunks.count) }
        let files = try fm.contentsOfDirectory(atPath: device.iTunesDir.path)
        if files.contains(where: { $0.hasPrefix("OTGPlaylistInfo") || ["iTunesStats","PlayCounts.plist","iTunesCDB"].contains($0) }) {
            throw PodError(tr("На плеере есть дополнительные данные синхронизации, которые Poddrop пока не умеет обновлять. Доступен просмотр.", "This iPod contains additional sync data that Poddrop can’t update yet. The library is read-only."))
        }
    }
}
