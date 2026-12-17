import Foundation
import MinpodKit

enum DeviceWriteTests {
    private static let fm = FileManager.default
    private static let quiet:ProgressText = { _ in }

    private static func check(_ condition: @autoclosure () throws -> Bool,_ name:String,line:Int = #line) throws {
        if try !condition() { throw PodError("DeviceWriteTests \(line)  \(name)") }
    }

    private static func files(_ root:URL) throws -> [String:Data] {
        var items = [String:Data]()
        for url in try fm.contentsOfDirectory(at:root,includingPropertiesForKeys:[.isDirectoryKey]) {
            if try url.resourceValues(forKeys:[.isDirectoryKey]).isDirectory == true {
                for (path,data) in try files(url) { items[url.lastPathComponent+"/"+path] = data }
            } else { items[url.lastPathComponent] = try Data(contentsOf:url) }
        }
        return items
    }

    static func run(_ parent:URL, mp3:URL) async throws {
        let mount = parent.appendingPathComponent("Metadata")
        let metadata = mount.appendingPathComponent("iPod_Control/Device")
        try fm.createDirectory(at:metadata,withIntermediateDirectories:true)
        let sys = metadata.appendingPathComponent("SysInfo")
        let ext = metadata.appendingPathComponent("SysInfoExtended")
        let detector = IPodDetector()
        for separator in ["\r\n","\r","\n"] {
            let lines = ["Version: 1","ModelNumStr: xA450LL/A","FirewireGuid: 0x000a2700123456ab","SerialNumber: test"]
            try Data(lines.joined(separator:separator).utf8).write(to:sys)
            let video = detector.makeDevice(at:mount)
            try check(video.firewireGUID == "000A2700123456AB" && video.serialNumber == "test" &&
                      PlayerLook.Body.diskModel(video,usb:nil) == .video,"SysInfo newlines")
        }
        try PropertyListSerialization.data(fromPropertyList:["FireWireGUID":"0x0000000000000000"],format:.xml,options:0).write(to:ext)
        try check(detector.makeDevice(at:mount).firewireGUID == "000A2700123456AB","invalid extended GUID")
        try Data("FirewireGuid: 0xBAD".utf8).write(to:sys)
        try check(detector.makeDevice(at:mount).firewireGUID == nil,"ignore malformed GUID")
        print("PASS  SysInfo model, line endings and GUID fallback")
        // Public test vector from dstaley/hashab, at the revision in Vendor/HashAB.
        func hex(_ value:String) -> [UInt8] {
            stride(from:0,to:value.count,by:2).map { UInt8(value.dropFirst($0).prefix(2),radix:16)! }
        }
        let digest = hex("915dd7203086aeea302740e97febb7aefa9ca9f1")
        let reference = hex("030056d7474d4843465449bd444266eb516bf4552726b94169d1424c4f433a8208fc5345e34507c3fe4a8f4e8a5052664515aad30e4b195c57")
        let ab = try DeviceChecksum.verifiedSignature(reference,digest:digest,ab:true,guid:hex("f832c65917da6785"))
        try check(try ab.signature(digest) == reference,"AB reference")
        let models = ["MA003","MA450","MB249","MB598","MC027","MC525","MD480","M8513","M8976","M9282","M9585","A1051",
                      "MA004","MA477","M9724","MA564","MB867","MC584"]
        for model in models {
            do { try await exercise(parent, model:model, mp3:mp3) }
            catch { throw PodError("\(model)  \(error.localizedDescription)") }
        }
        print("PASS  \(models.count) model fixtures, add and remove music, playlists, artwork, counters, undo and stale snapshots")
    }

