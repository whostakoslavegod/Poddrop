import AppKit

extension LegacyApp {
    /// All mutations, including undo, use the same snapshot and the same
    /// device check. Core operations recheck checksums and back up first.
    private func change(_ title:String, cancellable:Bool = false,
                        _ operation:@escaping (PodStore,Library,ProgressText) throws -> Report) {
        guard snapshots == nil, editable, let current = session else { return }
        run(title,cancellable:cancellable,work:{ progress -> (LegacySession,Report) in
            let store = try current.writableStore()
            try LegacyCancellation.check()
            let result = try operation(store,current.library,progress)
            return try (LegacySession(store:store,demo:current.demo),result)
        },done:{ updated,result in
            self.display(updated,reset:false,result:result)
        },failed:{
            // Never enable a subsequent mutation against a possibly stale
            // snapshot after the disk disappeared or a write failed.
            self.reload()
        })
    }

    @objc func addMusic() {
        guard snapshots == nil, editable, pane.section.mode != nil else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.prompt = tr("Добавить","Add Music")
        if panel.runModal() == .OK { _ = importMusic(panel.urls) }
    }

    @discardableResult
    func importMusic(_ urls:[URL]) -> Bool {
        guard snapshots == nil, editable, pane.section.mode != nil, !urls.isEmpty,
              urls.allSatisfy(\.isFileURL) else { return false }
        let internet = online
        let encoding = FLACOptions.saved()
        change(tr("Добавление музыки","Adding music"),cancellable:true) { store,library,progress in
            try store.add(urls,to:library,online:internet,flac:encoding,progress:progress)
        }
        return true
    }

    @objc func removeMusic() {
        guard editable, snapshots == nil, pane.section.mode != nil, !selected.isEmpty, let current = session else { return }
        let request = RemovalRequest(rows:selected.map { rows[$0] },fingerprint:current.library.fingerprint)
        let keep = keepAudio
        let count = songCount(request.ids.count)
        let title = tr("Удалить с iPod \(count)?","Remove \(count) from iPod?")
        let note: String
        if !keep {
            note = tr("Копии аудио отключены. Это удаление нельзя отменить.","Audio backups are off. This removal cannot be undone.")
        } else if current.demo != nil {
            note = tr("Копии доступны до выхода из демо.","Backups last until the demo is closed.")
        } else {
            note = tr("Копии треков будут сохранены на Mac.","Poddrop will back up the audio on this Mac.")
        }
        let names = request.rows.map { $0.name + " (" + songCount($0.songs.count) + ")" }
        guard confirm(title,bytes(request.total)+"\n"+note,action:tr("Удалить","Remove"),list:names),
              session === current else { return }
        let ids = request.ids
        change(tr("Удаление музыки","Removing music")) { store,library,progress in
            try store.remove(ids,from:library,keepAudio:keep,progress:progress)
        }
    }

    @objc func undoLast() {
        guard editable, snapshots == nil, pane.section != .lastFM, let current = session, current.library.undo != nil else { return }
        let question = current.library.undoIsLayout ? tr("Отменить оптимизацию Cover Flow?","Undo Cover Flow optimization?") :
            tr("Отменить последнее изменение?","Undo the last change?")
        guard confirm(question,tr("Медиатека вернётся в предыдущее состояние. Добавленные при этом импорте треки будут удалены с iPod.",
                                  "The previous library will be restored. Undoing an import removes its songs from the iPod."),
                      action:tr("Восстановить","Restore")), session === current else { return }
        change(tr("Восстановление","Restoring library")) { store,library,progress in
            try store.undo(library,progress:progress)
        }
    }

    func scanTool() {
        guard canUseTool(pane.section), let current = session, let store = current.store else { return }
        let title = pane.section.name
        switch pane.section {
        case .artwork:
            run(title,cancellable:true,work:{ try store.auditArtwork(current.library,progress:$0) },done:{
                self.issues = $0; self.scanned = true; self.refreshRows()
            })
        case .layout:
            run(title,cancellable:true,work:{ try store.previewLayout(current.library,progress:$0) },done:{
                self.layoutPlan = $0; self.scanned = true; self.refreshRows()
            })
        case .groups:
            run(title,cancellable:true,work:{ try store.splitAlbums(in:current.library,progress:$0) },done:{
                self.groups = $0; self.scanned = true; self.refreshRows()
            })
        default: break
        }
    }

