import Foundation

public extension ITunesDB {
    /// Metadata-only edit. Keep playlist membership and the hardware's order
    /// for all unaffected entries, even if the two masters use different slots.
    /// Include the entire selected album so index 5 can place it as one block.
    func refreshEditedIndexes(previous: ITunesDB, changedTrackIDs: Set<UInt32>) throws {
        guard !changedTrackIDs.isEmpty else { return }
        let before = previous.trackChunks, after = trackChunks
        guard previous !== self, before.count == after.count,
              previous.masterPlaylists.map(\.members) == masterPlaylists.map(\.members) else {
            throw IndexFormat.invalid
        }
        var originals = [UInt32: Chunk]()
        var moved = [UInt32: Set<UInt32>]()
        for (old, new) in zip(before, after) {
            let id = new.u32(at: 16)
            guard old.u32(at: 16) == id else { throw IndexFormat.invalid }
            guard changedTrackIDs.contains(id) else { continue }
            originals[id] = old
            let a = SortFields(old), b = SortFields(new)
            if a.title != b.title {
                moved[3, default: []].insert(id)
                moved[31, default: []].insert(id)
            }
            if a.artist != b.artist || a.release.artist != b.release.artist {
                moved[5, default: []].insert(id)
                moved[7, default: []].insert(id)
            }
            if a.explicitAlbumArtist != b.explicitAlbumArtist { moved[35, default: []].insert(id) }
            if a.albumArtist != b.albumArtist { moved[36, default: []].insert(id) }
        }
        guard originals.count == changedTrackIDs.count else { throw IndexFormat.invalid }
        try updateBrowseLists(originals: originals)
        try preserveBrowseOrder(previous: previous, moved: moved, selected: changedTrackIDs)
    }

    /// Keep the device's existing collation. Index 52 contains positions in
    /// *this master's* mhip sequence, which need not match mhit or the other master.
    func preserveBrowseOrder(previous: ITunesDB) throws {
        try preserveBrowseOrder(previous: previous, moved: [:], selected: [])
    }

    private func preserveBrowseOrder(previous: ITunesDB, moved: [UInt32: Set<UInt32>],
                                     selected: Set<UInt32>) throws {
        let before = previous.masterPlaylists, after = masterPlaylists
        guard !before.isEmpty, before.count == after.count else { throw IndexFormat.invalid }
        let missing = before.allSatisfy { $0.browseObjects(52).isEmpty && $0.browseObjects(53).isEmpty }
        // Unsigned catalogs on older click-wheel players can rely entirely on
        // the master playlist. Don't add modern jump tables to these files.
        // Still check every member and reject orphaned or malformed indexes.
        let indexless = missing && previous.root.u16(at: 0x30) == 0
        if !indexless && previous.trackChunks.isEmpty && missing {
            ensureIndexes()
            rebuildIndexes()
            return
        }

        var records = [UInt32: Chunk]()
        for track in trackChunks {
            guard records.updateValue(track, forKey: track.u32(at: 16)) == nil else { throw IndexFormat.invalid }
        }
        var cache = [UInt32: SortFields]()
        var changes = [(Chunk, [UInt8])]()
        for (old, new) in zip(before, after) {
            let oldIDs = old.members, newIDs = new.members
            let oldSet = Set(oldIDs)
            guard old.u64(at: 28) == new.u64(at: 28), oldSet.count == oldIDs.count,
                  newIDs.count == records.count, Set(newIDs) == Set(records.keys) else { throw IndexFormat.invalid }
            let locations = Dictionary(uniqueKeysWithValues: newIDs.enumerated().map { ($1, $0) })
            let remap = oldIDs.map { locations[$0] }
            let added = newIDs.indices.filter { !oldSet.contains(newIDs[$0]) }
            func fields(_ slot: Int) -> SortFields {
                let id = newIDs[slot]
                if let found = cache[id] { return found }
                // Membership in records was checked above, including the case of reordered masters.
                let result = SortFields(records[id]!)
                cache[id] = result
                return result
            }
            let oldIndexes = try old.browseMap(52), newIndexes = try new.browseMap(52)
            let oldJumps = try old.browseMap(53), newJumps = try new.browseMap(53)
            guard oldIndexes.keys == newIndexes.keys, oldJumps.keys == newJumps.keys,
                  oldJumps.keys.allSatisfy({ oldIndexes[$0] != nil }) else { throw IndexFormat.invalid }
            for (key, original) in oldIndexes {
                let sort = BrowseSort(key: key, fields: fields, editing: !selected.isEmpty)
                var mapping = remap, insertions = added
                var blocks = [Int: [Int]]()
                if let edits = moved[key] {
                    // For a metadata edit old and new MHIP sequences are equal.
                    if key == 5 {
                        let slots = newIDs.indices.filter { selected.contains(newIDs[$0]) }
                            .sorted { newIDs[$0] < newIDs[$1] }
                        let groups = Dictionary(grouping: slots) { fields($0).release }
                        for group in groups.values where group.contains(where: { edits.contains(newIDs[$0]) }) {
                            let sorted = group.sorted(by: sort.trackPrecedes)
                            // Reuse a plain credit's original position and jump section.
                            // Otherwise merge one representative for the whole release.
                            let keep = sorted.first { !edits.contains(newIDs[$0]) }
                            for slot in sorted where slot != keep { mapping[slot] = nil }
                            let anchor = keep ?? sorted[0]
                            if keep == nil { insertions.append(anchor) }
                            blocks[anchor] = sorted
                        }
                    } else {
                        for i in newIDs.indices where edits.contains(newIDs[i]) {
                            mapping[i] = nil
                            insertions.append(i)
                        }
                    }
                    // Keep equal sort keys deterministic across different MHIP sequences.
                    insertions.sort { newIDs[$0] < newIDs[$1] }
                }
                let result = try sort.update(index: original.trailing, jump: oldJumps[key]?.trailing,
                                             remap: mapping, added: insertions, total: newIDs.count,
                                             blocks: blocks)
                if !selected.isEmpty && moved[key] == nil { continue }
                changes.append((newIndexes[key]!, result.index))
                if let target = newJumps[key], let bytes = result.jump { changes.append((target, bytes)) }
            }
        }
        guard indexless || !changes.isEmpty else { throw IndexFormat.invalid }
        for (chunk, bytes) in changes { chunk.trailing = bytes }
    }
}

