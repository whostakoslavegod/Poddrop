import AppKit
import MinpodKit

extension LegacyApp {
    @objc func showLastFM() { navigate(.lastFM) }

    /// Reading the journal never changes Play Counts or the player's catalog.
    /// Automatic sends are considered only on a physical reconnection.
    func readLastFM(inserted:Bool = false) {
        guard !busy, snapshots == nil else { return }
        let visible = pane.section == .lastFM
        let current = session
        let automatic = inserted && current?.ejectable == true && fm.hasAutoDevice
        guard visible || automatic else { return }
        let model = fm
        run(tr("Проверяю прослушивания…","Checking play history…"),cancellable:true,work:{ _ -> (Error?,String?) in
            var warning: Error?
            model.clearDevice()
            if visible {
                do { try model.restore() } catch { warning = error }
            }
            if let current, let store = current.store, current.demo == nil {
                try model.load(store.listeningSnapshot(current.library))
                if automatic { return (warning,try model.sendNew()?.message) }
            }
            return (warning,nil)
        },done:{ warning, sent in
            if visible {
                self.fmKeychainBlocked = warning != nil && (warning as? LastFMError) != .invalidSession && !model.needsRemoval
                self.refreshFMRows()
            }
            if let text = warning?.localizedDescription ?? sent { self.status(text) }
            else { self.selectionStatus() }
        },failed:{
            if visible { self.refreshFMRows() }
        })
    }

    func refreshFMRows(preserving ids:Set<String>? = nil) {
        guard !busy, pane.section == .lastFM else { return }
        thumbnailBatch.removeAll()
        let plan = fm.plan
        if plan?.uncertain.isEmpty != false { fmHeld = false }
        fmRows = (fmHeld ? plan?.uncertain : plan?.events) ?? []
        if !fmRows.isEmpty, fmTracks.isEmpty, let current = session {
            for track in current.library.songs { fmTracks[track.dbid] = track }
        }
        let title = Section.lastFM.name
        pane.title.stringValue = title
        pane.title.toolTip = title
        pane.fmFilter.selectedSegment = fmHeld ? 1 : 0
        let fresh = plan?.events.count ?? 0, held = plan?.uncertain.count ?? 0
        pane.fmFilter.setLabel(tr("Новые (\(fresh))","New (\(fresh))"),forSegment:0)
        pane.fmFilter.setLabel(tr("Нет ответа (\(held))","Unconfirmed (\(held))"),forSegment:1)
        var note = ""
        if fm.authorizing {
            note = tr("Разрешите доступ на Last.fm и вернитесь в Poddrop.","Allow access on Last.fm and return to Poddrop.")
        } else if fmHeld {
            note = tr("Перед повторной отправкой проверьте профиль Last.fm.","Check your Last.fm profile before retrying.")
        } else if !fmRows.isEmpty && plan?.canSendAutomatically == false {
            note = tr("В истории могут быть треки с Mac. Выберите прослушивания с iPod.",
                      "This history may include plays from your Mac. Select the ones from your iPod.")
        }
        pane.hasNotice = !note.isEmpty
        pane.notice.stringValue = note
        pane.notice.toolTip = note
        var empty = tr("Нет новых прослушиваний","No new plays")
        if session == nil {
            empty = tr("Подключите iPod, чтобы посмотреть историю.","Connect an iPod to see your play history.")
        } else if session?.touch != nil {
            empty = tr("История iPod touch пока недоступна.","Play history isn’t available on iPod touch yet.")
        } else if session?.demo != nil {
            empty = tr("Для скробблинга подключите iPod.","Connect an iPod to scrobble your music.")
        } else if plan == nil {
            empty = tr("Обновите историю прослушиваний.","Refresh your play history.")
        } else if let last = plan?.lastExpired, plan?.sent == 0, held == 0 {
            let time = fmDate.string(from:Date(timeIntervalSince1970:TimeInterval(last)))
            empty = tr("Последнее прослушивание – \(time)","Last played on \(time)")
        }
        pane.empty.stringValue = empty
        pane.empty.isHidden = !fmRows.isEmpty
        pane.table.deselectAll(nil)
        pane.table.reloadData()
        let indices: IndexSet
        if let ids {
            indices = IndexSet(fmRows.indices.filter { ids.contains(fmRows[$0].id) })
        } else {
            indices = !fmHeld && plan?.canSendAutomatically == true ? IndexSet(fmRows.indices) : []
        }
        pane.table.selectRowIndexes(indices,byExtendingSelection:false)
        pane.table.scroll(.zero)
        updateButtons()
        fmStatus()
    }

