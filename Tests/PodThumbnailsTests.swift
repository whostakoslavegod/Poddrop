import Foundation
import CoreGraphics
import MinpodKit

/// Two solid-color PNGs exercise native thumbnails and shared or per-track MHII records.
enum PodThumbnailsTests {
    private static func check(_ ok: Bool, line: Int = #line) throws {
        if !ok { throw PodError("PodThumbnailsTests.swift, строка \(line)") }
    }

    private static func color(_ image: CGImage?, width: Int, red: Bool, line: Int = #line) throws {
        guard let image, image.width == width, image.height == width, image.bitsPerPixel == 24,
              let data = image.dataProvider?.data else { throw PodError("Ошибка миниатюры, строка \(line)") }
        let bytes = data as Data
        for row in 0..<width {
            // The first pixel of every row catches accidental use of the 55px padding.
            let i = row * image.bytesPerRow
            try check(bytes[i + (red ? 0 : 2)] > 240 && bytes[i + (red ? 2 : 0)] < 16, line: line)
        }
    }

    private static func trackImages(_ songs: [Track], device: IPodDevice) async throws {
        let lead = songs[0]
        // Use fresh DBIDs so a successful lookup cannot come from an MHII owner.
        func unlinked(_ id: UInt32) -> Track {
            var track = songs[1]
            track.id = id
            track.dbid = UInt64(id)
            track.artworkID = 0
            return track
        }
        let missing = unlinked(201)
        var broken = unlinked(202)
        broken.artworkID = .max
        var guest = unlinked(203)
        guest.artist = "Приглашённый исполнитель"
        guest.albumArtist = lead.artist
        var unrelated = unlinked(204)
        unrelated.artist = "Другой исполнитель"
        var differentAlbum = unlinked(205)
        differentAlbum.album = "Другой альбом"
        let source = PodThumbnails(device: device, songs: [missing, broken, guest, unrelated, differentAlbum, lead])
        for track in [missing, broken, guest] {
            try color(await source.image(for: track), width: 128, red: true)
        }
        try check(await source.image(for: unrelated) == nil)
        try check(await source.image(for: differentAlbum) == nil)

        // A track-specific picture takes priority even after another cover has
        // been loaded for the same album. Test both direct and DBID-only links.
        var own = songs[2]
        own.album = lead.album
        own.artist = lead.artist
        for link in [own.artworkID, 0] {
            own.artworkID = link
            let mixed = PodThumbnails(device: device, songs: [lead, own])
            try color(await mixed.image(for: lead), width: 128, red: true)
            try color(await mixed.image(for: own), width: 128, red: false)
        }

        // Blank tags must not turn placeholder names into a shared album.
        for (artist, album) in [("", lead.album), (lead.artist, ""), ("", "")] {
            var donor = lead, recipient = missing
            donor.artist = artist
            recipient.artist = artist
            donor.album = album
            recipient.album = album
            let untitled = PodThumbnails(device: device, songs: [donor, recipient])
            try color(await untitled.image(for: donor), width: 128, red: true)
            try check(await untitled.image(for: recipient) == nil)
        }
    }

    private static func deviceImages(at root: URL, original: Data, covers: [UInt64: Data]) async throws {
        // A copy without a SysInfo file must still be readable from its own ArtworkDB.
        let device = IPodDevice(mountPoint: root, volumeName: "Artwork", firewireGUID: nil,
                                modelNumber: nil, serialNumber: nil, family: .unknown)
        let store = PodStore(device)
        let fm = FileManager.default
        try fm.createDirectory(at: store.artDirectory, withIntermediateDirectories: true)
        let profiles: [(ClassicArtwork.Profile, [(Int, Int)])] = [
            (.video, [(1028,100), (1029,200)]),
            (.photo, [(1017,56), (1016,140)]),
            (.earlyNano, [(1027,100), (1031,42)]),
            (.nano3, [(1055,128), (1061,56), (1060,320)]),
            (.nano4, [(1055,128), (1078,80), (1074,50), (1071,240), (1084,240)]),
            (.nano5, [(1056,128), (1078,80), (1074,50), (1073,240)])
        ]
        for (profile, formats) in profiles {
            let db = try ITunesDB.parse(original)
            var seed: Data?
            if profile == .nano3 {
                // Some nano 3 libraries use 56 visible pixels instead of 55 plus padding.
                let base = try ClassicArtwork.plan(database: nil, fileSizes: [:], covers: covers, tracks: db, profile: profile)
                let index = try ChunkParser(base.database).parse()
                guard let list = index.descendants("mhli").first,
                      let format = index.descendants("mhif").first(where: { $0.u32(at: 16) == 1061 }) else { throw PodError.file }
                list.children.removeAll()
                format.setU32(at: 20, 56 * 56 * 2)
                seed = Data(ChunkSerializer().serialize(index))
            }
            let plan = try ClassicArtwork.plan(database: seed, fileSizes: [:], covers: covers, tracks: db, profile: profile)
            try plan.database.write(to: store.artIndex)
            for (file, data) in plan.appends { try data.write(to: store.artDirectory.appendingPathComponent(file)) }
            var songs = db.tracks
            if [.video, .photo, .earlyNano].contains(profile) {
                for i in songs.indices { songs[i].artworkID = 0 }
            }
            // Drop each preferred file in turn to exercise the smaller and full-size fallbacks.
            for (id, side) in formats {
                let loader = PodThumbnails(device: device, songs: songs)
                try color(await loader.image(for: songs[1]), width: side, red: true)
                try color(await loader.image(forDBID: songs[2].dbid), width: side, red: false)
                try fm.removeItem(at: store.artDirectory.appendingPathComponent("F\(id)_1.ithmb"))
            }
            try check(await PodThumbnails(device: device).image(for: songs) == nil)
        }
    }

