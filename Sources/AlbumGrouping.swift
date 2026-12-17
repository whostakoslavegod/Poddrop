import Foundation
import MinpodKit

struct GuestEdit: Identifiable, Equatable, Sendable {
    let track: Track
    let title: String
    var id: UInt32 { track.id }
}

struct SplitAlbum: Identifiable, Equatable, Sendable {
    let fingerprint: String
    let artist, title: String
    let tracks: [Track]
    let changes: [GuestEdit]
    let needsReview: Bool
    var id: UInt32 { tracks[0].id }
    var variants: Int { Set(tracks.map(\.artist)).count }
}

enum GuestCredits {
    static func key(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
    }

    private static let startsWithGuest = #"(?i)^(?:[\s,;&+/×]+(?:feat(?:uring)?\.?|ft\.?|with|при участии|совместно с|x|и)\s+|\s*[,;&+×]\s*|\s+/\s+|\s+\((?:feat(?:uring)?\.?|ft\.?)\s+)"#
    private static let endsWithMain = #"(?i)(?:\s*[,;&+×]\s*|\s+(?:x|with|и|/)\s+)$"#

    /// A separator is only meaningful next to a known, complete album artist.
    /// Never split the album artist itself at an ampersand or comma.
    static func guest(_ credit: String, main: String) -> String? {
        let cleaned = credit.trimmingCharacters(in: .whitespacesAndNewlines)
        let boundary = CharacterSet.whitespacesAndNewlines.union(.init(charactersIn: "\u{2060}\u{200B}"))
        if let match = cleaned.range(of: main, options: [.anchored, .caseInsensitive]) {
            let tail = String(cleaned[match.upperBound...])
            if let sep = tail.range(of: startsWithGuest, options: .regularExpression) {
                var name = String(tail[sep.upperBound...]).trimmingCharacters(in: boundary)
                if tail[sep].contains("("), name.last == ")" { name.removeLast() }
                return name.isEmpty ? nil : name
            }
        }
        if let match = cleaned.range(of: main, options: [.anchored, .backwards, .caseInsensitive]) {
            let head = String(cleaned[..<match.lowerBound])
            if let sep = head.range(of: endsWithMain, options: .regularExpression) {
                let name = String(head[..<sep.lowerBound]).trimmingCharacters(in: boundary)
                return name.isEmpty ? nil : name
            }
        }
        return nil
    }

    static func creditTitle(_ title: String, guest: String, explicit: Bool) -> String {
        let escaped = NSRegularExpression.escapedPattern(for: key(guest))
        let existing = #"(?:\(|\[|\bfeat(?:uring)?\.?\s+|\bft\.?\s+|\bwith\s+|\bисп\.\s*)\s*"# + escaped + #"(?=$|[\s\)\],;&])"#
        if key(title).range(of: existing, options: .regularExpression) != nil { return title }
        return title + (explicit ? " (feat. \(guest))" : " (исп. \(guest))")
    }

    static func inferredArtist(_ songs: [Track]) -> String? {
        var names = Set(songs.map(\.artist))
        for song in songs {
            if let match = song.artist.range(of: #"(?i)\s+(?:feat(?:uring)?\.?|ft\.?)\s+"#, options: .regularExpression) {
                names.insert(String(song.artist[..<match.lowerBound]))
            }
        }
        let allowed = names.filter { name in
            !name.isEmpty && songs.allSatisfy { key($0.artist) == key(name) || guest($0.artist, main: name) != nil }
        }
        guard Set(allowed.map(key)).count == 1 else { return nil }
        return allowed.sorted().first
    }

