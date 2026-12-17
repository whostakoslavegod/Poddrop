import Foundation
import MinpodKit

/// The shuffle plays its shadow catalog. The caller commits this with
/// iTunesDB and iTunesStats. Keep unchanged rows and unknown settings intact.
/// Formats: libgpod/src/itdb_itunesdb.c and nims11/IPod-Shuffle-4g/docs/iTunesSD3gen.md.
enum ShuffleCatalog {
    private static var invalid: PodError {
        PodError(tr("Не удалось сверить iTunesSD с медиатекой iPod shuffle. Запись отключена.",
                    "iTunesSD doesn’t match the iPod shuffle library or uses an unsupported format. Editing is disabled."))
    }

    private struct Song {
        let row: Chunk
        let track: Track
        let path: String
        var standard: Bool { track.mediaType & 0x0c == 0 }

        var fileType: UInt32 {
            switch (path as NSString).pathExtension.lowercased() {
            case "mp3": return 1
            case "m4a","m4b","aac","m4p": return 2
            case "wav","aif","aiff": return 4
            default: return 0
            }
        }

        func name(_ old: Bool) throws -> [UInt8] {
            guard let raw = path.data(using:old ? .utf16LittleEndian : .utf8),
                  raw.count < (old ? 522 : 256) else { throw invalid }
            return Array(raw)
        }

        func added(old:Bool) throws -> [UInt8] {
            let gain = Int(Int32(bitPattern:row.u32(at:0x40)))
            guard (-255...255).contains(gain), fileType != 0, standard else { throw invalid }
            let raw = try name(old)
            if old {
                var out = [UInt8](repeating:0,count:558)
                out.sdBE24(0,558)
                out.sdBE24(3,0x5aa501)
                out.sdBE24(6,Int(row.u32(at:0x44) >> 8))
                out.sdBE24(15,Int(row.u32(at:0x48) >> 8))
                out.sdBE24(24,((gain+255)*201)/511)
                out.sdBE24(27,Int(fileType))
                out.sdBE24(30,0x200)
                out.replaceSubrange(33..<33+raw.count,with:raw)
                out[555] = row.u8(at:0xa5) == 0 ? 1 : 0
                out[556] = row.u8(at:0xa6)
                return out
            }
            var out = [UInt8](repeating:0,count:372)
            out.replaceSubrange(0..<4,with:"rths".utf8)
            out.sdPut(4,372)
            out.sdPut(8,Int(row.u32(at:0x44)))
            out.sdPut(12,Int(row.u32(at:0x48)))
            out.sdPut(16,gain)
            out.sdPut(20,Int(fileType))
            out.replaceSubrange(24..<24+raw.count,with:raw)
            out.sdPut(280,Int(row.u32(at:0x6c)))
            out[284] = row.u8(at:0xa5) == 0 ? 1 : 0
            out[285] = row.u8(at:0xa6)
            out[286] = row.u8(at:0x102)
            for (dest,src) in [(288,0xb8),(292,0xc8),(296,0xbc),(304,0xf8),(312,0x120),(336,0x1e0)] {
                out.sdPut(dest,Int(row.u32(at:src)))
            }
            out.sdPut(316,Int(row.u16(at:0x2c)),2)
            out.sdPut(318,Int(row.u16(at:0x5c)),2)
            out.sdPut(328,Int(bitPattern:UInt(track.dbid)),8)
            return out
        }
    }

    private static func songs(_ db:ITunesDB) throws -> [Song] {
        let tracks = db.tracks
        guard tracks.count <= 100_000 else { throw invalid }
        var keys = Set<UInt64>(), paths = Set<String>(), ids = Set<UInt32>()
        return try zip(db.trackChunks,tracks).map { row,track in
            let name = track.ipodPath
            let parts = name.split(separator:":",omittingEmptySubsequences:false)
            guard track.dbid != 0, keys.insert(track.dbid).inserted, ids.insert(track.id).inserted,
                  paths.insert(name.lowercased()).inserted, !name.contains("/"), !name.contains("\\"),
                  name.rangeOfCharacter(from:.controlCharacters) == nil,
                  parts.count == 5, parts[0].isEmpty, parts[1].lowercased() == "ipod_control",
                  parts[2].lowercased() == "music",
                  parts[3].lowercased().hasPrefix("f"), parts[3].count == 3,
                  parts[3].dropFirst().utf8.allSatisfy({ (48...57).contains($0) }),
                  !parts[4].isEmpty, parts[4] != ".", parts[4] != ".." else { throw invalid }
            return Song(row:row,track:track,path:name.replacingOccurrences(of:":",with:"/"))
        }
    }

    private struct Playlist {
        var header:[UInt8]
        var slots:[Int]
        var kind:Int { header.sdWord(24) }
    }