    static func run() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("Poddrop-Thumbnails-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let device = try Fixture.make(at: root.appendingPathComponent("Classic"))
        let store = PodStore(device, storage: root.appendingPathComponent("Mac"))
        let original = try store.currentBytes()
        let db = try store.parse(original)
        let empty = PodThumbnails(device: device)
        try check(await empty.image(for: []) == nil)
        try check(await empty.image(for: db.tracks) == nil)
        guard let red = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAgAAAAICAIAAABLbSncAAAAEklEQVR4nGP4z8CAFWEXHbQSACj/P8Fu7N9hAAAAAElFTkSuQmCC"),
              let blue = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAgAAAAICAIAAABLbSncAAAAEElEQVR4nGNgYPiPAw0pCQCpcD/BFMrqcwAAAABJRU5ErkJggg==")
        else { throw PodError.file }
        let covers = Dictionary(uniqueKeysWithValues: db.tracks.map { ($0.dbid, $0.id == 103 ? blue : red) })
        try await deviceImages(at: root.appendingPathComponent("Copy"), original: original, covers: covers)
        let plan = try ClassicArtwork.plan(database: nil, fileSizes: [:], covers: covers, tracks: db)
        let songs = db.tracks
        try check(songs.count == 3 && songs[0].artworkID != 0 && songs[0].artworkID == songs[1].artworkID)
        try check(songs[2].artworkID != songs[0].artworkID)
        try fm.createDirectory(at: store.artDirectory, withIntermediateDirectories: false)
        try plan.database.write(to: store.artIndex)
        for (name, bytes) in plan.appends { try bytes.write(to: store.thumbnailFile(name)) }
        try await trackImages(songs, device: device)

        let loader = PodThumbnails(device: device)
        let cancelled = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return await loader.image(for: songs) == nil
        }
        try check(await cancelled.value)
        let first = await loader.image(for: [songs[0]])
        try color(first, width: 128, red: true)
        try check(await loader.image(for: [songs[1]]) === first)
        var noLink = songs[0]
        noLink.artworkID = 0
        try check(await loader.image(for: [noLink]) === first)
        var shared = songs[0]
        shared.artworkID = songs[2].artworkID
        try color(await loader.image(for: [shared]), width: 128, red: false)
        try color(await loader.image(for: [noLink, songs[2]]), width: 128, red: false)
        try check(try Data(contentsOf: store.artIndex) == plan.database)
        for (name, bytes) in plan.appends { try check(try Data(contentsOf: store.thumbnailFile(name)) == bytes) }

        let main = try store.thumbnailFile("F1055_1.ithmb")
        let small = try store.thumbnailFile("F1061_1.ithmb")
        let large = try store.thumbnailFile("F1060_1.ithmb")
        func fresh(_ tracks: [Track]) async -> CGImage? {
            await PodThumbnails(device: device).image(for: tracks)
        }

        // Reopening the library must discard cached pixels. A short read for the
        // second slot never affects the first, and a symlink cannot supply pixels.
        let full = try Data(contentsOf: main)
        try Data(full.prefix(32_768)).write(to: main)
        try check(await loader.image(for: [songs[0]]) === first)
        try color(await fresh(songs), width: 128, red: true)
        try color(await fresh([songs[2]]), width: 55, red: false)
        try fm.removeItem(at: main)
        let outside = root.appendingPathComponent("outside.ithmb")
        try full.write(to: outside)
        try fm.createSymbolicLink(at: main, withDestinationURL: outside)
        try color(await fresh(songs), width: 55, red: true)
        try fm.removeItem(at: small)
        try color(await fresh(songs), width: 320, red: true)
        try fm.removeItem(at: large)
        try check(await fresh(songs) == nil)
        try check(try Data(contentsOf: outside) == full)
        try fm.removeItem(at: main)
        try full.write(to: main)
        try color(await fresh([songs[2]]), width: 128, red: false)

        // Ambiguous DBID fallback and duplicate image IDs must never pick by row order.
        let index = try ChunkParser(plan.database).parse()
        let refs = index.descendants("mhii")
        try check(refs.count == 2)
        refs[1].setU64(at: 20, refs[0].u64(at: 20))
        try Data(ChunkSerializer().serialize(index)).write(to: store.artIndex)
        try check(await fresh([noLink]) == nil)
        try color(await fresh([songs[2]]), width: 128, red: false)
        refs[1].setU32(at: 16, refs[0].u32(at: 16))
        try Data(ChunkSerializer().serialize(index)).write(to: store.artIndex)
        try check(await fresh(songs) == nil)
        try Data(plan.database.prefix(12)).write(to: store.artIndex)
        try check(await fresh(songs) == nil)
        try check(try store.currentBytes() == original)
    }
}
