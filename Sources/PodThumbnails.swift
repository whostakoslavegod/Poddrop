import Foundation
import CoreGraphics
import Darwin
import MinpodKit

/// One actor per library snapshot. A single queue avoids competing seeks on a Classic.
actor PodThumbnails {
    private let store: PodStore
    private let touch: TouchCovers?
    private let librarySongs: [Track]
    // Built off the main thread only if a track needs its album's art. Search results
    // and folder contents may omit the only track carrying the album image.
    private lazy var albums: [FolderKey: [Track]] = {
        var result = [FolderKey: [Track]]()
        for song in librarySongs where (touch != nil && song.artworkID != 0) || records[song.artworkID] != nil || owners[song.dbid] != nil {
            if let key = Self.knownAlbum(song) { result[key, default: []].append(song) }
        }
        return result
    }()
    // Build the history lookup only for a library whose Last.fm page is opened.
    private lazy var songIndices = Dictionary(librarySongs.indices.map { (librarySongs[$0].dbid, $0) },
                                              uniquingKeysWith: { first, _ in first })

    func image(forDBID id: UInt64) async -> CGImage? {
        guard id != 0, let index = songIndices[id] else { return nil }
        return await image(for: librarySongs[index])
    }

    private var loaded = false
    private var records = [UInt32: ClassicImage]()
    private var owners = [UInt64: UInt32]()
    private var ambiguous = Set<UInt32>()
    private var unreadable = Set<UInt32>()
    private let cache = NSCache<NSNumber, CGImage>()

    init(device: IPodDevice, songs: [Track] = [], touch: TouchCovers? = nil) {
        self.touch = touch
        store = PodStore(device)
        librarySongs = songs
        cache.countLimit = 200
        cache.totalCostLimit = 12 * 1024 * 1024
    }

    private func loadIndex() {
        loaded = true
        guard store.device.mountPoint.isFileURL else { return }
        guard let data = try? store.readArtworkIndex(),
              let images = try? ClassicArtwork.records(in: data) else { return }
        records.reserveCapacity(images.count)
        owners.reserveCapacity(images.count)
        for image in images {
            if image.imageID != 0, records.updateValue(image, forKey: image.imageID) != nil {
                ambiguous.insert(image.imageID)
            }
            // Zero marks a DBID with multiple candidates. Never select one by position.
            if image.dbid != 0 { owners[image.dbid] = owners[image.dbid] == nil ? image.imageID : 0 }
        }
    }

    // Display labels for empty tags must never become shared album identities.
    private static func knownAlbum(_ song: Track) -> FolderKey? {
        let artist = song.albumArtist.isEmpty ? song.artist : song.albumArtist
        guard artist.contains(where: { !$0.isWhitespace }), song.album.contains(where: { !$0.isWhitespace }) else { return nil }
        return song.albumKey
    }

    func image(for track: Track) async -> CGImage? {
        if let own = await image(for: [track]) { return own }
        guard !Task.isCancelled, touch != nil || !records.isEmpty,
              let key = Self.knownAlbum(track), let siblings = albums[key] else { return nil }
        return await image(for: siblings)
    }

    func image(for songs: [Track]) async -> CGImage? {
        guard !songs.isEmpty, !Task.isCancelled else { return nil }
        if let touch {
            // Some versions of iOS keep separate JPEGs for every track. Avoid
            // probing an entire album if this player lacks the thumbnail format.
            var tried = Set<UInt32>()
            for song in songs where song.artworkID != 0 && tried.insert(song.artworkID).inserted {
                if let image = await touch.image(song.artworkID) { return image }
                if Task.isCancelled || tried.count == 2 { break }
            }
            return nil
        }
        if !loaded { loadIndex() }
        guard !records.isEmpty else { return nil }
        // A shared image often belongs to only one song. An explicit link on any
        // song in this row is stronger evidence than an old DBID-only association.
        for song in songs {
            guard !Task.isCancelled else { return nil }
            if song.artworkID != 0, let image = preview(song.artworkID) { return image }
        }
        for song in songs {
            guard !Task.isCancelled else { return nil }
            guard song.artworkID == 0 || records[song.artworkID] == nil,
                  let id = owners[song.dbid], id != 0 else { continue }
            if let image = preview(id) { return image }
        }
        return nil
    }

    private func preview(_ id: UInt32) -> CGImage? {
        guard !ambiguous.contains(id), !unreadable.contains(id), let record = records[id] else { return nil }
        let key = NSNumber(value: id)
        if let hit = cache.object(forKey: key) { return hit }
        var black: CGImage?
        // The shared list tries the Classic's 128px slot first. A copied
        // library may have a valid ArtworkDB but no model information.
        for (format, side) in PodStore.deviceCoverFormats {
            guard !Task.isCancelled else { return nil }
            let candidates = record.thumbnails.filter { $0.formatID == format }
            guard candidates.count == 1, let slot = candidates.first,
                  let bytes = read(slot, side: side), !Task.isCancelled,
                  let image = PodStore.decodeThumbnail(bytes, side: side) else { continue }
            guard !Task.isCancelled else { return nil }
            // Prefer a surviving nonempty sibling, but allow genuinely black covers.
            if bytes.allSatisfy({ $0 == 0 }) {
                if black == nil { black = image }
                continue
            }
            cache.setObject(image, forKey: key, cost: image.bytesPerRow * image.height)
            return image
        }
        guard !Task.isCancelled else { return nil }
        if let black { cache.setObject(black, forKey: key, cost: black.bytesPerRow * black.height) }
        else { unreadable.insert(id) }
        return black
    }

    private func read(_ slot: ClassicThumbnail, side: Int) -> Data? {
        let length = side * (side == 55 ? 56 : side) * 2
        guard slot.size == length, slot.offset >= 0, slot.offset % Int64(length) == 0,
              (1...side).contains(slot.width), (1...side).contains(slot.height),
              (0...side-slot.width).contains(slot.hpad), (0...side-slot.height).contains(slot.vpad),
              slot.file.hasPrefix("F\(slot.formatID)_"),
              PodStore.deviceThumbnailName(slot.file) else { return nil }

        // Open relative to the selected volume. Reject symlinks in every component
        // beneath it, and close both descriptors before decoding or caching anything.
        let root = open(store.device.mountPoint.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard root >= 0 else { return nil }
        defer { close(root) }
        let path = "iPod_Control/Artwork/" + slot.file
        let fd = openat(root, path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW_ANY)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              slot.offset <= info.st_size - Int64(length), !Task.isCancelled else { return nil }
        var bytes = Data(count: length)
        let count = bytes.withUnsafeMutableBytes { pread(fd, $0.baseAddress, length, slot.offset) }
        return count == length ? bytes : nil
    }
}
