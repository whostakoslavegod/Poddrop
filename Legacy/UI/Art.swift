import AppKit
import Darwin
import MinpodKit

/// One instance per library snapshot, accessed on the app's serial worker.
final class LegacyArt {
    let store: PodStore
    let touch: TouchUSB.Connection?
    private let songs: [Track]
    private var loaded = false
    private var images = [UInt32: ClassicImage]()
    private var owners = [UInt64: UInt32]()
    private var albums = [FolderKey: UInt32]()
    private var missing = Set<UInt32>()
    private let cache = NSCache<NSNumber, CGImage>()

    init(_ library: Library, touch: TouchUSB.Connection? = nil) {
        self.touch = touch
        store = PodStore(library.device)
        songs = library.songs
        cache.countLimit = 200
        cache.totalCostLimit = 12 * 1024 * 1024
    }

    private func load() {
        loaded = true
        if touch == nil, let bytes = try? store.readArtworkIndex(),
           let records = try? ClassicArtwork.records(in: bytes) {
            for item in records where item.imageID != 0 {
                if images.updateValue(item, forKey: item.imageID) != nil { missing.insert(item.imageID) }
                if item.dbid != 0 { owners[item.dbid] = owners[item.dbid] == nil ? item.imageID : 0 }
            }
        }
        for song in songs where !song.album.isEmpty && (!song.albumArtist.isEmpty || !song.artist.isEmpty) {
            if let id = direct(song), albums[song.albumKey] == nil { albums[song.albumKey] = id }
        }
    }

    private func direct(_ song: Track) -> UInt32? {
        if song.artworkID != 0, (touch != nil || images[song.artworkID] != nil) { return song.artworkID }
        if let id = owners[song.dbid], id != 0 { return id }
        return nil
    }

    func fetch(_ rows: [[Track]]) -> [CGImage?] {
        if !loaded { load() }
        let ids = rows.map { tracks -> UInt32? in
            for song in tracks { if let id = direct(song) { return id } }
            return tracks.first.flatMap { albums[$0.albumKey] }
        }
        if let touch {
            let needed = Set(ids.compactMap { $0 }.filter { !missing.contains($0) && cache.object(forKey: NSNumber(value:$0)) == nil })
            if !needed.isEmpty, TouchUSB.connected() == [touch],
               let data = try? TouchMedia.read(["thumbs"] + needed.map { String($0) }), TouchUSB.connected() == [touch] {
                let found = TouchCovers.decode(data, requested: needed)
                for (id, image) in found { keep(image,id) }
                missing.formUnion(needed.subtracting(found.keys))
            }
        }
        return ids.map { id in
            guard let id, !missing.contains(id) else { return nil }
            if let hit = cache.object(forKey: NSNumber(value:id)) { return hit }
            guard let image = images[id] else { return nil }
            for (format,side) in PodStore.deviceCoverFormats {
                let slots = image.thumbnails.filter { $0.formatID == format }
                if slots.count == 1, let cg = Self.read(slots[0], side, root: store.device.mountPoint) {
                    keep(cg,id)
                    return cg
                }
            }
            missing.insert(id)
            return nil
        }
    }

    private func keep(_ image: CGImage, _ id: UInt32) {
        cache.setObject(image, forKey:NSNumber(value:id), cost:image.bytesPerRow * image.height)
    }

    static func read(_ slot: ClassicThumbnail, _ side: Int, root: URL) -> CGImage? {
        guard PodStore.deviceCoverFormats.contains(where:{ $0.id == slot.formatID && $0.side == side }) else { return nil }
        let length = side * (side == 55 ? 56 : side) * 2
        guard slot.size == length, slot.offset >= 0, slot.offset % Int64(length) == 0,
              (1...side).contains(slot.width), (1...side).contains(slot.height),
              (0...side-slot.width).contains(slot.hpad), (0...side-slot.height).contains(slot.vpad),
              slot.file.hasPrefix("F\(slot.formatID)_"),
              PodStore.deviceThumbnailName(slot.file)
        else { return nil }
        let flags = O_RDONLY | O_CLOEXEC | O_NOFOLLOW
        var fd = open(root.path, flags | O_DIRECTORY)
        guard fd >= 0 else { return nil }
        // Mojave has no O_NOFOLLOW_ANY. Validate each component at open time.
        for component in ["iPod_Control", "Artwork", slot.file] {
            let next = openat(fd,component,flags | (component == slot.file ? O_NONBLOCK : O_DIRECTORY))
            close(fd)
            guard next >= 0 else { return nil }
            fd = next
        }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd,&info) == 0, info.st_mode & S_IFMT == S_IFREG,
              slot.offset <= info.st_size - Int64(length) else { return nil }
        var bytes = Data(count:length)
        let n = bytes.withUnsafeMutableBytes { pread(fd,$0.baseAddress,length,slot.offset) }
        return n == length ? PodStore.decodeThumbnail(bytes,side:side) : nil
    }
}