    func fmStatus() {
        guard !busy else { return }
        if fm.needsRemoval || fmKeychainBlocked {
            status(tr("Нет доступа к Связке ключей. Повторите попытку.","Keychain unavailable. Please try again."))
            return
        }
        var parts = [String]()
        if !fmRows.isEmpty {
            parts.append(tr("Выбрано \(selected.count) из \(fmRows.count)","Selected \(selected.count) of \(fmRows.count)"))
        }
        if let summary = fm.plan?.summary, !summary.isEmpty { parts.append(summary) }
        if parts.isEmpty && fm.connected {
            parts.append(fm.remembered ? tr("Last.fm подключён","Connected to Last.fm") :
                tr("Last.fm подключён до выхода из Poddrop","Connected until you quit Poddrop"))
        }
        status(parts.joined(separator:". "))
    }

    func updateFMButtons() {
        for button in [pane.fmConnect,pane.fmKey,pane.fmRemember,pane.fmSelect,pane.fmFilter,
                       pane.fmAuto,pane.fmExport,pane.fmSend] as [NSControl] { button.isEnabled = !busy }
        guard !busy else { return }
        let linked = fm.connected
        let pending = fm.authorizing
        let issue = fmKeychainBlocked || fm.needsRemoval
        let count = selected.count
        pane.fmConnect.title = linked || fm.needsRemoval ? tr("Отключить","Disconnect") :
            pending ? tr("Проверить доступ","Check Access") :
            issue ? tr("Повторить","Retry") : tr("Подключить","Connect")
        pane.fmConnect.toolTip = linked ? (fm.remembered ? tr("Сеанс в Связке ключей","Session saved in Keychain") :
            tr("До выхода из Poddrop","Until you quit Poddrop")) : nil
        pane.fmKey.title = pending ? tr("Отмена","Cancel") : tr("Свой ключ…","My Key…")
        pane.fmKey.isHidden = linked || issue || (!pending && appKeys == nil && fm.relay == nil)
        pane.fmRemember.isHidden = linked || issue || pending
        pane.fmSelect.isHidden = fmRows.isEmpty
        pane.fmSelect.state = count == 0 ? .off : count == fmRows.count ? .on : .mixed
        pane.fmFilter.isHidden = fm.plan?.uncertain.isEmpty != false
        pane.fmAuto.isHidden = !linked || session?.ejectable != true || fm.plan?.canSendAutomatically != true
        pane.fmAuto.state = fm.autoEnabled ? .on : .off
        pane.fmExport.isHidden = fmRows.isEmpty
        pane.fmSend.isHidden = !linked || fmRows.isEmpty || session?.demo != nil
        pane.fmExport.isEnabled = count > 0
        pane.fmSend.isEnabled = count > 0
        pane.fmSend.title = fmHeld ? tr("Повторить (\(count))","Retry (\(count))") :
                                     tr("Отправить (\(count))","Scrobble (\(count))")
        pane.needsLayout = true
    }

    @objc func filterFMPlays() {
        guard !busy else { return }
        fmHeld = pane.fmFilter.selectedSegment == 1
        refreshFMRows(preserving:[])
    }

    @objc func selectFMPlays() {
        guard !busy else { return }
        if selected.count == fmRows.count { pane.table.deselectAll(nil) }
        else { pane.table.selectAll(nil) }
    }

    @objc func toggleFMAutomatic() {
        guard !busy, snapshots == nil, session?.ejectable == true else { return }
        fm.setAuto(pane.fmAuto.state == .on)
        updateFMButtons()
    }

    private var chosenFM: Set<String> { Set(selected.map { fmRows[$0].id }) }

    @objc func exportFMPlays() {
        guard !busy, snapshots == nil, !selected.isEmpty else { return }
        let plays = selected.map { fmRows[$0] }
        let save = NSSavePanel()
        save.nameFieldStringValue = "Poddrop.scrobbler.log"
        guard save.runModal() == .OK, let url = save.url else { return }
        do { try ScrobblePlan.log(plays).write(to:url,atomically:true,encoding:.utf8) }
        catch { message("Last.fm",tr("Не удалось сохранить файл.","Couldn’t save the file.")) }
    }

