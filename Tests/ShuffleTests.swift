import Foundation
import MinpodKit

/// Temporary disk only. Start with independent fixtures for each shadow format.
enum ShuffleTests {
    private static func check(_ ok:Bool, line:Int = #line) throws {
        if !ok { throw PodError("ShuffleTests.swift \(line)") }
    }

    private static func reject(_ data:Data, _ db:ITunesDB, _ body:PlayerLook.Body, line:Int = #line) throws {
        do { try ShuffleCatalog.validate(data,db:db,body:body) }
        catch { return }
        throw PodError("ShuffleTests.swift \(line) accepted stale or corrupt iTunesSD")
    }

    private static func little(_ value:Int) -> Data {
        var encoded = UInt32(value).littleEndian
        return withUnsafeBytes(of:&encoded) { Data($0) }
    }

    static func v1(_ tracks:[Track]) -> Data {
        var bytes = Data([0,0,UInt8(tracks.count),1,6,0,0,0,18,0,0,0,0,0,0,0,0,0])
        for track in tracks {
            var row = Data(repeating:0,count:558)
            row[0..<6] = Data([0,2,46,0x5a,0xa5,1])
            row[24..<33] = Data([0,0,100,0,0,1,0,2,0])
            let path = track.ipodPath.replacingOccurrences(of:":",with:"/").data(using:.utf16LittleEndian)!
            row[33..<33+path.count] = path
            row[555] = 1
            row[557] = UInt8(track.id) // an opaque byte which must survive
            bytes.append(row)
        }
        return bytes
    }

    static func v2(_ tracks:[Track]) -> Data {
        // Three songs, a master and a second playlist containing 0 and 2.
        var bytes = Data("bdhs".utf8)
        for word in [0x02000003,64,3,2,0,0,0x0112,3,64,1212,0,0,0,0,0] { bytes += little(word) }
        bytes += Data("hths".utf8)
        for word in [32,3,0,0,96,468,840] { bytes += little(word) }
        for track in tracks {
            var row = Data(repeating:0,count:372)
            row[0..<4] = Data("rths".utf8)
            row[4..<8] = little(372)
            row[20] = 1
            let path = Data(track.ipodPath.replacingOccurrences(of:":",with:"/").utf8)
            row[24..<24+path.count] = path
            row[284] = 1
            var id = track.dbid.littleEndian
            row[328..<336] = withUnsafeBytes(of:&id) { Data($0) }
            row[371] = UInt8(track.id)
            bytes.append(row)
        }
        bytes += Data("hphs".utf8)
        for word in [28,2,0x0001ffff,0xffff,1240,1296] { bytes += little(word) }
        for words in [[56,3,3,0,0,1,0,0,0,0,0,1,2], [52,2,2,502,0,2,0,0,0,0,0,2]] {
            bytes += Data("lphs".utf8)
            for word in words { bytes += little(word) }
        }
        return bytes
    }

    static func run() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Poddrop-Shuffle-" + UUID().uuidString)
        let device = try Fixture.make(at:root)
        defer { try? FileManager.default.removeItem(at:root) }
        let source = try ITunesDB.read(from:device)
        let kept = try ITunesDB.read(from:device)
        kept.removeMusic(ids:[101])
        let empty = try ITunesDB.read(from:device)
        empty.removeMusic(ids:[101,102,103])
        let old = v1(source.tracks), modern = v2(source.tracks)
        try reject(old,source,.shuffle4)
        try reject(modern,source,.shuffle1)
        try reject(old,source,.classic)
        for body:PlayerLook.Body in [.shuffle1,.shuffle2,.shuffle3,.shuffle4] {
            let early = body == .shuffle1 || body == .shuffle2
            let bytes = early ? old : modern
            try ShuffleCatalog.validate(bytes,db:source,body:body)
            try check(try ShuffleCatalog.update(bytes,original:source,edited:source,body:body) == bytes)
            try reject(bytes,kept,body)
            try reject(Data(bytes.dropLast()),source,body)
            var bad = bytes
            bad[early ? 51 : 120] ^= 0x20
            try reject(bad,source,body)
            let shorter = try ShuffleCatalog.update(bytes,original:source,edited:kept,body:body)
            try ShuffleCatalog.validate(shorter,db:kept,body:body)
            if early {
                try check(shorter == v1(kept.tracks))
            } else {
                // Both playlists survive. Song #2 moves to position #1.
                try check(shorter.count == 964 && shorter[28] == 18 && shorter[29] == 1)
                try check(shorter[92..<464] == modern[468..<840] && shorter[464..<836] == modern[840..<1212])
                try check(shorter[916..<920] == Data("lphs".utf8) && shorter[932..<936] == little(502))
                try check(shorter.suffix(4) == little(1))
            }
            let cleared = try ShuffleCatalog.update(shorter,original:kept,edited:empty,body:body)
            try check(cleared.count == (early ? 18 : 104))
            let restored = try ShuffleCatalog.update(cleared,original:empty,edited:source,body:body)
            try ShuffleCatalog.validate(restored,db:source,body:body)
            try check(restored[early ? 573 : 380] == 1)
        }
        for offset in [40,68,84,424,1216,1236,1244,1344] {
            var bad = modern
            bad[offset..<offset+4] = little(0xffffffff)
            try reject(bad,source,.shuffle4)
        }
        print("PASS shuffle 1–4 shadow catalog, song order, playlists, settings, delete, refill and stale input")
    }
}
