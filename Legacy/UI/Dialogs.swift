import AppKit

extension LegacyApp: NSMenuItemValidation {
    func installMenus() {
        let bar = NSMenu()
        func menu(_ title:String) -> NSMenu {
            let item = NSMenuItem()
            let submenu = NSMenu(title:title)
            bar.addItem(item)
            item.submenu = submenu
            return submenu
        }
        func add(_ menu:NSMenu,_ title:String,_ action:Selector,_ key:String = "",app:Bool = false) {
            let item = menu.addItem(withTitle:title,action:action,keyEquivalent:key)
            if !app { item.target = self }
        }
        let app = menu("Poddrop Legacy")
        add(app,tr("О Poddrop Legacy","About Poddrop Legacy"),#selector(NSApplication.orderFrontStandardAboutPanel(_:)),app:true)
        add(app,pane.prefs.title,#selector(preferences),",")
        app.addItem(.separator())
        add(app,tr("Скрыть Poddrop Legacy","Hide Poddrop Legacy"),#selector(NSApplication.hide(_:)),"h",app:true)
        add(app,tr("Завершить Poddrop Legacy","Quit Poddrop Legacy"),#selector(NSApplication.terminate(_:)),"q",app:true)
        let file = menu(tr("Файл","File"))
        add(file,pane.open.title,#selector(openDisk),"o")
        add(file,tr("Открыть iPod touch","Open iPod touch"),#selector(openTouch))
        add(file,pane.demo.title,#selector(startDemo))
        file.addItem(.separator())
        add(file,pane.add.title,#selector(addMusic),"i")
        add(file,pane.remove.title,#selector(removeMusic),"\u{8}")
        add(file,tr("Открыть резервные копии","Show Backups"),#selector(showBackups))
        file.addItem(.separator())
        add(file,tr("Извлечь или закрыть","Eject or Close Library"),#selector(closeDevice),"e")
        add(file,tr("Закрыть окно","Close Window"),#selector(NSWindow.performClose(_:)),"w",app:true)
        let edit = menu(tr("Правка","Edit"))
        add(edit,tr("Отменить операцию на iPod…","Undo iPod Change…"),#selector(undoLast),"z")
        edit.addItem(.separator())
        add(edit,tr("Вырезать","Cut"),#selector(NSText.cut(_:)),"x",app:true)
        add(edit,tr("Копировать","Copy"),#selector(NSText.copy(_:)),"c",app:true)
        add(edit,tr("Вставить","Paste"),#selector(NSText.paste(_:)),"v",app:true)
        add(edit,tr("Выбрать всё","Select All"),#selector(NSResponder.selectAll(_:)),"a",app:true)
        add(edit,tr("Найти","Find"),#selector(findMusic),"f")
        let view = menu(tr("Вид","View"))
        add(view,tr("Назад","Back"),#selector(back),"[")
        add(view,tr("Обновить","Reload"),#selector(reload),"r")
        add(view,pane.info.title,#selector(details))
        add(view,"Last.fm",#selector(showLastFM))
        view.addItem(.separator())
        add(view,pane.check.title,#selector(runChecks))
        NSApp.mainMenu = bar
    }

    func validateMenuItem(_ menuItem:NSMenuItem) -> Bool {
        guard !busy, snapshots == nil else { return false }
        switch menuItem.action {
        case #selector(addMusic): return editable && pane.section.mode != nil
        case #selector(removeMusic): return editable && pane.section.mode != nil && !selected.isEmpty
        case #selector(undoLast): return pane.section != .lastFM && editable && session?.library.undo != nil && !(window.firstResponder is NSText)
        case #selector(findMusic): return session != nil && pane.section != .layout && pane.section != .lastFM
        case #selector(showBackups): return session?.store != nil && session?.demo == nil
        case #selector(closeDevice): return session != nil
        case #selector(details): return session != nil && pane.section != .lastFM
        case #selector(startDemo): return session?.demo == nil
        case #selector(back): return !history.isEmpty || (pane.section == .lastFM && session == nil)
        default: return true
        }
    }

    @objc func findMusic() {
        guard !busy, session != nil, pane.section != .layout, pane.section != .lastFM else { return }
        window.makeFirstResponder(pane.search)
        pane.search.selectText(nil)
    }

    @objc func showBackups() {
        guard snapshots == nil, !busy, let current = session, current.demo == nil, let store = current.store else { return }
        if !FileManager.default.fileExists(atPath:store.backups.path) || !NSWorkspace.shared.open(store.backups) {
            message(tr("Резервные копии","Backups"),tr("Для этого плеера пока нет доступных копий.","There are no accessible backups for this iPod yet."))
        }
    }

    private func alert(_ title:String,_ text:String,list:[String]) -> NSAlert {
        let dialog = NSAlert()
        dialog.messageText = title
        dialog.informativeText = text
        dialog.alertStyle = .informational
        if !list.isEmpty {
            let area = NSScrollView(frame:NSRect(x:0,y:0,width:430,height:194))
            area.hasVerticalScroller = true
            area.borderType = .bezelBorder
            let field = NSTextView(frame:NSRect(origin:.zero,size:area.contentSize))
            field.isEditable = false
            field.isSelectable = true
            field.isVerticallyResizable = true
            field.autoresizingMask = [.width]
            field.textContainer?.widthTracksTextView = true
            field.textContainerInset = NSSize(width:8,height:8)
            field.font = NSFont.systemFont(ofSize:13)
            field.string = list.joined(separator:"\n\n")
            area.documentView = field
            dialog.accessoryView = area
        }
        return dialog
    }

    func message(_ title:String,_ text:String,list:[String] = []) {
        let dialog = alert(title,text,list:list)
        dialog.addButton(withTitle:"OK")
        dialog.runModal()
    }

    func confirm(_ title:String,_ text:String,action:String,list:[String] = []) -> Bool {
        let dialog = alert(title,text,list:list)
        dialog.addButton(withTitle:tr("Отмена","Cancel")).keyEquivalent = "\r"
        dialog.addButton(withTitle:action).keyEquivalent = ""
        return dialog.runModal() == .alertSecondButtonReturn
    }

    @objc func details() {
        guard let current = session, !busy, pane.section != .lastFM else { return }
        let library = current.library
        var lines = [library.device.displayName + "\n" + current.connection]
        if let result = report { lines += [result.text] + result.details }
        if let readOnly = current.readOnly { lines.append(readOnly) }
        switch pane.section {
        case .groups: lines += review(selectedMatches.map { groups[$0] })
        case .artwork:
            for index in selectedMatches {
                let item = issues[index]
                lines.append(item.title + " – " + item.artist + "\n" + item.reason)
            }
        case .layout: break
        default:
            for index in selected {
                let row = rows[index]
                lines.append([row.name,row.subtitle,bytes(row.bytes)].joined(separator:", "))
            }
        }
        if current.demo == nil, let store = current.store {
            lines.append(tr("Резервные копии на Mac","Backups on this Mac") + "\n" + store.backups.path)
        }
        if current.ejectable {
            lines.append(tr("Перед изменениями завершите синхронизацию с iTunes и сделайте резервную копию плеера.",
                            "Finish iTunes sync and back up your iPod before making changes."))
        }
        message(current.modelName,songCount(library.songs.count),list:lines)
    }

    @objc func filterSize() {
        guard !busy, pane.section.mode != nil, session != nil else { return }
        let dialog = alert(tr("Размер в МБ","Size in MB"),tr("Оставьте поле пустым, чтобы снять ограничение.","Leave a field empty for no limit."),list:[])
        let box = NSView(frame:NSRect(x:0,y:0,width:300,height:32))
        let low = NSTextField(frame:NSRect(x:0,y:4,width:145,height:24))
        let high = NSTextField(frame:NSRect(x:155,y:4,width:145,height:24))
        low.placeholderString = tr("От","Minimum")
        high.placeholderString = tr("До","Maximum")
        low.stringValue = options.size.display(options.size.lower)
        high.stringValue = options.size.display(options.size.upper)
        box.addSubview(low)
        box.addSubview(high)
        dialog.accessoryView = box
        dialog.addButton(withTitle:tr("Применить","Apply"))
        dialog.addButton(withTitle:tr("Отмена","Cancel"))
        dialog.addButton(withTitle:tr("Сбросить","Reset"))
        switch dialog.runModal() {
        case .alertFirstButtonReturn:
            guard let size = SizeRange.parse(low.stringValue,high.stringValue) else {
                message(dialog.messageText,tr("Проверьте границы диапазона.","Check the minimum and maximum values."))
                return
            }
            options.size = size
        case .alertThirdButtonReturn: options.size = SizeRange()
        default: return
        }
        refreshRows()
    }

    @objc func preferences() {
        guard snapshots == nil, !busy else { return }
        let dialog = alert(pane.prefs.title,"",list:[])
        let form = LegacyPreferences()
        dialog.accessoryView = form
        dialog.addButton(withTitle:tr("Сохранить","Save"))
        dialog.addButton(withTitle:tr("Отмена","Cancel"))
        guard dialog.runModal() == .alertFirstButtonReturn else { return }
        let initial = AppLanguage.current
        form.save()
        if initial != AppLanguage.current {
            fmDate.locale = AppLanguage.current.locale
            pane.localize()
            installMenus()
            if session != nil { reload() } else { display(nil) }
        }
    }
}

final class LegacyPreferences: Flipped {
    let language = NSPopUpButton(), format = NSPopUpButton(), bitrate = NSPopUpButton()
    let backup = NSButton(checkboxWithTitle:tr("Сохранять удалённые треки на Mac","Back up removed songs to this Mac"),target:nil,action:nil)
    let online = NSButton(checkboxWithTitle:tr("Искать обложки в интернете","Look up missing artwork online"),target:nil,action:nil)

    init() {
        super.init(frame:NSRect(x:0,y:0,width:414,height:273))
        language.addItems(withTitles:AppLanguage.allCases.map(\.name))
        language.selectItem(at:AppLanguage.allCases.firstIndex(of:AppLanguage.current) ?? 0)
        format.addItems(withTitles:FLACOptions.Format.allCases.map(\.rawValue))
        format.selectItem(withTitle:FLACOptions.saved().format.rawValue)
        bitrate.addItems(withTitles:FLACOptions.rates.map { "\($0) " + tr("кбит/с","kbps") })
        format.target = self
        format.action = #selector(updateFormat)
        updateFormat()
        let defaults = UserDefaults.standard
        backup.state = (defaults.object(forKey:"saveRemovedAudio") as? Bool ?? true) ? .on : .off
        online.state = defaults.bool(forKey:"onlineCovers") ? .on : .off
        let rows = [(tr("Язык","Language"),language),(tr("FLAC в","Convert FLAC to"),format),
                    (tr("Битрейт","Bitrate"),bitrate)]
        for (index,row) in rows.enumerated() {
            let label = textLabel(13)
            label.stringValue = row.0
            let y = CGFloat(index)*34
            label.frame = NSRect(x:0,y:y+5,width:175,height:22)
            row.1.frame = NSRect(x:181,y:y,width:230,height:30)
            addSubview(label)
            addSubview(row.1)
        }
        func setting(_ button:NSButton,_ text:String,_ y:CGFloat) {
            button.frame = NSRect(x:0,y:y,width:414,height:22)
            addSubview(button)
            let label = textLabel(12,secondary:true)
            label.maximumNumberOfLines = 4
            label.lineBreakMode = .byWordWrapping
            label.stringValue = text
            label.frame = NSRect(x:20,y:y+24,width:394,height:60)
            addSubview(label)
        }
        setting(backup,tr("Без копии аудио удаление нельзя отменить. Копии базы сохраняются всегда.",
                          "Without audio backups, removal cannot be undone. The database is always backed up."),111)
        setting(online,tr("Если локальной обложки нет, отправлять название альбома и исполнителя в MusicBrainz и Deezer. Только точные совпадения.",
                          "When local artwork is missing, send album and artist names to MusicBrainz and Deezer. Exact matches only."),186)
    }
    required init?(coder:NSCoder) { nil }

    var encoding:FLACOptions.Format { FLACOptions.Format.allCases[format.indexOfSelectedItem] }
    @objc func updateFormat() {
        bitrate.isEnabled = encoding != .alac
        bitrate.selectItem(at:FLACOptions.rates.firstIndex(of:FLACOptions.saved(encoding).bitrate) ?? 2)
    }
    func save() {
        AppLanguage.current = AppLanguage.allCases[language.indexOfSelectedItem]
        FLACOptions(format:encoding,bitrate:FLACOptions.rates[bitrate.indexOfSelectedItem]).save()
        UserDefaults.standard.set(backup.state == .on,forKey:"saveRemovedAudio")
        UserDefaults.standard.set(online.state == .on,forKey:"onlineCovers")
    }
}
