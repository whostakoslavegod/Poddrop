// From apps/poddrop, in zsh:
// source scripts/core.sh
// "${compiler[@]}" Sources/{Language,PlayCounts,Library,ArtworkTransaction,ArtworkAudit,CoverOrder,CoverLayout,LayoutTransaction,TouchCatalog,Listening}.swift Tests/{Fixture,ListeningTests}.swift -o "$out/ListeningTests"
// "$out/ListeningTests"
import Foundation
import MinpodKit
import zlib

@main
enum ListeningTests {
    private static let unix = 1_767_250_000
    private static func mac(_ offset: Int) -> UInt32 { UInt32(unix + 2_082_844_800 + offset) }

    /// Build a binary sidecar in MHIT order, including a nonmusic track.
    private static func sidecar(_ stride: Int, date: UInt32, count: UInt32 = 3) -> Data {
        var file = Data(repeating: 0, count: 96 + 3 * stride)
        file.replaceSubrange(0..<4, with: "mhdp".utf8)
        func word(_ position: Int, _ value: UInt32) {
            var n = value.littleEndian
            withUnsafeBytes(of: &n) { file.replaceSubrange(position..<position+4, with: $0) }
        }
        word(4, 96)
        word(8, UInt32(stride))
        word(12, 3)
        word(96, 7)
        word(100, date) // movie
        word(100 + stride, date) // old last-played date, no new plays
        if stride == 28 {
            word(116 + stride, 2)
            word(120 + stride, date) // skips
        }
        word(96 + 2 * stride, count)
        word(100 + 2 * stride, date)
        return file
    }

    private static func rejects(_ work: () throws -> ListeningSnapshot) {
        do {
            _ = try work()
            preconditionFailure("Accepted an invalid listening snapshot")
        } catch { }
    }

    /// Keep the mhbd header outside the zlib stream, as on a nano 5G.
    private static func compressed(_ plain: [UInt8], header: Int) throws -> Data {
        let length = uLong(plain.count - header)
        var size = compressBound(length)
        var body = [UInt8](repeating: 0, count: Int(size))
        let status = plain.withUnsafeBufferPointer {
            compress2(&body, &size, $0.baseAddress?.advanced(by: header), length, Z_BEST_SPEED)
        }
        guard status == Z_OK else { throw PodError.invalid }
        var packed = Data(plain.prefix(header))
        packed[0xa8] = 1
        packed.append(contentsOf: body.prefix(Int(size)))
        withUnsafeBytes(of: UInt32(packed.count).littleEndian) { packed.replaceSubrange(8..<12, with: $0) }
        return packed
    }