    private static func exercise(_ parent:URL, model:String, mp3:URL) async throws {
        let root = parent.appendingPathComponent("Model-"+model)
        let fixture = try Fixture.make(at:root.appendingPathComponent("iPod"))
        let body = PlayerLook.part(model)!.body
        let guid = fixture.firewireGUID!
        let device = IPodDevice(mountPoint:fixture.mountPoint,volumeName:"Player",firewireGUID:body == .video ? nil : guid,
                                modelNumber:model,serialNumber:nil,family:body == .video ? .video : .unknown)
        let store = PodStore(device,storage:root.appendingPathComponent("Backups"))
        let db = try ITunesDB.read(from:device)
        let music = device.iTunesDir
        try check(store.deviceBody == body,"profile")
        try check(PlayerLook.Body.diskModel(device,usb:0x1261) == .unknown,"contradictory USB product")
        if body.sqliteCatalog {
            let hash72 = body == .nano5
            db.root.setU16(at:0x30,hash72 ? 2 : 3)
            db.root.setU32(at:16,0x75)
            let signature:DeviceChecksum = hash72 ? .hash72(iv:Array(0..<16),salt:Array(0..<12)) :
                .hashAB(guid:Hash58.guidBytes(guid)!,nonce:Array(0..<23))
            var bytes = try DeviceChecksum.pack(db.serialize(),header:db.root.header.count)
            try signature.sign(&bytes)
            try Data().write(to:device.iTunesDBURL)
            try Data(bytes).write(to:store.cdbURL)
            let companions = music.appendingPathComponent("iTunes Library.itlp")
            try NanoSQLiteTests.make(directory:companions,db:db)
            let file = companions.appendingPathComponent("Locations.itdb.cbk")
            let book = try signature.book(Data(contentsOf:companions.appendingPathComponent("Locations.itdb")))
            var invalid = book
            invalid[invalid.count-1] ^= 0x80
            try invalid.write(to:file)
            try check(try store.listeningLibrary().readOnly != nil,"corrupt checksum book")
            try book.write(to:file)
            bytes[0x72 + (hash72 ? 22 : 0x39 + 5)] ^= 1
            try Data(bytes).write(to:store.cdbURL)
            try check(try store.listeningLibrary().readOnly != nil,"corrupt CDB signature")
            try signature.sign(&bytes)
            try Data(bytes).write(to:store.cdbURL)
            let plays = ["tracks":[["persistentID":db.tracks[0].dbid,"playCount":1,"playMacOSDate":3_820_000_000]]]
            try PropertyListSerialization.data(fromPropertyList:plays,format:.binary,options:0)
                .write(to:music.appendingPathComponent("PlayCounts.plist"))
        } else if body != .nano3 && body != .nano4 {
            db.root.setU16(at:0x30,0)
            db.root.header.replaceSubrange(0x58..<0x6c,with:[UInt8](repeating:0,count:20))
            let size = body == .video ? (model == "MA003" ? 0xf4 : 0x148) : body.shadowCatalog ? 0x184 : 0x9c
            for record in db.trackChunks {
                record.header = Array(record.header.prefix(size))
                record.setU32(at:4,UInt32(size))
            }
            if body.shadowCatalog {
                let old = body == .shuffle1 || body == .shuffle2
                let sd = old ? ShuffleTests.v1(db.tracks) : ShuffleTests.v2(db.tracks)
                try sd.write(to:music.appendingPathComponent("iTunesSD"))
            } else if body == .video {
                db.root.setU32(at:16,size == 0xf4 ? 0x10 : 0x13)
                var counts = Data(repeating:0,count:96+3*16)
                counts.replaceSubrange(0..<4,with:"mhdp".utf8)
                counts[4] = 96
                counts[8] = 16
                counts[12] = 3
                counts[96] = 1
                counts[112] = 2
                counts[128] = 3
                try counts.write(to:store.countsFile)
                var list = Data(repeating:0,count:32)
                list.replaceSubrange(0..<4,with:"mhpo".utf8)
                list[4] = 20
                list[8] = 4
                list[12] = 3
                list[24] = 2
                list[28] = 1
                try list.write(to:music.appendingPathComponent("OTGPlaylistInfo"))
                try list.write(to:music.appendingPathComponent("OTGPlaylistInfo_1"))
            }
            try Data(db.serialize()).write(to:store.dbFile)
        }

        let initial = try store.listeningLibrary()
        try check(initial.readOnly == nil,initial.readOnly ?? "library")
        let opened = try store.openLibrary(appearance:PlayerLook(body),demo:false)
        try check(opened.readOnly != nil && opened.songs == initial.songs,"a folder copy must open read-only")
        do {
            try store.checkConnectedPlayer(initial)
            throw PodError("folder accepted as a connected player")
        } catch let error as PodError where error.message == PodError.changed.message {}
        let before = try files(device.mountPoint)
        if body == .nano5 || body == .shuffle2 || body == .video {
            let original = try store.editable(initial), next = try store.editable(initial)
            next.removeMusic(ids:[101])
            let folder = try store.saveOriginal(original)
            guard let write = try store.prepareRelated(original:original,edited:next,folder:folder).1 else { throw PodError.invalid }
            var reached = false
            let interrupted = CompanionWrite(space:write.space,install:{
                try write.install()
                reached = true
                throw PodError.changed
            },restore:write.restore)
            let old = try store.readCounts()
            let counts = try old.map { try PlayCounts($0,tracks:3).mapped(from:original,to:next) }
            do {
                try store.replaceDatabase(expected:initial.fingerprint,newData:store.deviceOutput(next,original:original),
                                          oldCounts:old,newCounts:counts,companions:interrupted)
                throw PodError("interruption ignored")
            } catch let error as PodError where error.message == PodError.changed.message {}
            try check(try reached && files(device.mountPoint) == before,"companion rollback")
        }
        let result = try await store.add([mp3],to:initial,online:false,progress:quiet)
        let added = try store.listeningLibrary()
        try check(added.readOnly == nil && added.songs.count == 4,added.readOnly ?? result.text+result.details.joined())
        guard let imported = added.songs.first(where:{ $0.title == "Sidecar" }) else { throw PodError("Missing MP3 title") }
        try check(try Data(contentsOf:store.songURL(imported.ipodPath)) == Data(contentsOf:mp3),"MP3 copy")
        let artwork = try store.readArtworkIndex()
        if let profile = store.deviceArtworkProfile {
            guard let index = artwork, ClassicArtwork.supports(index,profile:profile),
                  let image = try ClassicArtwork.records(in:index).first(where:{ $0.dbid == imported.dbid }),
                  !image.thumbnails.isEmpty else { throw PodError("Missing album artwork or format mismatch") }
            for slot in image.thumbnails {
                let file = try store.thumbnailFile(slot.file)
                try check(try Data(contentsOf:file).count >= Int(slot.offset)+slot.size,"truncated artwork")
            }
        } else {
            try check(artwork == nil,"unexpected artwork for this model")
        }
        if body.sqliteCatalog {
            let snapshot = try store.listeningSnapshot(added)
            try check(snapshot.entries.count == 1,"scrobbles after import")
        }
        let after = try files(device.mountPoint)
        do {
            _ = try store.remove([101],from:initial,progress:quiet)
            throw PodError("stale edit accepted")
        } catch let error as PodError where error.message == PodError.changed.message {}
        try check(try files(device.mountPoint) == after,"stale edit")
        _ = try store.remove([101],from:added,progress:quiet)
        let removed = try store.listeningLibrary()
        let edited = try store.editable(removed)
        try check(removed.songs.count == 3 && !removed.songs.contains { $0.id == 101 },"removed ID")
        try check(!edited.root.descendants("mhip").contains { $0.u32(at:24) == 101 },"dangling playlist member")
        try check(!fm.fileExists(atPath:try store.songURL(initial.songs[0].ipodPath).path),"audio removed")
        if body == .video {
            let counts = try store.readCounts()!
            try check(counts[96] == 2 && counts[112] == 3 && counts[128] == 0,"reindexed counters")
            for name in ["OTGPlaylistInfo","OTGPlaylistInfo_1"] {
                let list = try Data(contentsOf:music.appendingPathComponent(name))
                try check(list.count == 28 && list[12] == 2 && list[20] == 1 && list[24] == 0,"On-The-Go positions")
            }
        }
        _ = try store.undo(removed,progress:quiet)
        try check(try files(device.mountPoint) == after,"remove undo")
        _ = try store.undo(store.listeningLibrary(),progress:quiet)
        try check(try files(device.mountPoint) == before,"import undo")
        print("PASS  \(model)  \(body.rawValue)")
    }
}