    private struct Catalog {
        var header:[UInt8]
        var tracks:[UInt8] = []
        var rows = [[UInt8]]()
        var lists:[UInt8] = []
        var playlists = [Playlist]()
        var old:Bool { header.count == 18 }
    }

    static func validate(_ data:Data, db:ITunesDB, body:PlayerLook.Body) throws {
        _ = try read(data,songs: songs(db),body:body)
    }

    /// Check fixed sizes before reading fields. Every offset must point to the
    /// start of the expected record, including the final playlist boundary.
    private static func read(_ data:Data, songs:[Song], body:PlayerLook.Body) throws -> Catalog {
        guard data.count <= 64 * 1024 * 1024 else { throw invalid }
        let bytes = Array(data)
        let n = songs.count
        switch body {
        case .shuffle1,.shuffle2:
            guard bytes.count == 18 + n*558, bytes.sd24(0) == n,
                  [0x010600,0x010800].contains(bytes.sd24(3)), bytes.sd24(6) == 18 else { throw invalid }
            var catalog = Catalog(header:Array(bytes.prefix(18)))
            for (i,song) in songs.enumerated() {
                let start = 18 + i*558
                let row = Array(bytes[start..<start+558])
                guard row.sd24(0) == 558, row.sd24(3) == 0x5aa501,
                      row.sd24(30) == 0x200, try row.sdPath(33,song.name(true),2) else { throw invalid }
                catalog.rows.append(row)
            }
            return catalog
        case .shuffle3,.shuffle4: break
        default: throw invalid
        }
        let base = 84 + 4*n
        let lists = base + 372*n
        guard bytes.count >= lists + 20, bytes.sdTag(0,"bdhs"),
              [0x02000003,0x02010001].contains(bytes.sdWord(4)), bytes.sdWord(8) == 64,
              bytes.sdWord(12) == n, bytes.sdWord(32) <= n, bytes.sdWord(36) == 64, bytes.sdWord(40) == lists,
              bytes.sdTag(64,"hths"), bytes.sdWord(68) == base - 64, bytes.sdWord(72) == n,
              bytes.sdTag(lists,"hphs") else { throw invalid }
        var catalog = Catalog(header:Array(bytes[0..<64]),tracks:Array(bytes[64..<84]))
        for (i,song) in songs.enumerated() {
            let start = base + 372*i
            guard bytes.sdWord(84+4*i) == start else { throw invalid }
            let row = Array(bytes[start..<start+372])
            guard row.sdTag(0,"rths"), row.sdWord(4) == 372,
                  try row.sdPath(24,song.name(false),1), row.sdWord(328,8) == Int(bitPattern:UInt(song.track.dbid))
            else { throw invalid }
            catalog.rows.append(row)
        }
        let count = bytes.sdWord(16)
        guard count <= 65534, bytes.sdWord(lists+8) == count,
              bytes.sdWord(lists+4) == 20+4*count else { throw invalid }
        var cursor = lists+20+count*4
        guard cursor <= bytes.count else { throw invalid }
        catalog.lists = Array(bytes[lists..<lists+20])
        var master = false
        for i in 0..<count {
            guard bytes.sdWord(lists+20+4*i) == cursor, cursor <= bytes.count - 44,
                  bytes.sdTag(cursor,"lphs") else { throw invalid }
            let tracks = bytes.sdWord(cursor+8)
            let end = cursor + 44 + 4*tracks
            guard end <= bytes.count, bytes.sdWord(cursor+4) == end-cursor,
                  bytes.sdWord(cursor+12) <= tracks else { throw invalid }
            let header = Array(bytes[cursor..<cursor+44])
            let slots = try (0..<tracks).map { j -> Int in
                let slot = bytes.sdWord(cursor+44+j*4)
                guard slot < n else { throw invalid }
                return slot
            }
            let playlist = Playlist(header:header,slots:slots)
            guard (1...4).contains(playlist.kind) else { throw invalid }
            if playlist.kind == 1 {
                let present = Set(slots)
                guard !master, present.count == tracks,
                      songs.indices.allSatisfy({ !songs[$0].standard || present.contains($0) }) else { throw invalid }
                master = true
            }
            catalog.playlists.append(playlist)
            cursor = end
        }
        guard cursor == bytes.count, master || !songs.contains(where: { $0.standard }) else { throw invalid }
        return catalog
    }