    private static func compressedNano(at root: URL) throws {
        let fm = FileManager.default
        let fixture = try Fixture.make(at: root.appendingPathComponent("nano5"))
        let device = IPodDevice(mountPoint: fixture.mountPoint, volumeName: "nano 5G",
                                firewireGUID: fixture.firewireGUID, modelNumber: "MC027",
                                serialNumber: "TESTNANO5", family: .classic7)
        let home = root.appendingPathComponent("nano5-Mac")
        let store = PodStore(device, storage: home)
        let cdb = device.iTunesDir.appendingPathComponent("iTunesCDB")
        let db = try store.parse(store.currentBytes())
        db.trackChunks[0].setU32(at: 0xd0, 2) // the first sidecar row belongs to a movie
        db.trackChunks[2].setU32(at: 0x50, 7)
        db.trackChunks[2].setU32(at: 0x58, mac(-1000))
        var bytes = db.serialize()
        try ChecksumScheme.hash58.apply(to: &bytes, firewireGUID: device.firewireGUID)
        let plain = Data(bytes)
        let packed = try compressed(bytes, header: db.root.header.count)
        let expanded = try TouchCatalog.catalogData(packed)
        precondition(expanded == plain)
        try store.verify(store.parse(expanded)) // valid hash58 must not enable writes to CDB
        try fm.removeItem(at: device.iTunesDBURL)
        precondition(!store.hasMusicIndex)
        try packed.write(to: cdb)
        precondition(store.hasMusicIndex)
        let original = try store.listeningLibrary()
        precondition(original.readOnly != nil && original.undo == nil && original.songs.count == 2)
        let initial = try store.listeningSnapshot(original)
        precondition(initial.source == "iTunesCDB")
        precondition(initial.entries.count == 1 && initial.entries[0].count == 7)
        precondition(initial.entries[0].playedAt == unix - 1000 && initial.entries[0].pendingCount == nil)
        precondition(!fm.fileExists(atPath: device.iTunesDBURL.path))

        let counts = sidecar(28, date: mac(0))
        try counts.write(to: store.countsFile)
        for placeholder in [false, true] {
            if placeholder { try Data().write(to: device.iTunesDBURL) }
            let library = try store.listeningLibrary()
            precondition(library.readOnly != nil && library.fingerprint == original.fingerprint)
            do {
                _ = try store.editable(library)
                preconditionFailure("Incomplete SQLite library allowed editing")
            } catch {}
            let snapshot = try store.listeningSnapshot(library)
            precondition(snapshot.source == "Play Counts" && snapshot.entries.count == 1)
            let play = snapshot.entries[0]
            precondition(play.dbid == db.trackChunks[2].u64(at: 0x70) && play.playedAt == unix)
            precondition(play.count == 10 && play.pendingCount == 3)
            let current = try Data(contentsOf: cdb)
            let remaining = try Data(contentsOf: store.countsFile)
            let dbBytes = try? Data(contentsOf: device.iTunesDBURL)
            precondition(current == packed && remaining == counts && dbBytes == (placeholder ? Data() : nil))
            precondition(!fm.fileExists(atPath: home.path))
        }

        // Never fall back to a plain DB if an authoritative compressed index is broken.
        try plain.write(to: device.iTunesDBURL)
        var corrupt = packed
        corrupt[corrupt.count - 1] ^= 0xff
        try corrupt.write(to: cdb)
        rejects { try store.listeningSnapshot(original) }
        do {
            _ = try store.listeningLibrary()
            preconditionFailure("Corrupt iTunesCDB silently fell back to iTunesDB")
        } catch {}
        let untouched = try Data(contentsOf: cdb)
        precondition(untouched == corrupt)

        db.trackChunks[2].setU32(at: 0x50, 8)
        let changed = try compressed(db.serialize(), header: db.root.header.count)
        try changed.write(to: cdb)
        rejects { try store.listeningSnapshot(original) }
        let updated = try store.listeningLibrary()
        let refreshed = try store.listeningSnapshot(updated)
        precondition(updated.readOnly != nil && refreshed.entries[0].count == 11)
        // A sync client can also leave both files uncompressed and byte-identical.
        try plain.write(to: cdb)
        let mirrored = try store.listeningLibrary()
        precondition(mirrored.readOnly != nil && mirrored.fingerprint != PodStore.digest(plain))
        try fm.removeItem(at: cdb)
        rejects { try store.listeningSnapshot(mirrored) }
        let fallback = try store.listeningLibrary()
        let fallbackBytes = try Data(contentsOf: device.iTunesDBURL)
        let remaining = try Data(contentsOf: store.countsFile)
        precondition(fallback.fingerprint == PodStore.digest(plain) && fallbackBytes == plain)
        precondition(remaining == counts && !fm.fileExists(atPath: home.path))
        print("PASS · synthetic nano 5G, read-only iTunesCDB, placeholder DB, counts, corruption and stale indexes")
    }

    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("PoddropListening-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let device = try Fixture.make(at: root.appendingPathComponent("iPod"))
        let home = root.appendingPathComponent("Mac")
        let store = PodStore(device, storage: home)
        let plist = device.iTunesDir.appendingPathComponent("PlayCounts.plist")
        let stats = device.iTunesDir.appendingPathComponent("iTunesStats")
        let db = try store.parse(store.currentBytes())
        let highID = UInt64.max - 1234
        let songs = db.trackChunks
        let east = 19_800
        db.root.setU32(at: 0x6c, UInt32(east))
        songs[0].setU32(at: 0xd0, 2) // movie before the audio records
        songs[0].setU32(at: 0x50, 80)
        songs[0].setU32(at: 0x58, mac(east))
        songs[1].setU32(at: 0x50, 9)
        songs[1].setU32(at: 0x58, mac(east))
        songs[2].setU64(at: 0x70, highID)
        songs[2].setU32(at: 0x50, .max - 1)
        songs[2].setU32(at: 0x54, 100) // secondary count must not be added
        songs[2].setU32(at: 0x58, mac(east) - 1000)
        func save() throws -> Library {
            try Data(db.serialize()).write(to: device.iTunesDBURL)
            return try store.load()
        }
        let original = try save()
        precondition(original.readOnly != nil && original.songs.count == 2) // deliberately invalid signature
        let initial = try store.listeningSnapshot(original)
        precondition(initial.source == "iTunesDB" && initial.entries.count == 2)
        precondition(initial.deviceKey.count == 64 && initial.deviceKey.allSatisfy(\.isHexDigit))
        precondition(initial.entries[0].count == 9 && initial.entries[0].playedAt == unix)
        precondition(initial.entries[1].pendingCount == nil && initial.entries[1].playedAt == unix - 1000)
        let originalBytes = try store.currentBytes()
        try Data().write(to:store.countsFile)
        let cleared = try store.listeningSnapshot(original)
        precondition(cleared.source == "iTunesDB" && cleared.entries.count == 2)
        for stride in [12,16,20,28] {
            let counts = sidecar(stride, date: mac(east))
            try counts.write(to: store.countsFile)
            let snapshot = try store.listeningSnapshot(original)
            precondition(snapshot.source == "Play Counts" && snapshot.entries.count == 1)
            precondition(snapshot.deviceKey == initial.deviceKey)
            let item = snapshot.entries[0]
            precondition(item.dbid == highID && item.playedAt == unix && item.duration == 180)
            precondition(item.count == UInt64(UInt32.max) + 2 && item.pendingCount == 3)
            precondition(item.title == original.songs[1].title && item.artist == original.songs[1].artist)
            let observed = try Data(contentsOf: store.countsFile)
            precondition(observed == counts)
        }
        for invalidDate: UInt32 in [0, UInt32.max, 3_061_152_000 + UInt32(east)] {
            try sidecar(28,date:invalidDate).write(to:store.countsFile)
            let empty = try store.listeningSnapshot(original)
            precondition(empty.entries.isEmpty) // do not reuse old MHIT timestamps
        }
        try sidecar(28,date:mac(east),count:0).write(to:store.countsFile)
        let noNewPlays = try store.listeningSnapshot(original)
        precondition(noNewPlays.source == "Play Counts" && noNewPlays.entries.isEmpty)
        try sidecar(28,date:mac(east)).dropLast().write(to:store.countsFile)
        rejects { try store.listeningSnapshot(original) }
        try sidecar(12,date:mac(east)).write(to:store.countsFile)

        func writePlist(_ rows: [[String:Any]], format:PropertyListSerialization.PropertyListFormat = .binary) throws {
            let payload = try PropertyListSerialization.data(fromPropertyList:["tracks":rows],format:format,options:0)
            try payload.write(to:plist)
        }
        let row: [String:Any] = ["persistentID":Int64(bitPattern:highID),"playCount":2,"playMacOSDate":mac(east)]
        try writePlist([row])
        rejects { try store.listeningSnapshot(original) } // competing pending files
        try fm.removeItem(at:store.countsFile)
        for format in [PropertyListSerialization.PropertyListFormat.xml,.binary] {
            for id in [NSNumber(value:Int64(bitPattern:highID)),NSNumber(value:highID)] {
                var value = row
                value["persistentID"] = id
                try writePlist([value,["persistentID":original.songs[0].dbid,"skipCount":3]],format:format)
                let before = try Data(contentsOf:plist)
                let snapshot = try store.listeningSnapshot(original)
                precondition(snapshot.source == "PlayCounts.plist" && snapshot.entries.count == 1)
                precondition(snapshot.entries[0].pendingCount == 2 && snapshot.entries[0].count == UInt64(UInt32.max) + 1)
                precondition(snapshot.entries[0].playedAt == unix && snapshot.entries[0].dbid == highID)
                let after = try Data(contentsOf:plist)
                precondition(after == before)
            }
        }
        try writePlist([row,row])
        rejects { try store.listeningSnapshot(original) }
        for bad in [true,-1,1.5,"3"] as [Any] {
            var corrupt = row
            corrupt["playCount"] = bad
            try writePlist([corrupt])
            rejects { try store.listeningSnapshot(original) }
        }
        try writePlist([["persistentID":highID,"playCount":2]])
        let incomplete = try store.listeningSnapshot(original)
        precondition(incomplete.entries.isEmpty)
        try fm.removeItem(at:plist)
        try fm.createSymbolicLink(at:store.countsFile,withDestinationURL:device.iTunesDBURL)
        rejects { try store.listeningSnapshot(original) }
        try fm.removeItem(at:store.countsFile)
        try Data([1]).write(to:stats)
        rejects { try store.listeningSnapshot(original) }
        try fm.removeItem(at:stats)
        let unchanged = try store.currentBytes()
        precondition(originalBytes == unchanged && !fm.fileExists(atPath:home.path))
        let west = -25_200
        db.root.setU32(at: 0x6c, UInt32(bitPattern:Int32(west)))
        songs[1].setU32(at: 0x58, mac(west))
        songs[2].setU32(at: 0x50, 0)
        let updated = try save()
        rejects { try store.listeningSnapshot(original) }
        let changed = try store.listeningSnapshot(updated)
        precondition(changed.entries.count == 1 && changed.entries[0].playedAt == unix)
        precondition(changed.deviceKey == initial.deviceKey)
        let nano = IPodDevice(mountPoint:device.mountPoint,volumeName:"nano",firewireGUID:nil,
                              modelNumber:"MA477",serialNumber:nil,family:.nanoOld)
        let other = PodStore(nano,storage:home)
        rejects { try other.listeningSnapshot(updated) }
        db.root.setU64(at:0x18,12345)
        _ = try save()
        let oldNano = try other.listeningSnapshot(other.load())
        precondition(oldNano.entries.count == 1 && oldNano.deviceKey != initial.deviceKey)
        songs[2].setU64(at:0x70,songs[1].u64(at:0x70))
        let duplicate = try save()
        rejects { try store.listeningSnapshot(duplicate) }
        precondition(!fm.fileExists(atPath:home.path))
        print("PASS · read-only listening snapshots, Mac times, full MHIT order, plist IDs, stale and invalid files")
        try compressedNano(at: root)
    }
}
