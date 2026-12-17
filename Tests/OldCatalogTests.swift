import Foundation
import MinpodKit

/// Exercise catalog layouts independently of hardware detection and signing.
enum OldCatalogTests {
    private struct Failure: Error { let line: Int }
    private static func check(_ condition: Bool, line: Int = #line) throws {
        guard condition else { throw Failure(line:line) }
    }

    static func run(sample: URL) async throws {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:work) }
        let player = try Fixture.make(at:work)
        let baseline = try ITunesDB.read(from:player)
        var meta = await AudioMetadata.read(url:sample)
        meta.title = "Fünf"
        meta.artist = "Artist"
        meta.album = "Album"
        meta.fileExtension = "mp3"
        meta.durationMS = 127_000
        meta.sampleRate = 44_100
        meta.fileSize = 1_234_567
        meta.isAppleLossless = false
        // 4.7-era mini, Video, Video 5.5, nano 3 and a late iTunes library.
        for (version,size) in [(0x0B,0x9C),(0x10,0xF4),(0x13,0x148),(0x19,0x184),(0x75,0x270)] {
            let db = ITunesDB(root:baseline.root.deepCopy(),sourceBytes:[])
            db.root.setU32(at:16,UInt32(version))
            db.root.setU16(at:0x30,version < 0x19 ? 0 : 1)
            for record in db.trackChunks {
                record.header = Array(record.header.prefix(size))
                record.header += [UInt8](repeating:0,count:size-record.header.count)
                record.setU32(at:4,UInt32(size))
            }
            if version == 0x0B {
                db.root.header = Array(db.root.header.prefix(0x68))
                db.root.setU32(at:4,0x68)
            }
            for playlist in db.root.descendants("mhyp") {
                if version < 0x19 {
                    // Earliest catalogs have no index, then only MHOD 52.
                    playlist.children.removeAll {
                        $0.magic == "mhod" && ($0.u32(at:12) == 53 || (version < 0x13 && $0.u32(at:12) == 52))
                    }
                    playlist.setU32(at:12,UInt32(playlist.children.filter { $0.magic == "mhod" }.count))
                }
                if version == 0x0B {
                    playlist.children = playlist.children.flatMap { child -> [Chunk] in
                        guard child.magic == "mhip" else { return [child] }
                        let order = child.children
                        child.children.removeAll()
                        child.header = Array(child.header.prefix(36))
                        child.setU32(at:4,36)
                        return [child] + order
                    }
                }
            }
            let original = try ITunesDB.parse(Data(db.serialize()))
            let edited = try ITunesDB.parse(Data(original.serialize()))
            try edited.insertTrack(id:104,dbid:99,meta:meta,ipodPath:":iPod_Control:Music:F00:NEW1.mp3")
            edited.removeMusic(ids:[101])
            try edited.updateBrowseLists()
            try edited.preserveBrowseOrder(previous:original)
            let result = try ITunesDB.parse(Data(edited.serialize()))
            try check(result.roundTripsExactly() && result.root.u32(at:16) == version)
            try check(result.trackChunks.last?.header.count == size)
            try check(result.tracks.last?.title == meta.title && result.tracks.last?.dbid == 99)
            try check(result.trackChunks.last?.u32(at:0x3C) == 44_100 << 16)
            try check(result.trackChunks.last?.u32(at:0xD0) == (size < 0xF4 ? 0 : 1))
            for playlist in result.root.descendants("mhyp") {
                let expected:[UInt32] = playlist.u8(at:20) == 1 ? [102,103,104] : [103]
                let members = playlist.children.filter { $0.magic == "mhip" }
                try check(members.map { $0.u32(at:24) } == expected && playlist.u32(at:16) == expected.count)
                let positions = playlist.descendants("mhod").filter { $0.u32(at:12) == 100 }
                try check(positions.count == expected.count)
                if version == 0x0B {
                    try check(members.allSatisfy { $0.children.isEmpty && $0.header.count == 36 })
                    try check(positions.map { $0.trailing[0] } == (expected.count == 3 ? [1,2,3] : [1]))
                }
            }
            // Removing every song leaves no MHIT or MHIP template for a later import.
            let blank = try ITunesDB.parse(Data(original.serialize()))
            blank.removeMusic(ids:[101,102,103])
            try blank.preserveBrowseOrder(previous:original)
            let refilled = try ITunesDB.parse(Data(blank.serialize()))
            try refilled.insertTrack(id:105,dbid:100,meta:meta,ipodPath:":iPod_Control:Music:F00:NEW2.mp3")
            try refilled.preserveBrowseOrder(previous:blank)
            try check(refilled.trackChunks.first?.header.count == size)
            try check(refilled.masterPlaylists.allSatisfy { $0.u32(at:16) == 1 })
            if version < 0x13 { try check(!refilled.root.descendants("mhod").contains { [52,53].contains($0.u32(at:12)) }) }
        }
        print("PASS  Legacy catalog headers, playlist links, optional indexes and empty libraries")
    }
}
