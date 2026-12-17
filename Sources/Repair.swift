import Foundation
import MinpodKit

extension PodStore {
    /// Resolve each album once, then publish all changes in one undoable operation.
    func repair(_ issues: [ArtworkIssue], in library: Library, online: Bool, image: URL? = nil,
                progress: ProgressText) async throws -> Report {
        guard deviceBody.supportsArtworkRepair else { throw PodError.invalid }
        guard !issues.isEmpty else { throw PodError.changed }
        let db = try editable(library)
        let tracks = Dictionary(uniqueKeysWithValues: db.trackChunks.map { ($0.u32(at: 16), $0) })
        var fixed = 0
        var details = [String]()
        var covers = [UInt64: Data]()
        let manual = image.flatMap(LocalCovers.image)
        if image != nil && (manual == nil || issues.count != 1) { throw PodError(tr("Не удалось прочитать картинку. Выберите один JPEG или PNG для одного альбома.", "Couldn’t read the image. Choose a single JPEG or PNG file for one album.")) }
        var records: [ClassicImage] = []
        if issues.contains(where: { $0.reusable != nil }) {
            let folder = device.controlDir.appendingPathComponent("Artwork")
            try directory(folder)
            let file = folder.appendingPathComponent("ArtworkDB")
            guard try size(file) <= 128 * 1024 * 1024 else { throw PodError.file }
            records = try ClassicArtwork.records(in: Data(contentsOf: file))
        }
        let fresh = Set(library.songs)
        for (i, issue) in issues.enumerated() {
            try Task.checkCancellation()
            progress(tr("Ищу обложку «\(issue.title)» (\(i+1) из \(issues.count))", "Finding artwork for “\(issue.title)” (\(i+1) of \(issues.count))"))
            guard issue.songs.allSatisfy(fresh.contains), issue.affected.allSatisfy(fresh.contains) else { throw PodError.changed }
            // Reuse a known good reference including its working miniatures.
            if manual == nil, let good = issue.reusable, records.contains(good),
               try recoverArtwork(issue) != nil {
                for song in issue.affected {
                    guard let track = tracks[song.id] else { throw PodError.changed }
                    try ClassicArtwork.link(imageID: good.imageID, originalSize: good.originalSize, to: track)
                }
                fixed += 1
                continue
            }
            var found = manual
            if found == nil, issue.recoverable { found = try recoverArtwork(issue) }
            for song in issue.songs where found == nil {
                try Task.checkCancellation()
                guard let url = try? songURL(song.ipodPath), fm.fileExists(atPath: url.path) else { continue }
                if let raw = await AudioMetadata.read(url: url).artworkData, ClassicArtwork.canDecode(raw) { found = raw }
            }
            var reason = tr("нет локальной обложки", "no local artwork")
            let key = ReleaseKey(issue.artist, issue.title)
            if found == nil && !issue.recoverable && online && key.searchable {
                let songs = issue.songs.map { CoverSong($0.title, $0.lengthMS) }
                do {
                    found = try await CoverSearch.shared.lookup(key, songs: songs)
                    reason = tr("нет однозначного совпадения", "no clear match")
                } catch {
                    try Task.checkCancellation()
                    reason = error.localizedDescription
                }
            }
            guard let found else {
                details.append("\(issue.artist) – \(issue.title) (\(reason))")
                continue
            }
            for song in issue.affected { covers[song.dbid] = found }
            fixed += 1
        }
        try Task.checkCancellation()
        guard fixed > 0 else { return Report(text: tr("Подходящих обложек нет", "No matching artwork found"), details: details) }
        progress(tr("Записываю обложки…", "Saving artwork…"))
        let folder = try saveOriginal(db)
        details += try commit(db, to: folder, covers: covers)
        let summary = issues.count == 1
            ? tr("Обложка обновлена", "Artwork updated")
            : tr("Обложки обновлены (\(fixed) из \(issues.count))", "Artwork updated (\(fixed) of \(issues.count))")
        return Report(text: summary, details: details)
    }
}
