import AppKit
import MinpodKit

struct LegacyLocation {
    let folder: FolderKey
    let query: String
    let options: ListOptions
    let position: NSPoint
}

final class ThumbnailRequest {
    weak var cell: LegacyCell?
    let token: UUID
    let tracks: [Track]
    init(_ cell:LegacyCell,_ tracks:[Track]) {
        self.cell = cell
        token = cell.token
        self.tracks = tracks
    }
    var valid: Bool { cell?.token == token }
}

func bytes(_ count:Int64) -> String {
    ByteCountFormatter.string(fromByteCount:count,countStyle:.file)
}

extension LegacyApp: NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    var selected: [Int] {
        let count = numberOfRows(in:pane.table)
        return pane.table.selectedRowIndexes.filter { $0 < count }
    }

    var selectedMatches:[Int] { selected.compactMap { matches.indices.contains($0) ? matches[$0] : nil } }

    func updateButtons() {
        let active = session != nil && !busy
        pane.backups.isEnabled = !busy && session?.store != nil && session?.demo == nil
        pane.eject.icon = session?.ejectable == true ? .eject : session?.demo == nil ? .close : .exitDemo
        for button in [pane.open,pane.tryOpen,pane.demo,pane.tryDemo,pane.tryCheck,pane.check,pane.prefs] {
            button.isEnabled = !busy
        }
        for item in pane.sections {
            let lastFM = item.tag == Section.lastFM.rawValue
            item.current = (session != nil || lastFM) && item.tag == pane.section.rawValue
            item.isEnabled = lastFM ? !busy : active && (item.tag < 4 || canUseTool(Section.allCases[item.tag]))
        }
        for item in [pane.back,pane.eject,pane.refresh,pane.info,pane.sort,pane.size,pane.search] as [NSControl] {
            item.isEnabled = active
        }
        let browse = pane.section.mode != nil
        pane.table.canDrop = editable && browse
        pane.add.isEnabled = editable && browse
        pane.remove.isEnabled = editable && browse && !selected.isEmpty
        pane.undo.isEnabled = pane.section != .lastFM && editable && session?.library.undo != nil
        pane.manual.isEnabled = editable && pane.section == .artwork && selectedMatches.count == 1
        pane.tools.isEnabled = editable
        switch pane.section {
        case .lastFM:
            pane.refresh.isEnabled = !busy
            pane.back.isEnabled = !busy && session == nil
            updateFMButtons()
        case .artwork:
            let count = selectedMatches.isEmpty ? matches.count : selectedMatches.count
            pane.tools.title = scanned ? tr("Исправить (\(count))","Repair (\(count))") : tr("Проверить","Scan")
            pane.tools.isEnabled = editable && (!scanned || count > 0)
        case .groups:
            pane.tools.title = scanned ? tr("Объединить…","Group Albums…") : tr("Найти дубли","Find Split Albums")
            pane.tools.isEnabled = editable && (!scanned || !selectedMatches.isEmpty)
        case .layout:
            pane.tools.title = scanned ? tr("Оптимизировать…","Optimize…") : tr("Проверить","Analyze")
            pane.tools.isEnabled = editable && (!scanned || layoutPlan?.canOptimize == true)
        default: break
        }
        pane.canGoBack = !history.isEmpty
        pane.size.title = options.size.active ? options.size.label : tr("Размер…","Size…")
        pane.size.toolTip = pane.size.title
        pane.sort.selectItem(at:RowOrder.allCases.firstIndex(of:options.order) ?? 0)
    }

    @objc func selectSection(_ button:NSButton) {
        guard !busy, let section = Section(rawValue:button.tag),
              section == .lastFM || (session != nil && (section.mode != nil || canUseTool(section))) else { return }
        report = nil
        navigate(section)
    }

    func navigate(_ section:Section,reset:Bool = true,inserted:Bool = false) {
        guard !busy else { return }
        if reset {
            history.removeAll()
            options = ListOptions()
            pane.search.stringValue = ""
        }
        pane.section = section
        issues.removeAll()
        groups.removeAll()
        layoutPlan = nil
        scanned = false
        fmRows.removeAll()
        fmTracks.removeAll()
        fmHeld = false
        refreshRows()
        if section == .lastFM || (inserted && fm.hasAutoDevice) {
            readLastFM(inserted:inserted)
        } else if canUseTool(section) { scanTool() }
    }

    @objc func sortChanged() {
        guard !busy, RowOrder.allCases.indices.contains(pane.sort.indexOfSelectedItem) else { return }
        options.order = RowOrder.allCases[pane.sort.indexOfSelectedItem]
        refreshRows()
    }

    func controlTextDidChange(_ obj:Notification) {
        guard let field = obj.object as? NSSearchField, field === pane.search, !busy else { return }
        refreshRows()
    }

    func refreshRows() {
        thumbnailBatch.removeAll()
        rows.removeAll()
        matches.removeAll()
        if pane.section == .lastFM { refreshFMRows(); return }
        let query = pane.search.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
        func includes(_ title:String,_ artist:String) -> Bool {
            query.isEmpty || title.localizedStandardContains(query) || artist.localizedStandardContains(query)
        }
        var notice = session?.readOnly ?? ""
        if session?.demo != nil {
            notice = tr("Демо. Изменения сохраняются до закрытия медиатеки.",
                        "Demo changes last until you close the library.")
        }
        var empty = tr("Здесь пока нет музыки.","No music here yet.")
        if let library = session?.library, let mode = pane.section.mode {
            rows = library.rows(mode:mode,trail:history.map(\.folder),search:query,options:options)
        } else {
            switch pane.section {
            case .artwork:
                matches = issues.indices.filter { includes(issues[$0].title,issues[$0].artist) }
                empty = tr("Все обложки в порядке.","All artwork passed the check.")
                if !matches.isEmpty {
                    notice = tr("Выберите альбомы для исправления. Без выделения будут проверены все альбомы из списка.",
                                "Select albums to repair, or leave all unselected to repair the entire filtered list.")
                }
            case .groups:
                matches = groups.indices.filter { includes(groups[$0].title,groups[$0].artist) }
                empty = tr("Дубли из-за приглашённых артистов не найдены.","No albums split by guest credits were found.")
                if !matches.isEmpty {
                    notice = tr("Выберите альбомы. Перед объединением проверьте, как изменятся имена артистов и названия треков.",
                                "Select albums to review artist and song title changes before grouping.")
                }
            case .layout:
                if let plan = layoutPlan {
                    notice = plan.canOptimize ?
                        tr("Миниатюры можно расположить в порядке прокрутки альбомов.","Thumbnails can be arranged in Cover Flow order.") :
                        tr("Оптимизация не требуется.","No optimization is needed.")
                }
            default: break
            }
            if !scanned { empty = tr("Запустите проверку, чтобы увидеть результат.","Run a scan to see results.") }
        }
        if !query.isEmpty || options.size.active { empty = tr("Совпадений нет.","No matches.") }
        pane.title.stringValue = history.last?.folder.title ?? pane.section.name
        pane.title.toolTip = ([pane.section.name] + history.map(\.folder.title)).joined(separator:" › ")
        pane.hasNotice = !notice.isEmpty
        pane.notice.stringValue = notice
        pane.notice.toolTip = notice
        pane.empty.stringValue = empty
        pane.empty.isHidden = session == nil || numberOfRows(in:pane.table) != 0
        pane.table.deselectAll(nil)
        pane.table.reloadData()
        pane.table.scroll(.zero)
        updateButtons()
        selectionStatus()
    }

    func selectionStatus() {
        guard !busy else { return }
        if pane.section == .lastFM { fmStatus(); return }
        if session == nil { status(""); return }
        let indices = selected
        if !indices.isEmpty && pane.section.mode != nil {
            let count = indices.reduce(0) { $0 + rows[$1].songs.count }
            let length = indices.reduce(Int64(0)) { $0 + rows[$1].bytes }
            status(tr("Выбрано ","Selected ") + songCount(count) + " (" + bytes(length) + ")")
        } else if let result = report {
            status(result.text)
        } else {
            let count = numberOfRows(in:pane.table)
            status(tr("В списке \(count)","Items (\(count))"))
        }
    }

    func tableViewSelectionDidChange(_ notification:Notification) {
        updateButtons()
        selectionStatus()
    }

    @objc func openRow() {
        guard !busy, pane.section != .lastFM, session != nil, selected.count == 1, let index = selected.first else { return }
        if pane.section.mode == nil { details(); return }
        guard let folder = rows[index].folder else { details(); return }
        history.append(LegacyLocation(folder:folder,query:pane.search.stringValue,options:options,
                                position:pane.scroll.contentView.bounds.origin))
        options = ListOptions()
        pane.search.stringValue = ""
        report = nil
        refreshRows()
    }

    @objc func back() {
        if !busy, pane.section == .lastFM, session == nil { navigate(.folders); return }
        guard !busy, let previous = history.popLast() else { return }
        options = previous.options
        pane.search.stringValue = previous.query
        report = nil
        refreshRows()
        pane.layoutSubtreeIfNeeded()
        if let index = rows.firstIndex(where:{ $0.folder == previous.folder }) {
            pane.table.selectRowIndexes(IndexSet(integer:index),byExtendingSelection:false)
            pane.table.scroll(previous.position)
            pane.table.scrollRowToVisible(index)
        }
    }

    func numberOfRows(in tableView:NSTableView) -> Int {
        switch pane.section {
        case .lastFM: return fmRows.count
        case .artwork,.groups: return matches.count
        case .layout: return layoutPlan == nil ? 0 : 4
        default: return rows.count
        }
    }

    func tableView(_ tableView:NSTableView,viewFor tableColumn:NSTableColumn?,row:Int) -> NSView? {
        guard row >= 0, row < numberOfRows(in:tableView) else { return nil }
        let identifier = NSUserInterfaceItemIdentifier("LegacyCell")
        let cell = tableView.makeView(withIdentifier:identifier,owner:nil) as? LegacyCell ?? LegacyCell(frame:.zero)
        cell.identifier = identifier
        let music = defaultMusic
        var pictures = [Track]()
        switch pane.section {
        case .lastFM:
            let play = fmRows[row]
            let date = Date(timeIntervalSince1970:TimeInterval(play.track.timestamp))
            cell.configure(play.track.title,play.track.artist,fmDate.string(from:date),icon:music)
            if let track = fmTracks[play.dbid] { pictures = [track] }
        case .artwork:
            let issue = issues[matches[row]]
            cell.configure(issue.title,issue.artist + ", " + issue.reason,
                           issue.recoverable ? tr("Есть на iPod","On iPod") : songCount(issue.affected.count),icon:music)
            pictures = issue.songs
        case .groups:
            let group = groups[matches[row]]
            cell.configure(group.title,group.artist + " (" + songCount(group.tracks.count) + ")",
                           group.needsReview ? tr("Проверить","Review") : songCount(group.changes.count),icon:music)
            pictures = group.tracks
        case .layout:
            guard let plan = layoutPlan else { return nil }
            let text = [
                (tr("Обложки","Artwork"),tr("Миниатюры Cover Flow","Cover Flow thumbnails"),String(plan.count)),
                (tr("Порядок на диске","Disk order"),tr("Соседние пары до и после","Adjacent pairs before and after"),"\(plan.before) → \(plan.after)"),
                (tr("Резервная копия","Backup"),tr("Потребуется на Mac","Required on this Mac"),bytes(plan.backupBytes)),
                (tr("Временные файлы","Staging space"),tr("Потребуется на iPod","Required on the iPod"),bytes(plan.requiredBytes))
            ][row]
            cell.configure(text.0,text.1,text.2,icon:nil)
        default:
            let item = rows[row]
            let icon: NSImage?
            switch item.kind {
            case .artist: icon = nil
            case .folder: icon = NSImage(named:NSImage.folderName)
            case .album,.track: icon = music; pictures = item.songs
            }
            cell.configure(item.name,item.subtitle,bytes(item.bytes),icon:icon)
        }
        if !pictures.isEmpty {
            thumbnailBatch.append(ThumbnailRequest(cell,pictures))
            if thumbnailBatch.count == 1 { DispatchQueue.main.async { self.fetchThumbnails() } }
        }
        return cell
    }

    func fetchThumbnails() {
        guard !fetching, !busy, let current = session else { return }
        let batch = thumbnailBatch.filter(\.valid)
        thumbnailBatch.removeAll()
        guard !batch.isEmpty else { return }
        fetching = true
        worker.async {
            let images = current.art.fetch(batch.map(\.tracks))
            DispatchQueue.main.async {
                self.fetching = false
                if current === self.session {
                    for (ticket,image) in zip(batch,images) where ticket.valid {
                        if let image { ticket.cell?.picture.image = NSImage(cgImage:image,size:NSSize(width:38,height:38)) }
                    }
                }
                self.fetchThumbnails()
            }
        }
    }
}
