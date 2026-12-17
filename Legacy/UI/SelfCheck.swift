import Foundation
import MinpodKit

/// The demo and diagnostics each own a different, temporary iPod and a private
/// backup directory. No path, library or device is accepted from the caller.
final class DemoDisk {
    let root: URL
    let store: PodStore
    private let fm = FileManager.default

    init() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("PoddropLegacy-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        do {
            let device = try Fixture.make(at: directory.appendingPathComponent("Demo"))
            let demo = PodStore(device, storage: directory.appendingPathComponent("Backups"))
            let db = try demo.editable(demo.load())
            var art = [UInt64:Data]()
            for track in db.tracks {
                let name = track.id == 103 ? "sleeve-1" : "sleeve-0"
                guard let url = Bundle.main.url(forResource:name,withExtension:"png") else { throw PodError.file }
                art[track.dbid] = try Data(contentsOf:url)
            }
            _ = try demo.commit(db,to:demo.saveOriginal(db),covers:art,undoable:false)
            root = directory
            store = demo
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    deinit { try? fm.removeItem(at:root) }
}

enum SelfCheck {
    static func run(_ progress: ProgressText) throws -> String {
        var lines = ["Poddrop Legacy 2.2 preview 3 (Intel)",ProcessInfo.processInfo.operatingSystemVersionString]
        var phase = "Test library"
        func passed(_ item:String) {
            lines.append("PASS  "+item)
            progress(item)
        }
        do {
            let disk = try DemoDisk()
            defer { withExtendedLifetime(disk) {} }
            let store = disk.store
            let library = try store.load()
            let raw = try store.currentBytes()
            guard library.readOnly == nil, library.songs.count == 3,
                  library.rows(mode:.albums,trail:[],search:"").count == 2,
                  try store.editable(library).roundTripsExactly() else { throw PodError.invalid }
            passed("Read and verify a synthetic iTunesDB")
            phase = "Artwork"
            let art = LegacyArt(library)
            let thumbs = art.fetch(library.songs.map { [$0] })
            guard thumbs.count == 3, thumbs.allSatisfy({ $0 != nil }),
                  try store.auditArtwork(library,progress:progress).isEmpty else { throw PodError.invalid }
            _ = try store.previewLayout(library,progress:progress)
            passed("Decode album covers and check Cover Flow order")
            phase = "Undo"
            let track = library.songs[0]
            let original = try store.songURL(track.ipodPath)
            let bytes = try Data(contentsOf:original)
            _ = try store.remove([track.id],from:library,progress:progress)
            let removed = try store.load()
            guard removed.songs.count == 2, !FileManager.default.fileExists(atPath:original.path) else { throw PodError.changed }
            _ = try store.undo(removed,progress:progress)
            guard try store.currentBytes() == raw, try Data(contentsOf:original) == bytes else { throw PodError.changed }
            passed("Remove and restore track and database byte for byte")
            guard let source=Bundle.main.url(forResource:"TestTone",withExtension:"flac") else { throw PodError.file }
            let tone=disk.root.appendingPathComponent("TestTone.flac")
            try FileManager.default.copyItem(at:source,to:tone)
            for format in FLACOptions.Format.allCases {
                phase = "FLAC → " + format.rawValue
                try LegacyCancellation.check()
                let result = try store.add([tone],to:store.load(),online:false,flac:FLACOptions(format:format),progress:progress)
                let updated = try store.load()
                guard updated.songs.count == 4, updated.readOnly == nil else {
                    throw PodError(result.details.first ?? result.text)
                }
                _ = try store.undo(updated,progress:progress)
                guard try store.currentBytes() == raw else { throw PodError.changed }
                passed(phase+"  import and undo")
            }
            phase = "iPod video"
            let fixture = try Fixture.make(at:disk.root.appendingPathComponent("Video"))
            let player = IPodDevice(mountPoint:fixture.mountPoint,volumeName:"5G test",
                                    firewireGUID:nil,modelNumber:"MA450",serialNumber:nil,family:.video)
            let video = PodStore(player,storage:disk.root.appendingPathComponent("Video Backups"))
            guard try video.load().readOnly != nil else { throw PodError.invalid }
            let videoDB = try ITunesDB.read(from:player)
            videoDB.root.setU16(at:0x30,0)
            videoDB.root.setU32(at:16,0x13)
            videoDB.root.header.replaceSubrange(0x58..<0x6c,with:[UInt8](repeating:0,count:20))
            for record in videoDB.trackChunks {
                record.header = Array(record.header.prefix(0x148))
                record.setU32(at:4,0x148)
            }
            let videoBytes = Data(videoDB.serialize())
            try videoBytes.write(to:player.iTunesDBURL,options:.atomic)
            _ = try video.add([tone],to:video.load(),online:false,flac:FLACOptions(format:.mp3),progress:progress)
            let expanded = try video.load()
            guard expanded.songs.count == 4, let added = expanded.songs.last else { throw PodError.invalid }
            let file = try video.songURL(added.ipodPath)
            let hash = try video.fileDigest(file)
            _ = try video.remove([added.id],from:expanded,progress:progress)
            guard try video.load().songs.count == 3, !FileManager.default.fileExists(atPath:file.path) else { throw PodError.changed }
            _ = try video.undo(video.load(),progress:progress)
            guard try video.fileDigest(file) == hash else { throw PodError.changed }
            _ = try video.undo(video.load(),progress:progress)
            let videoLibrary = try video.listeningLibrary()
            guard videoLibrary.readOnly == nil, try video.currentBytes() == videoBytes else { throw PodError.invalid }
            passed("iPod video 5G import, removal and undo on a temporary library")
            phase = "Last.fm"
            let now = 1_800_000_000
            let counts = player.iTunesDir.appendingPathComponent("PlayCounts.plist")
            let play: [String:Any] = ["persistentID":track.dbid, "playCount":1,
                                      "playMacOSDate":now + 2_082_844_800 - 300]
            let data = try PropertyListSerialization.data(fromPropertyList:["tracks":[play]],format:.binary,options:0)
            try data.write(to:counts,options:.withoutOverwriting)
            let snapshot = try video.listeningSnapshot(videoLibrary)
            let journal = ScrobbleJournal(directory:disk.root.appendingPathComponent("Listening"))
            let plan = try journal.preview(snapshot,now:now)
            guard let first = plan.events.first, plan.events.count == 1, first.dbid == track.dbid,
                  plan.canSendAutomatically else { throw PodError.invalid }
            let result = try journal.send(snapshot,selection:[first.id],clock:{ now }) { batch in
                guard batch == [first.track] else { throw PodError.invalid }
                return [0]
            }
            guard result.accepted == 1, try journal.preview(snapshot,now:now).events.isEmpty,
                  try Data(contentsOf:counts) == data, try video.currentBytes() == videoBytes else { throw PodError.changed }
            passed("Read play history and prevent duplicate scrobbles offline")
            return lines.joined(separator:"\n")
        } catch is LegacyCancelled {
            throw LegacyCancelled()
        } catch {
            let e = error as NSError
            // Do not include usernames, device identifiers or paths in a shared report.
            lines.append("FAIL  \(phase)  \(e.domain) \(e.code)")
            throw PodError(lines.joined(separator:"\n"))
        }
    }
}
