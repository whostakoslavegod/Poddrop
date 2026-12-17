import AppKit
import MinpodKit

@main
enum LegacyMain {
    static func main() {
        let arguments = CommandLine.arguments
        if arguments.contains("--self-test") {
            do {
                LegacyCancellation.start()
                print(try SelfCheck.run { _ in })
                return
            } catch {
                fputs(error.localizedDescription + "\n",stderr)
                exit(EXIT_FAILURE)
            }
        }
        var snapshots: URL?
        if let position = arguments.firstIndex(of:"--ui-test") {
            guard arguments.indices.contains(position+1), !arguments[position+1].isEmpty,
                  !arguments[position+1].hasPrefix("-") else { exit(EXIT_FAILURE) }
            snapshots = URL(fileURLWithPath:arguments[position+1],isDirectory:true)
        }
        let app = NSApplication.shared
        app.setActivationPolicy(snapshots == nil ? .regular : .accessory)
        let controller = LegacyApp(snapshots:snapshots)
        app.delegate = controller
        withExtendedLifetime(controller) { app.run() }
        if controller.testFailed { exit(EXIT_FAILURE) }
    }
}

/// Each open operation owns a fresh snapshot and thumbnail cache. USB-only
/// sessions have no PodStore. Demo storage survives until its last queued job.
final class LegacySession {
    let store: PodStore?
    let library: Library
    let demo: DemoDisk?
    let touch: TouchUSB.Connection?
    let appearance: PlayerLook
    let art: LegacyArt
    let ejectable: Bool
    let readOnly: String?

    var modelName:String {
        if let touch, let generation = TouchMedia.detail(touch.product,model:library.device.modelNumber) {
            return appearance.title + " " + generation
        }
        return appearance.modelName(partNumber:library.device.modelNumber)
    }

    var connection:String {
        if demo != nil { return tr("Демо на Mac","Demo on Mac") }
        if touch != nil { return tr("USB через службу iOS","USB via iOS device service") }
        if !ejectable { return tr("Копия медиатеки","Library copy") }
        return appearance.body.diskConnection
    }

    init(store: PodStore, demo: DemoDisk? = nil) throws {
        self.store = store
        self.demo = demo
        touch = nil
        appearance = demo == nil ? PlayerAppearance.detect(store.device).look : .classic
        library = try store.openLibrary(appearance:appearance, demo:demo != nil)
        art = LegacyArt(library)
        ejectable = demo == nil && store.isMountedPlayer
        readOnly = library.readOnly
    }

    init(touch: TouchUSB.Connection) throws {
        guard TouchUSB.connected() == [touch] else { throw PodError(TouchMedia.message(4)) }
        library = try TouchMedia.library(touch.product)
        guard TouchUSB.connected() == [touch] else { throw PodError(TouchMedia.message(4)) }
        self.touch = touch
        art = LegacyArt(library,touch:touch)
        appearance = PlayerLook(.touch)
        store = nil
        demo = nil
        ejectable = false
        readOnly = library.readOnly
    }

    static func disk(_ root: URL) throws -> LegacySession {
        let device = IPodDetector().makeDevice(at:root)
        let storage = PodStore.appHome.deletingLastPathComponent().appendingPathComponent("Poddrop Legacy")
        return try LegacySession(store:PodStore(device,storage:storage))
    }

    func reloaded() throws -> LegacySession {
        if let touch { return try LegacySession(touch:touch) }
        if let demo { return try LegacySession(store:demo.store,demo:demo) }
        return try LegacySession.disk(library.device.mountPoint)
    }

    func writableStore() throws -> PodStore {
        if let readOnly { throw PodError(readOnly) }
        guard let store, touch == nil, !library.isTouch, library.readOnly == nil else { throw PodError.invalid }
        if demo == nil { try store.checkConnectedPlayer(library) }
        return store
    }
}