private enum IndexFormat: LocalizedError {
    case invalid
    var errorDescription: String? { "Не удалось проверить индексы главного плейлиста iPod. Запись остановлена." }
}

private extension Chunk {
    var members: [UInt32] { children.filter { $0.magic == "mhip" }.map { $0.u32(at: 24) } }
    func browseObjects(_ type: UInt32) -> [Chunk] {
        children.filter { $0.magic == "mhod" && $0.u32(at: 12) == type }
    }
    func browseMap(_ type: UInt32) throws -> [UInt32: Chunk] {
        var map = [UInt32: Chunk]()
        for object in browseObjects(type) {
            guard object.trailing.count >= 4,
                  map.updateValue(object, forKey: le32(object.trailing, 0)) == nil else { throw IndexFormat.invalid }
        }
        return map
    }
}

private struct SortFields {
    struct Release: Hashable {
        let artist, album: String
        let id: UInt32
    }
    let release: Release
    let title, artist, album, albumArtist, explicitAlbumArtist, genre, composer: String
    let disc, number: UInt32

    init(_ track: Chunk) {
        func first(_ types: UInt32...) -> String {
            for type in types {
                if let item = track.children.first(where: { $0.magic == "mhod" && $0.u32(at: 12) == type }),
                   let value = decodeMHODString(item), !value.isEmpty { return value }
            }
            return ""
        }
        release = Release(artist: first(4), album: first(3), id: track.u32(at: 0x120))
        title = first(27, 1)
        album = first(28, 3)
        artist = first(23, 4)
        albumArtist = first(29, 22, 23, 4)
        explicitAlbumArtist = first(29, 22)
        genre = first(5)
        composer = first(30, 12)
        disc = track.u32(at: 0x5C)
        number = track.u32(at: 0x2C)
    }

    func primary(_ key: UInt32, editing: Bool) -> String {
        switch key {
        case 3, 31: return title
        case 4: return album
        case 5: return artist
        case 7: return genre
        case 18: return composer
        // On the Classic, 35 groups missing album credits together while 36
        // falls back to artist. Keep the existing import policy independent.
        case 35: return editing ? explicitAlbumArtist : albumArtist
        case 36: return editing ? albumArtist : artist
        default: return ""
        }
    }
}

private struct BrowseSort {
    let key: UInt32
    let fields: (Int) -> SortFields
    let editing: Bool
    private static let locale = Locale(identifier: "en_US")

    private func compare(_ a: String, _ b: String) -> ComparisonResult {
        if a == b { return .orderedSame }
        if a.isEmpty || b.isEmpty { return a.isEmpty ? .orderedDescending : .orderedAscending }
        return a.compare(b, options: [.caseInsensitive, .diacriticInsensitive, .numeric], locale: Self.locale)
    }

    private func precedes(_ slot: Int, _ other: Int) -> Bool {
        let a = fields(slot), b = fields(other)
        var result = compare(a.primary(key, editing: editing), b.primary(key, editing: editing))
        if key != 3 && key != 31 {
            if result == .orderedSame && key == 7 { result = compare(a.artist, b.artist) }
            if result == .orderedSame { result = compare(a.album, b.album) }
            if result == .orderedSame { return trackPrecedes(slot, other) }
        }
        return result == .orderedAscending
    }

    // Merge only new slots. Invisible device-specific tie breakers on existing
    // tracks cannot be reconstructed, so never re-sort the original subsequence.
    private func merge(_ kept: ArraySlice<Int>, _ new: [Int]) -> [Int] {
        guard !new.isEmpty else { return Array(kept) }
        guard [3, 4, 5, 7, 18, 31, 35, 36].contains(key) else { return Array(kept) + new }
        var out = [Int]()
        out.reserveCapacity(kept.count + new.count)
        var start = kept.startIndex
        for slot in new.sorted(by: precedes) {
            var lo = start, hi = kept.endIndex
            while lo < hi {
                let mid = lo + (hi - lo) / 2
                if precedes(slot, kept[mid]) { hi = mid } else { lo = mid + 1 }
            }
            out.append(contentsOf: kept[start..<lo])
            out.append(slot)
            start = lo
        }
        out.append(contentsOf: kept[start...])
        return out
    }

