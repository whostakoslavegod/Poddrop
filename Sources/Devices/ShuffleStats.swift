import Foundation
import MinpodKit

/// iTunesStats follows the physical order of the iTunesSD tracks. The shadow
/// catalog verifier checks that this order matches the MHIT sequence. Preserve
/// all original record bytes, including skips, bookmarks and unknown fields.
enum ShuffleStats {
    private static var invalid: PodError {
        PodError(tr("Не удалось сопоставить историю iPod shuffle с медиатекой. Завершите синхронизацию и обновите список.",
                    "The iPod shuffle history doesn’t match the library. Finish syncing and reload."))
    }

    private static var badOrder: PodError {
        PodError(tr("Не удалось проверить порядок воспроизведения iPod shuffle. Запись остановлена.",
                    "Couldn’t verify the iPod shuffle playback order. No changes were saved."))
    }

    private static func width(_ body: PlayerLook.Body) throws -> Int {
        switch body {
        case .shuffle1, .shuffle2: return 3
        case .shuffle3, .shuffle4: return 4
        default: throw invalid
        }
    }

    // Both generations store little-endian fields here, even though the
    // original iTunesSD uses big-endian integers. Callers bound each access.
    private static func number(_ data: Data, _ pos: Int, _ size: Int) -> Int {
        var value = 0
        for i in 0..<size { value |= Int(data[pos+i]) << (8*i) }
        return value
    }

    private static func put(_ value: Int, _ data: inout Data, _ offset: Int, _ size: Int) {
        for i in 0..<size { data[data.startIndex+offset+i] = UInt8(truncatingIfNeeded:value >> (8*i)) }
    }

    private static func ids(_ db: ITunesDB) throws -> [UInt64] {
        // A new song can reuse a deleted local track number. Use the same
        // persistent ID as the shadow catalog when carrying history forward.
        var local = Set<UInt32>(), persistent = Set<UInt64>()
        return try db.trackChunks.map { track in
            let id = track.u32(at:16), dbid = track.u64(at:0x70)
            guard id != 0, dbid != 0, local.insert(id).inserted,
                  persistent.insert(dbid).inserted else { throw invalid }
            return dbid
        }
    }

    // libgpod itdb_itunesdb.c, itunesstats_read. Each record declares its
    // own length. A zero-byte file can be left by a completed iTunes sync.
    private static func rows(_ data: Data, count: Int, size: Int) throws -> [Range<Int>] {
        guard !data.isEmpty else { return [] }
        let header = 2 * size, minimum = size == 3 ? 18 : 32
        guard data.count >= header, number(data,data.startIndex,size) == count,
              count <= (data.count - header) / minimum else { throw invalid }
        var pos = data.startIndex + header
        var ranges = [Range<Int>]()
        ranges.reserveCapacity(count)
        for _ in 0..<count {
            guard data.endIndex - pos >= minimum else { throw invalid }
            let length = number(data,pos,size)
            guard length >= minimum, length <= data.endIndex - pos else { throw invalid }
            ranges.append(pos..<(pos+length))
            pos += length
        }
        guard pos == data.endIndex else { throw invalid }
        return ranges
    }

    static func validate(_ data: Data, db: ITunesDB, body: PlayerLook.Body) throws {
        _ = try rows(data,count:ids(db).count,size:width(body))
    }

    static func update(_ data: Data, original: ITunesDB, edited: ITunesDB, body: PlayerLook.Body) throws -> Data {
        let size = try width(body), before = try ids(original), after = try ids(edited)
        let entries = try rows(data,count:before.count,size:size)
        guard after.count < (1 << (size*8)) else { throw invalid }
        guard !data.isEmpty else { return data }
        let offsets = Dictionary(uniqueKeysWithValues:zip(before,entries))
        var result = Data(data.prefix(size * 2))
        put(after.count,&result,0,size)
        var fresh = Data(repeating:0,count:size == 3 ? 18 : 32)
        put(fresh.count,&fresh,0,size)
        if size == 3 { put(0xFFFFFF,&fresh,3,3) } // No bookmark on a new song.
        for id in after {
            if let range = offsets[id] { result.append(data[range]) }
            else { result.append(fresh) }
        }
        return result
    }

    /// Old shuffle playback state has seven 24-bit words. Update only the
    /// current track and its shuffled position. Preserve volume, mode and
    /// firmware flags. Never synthesize absent sidecars or erase a cache.
    static func playback(order: Data?, state: Data?, original: ITunesDB, edited: ITunesDB,
                         body: PlayerLook.Body) throws -> (order: Data?, state: Data?) {
        let size = try width(body)
        guard order?.isEmpty == false || state?.isEmpty == false else { return (order,state) }
        let before = try ids(original), after = try ids(edited)
        guard after.count <= 0xFFFFFF else { throw badOrder }
        let locations = Dictionary(uniqueKeysWithValues:after.enumerated().map { ($1,$0) })
        let map = before.map { locations[$0] }
        var newOrder = order
        var sequence = [Int]()
        if let order, !order.isEmpty {
            guard size == 3, order.count % 3 == 0, order.count / 3 <= before.count else { throw badOrder }
            var seen = Set<Int>()
            for pos in stride(from:order.startIndex,to:order.endIndex,by:3) {
                let old = number(order,pos,3)
                guard old < before.count, seen.insert(old).inserted else { throw badOrder }
                if let new = map[old] { sequence.append(new) }
            }
            // Some writers omit tracks marked "skip when shuffling".
            if seen.count != before.count {
                let tracks = original.trackChunks
                guard seen == Set(tracks.indices.filter { tracks[$0].u8(at:0xA5) == 0 }) else { throw badOrder }
            }
            let known = Set(before)
            let tracks = edited.trackChunks
            let additions = after.indices.filter { !known.contains(after[$0]) && tracks[$0].u8(at:0xA5) == 0 }
            sequence.append(contentsOf:additions.shuffled())
            var bytes = Data(repeating:0,count:3 * sequence.count)
            for (i,slot) in sequence.enumerated() { put(slot,&bytes,3*i,3) }
            newOrder = bytes
        }
        guard var position = state, size == 3, position.count == 21, before != after else {
            return (newOrder,state)
        }
        let current = number(position,position.startIndex+6,3)
        let next = map.indices.contains(current) ? map[current] : nil
        let slot = next ?? sequence.first ?? 0
        put(slot,&position,6,3)
        put(sequence.firstIndex(of:slot) ?? 0,&position,3,3)
        if next == nil { put(0,&position,12,3) }
        return (newOrder,position)
    }
}
