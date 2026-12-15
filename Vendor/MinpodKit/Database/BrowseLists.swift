import Foundation

public extension ITunesDB {
    /// Call after the last insertion/deletion and before serializing the database.
    /// Only maintain the optional tables the device already uses.
    func updateBrowseLists() throws {
        try updateBrowseLists(originals: [:])
    }

    internal func updateBrowseLists(originals: [UInt32: Chunk]) throws {
        let tables = try BrowseTable.allCases.compactMap { kind -> (BrowseTable, Chunk)? in
            let sets = root.children.filter { $0.magic == "mhsd" && $0.u32(at: 12) == kind.rawValue }
            guard let dataset = sets.first else { return nil }
            guard sets.count == 1, dataset.children.count == 1,
                  let list = dataset.firstChild(kind.listMagic), !list.hasTotalLen else {
                throw BrowseError.invalid(kind.listMagic)
            }
            return (kind, list)
        }
        guard !tables.isEmpty else { return }
        guard let tracks = trackListHeader, tracks.children.allSatisfy({ $0.magic == "mhit" }) else {
            throw BrowseError.invalid("mhlt")
        }
        // Validate both tables before changing either one.
        let edits = try tables.map { try $0.0.plan(list: $0.1, tracks: tracks.children, originals: originals) }
        for edit in edits { edit() }
    }
}

private enum BrowseError: LocalizedError {
    case invalid(String)
    var errorDescription: String? {
        switch self {
        case .invalid(let tag): return "Не удалось проверить структуру \(tag) в медиатеке iPod."
        }
    }
}

private struct BrowseName: Hashable {
    let title: String
    let albumArtist: String
}

private enum BrowseTable: UInt32, CaseIterable {
    case albums = 4, artists = 8

    var listMagic: String { self == .albums ? "mhla" : "mhli" }
    var itemMagic: String { self == .albums ? "mhia" : "mhii" }
    var link: Int { self == .albums ? 0x120 : 0x1E0 }
    var titleType: UInt32 { self == .albums ? 200 : 300 }

    private func name(_ item: Chunk) -> BrowseName {
        func text(_ type: UInt32) -> String {
            guard let field = item.children.first(where: { $0.magic == "mhod" && $0.u32(at: 12) == type })
            else { return "" }
            return decodeMHODString(field) ?? ""
        }
        guard item.magic == "mhit" else {
            return BrowseName(title: text(titleType), albumArtist: self == .albums ? text(201) : "")
        }
        let artist = text(MHODType.artist.rawValue)
        if self == .artists { return BrowseName(title: artist, albumArtist: "") }
        let albumArtist = text(MHODType.albumArtist.rawValue)
        let fallback = item.u8(at: 0x1E) == 1 ? "" : artist
        return BrowseName(title: text(MHODType.album.rawValue),
                          albumArtist: albumArtist.isEmpty ? fallback : albumArtist)
    }

    private func newItem(_ key: BrowseName, id: UInt32, persistentID: UInt64) -> Chunk {
        func text(_ type: UInt32, _ value: String) -> Chunk {
            let object = TrackBuilder.makeStringMHOD(type: .title, value)
            object.setU32(at: 12, type)
            return object
        }
        var fields = [text(titleType, key.title)]
        if !key.albumArtist.isEmpty { fields.append(text(201, key.albumArtist)) }
        let length = self == .albums ? 88 : 80
        let item = Chunk(magic: itemMagic, header: Array(itemMagic.utf8) + Array(repeating: 0, count: length - 4),
                         children: fields, trailing: [], hasTotalLen: true)
        item.setU32(at: 4, UInt32(length))
        item.setU32(at: 12, UInt32(fields.count))
        item.setU32(at: 16, id)
        item.setU64(at: 20, persistentID)
        item.setU32(at: 28, 2)
        return item
    }

    func plan(list: Chunk, tracks: [Chunk], originals: [UInt32: Chunk]) throws -> () -> Void {
        var ids = Set<UInt32>()
        var persistentIDs = Set<UInt64>()
        for entry in list.children {
            let id = entry.u32(at: 16)
            guard entry.magic == itemMagic, entry.header.count >= 28,
                  id != 0, ids.insert(id).inserted else { throw BrowseError.invalid(itemMagic) }
            persistentIDs.insert(entry.u64(at: 20))
        }

        // Original links take priority over derived names. For example, two
        // releases can have identical tags but different persistent IDs.
        var referenced = Set<UInt32>()
        var superseded = Set<UInt32>()
        var lookup = [BrowseName: UInt32]()
        var pending = [(Chunk, BrowseName)]()
        for track in tracks {
            guard track.header.count >= link + 4 else { throw BrowseError.invalid("mhit") }
            let id = track.u32(at: link)
            let key = name(track)
            // A valid old ID still points to the former artist/release if its
            // name changed. Reuse an existing target row before allocating one.
            let renamed = originals[track.u32(at: 16)].map { name($0) != key } ?? false
            if ids.contains(id) && !renamed {
                referenced.insert(id)
                if lookup[key] == nil { lookup[key] = id }
            } else if renamed || originals.isEmpty {
                if renamed { superseded.insert(id) }
                pending.append((track, key))
            }
        }
        for entry in list.children {
            let key = name(entry)
            if lookup[key] == nil { lookup[key] = entry.u32(at: 16) }
        }

        var next = ids.max() ?? 0
        var additions = [Chunk]()
        var links = [(Chunk, UInt32)]()
        for (track, key) in pending {
            if key.title.isEmpty {
                links.append((track, 0))
                continue
            }
            let id: UInt32
            if let existing = lookup[key] {
                id = existing
            } else {
                repeat { next = next == .max ? 1 : next + 1 } while !ids.insert(next).inserted
                id = next
                lookup[key] = id
                var persistent: UInt64
                repeat { persistent = UInt64.random(in: 1...UInt64.max) }
                while !persistentIDs.insert(persistent).inserted
                additions.append(newItem(key, id: id, persistentID: persistent))
            }
            referenced.insert(id)
            links.append((track, id))
        }
        return {
            list.children.removeAll {
                let id = $0.u32(at: 16)
                return !referenced.contains(id) && (originals.isEmpty || superseded.contains(id))
            }
            list.children.append(contentsOf: additions)
            for (track, id) in links { track.setU32(at: link, id) }
        }
    }
}