final class LegacyApp: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let snapshots: URL?
    var testFailed = false
    let worker = DispatchQueue(label:"local.poddrop.legacy.library",qos:.userInitiated)
    let pane = LegacyPane(frame:NSRect(x:0,y:0,width:935,height:627))
    var window: NSWindow!
    var session: LegacySession?
    let fm: LegacyScrobbler
    let appKeys = LastFMAppKeys.configured()
    var fmRows = [ScrobbleEvent]()
    var fmTracks = [UInt64:Track]()
    var fmHeld = false
    var fmKeychainBlocked = false
    lazy var fmDate: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = AppLanguage.current.locale
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        formatter.doesRelativeDateFormatting = true
        return formatter
    }()
    var job: UUID?
    var report: Report?
    let detector = IPodDetector()
    var touchTimer: Timer?
    var knownTouches = [TouchUSB.Connection]()
    var refreshVolumes = false
    var history = [LegacyLocation]()
    var options = ListOptions()
    var rows = [BrowserRow]()
    var issues = [ArtworkIssue]()
    var groups = [SplitAlbum]()
    var layoutPlan: CoverLayout?
    var matches = [Int]()
    var scanned = false
    var thumbnailBatch = [ThumbnailRequest]()
    var fetching = false
    lazy var defaultMusic = NSImage(size:NSSize(width:38,height:38),flipped:false) { rect in
        NSColor.systemGray.withAlphaComponent(0.15).setFill()
        rect.fill()
        let attributes: [NSAttributedString.Key:Any] = [.font:NSFont.systemFont(ofSize:23,weight:.medium),.foregroundColor:NSColor.secondaryLabelColor]
        ("♫" as NSString).draw(at:NSPoint(x:8,y:5),withAttributes:attributes)
        return true
    }
    var busy: Bool { job != nil }
    var editable: Bool { !busy && session?.store != nil && session?.readOnly == nil }
    func canUseTool(_ section:Section) -> Bool {
        guard editable, let model = session?.store?.deviceBody else { return false }
        switch section {
        case .layout: return model.supportsLayout
        case .artwork: return model.supportsArtworkRepair
        case .groups: return model.supportsGrouping
        default: return false
        }
    }
    var keepAudio: Bool { UserDefaults.standard.object(forKey:"saveRemovedAudio") as? Bool ?? true }
    var online: Bool { snapshots == nil && session?.demo == nil && UserDefaults.standard.bool(forKey:"onlineCovers") }

    init(snapshots: URL?) {
        self.snapshots = snapshots
        fm = snapshots.map { LegacyScrobbler(directory:$0.appendingPathComponent("PreviewHistory")) } ?? LegacyScrobbler()
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        window = NSWindow(contentRect:pane.bounds,styleMask:[.titled,.closable,.miniaturizable,.resizable],
                          backing:.buffered,defer:false)
        window.contentMinSize = NSSize(width:842,height:560)
        window.contentView = pane
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.title = "Poddrop Legacy"
        window.center()
        attachControls()
        installMenus()
        display(nil)
        if let snapshots {
            runPreview(in:snapshots)
            return
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps:true)
        detectPlayers()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ sender:NSApplication) -> NSApplication.TerminateReply {
        if busy { NSSound.beep(); return .terminateCancel }
        return .terminateNow
    }
    func windowShouldClose(_ sender:NSWindow) -> Bool {
        if busy { NSSound.beep() }
        return !busy
    }
    func applicationWillTerminate(_ notification:Notification) {
        touchTimer?.invalidate()
        session = nil
    }

    func attachControls() {
        func bind(_ buttons:[NSControl],_ action:Selector) {
            for b in buttons { b.target = self; b.action = action }
        }
        bind([pane.backups],#selector(showBackups))
        bind([pane.open,pane.tryOpen],#selector(openDisk))
        bind([pane.demo,pane.tryDemo],#selector(startDemo))
        bind([pane.check,pane.tryCheck],#selector(runChecks))
        bind([pane.prefs],#selector(preferences))
        bind([pane.eject],#selector(closeDevice))
        bind([pane.back],#selector(back))
        bind([pane.refresh],#selector(reload))
        bind([pane.info],#selector(details))
        bind([pane.sort],#selector(sortChanged))
        bind([pane.size],#selector(filterSize))
        bind([pane.add],#selector(addMusic))
        bind([pane.remove],#selector(removeMusic))
        bind([pane.undo],#selector(undoLast))
        bind([pane.cancel],#selector(stopOperation))
        bind([pane.tools],#selector(applyTool))
        bind([pane.manual],#selector(chooseImage))
        bind([pane.fmConnect],#selector(connectLastFM))
        bind([pane.fmKey],#selector(customLastFM))
        bind([pane.fmSelect],#selector(selectFMPlays))
        bind([pane.fmFilter],#selector(filterFMPlays))
        bind([pane.fmAuto],#selector(toggleFMAutomatic))
        bind([pane.fmSend],#selector(sendFMPlays))
        bind([pane.fmExport],#selector(exportFMPlays))
        bind(pane.sections,#selector(selectSection(_:)))
        pane.search.delegate = self
        pane.table.delegate = self
        pane.table.dataSource = self
        pane.table.target = self
        pane.table.doubleAction = #selector(openRow)
        pane.table.receive = { [weak self] in self?.importMusic($0) ?? false }
        pane.table.removeSelected = { [weak self] in self?.removeMusic() }
        pane.table.goBack = { [weak self] in self?.back() }
    }

    func status(_ text:String) {
        pane.status.stringValue = text
        pane.status.toolTip = text
    }

    @objc func stopOperation() {
        guard busy, pane.cancel.isEnabled else { return }
        LegacyCancellation.cancel()
        pane.cancel.isEnabled = false
        status(tr("Завершаю текущий шаг…","Finishing the current step…"))
    }

    /// The serial worker prevents a pending thumbnail request from racing
    /// replacement of ArtworkDB. The UI never interrupts a commit or restore.
    func run<Value>(_ title:String, cancellable:Bool = false,
                    work:@escaping (ProgressText) throws -> Value,
                    done:@escaping (Value) -> Void, failed:(() -> Void)? = nil) {
        guard !busy else { return }
        let id = UUID()
        job = id
        LegacyCancellation.start()
        pane.busy = true
        pane.cancel.isEnabled = cancellable
        pane.activity.startAnimation(nil)
        status(title)
        updateButtons()
        let relay = LegacyProgress(self)
        let progress: ProgressText = { text in
            DispatchQueue.main.async {
                guard let self = relay.controller, self.job == id else { return }
                self.status(text)
                if text == tr("Записываю обложки…","Saving artwork…") ||
                    text == tr("Обновляю медиатеку iPod…","Updating the iPod library…") || text == CoverLayout.writing {
                    self.pane.cancel.isEnabled = false
                }
            }
        }
        worker.async {
            let result = Result { try work(progress) }
            DispatchQueue.main.async {
                guard self.job == id else { return }
                self.job = nil
                self.pane.busy = false
                self.pane.activity.stopAnimation(nil)
                self.updateButtons()
                defer { self.fetchThumbnails() }
                switch result {
                case .success(let value): done(value)
                case .failure(let error):
                    failed?()
                    self.status(error.localizedDescription)
                    if !(error is LegacyCancelled) {
                        self.message(title,error.localizedDescription)
                    }
                }
            }
        }
    }
}


// The worker captures a reference only. Its weak target is always read
// from the main queue, where all controller state lives.
private final class LegacyProgress: @unchecked Sendable {
    weak var controller: LegacyApp?
    init(_ target: LegacyApp) { controller = target }
}