    static func update(_ data:Data, original:ITunesDB, edited:ITunesDB, body:PlayerLook.Body) throws -> Data {
        let previous = try songs(original), current = try songs(edited)
        let catalog = try read(data,songs:previous,body:body)
        let oldIndex = Dictionary(uniqueKeysWithValues:previous.enumerated().map { ($1.track.dbid,$0) })
        var remap = [Int:Int]()
        var added = [Int]()
        let rows = try current.enumerated().map { i,song -> [UInt8] in
            guard let source = oldIndex[song.track.dbid] else {
                added.append(i)
                return try song.added(old:catalog.old)
            }
            guard previous[source].path == song.path, previous[source].track.id == song.track.id else { throw invalid }
            remap[source] = i
            var row = catalog.rows[source]
            // Rebuilding album/artist indexes can change these two references.
            if !catalog.old {
                for (offset,ref) in [(312,0x120),(336,0x1e0)] where previous[source].row.u32(at:ref) != song.row.u32(at:ref) {
                    row.sdPut(offset,Int(song.row.u32(at:ref)))
                }
            }
            return row
        }
        if added.isEmpty && remap.count == previous.count && remap.allSatisfy({ $0.key == $0.value }) && rows == catalog.rows {
            return data
        }
        var out = catalog.header
        if catalog.old {
            out.sdBE24(0,rows.count)
            for row in rows { out += row }
        } else {
            var playlists = [Playlist]()
            for var playlist in catalog.playlists {
                playlist.slots = playlist.slots.compactMap { remap[$0] }
                if playlist.kind == 1 { playlist.slots += added }
                if !playlist.slots.isEmpty { playlists.append(playlist) }
            }
            if !current.isEmpty, !playlists.contains(where: { $0.kind == 1 }) {
                var header = [UInt8](repeating:0,count:44)
                header.replaceSubrange(0..<4,with:"lphs".utf8)
                header.sdPut(24,1)
                playlists.insert(Playlist(header:header,slots:Array(current.indices)),at:0)
            }
            guard playlists.count <= 65534 else { throw invalid }
            out.sdPut(12,rows.count)
            out.sdPut(16,playlists.count)
            out.sdPut(32,current.filter(\.standard).count)
            out += catalog.tracks
            out.sdPut(68,20+4*rows.count)
            out.sdPut(72,rows.count)
            let base = out.count + 4*rows.count
            for i in rows.indices { out.sdAppend(base + i*372) }
            for row in rows { out += row }
            let lists = out.count
            out.sdPut(40,lists)
            out += catalog.lists
            out.sdPut(lists+4,20+4*playlists.count)
            out.sdPut(lists+8,playlists.count)
            for (offset,kind) in [(12,3),(14,1),(16,4)] {
                let total = playlists.filter { $0.kind == kind }.count
                let number = kind == 1 ? total : playlists.count - total
                if total != 0 || catalog.lists.sdWord(offset,2) != 0xffff {
                    out.sdPut(lists+offset,number,2)
                }
            }
            out += [UInt8](repeating:0,count:4*playlists.count)
            for (i,playlist) in playlists.enumerated() {
                let start = out.count
                out.sdPut(lists+20+4*i,start)
                out += playlist.header
                out.sdPut(start+4,44+4*playlist.slots.count)
                out.sdPut(start+8,playlist.slots.count)
                out.sdPut(start+12,playlist.slots.filter { current[$0].standard }.count)
                for slot in playlist.slots { out.sdAppend(slot) }
            }
        }
        let result = Data(out)
        _ = try read(result,songs:current,body:body)
        return result
    }
}

// Fixed-width accesses are confined to validated headers and record slices.
private extension Array where Element == UInt8 {
    func sdTag(_ pos:Int,_ tag:String) -> Bool { self[pos..<pos+4].elementsEqual(tag.utf8) }
    func sdPath(_ pos:Int,_ path:[UInt8],_ terminator:Int) -> Bool {
        let end = pos+path.count
        return self[pos..<end].elementsEqual(path) && self[end..<end+terminator].allSatisfy { $0 == 0 }
    }
    func sd24(_ pos:Int) -> Int { self[pos..<pos+3].reduce(0) { ($0 << 8) | Int($1) } }
    func sdWord(_ pos:Int,_ width:Int = 4) -> Int {
        self[pos..<pos+width].reversed().reduce(0) { ($0 << 8) | Int($1) }
    }
    mutating func sdBE24(_ pos:Int,_ value:Int) {
        for i in 0..<3 { self[pos+i] = UInt8(truncatingIfNeeded:value >> (16-8*i)) }
    }
    mutating func sdPut(_ pos:Int,_ value:Int,_ width:Int = 4) {
        for i in 0..<width { self[pos+i] = UInt8(truncatingIfNeeded:value >> (8*i)) }
    }
    mutating func sdAppend(_ value:Int) {
        for i in 0..<4 { append(UInt8(truncatingIfNeeded:value >> (8*i))) }
    }
}