    private func section(_ slot: Int, latin: Bool) -> UInt32 {
        let name = fields(slot).primary(key, editing: editing)
        let text = latin ? name.folding(options: .diacriticInsensitive, locale: Self.locale) : name
        for scalar in text.unicodeScalars {
            if CharacterSet.decimalDigits.contains(scalar) { return 48 }
            guard CharacterSet.letters.contains(scalar) else { continue }
            guard let code = String(scalar).uppercased().utf16.first else { break }
            if latin && !(65...90).contains(code) { return 48 }
            return UInt32(code)
        }
        return latin ? 0 : 48
    }

    func trackPrecedes(_ x: Int, _ y: Int) -> Bool {
        let a = fields(x), b = fields(y)
        if a.disc != b.disc { return a.disc < b.disc }
        if a.number != b.number { return a.number < b.number }
        return compare(a.title, b.title) == .orderedAscending
    }

    func update(index: [UInt8], jump: [UInt8]?, remap: [Int?], added: [Int], total: Int, blocks: [Int: [Int]])
        throws -> (index: [UInt8], jump: [UInt8]?) {
        guard index.count == 48 + 4 * remap.count, Int(le32(index, 4)) == remap.count else {
            throw IndexFormat.invalid
        }
        var seen = Array(repeating: false, count: remap.count)
        var retained = [Int]()
        var prefix = [0] // prefix[i] is the number of survivors before old sorted offset i.
        for i in remap.indices {
            let old = Int(le32(index, 48 + 4 * i))
            guard old < remap.count, !seen[old] else { throw IndexFormat.invalid }
            seen[old] = true
            if let slot = remap[old] { retained.append(slot) }
            prefix.append(retained.count)
        }
        let output = ByteWriter(capacity: 48 + total * 4)
        output.append(Array(index.prefix(48)))
        output.patchUInt32(at: 4, value: UInt32(total))
        var emitted = 0
        func emit(_ slots: [Int]) {
            for slot in slots {
                if let group = blocks[slot] {
                    for member in group { output.appendUInt32(UInt32(member)) }
                    emitted += group.count
                } else {
                    output.appendUInt32(UInt32(slot))
                    emitted += 1
                }
            }
        }
        guard let jump else {
            emit(merge(retained[...], added))
            guard emitted == total else { throw IndexFormat.invalid }
            return (output.bytes, nil)
        }

        guard jump.count >= 16, jump.count == 16 + 12 * Int(le32(jump, 4)) else { throw IndexFormat.invalid }
        var sections = [(letter: UInt32, range: Range<Int>)]()
        var cursor = 0
        for pos in stride(from: 16, to: jump.count, by: 12) {
            let end = cursor + Int(le32(jump, pos + 8))
            guard Int(le32(jump, pos + 4)) == cursor, end <= remap.count else { throw IndexFormat.invalid }
            sections.append((le32(jump, pos), prefix[cursor]..<prefix[end]))
            cursor = end
        }
        guard cursor == remap.count else { throw IndexFormat.invalid }

        // On a Latin iPod the final '0' holds digits and other scripts. A
        // separate NUL section follows it for blank values. Some databases
        // instead have native alphabet sections, including Cyrillic.
        let latin = sections.allSatisfy { $0.letter == 0 || $0.letter == 48 || (65...90).contains($0.letter) }
        var buckets = Dictionary(grouping: added) { section($0, latin: latin) }
        let existing = Set(sections.map(\.letter))
        func rank(_ letter: UInt32) -> UInt32 {
            if letter == 0 { return .max }
            if letter == 48 && latin { return .max - 1 }
            return letter
        }
        let extra = buckets.keys.filter { !existing.contains($0) }.sorted { rank($0) < rank($1) }
        let table = ByteWriter()
        table.append(Array(jump.prefix(16)))
        func writeSection(_ letter: UInt32, _ range: Range<Int>) {
            let slots = merge(retained[range], buckets.removeValue(forKey: letter) ?? [])
            guard !slots.isEmpty else { return }
            table.appendUInt32(letter)
            table.appendUInt32(UInt32(emitted))
            let start = emitted
            emit(slots)
            table.appendUInt32(UInt32(emitted - start))
        }
        var next = 0
        for section in sections {
            while next < extra.count && rank(extra[next]) < rank(section.letter) {
                writeSection(extra[next], 0..<0)
                next += 1
            }
            writeSection(section.letter, section.range)
        }
        for letter in extra[next...] { writeSection(letter, 0..<0) }
        guard emitted == total else { throw IndexFormat.invalid }
        table.patchUInt32(at: 4, value: UInt32((table.count - 16) / 12))
        return (output.bytes, table.bytes)
    }
}