    static func propose(_ tracks: [Track], fingerprint: String, additionalReview: Bool) -> SplitAlbum? {
        guard tracks.count > 1, let first = tracks.first,
              !key(first.album).isEmpty, Set(tracks.map(\.artist)).count > 1,
              tracks.allSatisfy({ $0.album == first.album && !key($0.artist).isEmpty && !key($0.title).isEmpty }) else { return nil }
        let credits = tracks.map(\.albumArtist).filter { !key($0).isEmpty }
        guard Set(credits.map(key)).count <= 1,
              let name = (credits.first ?? inferredArtist(tracks))?.trimmingCharacters(in: .whitespacesAndNewlines),
              !["", "va", "v.a.", "various", "various artists", "разные исполнители", "разные артисты",
                "сборник", "unknown", "unknown artist", "без исполнителя"].contains(key(name)) else { return nil }
        var changes = [GuestEdit]()
        var review = additionalReview || credits.count != tracks.count
        var recognized = 0
        for song in tracks {
            var title = song.title
            if key(song.artist) == key(name) {
                recognized += 1
            } else if let other = guest(song.artist, main: name) {
                title = creditTitle(title, guest: other, explicit: true)
                recognized += 1
            } else {
                // A different performer on the same release is not necessarily a guest.
                // Keep the entire credit, and require explicit, individual selection.
                review = true
                title = creditTitle(title, guest: song.artist, explicit: false)
            }
            if song.artist != name || song.albumArtist != name || song.title != title {
                changes.append(GuestEdit(track: song, title: title))
            }
        }
        guard !changes.isEmpty, recognized > 0, recognized * 2 >= tracks.count else { return nil }
        return SplitAlbum(fingerprint: fingerprint, artist: name, title: first.album, tracks: tracks,
                          changes: changes, needsReview: review)
    }
}

private struct ReleaseGroup: Hashable {
    let album: String
    let albumID: UInt32
    let artist: String
    let year: UInt32
    let image: UInt32
}

extension PodStore {
    private func splitAlbums(_ db: ITunesDB, fingerprint: String) throws -> [SplitAlbum] {
        let records = Dictionary(uniqueKeysWithValues: db.trackChunks.map { ($0.u32(at: 16), $0) })
        let songs = db.tracks.filter { $0.isSong && !$0.album.isEmpty }
        // Some untagged imports have distinct album IDs for individual credits. A common
        // artwork link, exact title, year and verifiable artist provide a review-only fallback.
        var groups = [ReleaseGroup: [Track]]()
        let taggedAlbums = Set(songs.compactMap { song -> UInt32? in
            guard !song.albumArtist.isEmpty else { return nil }
            return records[song.id]?.u32(at: 0x120)
        })
        let imageAlbums = Dictionary(grouping: songs.filter { $0.albumArtist.isEmpty }) { song in
            ReleaseGroup(album: song.album, albumID: 0, artist: "", year: song.year, image: records[song.id]?.u32(at: 0x160) ?? 0)
        }.mapValues { tracks in Set(tracks.compactMap { records[$0.id]?.u32(at: 0x120) }) }
        for song in songs {
            guard let t = records[song.id] else { throw PodError.changed }
            let albumID = t.u32(at: 0x120)
            let image = t.u32(at: 0x160)
            let picture = ReleaseGroup(album: song.album, albumID: 0, artist: "", year: song.year, image: image)
            let byPicture = song.albumArtist.isEmpty && image != 0 &&
                (albumID == 0 || (!taggedAlbums.contains(albumID) && (imageAlbums[picture]?.count ?? 0) > 1))
            let key = ReleaseGroup(album: song.album, albumID: byPicture ? 0 : albumID,
                                   artist: albumID == 0 ? GuestCredits.key(song.albumArtist) : "",
                                   year: byPicture || albumID == 0 ? song.year : 0,
                                   image: byPicture ? image : 0)
            groups[key, default: []].append(song)
        }
        var proposals = [SplitAlbum]()
        for (group, songs) in groups {
            try checkPodCancellation()
            guard songs.count > 1, songs.allSatisfy({ records[$0.id]?.u8(at: 0x1E) == 0 }) else { continue }
            let sorted = songs.sorted { a,b in
                let discA = records[a.id]?.u32(at: 0x5C) ?? 0, discB = records[b.id]?.u32(at: 0x5C) ?? 0
                if discA != discB { return discA < discB }
                if a.trackNumber != b.trackNumber { return a.trackNumber < b.trackNumber }
                return a.id < b.id
            }
            let positions = songs.filter { $0.trackNumber > 0 }.map { UInt64(records[$0.id]?.u32(at: 0x5C) ?? 0) << 32 | UInt64($0.trackNumber) }
            let overlaps = Set(positions).count != positions.count
            if overlaps && group.albumID == 0 && group.artist.isEmpty { continue }
            let review = overlaps || Set(songs.map(\.year).filter { $0 > 0 }).count > 1
            if let proposal = GuestCredits.propose(sorted, fingerprint: fingerprint, additionalReview: review) {
                proposals.append(proposal)
            }
        }
        return proposals.sorted { a,b in
            if a.needsReview != b.needsReview { return !a.needsReview }
            let comparison = a.artist.localizedStandardCompare(b.artist)
            if comparison != .orderedSame { return comparison == .orderedAscending }
            let album = a.title.localizedStandardCompare(b.title)
            return album == .orderedSame ? a.id < b.id : album == .orderedAscending
        }
    }