    @objc func applyTool() {
        guard canUseTool(pane.section), snapshots == nil, let current = session else { return }
        guard scanned else { scanTool(); return }
        let title = pane.section.name
        switch pane.section {
        case .artwork:
            let items = (selectedMatches.isEmpty ? matches : selectedMatches).map { issues[$0] }
            let internet = online
            let note = internet ?
                tr("Сначала поиск на iPod, затем поиск точных совпадений в MusicBrainz и Deezer.",
                   "Search this iPod first, then look for exact matches on MusicBrainz and Deezer.") :
                tr("Только локальные обложки. Поиск в интернете можно включить в настройках.",
                   "Local artwork only. Online lookup can be enabled in Preferences.")
            guard !items.isEmpty, confirm(tr("Исправить обложки (\(items.count))?","Repair artwork for \(items.count) albums?"),
                                          note,action:tr("Исправить","Repair"),list:items.map { $0.title+" – "+$0.artist }),
                  current === session else { return }
            change(title,cancellable:true) { store,library,progress in
                try store.repair(items,in:library,online:internet,progress:progress)
            }
        case .layout:
            guard let plan = layoutPlan, plan.canOptimize else { return }
            let note = tr("Понадобится \(bytes(plan.requiredBytes)) на iPod и \(bytes(plan.backupBytes)) на Mac. Не отключайте плеер.",
                          "Needs \(bytes(plan.requiredBytes)) on iPod and \(bytes(plan.backupBytes)) on this Mac. Keep the iPod connected.")
            guard confirm(tr("Оптимизировать Cover Flow?","Optimize Cover Flow?"),note,action:tr("Продолжить","Continue")),
                  current === session else { return }
            change(title,cancellable:true) { store,library,progress in
                try store.optimizeLayout(plan,in:library,progress:progress)
            }
        case .groups:
            let albums = selectedMatches.map { groups[$0] }
            let note = tr("Приглашённые артисты останутся в названии трека. Изменения затронут только медиатеку iPod.",
                          "Guest credits move to song titles. Only the iPod library changes.")
            guard !albums.isEmpty, confirm(tr("Объединить альбомы (\(albums.count))?","Group \(albums.count) albums?"),
                                           note,action:tr("Объединить","Group"),list:review(albums)),
                  current === session else { return }
            change(title) { store,library,progress in
                try store.groupAlbums(albums,in:library,progress:progress)
            }
        default: break
        }
    }

    func review(_ albums:[SplitAlbum]) -> [String] {
        albums.flatMap { album -> [String] in
            let heading = (album.needsReview ? tr("Проверьте ","Review ") : "") + album.title + " – " + album.artist
            return [heading] + album.changes.map { "\($0.track.artist) – \($0.track.name)\n→ \(album.artist) – \($0.title)" }
        }
    }

    @objc func chooseImage() {
        guard editable, snapshots == nil, pane.section == .artwork, selectedMatches.count == 1,
              let index = selectedMatches.first, let current = session else { return }
        let issue = issues[index]
        let panel = NSOpenPanel()
        panel.allowedFileTypes = ["png","jpg","jpeg"]
        panel.prompt = tr("Применить","Apply")
        panel.message = issue.title+" – "+issue.artist
        guard panel.runModal() == .OK, let url = panel.url, current === session else { return }
        change(tr("Обложка","Artwork"),cancellable:true) { store,library,progress in
            try store.repair([issue],in:library,online:false,image:url,progress:progress)
        }
    }

    @objc func runChecks() {
        guard !busy, snapshots == nil else { return }
        let title = tr("Самопроверка","Self-Check")
        run(title,cancellable:true,work:{ try SelfCheck.run($0) },done:{ result in
            let text = tr("Все проверки пройдены","All checks passed")
            self.status(text)
            self.message(text,"Poddrop Legacy",list:result.components(separatedBy:"\n"))
        })
    }
}
