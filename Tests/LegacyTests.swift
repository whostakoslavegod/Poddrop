#if PODDROP_LEGACY
import Foundation
import AVFoundation
import MinpodKit

/// Local integration checks. All writes, including the backups, stay inside a new
/// temporary fixture. The command accepts no device path.
@main
enum LegacyTests {
    private static let fm = FileManager.default
    private static let quiet: ProgressText = { _ in }

    private static func check(_ condition: @autoclosure () throws -> Bool,
                              _ message: String, line: Int = #line) throws {
        if try !condition() { throw PodError("LegacyTests.swift \(line) · \(message)") }
    }

    private static func reject<T>(_ operation: () throws -> T, line: Int = #line) throws {
        do { _ = try operation() } catch { return }
        throw PodError("LegacyTests.swift \(line) · unexpectedly accepted an invalid operation")
    }

    /// Compare the actual files instead of relying on the database fingerprint alone.
    private static func files(_ folder: URL) throws -> [String:Data] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey]
        var result: [String:Data] = [:]
        for file in try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys) {
            let item = try file.resourceValues(forKeys: Set(keys))
            if item.isRegularFile == true {
                result[file.lastPathComponent] = try Data(contentsOf: file)
            } else if item.isDirectory == true {
                for (path, data) in try files(file) { result[file.lastPathComponent + "/" + path] = data }
            } else { throw PodError.file }
        }
        return result
    }

    private static func io(_ root: URL) throws {
        let path = root.appendingPathComponent("io.bin")
        let bytes = Data(repeating: 97, count: 1_000_000)
        try check(PodStore.digest(bytes) == "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0", "SHA-256 test vector")
        var hash = SHA256()
        hash.update(data: bytes.prefix(17))
        hash.update(data: bytes.dropFirst(17))
        try check(Data(hash.finalize()) == Data(SHA256.hash(data: bytes)), "incremental SHA-256")
        try bytes.write(to: path)
        let handle = try FileHandle(forReadingFrom: path)
        defer { try? handle.pdClose() }
        try handle.pdSeek(toOffset: UInt64(bytes.count - 2))
        try check(try handle.pdRead(upToCount: 4096) == bytes.suffix(2), "short read")
        try check(try handle.pdRead(upToCount: 8) == nil, "end of file")
        try reject { try handle.pdWrite(contentsOf: Data([1])) }
        try reject { try handle.pdTruncate(atOffset: 0) }
        try reject { try handle.pdSeek(toOffset: UInt64.max) }
        try check(try Data(contentsOf: path) == bytes, "failed writes must leave source intact")
        print("PASS · SHA-256, partial reads, EOF, failed writes and invalid offsets")
    }

    private static func browse(_ library: Library) throws {
        let first = library.songs[0]
        let artist = FolderKey(title: first.groupArtist)
        let albums = library.rows(mode: .artists, trail: [artist], search: "")
        try check(albums.count == 1 && albums[0].folder == first.albumKey, "albums by artist")
        let tracks = library.rows(mode: .artists, trail: [artist,first.albumKey], search: "")
        try check(tracks.map(\.songs[0].id) == [101,102], "album order")
        let query = " " + first.groupArtist.uppercased() + " "
        try check(library.rows(mode: .albums, trail: [], search: query).count == 1, "artist search")
        let biggest = library.rows(mode: .songs, trail: [], search: "", options: ListOptions(order: .largest))
        try check(biggest.map(\.songs[0].id) == [103,102,101], "size sorting")
        guard let range = SizeRange.parse("0,002", "0.003") else { throw PodError.invalid }
        let folders = library.rows(mode: .folders, trail: [], search: "", options: ListOptions(size: range))
        try check(folders.count == 1 && folders[0].songs.count == 2, "size filtering after grouping")
        let grouped = library.rows(mode: .folders, trail: [], search: "")
        try check(grouped.count == 2, "folder count")
        var selection = RowSelection()
        selection.tap(grouped[0].id, in: grouped, range: false, additive: false)
        selection.tap(grouped[1].id, in: grouped, range: true, additive: false)
        let selected = grouped.filter { selection.keys.contains($0.id) }
        let request = RemovalRequest(rows: selected, fingerprint: library.fingerprint)
        try check(request.folders == 2 && request.ids == [101,102,103], "multiselect covers entire folders")
    }

    private static func readOnly(_ root: URL, mp3: URL) throws {
        let mount = root.appendingPathComponent("Video")
        let device = try Fixture.make(at: mount)
        let backups = root.appendingPathComponent("Video backups")
        let classic = PodStore(device, storage: backups)
        let original = try files(mount)
        try check(try classic.load().readOnly == nil, "valid signed Classic fixture")
        // A signed database copied from a Classic is not an unsigned 5G catalog.
        for (model, family) in [("MA147", device.family), ("MB029", .video)] {
            let suspect = IPodDevice(mountPoint: mount, volumeName: "Synthetic Video",
                                     firewireGUID: device.firewireGUID, modelNumber: model,
                                     serialNumber: nil, family: family)
            let protected = PodStore(suspect, storage: backups)
            let copy = try protected.load()
            try check(copy.readOnly != nil && copy.songs.count == 3, "inconsistent model and format")
            try reject { try protected.remove([101], from: copy, progress: quiet) }
            try check(try files(mount) == original, "signed library on a 5G must stay untouched")
        }
        let video = IPodDevice(mountPoint: mount, volumeName: "Synthetic Video", firewireGUID: nil,
                               modelNumber: "MA002", serialNumber: nil, family: .video)
        let store = PodStore(video, storage: backups)
        // Simulate older unsigned records. This is not a dump from a physical 5G.
        let db = try ITunesDB.read(from: device)
        db.root.setU16(at: 0x30, 0)
        db.root.header.replaceSubrange(0x58..<0x6c, with: [UInt8](repeating: 0, count: 20))
        for track in db.trackChunks {
            track.header = Array(track.header.prefix(0x9c))
            track.setU32(at: 4, UInt32(track.header.count))
        }
        let bytes = Data(db.serialize())
        try bytes.write(to: store.dbFile)
        let unchanged = try files(mount)
        try check(try classic.load().readOnly != nil, "unsigned library blocks writes even on a Classic")
        let library = try store.load()
        try check(library.songs.count == 3 && library.readOnly != nil, "undersized Video records remain browsable")
        try browse(library)
        try reject { try store.add([mp3], to: library, progress: quiet) }
        try reject { try store.remove([101], from: library, progress: quiet) }
        try reject { try store.previewLayout(library, progress: quiet) }
        try reject { try store.undo(library, progress: quiet) }
        try check(try files(mount) == unchanged, "read-only library must remain unchanged")
        try Data(bytes.dropLast()).write(to: store.dbFile)
        try reject { try store.load() }
        try check(try Data(contentsOf: store.dbFile) == bytes.dropLast(), "truncated database must stay untouched")
        print("PASS · simulated 5G with signed and unsigned libraries, short records, corrupt DB, browser and filters")
    }

    @discardableResult
    private static func ffmpeg(_ args: [String]) throws -> Data {
        guard let tool = ["/opt/homebrew/bin/ffmpeg","/usr/local/bin/ffmpeg"].first(where: fm.isExecutableFile)
        else { throw PodError("Install ffmpeg to generate the test sources") }
        let job = Process(), pipe = Pipe()
        job.executableURL = URL(fileURLWithPath: tool)
        job.arguments = ["-nostdin", "-v", "error", "-n"] + args
        job.standardOutput = pipe
        try job.run()
        let result = pipe.fileHandleForReading.readDataToEndOfFile()
        job.waitUntilExit()
        try check(job.terminationStatus == 0, "ffmpeg test input or PCM decode")
        return result
    }

    private static func pcm(_ url: URL) throws -> Data {
        try ffmpeg(["-i", url.path, "-map", "0:a", "-f", "s16le", "pipe:1"])
    }

    private static func sources(_ root: URL) throws -> (URL, URL, URL, URL) {
        let folder = root.appendingPathComponent("Music/Лето")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let mp3 = folder.appendingPathComponent("01 Track.mp3")
        let flac = folder.appendingPathComponent("02 Lossless.flac")
        let front = folder.appendingPathComponent("cover.png")
        let other = root.appendingPathComponent("embedded.png")
        for (color, output) in [("0x369471",front),("0xdb5364",other)] {
            try ffmpeg(["-f", "lavfi", "-i", "color=c=\(color):size=128x128", "-frames:v", "1", output.path])
        }
        try ffmpeg(["-f", "lavfi", "-i", "sine=f=440:r=44100:d=1.5", "-ac", "2", "-c:a", "libmp3lame",
                    "-metadata", "artist=Guest", "-metadata", "title=Sidecar", "-metadata", "album=Echo", mp3.path])
        try ffmpeg(["-f", "lavfi", "-i", "anoisesrc=c=pink:r=44100:d=2.98:s=57[a];anoisesrc=c=pink:r=44100:d=2.98:s=32[b];[a][b]amerge=inputs=2,aformat=sample_fmts=s16",
                    "-i", other.path, "-map", "0:a", "-map", "1:v", "-c:a", "flac", "-c:v", "copy",
                    "-disposition:v", "attached_pic", "-metadata:s:v", "comment=Cover (front)",
                    "-metadata", "title=Снег", "-metadata", "artist=Лето", "-metadata", "album_artist=Карты",
                    "-metadata", "album=Дорога", "-metadata", "date=2001-02-03", "-metadata", "track=08", flac.path])
        try check(try LocalCovers.flacPicture(flac) == Data(contentsOf: other), "FLAC picture parser")
        return (mp3, flac, front, other)
    }

    private static func importMusic(_ store: PodStore, mp3: URL, flac: URL) throws {
        let mount = store.device.mountPoint
        let baseline = try files(mount)
        let initial = try store.load()
        try check(initial.songs.count == 3 && initial.readOnly == nil, "signed library")
        let folder = mp3.deletingLastPathComponent().deletingLastPathComponent()
        let input = try files(folder)
        do {
            defer { LegacyCancellation.start() }
            _ = try store.add([folder], to: initial) { text in
                if text.contains(flac.lastPathComponent) { LegacyCancellation.cancel() }
            }
            throw PodError("Cancelled folder import succeeded")
        } catch is LegacyCancelled {}
        try check(try files(mount) == baseline, "cancel rolls back files already copied")
        let report = try store.add([folder], to: initial, progress: quiet)
        try check(report.details.isEmpty, "folder import \(report.details)")
        let imported = try store.load()
        try check(imported.readOnly == nil && imported.songs.count == 5, "signed import")
        let added = imported.songs.filter { $0.id > 103 }
        try check(added.allSatisfy { imported.path($0) == ["Music", "Лето"] }, "folder map")
        guard let mp3Track = added.first(where: { $0.title == "Sidecar" }),
              let flacTrack = added.first(where: { $0.title == "Снег" })
        else { throw PodError("Missing MP3 or FLAC metadata") }
        try check(try Data(contentsOf: store.songURL(mp3Track.ipodPath)) == Data(contentsOf: mp3), "unmodified MP3")
        try check(mp3Track.artworkID != 0 && flacTrack.artworkID != 0 && mp3Track.artworkID != flacTrack.artworkID,
                  "embedded FLAC picture takes precedence over the shared folder image")
        let db = try store.editable(imported)
        try check(db.roundTripsExactly() && db.userPlaylists.first?.trackIds == [101,103], "round trip and playlists")
        let newFiles = try files(mount)
        _ = try store.add([folder], to: imported, flac: FLACOptions(format: .mp3), progress: quiet)
        try check(try files(mount) == newFiles, "duplicate drop with a different conversion format")
        _ = try store.remove([101,102], from: imported, progress: quiet)
        let removed = try store.load()
        try check(try store.editable(removed).userPlaylists.first?.trackIds == [103], "playlist after removal")
        _ = try store.undo(removed, progress: quiet)
        try check(try files(mount) == newFiles, "undo batch removal")
        _ = try store.undo(store.load(), progress: quiet)
        try check(try files(mount) == baseline, "undo folder import")
        print("PASS · cancelled import, folder tree, MP3 copy, artwork priority, duplicates, playlists, removal and undo")

        let original = try pcm(flac)
        let formats = FLACOptions.rates.map { FLACOptions(format: .aac, bitrate: $0) }
            + FLACOptions.rates.map { FLACOptions(format: .mp3, bitrate: $0) } + [FLACOptions(format: .alac)]
        for options in formats {
            let result = try store.add([flac], to: store.load(), flac: options, progress: quiet)
            try check(result.details.isEmpty, "\(options.format.rawValue) import \(result.details)")
            let library = try store.load()
            guard let track = library.songs.first(where: { $0.title == "Снег" })
            else { throw PodError("Converted track missing") }
            try check(library.readOnly == nil && library.songs.count == 4 && track.trackNumber == 8 &&
                      track.year == 2001 && track.artist == "Лето" && track.albumArtist == "Карты" &&
                      track.album == "Дорога" && track.artworkID != 0, "converted tags and signature")
            let output = try store.songURL(track.ipodPath)
            let asset = AVURLAsset(url: output)
            guard let audio = asset.tracks(withMediaType: .audio).first,
                  let description = (audio.formatDescriptions as? [CMFormatDescription])?.first,
                  let stream = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee
            else { throw PodError("Missing output stream") }
            try check(stream.mFormatID == options.format.codec && output.pathExtension == options.format.ext &&
                      stream.mSampleRate == 44100 && stream.mChannelsPerFrame == 2, "audio stream")
            let decoded = try pcm(output)
            try check(decoded.count > 500_000 && decoded.contains { $0 != 0 }, "decodable output audio")
            let rate = Int(audio.estimatedDataRate / 1000)
            switch options.format {
            case .aac: try check(abs(rate-options.bitrate)<32, "AAC bitrate \(rate)")
            case .mp3: try check(rate == options.bitrate, "MP3 bitrate \(rate)")
            case .alac: try check(decoded == original, "bit-exact ALAC conversion")
            }
            _ = try store.undo(library, progress: quiet)
            try check(try files(mount) == baseline, "undo converted track and all artwork")
        }
        try check(try files(folder) == input, "source audio and covers must stay unchanged")
        print("PASS · FLAC to AAC and MP3 at 128/192/256/320, lossless ALAC, decoded PCM and tags")
    }

    private static func rasters(_ store: PodStore) throws -> [UInt32:[UInt32:Data]] {
        let records = try ClassicArtwork.records(in: Data(contentsOf: store.artIndex))
        var result: [UInt32:[UInt32:Data]] = [:]
        for record in records {
            var slots: [UInt32:Data] = [:]
            for t in record.thumbnails {
                let bytes = try Data(contentsOf: store.thumbnailFile(t.file))
                let start = Int(t.offset)
                try check(start >= 0 && t.size > 0 && start <= bytes.count-t.size, "thumbnail bounds")
                slots[t.formatID] = bytes.subdata(in: start..<(start+t.size))
            }
            try check(slots[1055]?.count == 32768 && slots[1060]?.count == 204800 && slots[1061]?.count == 6160,
                      "native thumbnail dimensions including row padding")
            result[record.imageID] = slots
        }
        return result
    }

    private static func covers(_ store: PodStore, front: URL, other: URL) throws {
        let mount = store.device.mountPoint
        let baseline = try files(mount)
        func audit() throws -> [ArtworkIssue] { try store.auditArtwork(store.load(), progress: quiet) }
        let missing = try audit()
        try check(missing.count == 2 && missing.allSatisfy { $0.kind == .missing }, "initial missing albums")
        // Save the two albums in reverse order to force a physical reordering.
        for (issue, image) in zip(missing.reversed(), [front, other]) {
            let result = try store.repair([issue], in: store.load(), online: false, image: image, progress: quiet)
            try check(result.details.isEmpty, "manual cover repair")
        }
        let repaired = try store.load()
        let prior = try files(mount)
        let pictures = try rasters(store)
        try check(try audit().isEmpty && pictures.count == 2 && repaired.songs[0].artworkID == repaired.songs[1].artworkID,
                  "shared cover and clean rescan")
        let plan = try store.previewLayout(repaired, progress: quiet)
        try check(plan.count == 2 && plan.canOptimize, "reverse physical order")
        let url = try store.thumbnailFile("F1055_1.ithmb")
        let raw = try Data(contentsOf: url)
        var changed = raw
        changed[0] ^= 1
        try changed.write(to: url)
        let stale = try files(mount)
        try reject { try store.optimizeLayout(plan, in: repaired, progress: quiet) }
        try check(try files(mount) == stale, "stale preview cannot authorize a write")
        try raw.write(to: url)
        _ = try store.optimizeLayout(plan, in: repaired, progress: quiet)
        let optimized = try store.load()
        try check(optimized.fingerprint == repaired.fingerprint && optimized.undoIsLayout, "layout only changes artwork")
        try check(try rasters(store) == pictures && !store.previewLayout(optimized, progress: quiet).canOptimize,
                  "idempotence and identical cover pixels by image ID")
        _ = try store.undo(optimized, progress: quiet)
        try check(try files(mount) == prior, "byte-exact Cover Flow undo")
        let full = try store.thumbnailFile("F1060_1.ithmb")
        let fullBytes = try Data(contentsOf: full)
        try fullBytes.prefix(204800).write(to: full)
        guard let broken = try audit().first(where: { $0.kind == .broken }),
              let recovered = try store.recoverArtwork(broken), ClassicArtwork.canDecode(recovered)
        else { throw PodError("Undetected truncation or unreadable surviving thumbnail") }
        try fullBytes.write(to: full)
        for _ in 0..<2 { _ = try store.undo(store.load(), progress: quiet) }
        try check(try files(mount) == baseline, "undo both artwork edits")
        print("PASS · artwork repair, truncated thumbnail recovery, Cover Flow, stale previews, exact undo")
    }

    static func main() {
        do {
            #if !arch(x86_64)
            throw PodError("Legacy integration tests require the Intel build")
            #endif
            print("Poddrop Legacy · x86_64 · host \(ProcessInfo.processInfo.operatingSystemVersionString)")
            let root = fm.temporaryDirectory.appendingPathComponent("Poddrop-Legacy-" + UUID().uuidString)
            try fm.createDirectory(at: root, withIntermediateDirectories: false)
            defer { try? fm.removeItem(at: root) }
            LegacyCancellation.start()
            try PlayerLooks.run()
            try OldCatalogTests.run(sample:URL(fileURLWithPath:"Legacy/TestTone.flac"))
            try NanoSQLiteTests.run()
            try ShuffleTests.run()
            try ShuffleStatsTests.run()
            try OnTheGoTests.run()
            try LegacyFMTests.run()
            try io(root)
            try RemovalTests.run()
            try OptionsTests.run()
            try GroupingTests.run()
            print("PASS · backup policy, signatures, unsafe paths, exact artwork matching and guest credit grouping")
            let (mp3, flac, front, other) = try sources(root)
            try DeviceWriteTests.run(root,mp3:mp3)
            try readOnly(root, mp3: mp3)
            let classic = try Fixture.make(at: root.appendingPathComponent("Classic"))
            let store = PodStore(classic, storage: root.appendingPathComponent("Local"))
            try covers(store, front: front, other: other)
            try importMusic(store, mp3: mp3, flac: flac)
        } catch {
            print("FAIL · \(error)")
            exit(1)
        }
    }
}
#endif