    @objc func sendFMPlays() {
        guard !busy, snapshots == nil, fm.connected, let current = session, current.demo == nil,
              current.store != nil, !selected.isEmpty else { return }
        let retry = fmHeld, ids = chosenFM, model = fm
        if retry && !confirm(tr("Повторить отправку?","Try again?"),
            tr("Если Last.fm уже принял треки, в профиле появятся дубли.",
               "If Last.fm already accepted these plays, retrying will create duplicates."),
            action:tr("Повторить","Retry")) { return }
        run(tr("Отправляю в Last.fm…","Scrobbling…"),cancellable:true,work:{ progress in
            try model.send(ids,retry:retry) { total in progress(tr("Отправлено \(total)","Sent \(total)")) }
        },done:{ result in
            self.refreshFMRows(preserving:ids)
            self.status(result.message)
        },failed:{ self.refreshFMRows(preserving:ids) })
    }
}

extension LegacyApp {
    func applicationDidBecomeActive(_ notification:Notification) {
        guard snapshots == nil, !busy, pane.section == .lastFM, fm.authorizing, NSApp.modalWindow == nil else { return }
        connectLastFM()
    }

    @objc func connectLastFM() {
        guard !busy, snapshots == nil, pane.section == .lastFM else { return }
        let model = fm, chosen = chosenFM
        if model.connected || model.needsRemoval {
            run(tr("Отключаю Last.fm…","Disconnecting Last.fm…"), work:{ _ in try model.disconnect() },
                done:{ self.refreshFMRows(preserving:chosen) },
                failed:{ self.refreshFMRows(preserving:chosen) })
        } else if fmKeychainBlocked {
            readLastFM()
        } else if model.authorizing {
            run(tr("Проверяю доступ…","Checking access…"),cancellable:true,work:{ _ in try model.finish() },
                done:{ self.refreshFMRows(preserving:chosen) },
                failed:{ self.refreshFMRows(preserving:chosen) })
        } else if let relay = model.relay {
            if confirm(tr("Подключить Last.fm?","Connect Last.fm?"),relay.notice,
                       action:tr("Открыть Last.fm","Open Last.fm")) {
                beginLastFM(LastFMAPI(relay:relay))
            }
        } else if let appKeys {
            beginLastFM(LastFMAPI(key:appKeys.key,secret:appKeys.secret))
        } else { customLastFM() }
    }

    private func beginLastFM(_ api:LastFMAPI) {
        let remember = pane.fmRemember.state == .on, model = fm, chosen = chosenFM
        run(tr("Подключаю Last.fm…","Connecting to Last.fm…"),cancellable:true,work:{ _ in
            try model.begin(api,remember:remember)
        },done:{ url in
            let opened = NSWorkspace.shared.open(url)
            if !opened { model.cancelAuthorization() }
            self.refreshFMRows(preserving:chosen)
            if !opened { self.message("Last.fm",tr("Не удалось открыть браузер.","Couldn’t open the browser.")) }
        })
    }

    @objc func customLastFM() {
        guard !busy, snapshots == nil, pane.section == .lastFM, !fm.connected else { return }
        if fm.authorizing {
            fm.cancelAuthorization()
            refreshFMRows(preserving:chosenFM)
            return
        }
        let dialog = NSAlert()
        dialog.messageText = tr("Ключи приложения Last.fm","Last.fm app keys")
        dialog.informativeText = tr("С вашими ключами Poddrop отправляет прослушивания напрямую в Last.fm.",
                                    "With your own keys, Poddrop sends plays directly to Last.fm.")
        let form = NSView(frame:NSRect(x:0,y:0,width:316,height:68))
        let key = NSSecureTextField(frame:NSRect(x:0,y:37,width:316,height:24))
        let secret = NSSecureTextField(frame:NSRect(x:0,y:4,width:316,height:24))
        key.placeholderString = "API key"
        secret.placeholderString = "Shared secret"
        key.setAccessibilityLabel("API key")
        secret.setAccessibilityLabel("Shared secret")
        form.addSubview(key)
        form.addSubview(secret)
        key.nextKeyView = secret
        dialog.accessoryView = form
        dialog.addButton(withTitle:tr("Подключить","Connect"))
        dialog.addButton(withTitle:tr("Отмена","Cancel")).keyEquivalent = "\u{1b}"
        dialog.window.initialFirstResponder = key
        defer { key.stringValue = ""; secret.stringValue = "" }
        guard dialog.runModal() == .alertFirstButtonReturn else { return }
        let fields = [key,secret].map { $0.stringValue.trimmingCharacters(in:.whitespacesAndNewlines) }
        guard fields.allSatisfy({ $0.count == 32 && $0.allSatisfy(\.isHexDigit) }) else {
            message("Last.fm",tr("Проверьте ключ и секрет приложения.","Check the API key and shared secret."))
            return
        }
        beginLastFM(LastFMAPI(key:fields[0],secret:fields[1]))
    }
}
