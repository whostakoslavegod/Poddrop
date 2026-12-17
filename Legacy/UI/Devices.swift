import AppKit
import MinpodKit

extension LegacyApp {
    func detectPlayers() {
        guard snapshots == nil else { return }
        detector.onChange = { [weak self] devices in
            DispatchQueue.main.async { self?.volumesChanged(devices) }
        }
        detector.start()
        volumesChanged(detector.currentDevices())
        checkTouch()
        touchTimer = Timer.scheduledTimer(withTimeInterval:2.5,repeats:true) { [weak self] _ in
            if let self, self.refreshVolumes, !self.busy, NSApp.modalWindow == nil {
                self.volumesChanged(self.detector.currentDevices())
            }
            self?.checkTouch()
        }
    }

    private func volumesChanged(_ devices:[IPodDevice]) {
        guard snapshots == nil else { return }
        guard !busy, NSApp.modalWindow == nil else { refreshVolumes = true; return }
        refreshVolumes = false
        if let current = session {
            if current.ejectable && !devices.contains(where: { $0.mountPoint.standardizedFileURL == current.library.device.mountPoint.standardizedFileURL }) {
                display(nil)
            }
        } else if devices.count == 1, let device = devices.first {
            loadDisk(device.mountPoint)
        } else if devices.count > 1 {
            status(tr("Выберите нужный iPod через «Открыть диск».","Choose a player using Open iPod Disk."))
        }
    }

    private func checkTouch() {
        guard snapshots == nil, !busy, NSApp.modalWindow == nil else { return }
        if let s = session, s.ejectable, !FileManager.default.fileExists(atPath:s.library.device.mountPoint.path) {
            display(nil)
        }
        guard session == nil || session?.touch != nil else { return }
        let touches = TouchUSB.connected()
        guard knownTouches != touches else { return }
        knownTouches = touches
        if let active = session?.touch, touches != [active] { display(nil) }
        guard session == nil else { return }
        if touches.count == 1 { openTouch() }
        else if touches.count > 1 { status(TouchMedia.message(5)) }
        else { status("") }
    }

    @objc func openTouch() {
        guard snapshots == nil, !busy else { return }
        let touches = TouchUSB.connected()
        guard touches.count == 1, let touch = touches.first else {
            message("iPod touch",TouchMedia.message(touches.isEmpty ? 4 : 5))
            return
        }
        knownTouches = touches
        run(tr("Открываю iPod touch…","Opening iPod touch…"),work:{ _ in try LegacySession(touch:touch) },
            done:{ self.display($0) })
    }

    @objc func openDisk() {
        guard snapshots == nil, !busy else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.directoryURL = URL(fileURLWithPath:"/Volumes",isDirectory:true)
        panel.prompt = tr("Открыть iPod","Open iPod")
        panel.message = tr("Выберите диск iPod или папку с копией iPod_Control.",
                           "Choose an iPod disk or a folder containing a copy of iPod_Control.")
        if panel.runModal() == .OK, let url = panel.url { loadDisk(url) }
    }

    func loadDisk(_ input:URL) {
        guard !busy, snapshots == nil, input.isFileURL else { return }
        var root = input.standardizedFileURL.resolvingSymlinksInPath()
        if root.lastPathComponent.lowercased() == "ipod_control" { root.deleteLastPathComponent() }
        let folder = root.appendingPathComponent("iPod_Control")
        guard root.path != "/", (try? folder.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])).map({
            $0.isDirectory == true && $0.isSymbolicLink != true
        }) == true else {
            message("Poddrop Legacy",tr("Выберите диск с папкой iPod_Control.","Choose the disk containing iPod_Control."))
            return
        }
        let url = root
        run(tr("Открываю медиатеку…","Opening library…"),work:{ _ in try LegacySession.disk(url) },
            done:{ self.display($0) })
    }

    @objc func startDemo() {
        guard !busy, snapshots == nil, session?.demo == nil else { return }
        run(tr("Готовлю демо…","Preparing demo…"),work:{ _ in
            let demo = try DemoDisk()
            return try LegacySession(store:demo.store,demo:demo)
        },done:{ self.display($0) })
    }

    @objc func reload() {
        guard !busy, snapshots == nil else { return }
        if pane.section == .lastFM && (session == nil || fmKeychainBlocked) {
            readLastFM()
            return
        }
        guard let current = session else {
            volumesChanged(detector.currentDevices())
            if !busy, !TouchUSB.connected().isEmpty { openTouch() }
            return
        }
        run(tr("Обновляю медиатеку…","Refreshing library…"),work:{ _ in try current.reloaded() },
            done:{ self.display($0,reset:false) },failed:{ self.display(nil) })
    }

    @objc func closeDevice() {
        guard !busy, snapshots == nil, let current = session else { return }
        if current.ejectable {
            run(tr("Извлекаю iPod…","Ejecting iPod…"),work:{ _ in
                let device = current.library.device
                guard IPodDetector().makeDevice(at:device.mountPoint) == device else { throw PodError.changed }
                try NSWorkspace.shared.unmountAndEjectDevice(at:device.mountPoint)
            },done:{ self.display(nil) })
        } else {
            display(nil)
        }
    }

    func display(_ next:LegacySession?, reset:Bool = true, result:Report? = nil) {
        fm.clearDevice()
        session = next
        report = result
        pane.connected = next != nil
        pane.deviceImage.image = NSApp.applicationIconImage
        pane.space.isHidden = true
        pane.capacity.stringValue = ""
        pane.notice.stringValue = ""
        if let next {
            let lib = next.library
            let label = next.touch == nil ? next.modelName : next.appearance.title
            pane.device.stringValue = next.demo == nil ? label : tr("Демо iPod","Demo iPod")
            pane.device.toolTip = [lib.device.displayName,next.modelName,next.connection].joined(separator:"\n")
            pane.deviceImage.image = deviceIcon(next.appearance)
            pane.deviceInfo.stringValue = songCount(lib.songs.count)
            pane.eject.title = next.ejectable ? tr("Извлечь iPod","Eject iPod") :
                next.demo == nil ? tr("Закрыть","Close Library") : tr("Выйти из демо","Close Demo")
            if next.demo != nil {
                pane.capacity.stringValue = tr("Временная медиатека","Temporary library")
            } else if lib.capacity > 0 {
                pane.space.isHidden = false
                pane.space.doubleValue = max(0,min(1,1 - Double(lib.free) / Double(lib.capacity)))
                pane.capacity.stringValue = tr("Свободно \(bytes(lib.free)) из \(bytes(lib.capacity))",
                                               "\(bytes(lib.free)) free of \(bytes(lib.capacity))")
            } else if let touch = next.touch {
                pane.capacity.stringValue = TouchMedia.detail(touch.product,model:lib.device.modelNumber) ?? "USB"
            }
        } else {
            pane.device.stringValue = "Poddrop Legacy"
            pane.device.toolTip = nil
            pane.deviceInfo.stringValue = tr("Нет плеера","No iPod connected")
        }
        let keepFM = pane.section == .lastFM && next?.demo == nil
        let target:Section = keepFM ? .lastFM :
            (reset || (next?.readOnly != nil && pane.section.mode == nil) ? .folders : pane.section)
        navigate(target,reset:reset || target != pane.section,inserted:reset && next?.ejectable == true)
    }

    private func deviceIcon(_ look:PlayerLook) -> NSImage { look.legacyIcon }
}
