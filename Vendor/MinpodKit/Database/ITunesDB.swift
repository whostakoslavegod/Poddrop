import Foundation

/// High-level wrapper around a parsed iTunesDB chunk tree.
public final class ITunesDB {
    public let root: Chunk
    /// The raw bytes this DB was parsed from (used to validate round-trips).
    public let sourceBytes: [UInt8]

    public init(root: Chunk, sourceBytes: [UInt8]) {
        self.root = root
        self.sourceBytes = sourceBytes
    }

    public static func read(from device: IPodDevice) throws -> ITunesDB {
        let data = try Data(contentsOf: device.iTunesDBURL)
        return try parse(data)
    }

    public static func parse(_ data: Data) throws -> ITunesDB {
        let bytes = [UInt8](data)
        let root = try ChunkParser(bytes).parse()
        return ITunesDB(root: root, sourceBytes: bytes)
    }

    /// The mhsd dataset of a given type (1 = tracks, 2 = playlists, 3 = podcasts).
    public func dataset(type: UInt32) -> Chunk? {
        root.children.first { $0.magic == "mhsd" && $0.u32(at: 12) == type }
    }

    /// The track-list header (mhlt) inside the type-1 dataset.
    public var trackListHeader: Chunk? {
        dataset(type: 1)?.firstChild("mhlt")
    }

    public var trackChunks: [Chunk] {
        trackListHeader?.children.filter { $0.magic == "mhit" } ?? []
    }

    public var tracks: [Track] {
        trackChunks.map(Track.from(mhit:))
    }

    /// The first master/library playlist (kept for diagnostics).
    public var masterPlaylist: Chunk? { masterPlaylists.first }

    public var masterPlaylists: [Chunk] {
        root.children.filter { $0.magic == "mhsd" && [2,3].contains($0.u32(at: 12)) }
            .compactMap { $0.firstChild("mhlp") }
            .flatMap { $0.children.filter { $0.magic == "mhyp" && $0.u8(at: 0x14) == 1 } }
    }

    /// Build one audio record and append it to both views of the master library.
    public func insertTrack(id: UInt32, dbid: UInt64, meta: AudioMetadata, ipodPath: String,
                            artworkSize: UInt32? = nil) throws {
        guard let list = trackListHeader else { throw SyncError.noTrackTemplate }
        let masters = masterPlaylists
        guard !masters.isEmpty else { throw SyncError.noMasterPlaylist }
        let template = list.children.first ?? TrackBuilder.record("mhit", size: 584)
        let track = TrackBuilder.makeTrack(template: template, id: id, dbid: dbid,
                                          meta: meta, ipodPath: ipodPath, artworkSize: artworkSize)
        list.children.append(track)
        for master in masters {
            let item = TrackBuilder.record("mhip", size: master.firstChild("mhip")?.header.count ?? 76)
            let order = TrackBuilder.record("mhod", size: 24)
            order.setU32(at: 12, 100)
            let position = ByteWriter()
            let lastOrder = master.children.last(where: { $0.magic == "mhip" })?.firstChild("mhod")?.trailing
            if let lastOrder, lastOrder.count >= 4, le32(lastOrder, 0) < UInt32.max {
                position.appendUInt32(le32(lastOrder, 0) + 1)
            } else { position.appendUInt32(master.u32(at: 0x10)) }
            position.appendZeros(16)
            order.trailing = position.bytes
            item.setU32(at: 12, 1)
            item.setU32(at: 0x18, id)
            item.children.append(order)
            master.children.append(item)
            master.setU32(at: 0x10, master.u32(at: 0x10) + 1)
        }
    }

    /// One pass for an entire folder, including its appearances in user playlists.
    public func removeMusic(ids: Set<UInt32>) {
        trackListHeader?.children.removeAll { $0.magic == "mhit" && ids.contains($0.u32(at: 16)) }
        for playlist in root.descendants("mhyp") {
            let previous = playlist.children.count
            playlist.children.removeAll { $0.magic == "mhip" && $0.u32(at: 16) != 256 && ids.contains($0.u32(at: 24)) }
            guard playlist.children.count != previous else { continue }
            // Existing iTunes order keys are sparse. Removing a member doesn't change the other keys.
            playlist.setU32(at: 16, UInt32(playlist.children.filter { $0.magic == "mhip" }.count))
        }
    }

    /// Empty iTunesDBs can omit the browse indexes. Populate them before sorting.
    public func ensureIndexes() {
        for master in masterPlaylists {
            guard !master.children.contains(where: { $0.magic == "mhod" && $0.u32(at: 12) == 52 }) else { continue }
            var offset = master.children.firstIndex { $0.magic == "mhip" } ?? master.children.count
            for key: UInt8 in [3,4,5,7,18] {
                for kind: UInt32 in [52,53] {
                    let entry = TrackBuilder.record("mhod", size: 24)
                    entry.setU32(at: 12, kind)
                    entry.trailing = [key,0,0,0]
                    master.children.insert(entry, at: offset)
                    offset += 1
                }
            }
            master.setU32(at: 12, UInt32(offset))
        }
    }

    // MARK: Playlists

    public struct PlaylistInfo: Sendable, Identifiable {
        public let id: UInt64
        public let name: String
        public let trackIds: [UInt32]
    }

    /// The mhlp list headers that hold playlists (datasets that contain a
    /// master/library playlist — typically type 2 and type 3).
    private var playlistLists: [Chunk] {
        var out: [Chunk] = []
        for ds in root.children where ds.magic == "mhsd" {
            guard let mhlp = ds.children.first(where: { $0.magic == "mhlp" }) else { continue }
            if mhlp.children.contains(where: { pl in
                pl.magic == "mhyp" && pl.children.contains { $0.magic == "mhod" && $0.u32(at: 12) == 52 }
            }) { out.append(mhlp) }
        }
        return out
    }

    private func isMaster(_ mhyp: Chunk) -> Bool { mhyp.u8(at: 0x14) == 1 }
    private func playlistTitle(_ mhyp: Chunk) -> String {
        for m in mhyp.children where m.magic == "mhod" && m.u32(at: 12) == 1 {
            if let s = decodeMHODString(m) { return s }
        }
        return "Untitled"
    }

    /// User (non-master) playlists, read from the first playlist dataset.
    public var userPlaylists: [PlaylistInfo] {
        guard let mhlp = playlistLists.first else { return [] }
        return mhlp.children.filter { $0.magic == "mhyp" && !isMaster($0) }.map { pl in
            PlaylistInfo(id: pl.u64(at: 0x1C), name: playlistTitle(pl),
                         trackIds: pl.children.filter { $0.magic == "mhip" }.map { $0.u32(at: 0x18) })
        }
    }

    /// Regenerate the master playlist's sort/browse indices (mhod 52/53) so the
    /// iPod's Songs/Artists/Albums lists include current tracks. Must be called
    /// after inserting or removing tracks, before serialize.
    public func rebuildIndexes() {
        LibraryIndex.rebuild(self)
    }

    /// Serialize back to bytes (checksums applied separately).
    public func serialize() -> [UInt8] {
        ChunkSerializer().serialize(root)
    }

    /// True when re-serializing reproduces the source bytes exactly.
    public func roundTripsExactly() -> Bool {
        serialize() == sourceBytes
    }
}
