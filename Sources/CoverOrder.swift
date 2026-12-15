import Foundation
import MinpodKit

/// Apple's Classic guide describes Cover Flow as alphabetical by artist.
/// MHOD 52 / 5 is the device's artist order, including its locale and sort tags.
/// It is a proxy for the firmware's carousel, not a list of physical ITHMB slots.
enum CoverOrder {
    private static var invalid: PodError { PodError(tr("Не удалось проверить порядок исполнителей в главном плейлисте iPod.", "Couldn’t verify the artist order in the iPod’s main playlist.")) }

    static func images(in db: ITunesDB) throws -> [UInt32] {
        let songs = db.tracks.filter(\.isSong)
        var tracks = [UInt32: UInt32]()
        for record in db.trackChunks {
            let id = record.u32(at: 16)
            guard id != 0, tracks.updateValue(record.u32(at: 0x160), forKey: id) == nil else { throw invalid }
        }
        let music = Set(songs.map(\.id))
        var order: [UInt32]?
        for master in db.masterPlaylists {
            let members = master.children.filter { $0.magic == "mhip" }.map { $0.u32(at: 24) }
            guard members.count == tracks.count, master.u32(at: 16) == members.count,
                  Set(members) == Set(tracks.keys) else { throw invalid }

            var found = false
            for index in master.children where index.magic == "mhod" && index.u32(at: 12) == 52 {
                let bytes = index.trailing
                guard bytes.count >= 4 else { throw invalid }
                func word(_ offset: Int) -> Int {
                    Int(bytes[offset]) | Int(bytes[offset+1]) << 8 |
                    Int(bytes[offset+2]) << 16 | Int(bytes[offset+3]) << 24
                }
                guard word(0) == 5 else { continue }
                guard !found, bytes.count == 48 + 4 * members.count,
                      word(4) == members.count else { throw invalid }
                found = true

                // Index values are zero-based positions in this playlist's MHIPs.
                // Neither the physical MHIT order nor the other master is interchangeable.
                var used = [Bool](repeating: false, count: members.count)
                var ordered = [UInt32]()
                for i in members.indices {
                    let slot = word(48 + 4 * i)
                    guard slot < members.count, !used[slot] else { throw invalid }
                    used[slot] = true
                    ordered.append(members[slot])
                }
                if let order, order != ordered { throw invalid }
                order = ordered
            }
        }

        // Some new or synthetic libraries have no browse index yet. Reconstruct
        // a deterministic artist/album order only for a missing (never malformed) index.
        if order == nil {
            order = songs.sorted { a, b in
                let artist = a.artist.localizedStandardCompare(b.artist)
                if artist != .orderedSame { return artist == .orderedAscending }
                let album = a.album.localizedStandardCompare(b.album)
                if album != .orderedSame { return album == .orderedAscending }
                if a.trackNumber != b.trackNumber { return a.trackNumber < b.trackNumber }
                return a.id < b.id
            }.map(\.id)
        }

        var seen = Set<UInt32>()
        return (order ?? []).compactMap { id in
            guard music.contains(id), let link = tracks[id], link != 0,
                  seen.insert(link).inserted else { return nil }
            return link
        }
    }
}