    func splitAlbums(in library: Library, progress: ProgressText) throws -> [SplitAlbum] {
        guard deviceBody.supportsGrouping else { throw PodError.invalid }
        progress(tr("Ищу альбомы с разными исполнителями…", "Finding albums with different track artists…"))
        let db = try editable(library)
        let groups = try splitAlbums(db, fingerprint: library.fingerprint)
        guard try Self.digest(currentBytes()) == library.fingerprint else { throw PodError.changed }
        return groups
    }

    func groupAlbums(_ groups: [SplitAlbum], in library: Library, progress: ProgressText) throws -> Report {
        guard deviceBody.supportsGrouping else { throw PodError.invalid }
        guard !groups.isEmpty, Set(groups.map(\.id)).count == groups.count else { throw PodError.changed }
        progress(tr("Сверяю альбомы перед объединением…", "Checking albums before grouping…"))
        let db = try editable(library)
        let valid = try splitAlbums(db, fingerprint: library.fingerprint)
        let byID = Dictionary(uniqueKeysWithValues: valid.map { ($0.id, $0) })
        let records = Dictionary(uniqueKeysWithValues: db.trackChunks.map { ($0.u32(at: 16), $0) })
        var edited = Set<UInt32>()
        for group in groups {
            try checkPodCancellation()
            guard byID[group.id] == group else { throw PodError.changed }
            // Use the canonical sort-as string of the plain artist when available.
            let plain = group.tracks.first { $0.artist == group.artist }.flatMap { records[$0.id] }
            let sortAlbumArtist = group.tracks.compactMap { records[$0.id]?.musicText(29) }.first
            let sortArtist = plain?.musicText(23) ?? sortAlbumArtist
            let sortAlbum = plain?.musicText(28) ?? group.tracks.compactMap { records[$0.id]?.musicText(28) }.first
            let changes = Dictionary(uniqueKeysWithValues: group.changes.map { ($0.id, $0) })
            for song in group.tracks {
                guard let track = records[song.id] else { throw PodError.changed }
                // Include the complete release in the artist index splice, even if an
                // unchanged lead vocal was separated by another album in the old index.
                edited.insert(song.id)
                if let change = changes[song.id] {
                    if change.title != song.title {
                        try track.replaceMusicText(1, with: change.title)
                        try track.replaceMusicText(27, with: nil)
                    }
                    try track.replaceMusicText(4, with: group.artist)
                    try track.replaceMusicText(22, with: group.artist)
                }
                for (field, value) in [(UInt32(23), sortArtist), (28, sortAlbum), (29, sortAlbumArtist)]
                    where track.musicText(field) != value {
                    try track.replaceMusicText(field, with: value)
                }
            }
        }
        guard !edited.isEmpty else { throw PodError.changed }
        progress(tr("Обновляю список артистов и альбомов…", "Updating artist and album indexes…"))
        let backup = try saveOriginal(db)
        let warnings = try commit(db, to: backup, edited: edited)
        let count = groups.reduce(0) { $0 + $1.changes.count }
        let summary = "\(albumCount(groups.count)), \(songCount(count))"
        return Report(text: tr("Дубли объединены (\(summary))", "Grouped \(albumCount(groups.count)) (\(songCount(count)))"), details: warnings)
    }
}
