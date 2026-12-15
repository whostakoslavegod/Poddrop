import AppKit
import UniformTypeIdentifiers
import SwiftUI
import MinpodKit

enum Operation {
    case add([URL])
    case remove(Set<UInt32>)
    case undo
    case repair([ArtworkIssue], URL?)
    case optimize(CoverLayout)
    case group([SplitAlbum])
}

@MainActor
final class PodModel: ObservableObject {
    static let shared = PodModel()
    private let detector = IPodDetector()
    private let touchObserver = TouchObserver()
    private let touchCovers: (TouchUSB.Connection) -> TouchCovers

    init(touchCovers: @escaping (TouchUSB.Connection) -> TouchCovers = TouchCovers.usb) {
        self.touchCovers = touchCovers
    }

    private var touchRead: Task<Library, Error>?
    @Published private(set) var touches = [TouchUSB.Connection]()
    @Published private(set) var touchNotice: String?
    var browsingTouch: Bool { library?.isTouch == true }
    var showingTouch: Bool { library == nil && welcomeLook == nil && !touches.isEmpty && !demo }
    private var started = false
    private var demoRoot: URL?
    private var store: PodStore?
    private var job = UUID()

    @Published var navigation = FolderNavigation()
    @Published var showSettings = false
    @Published var language = AppLanguage.current {
        didSet {
            AppLanguage.current = language
            report = nil
            issues = nil
            navigate(mode)
        }
    }
    @Published var flac = FLACOptions.saved() {
        didSet { flac.save() }
    }
    var hasActiveWork: Bool { busy != nil }
    @Published var showArtwork = false
    @Published var issues: [ArtworkIssue]?
    @Published var layoutProposal: CoverLayout?
    @Published var grouping: AlbumReview?
    @Published var confirmation: RemovalRequest?
    @Published var saveAudio = UserDefaults.standard.object(forKey: "saveRemovedAudio") as? Bool ?? true {
        didSet { UserDefaults.standard.set(saveAudio, forKey: "saveRemovedAudio") }
    }
    @Published var onlineCovers = UserDefaults.standard.object(forKey: "onlineCovers") as? Bool ?? true {
        didSet { UserDefaults.standard.set(onlineCovers, forKey: "onlineCovers") }
    }
    private var scan: Task<[ArtworkIssue], Error>?
    private var planning: Task<CoverLayout, Error>?
    private var albumScan: Task<[SplitAlbum], Error>?
    private var pendingWrite: Task<(Report,Library), Error>?
    @Published var canCancel = false
    // ArtworkDB can change even when iTunesDB has the same fingerprint (Cover Flow layout).
    private(set) var thumbnails: PodThumbnails?
    @Published var library: Library? {
        didSet {
            thumbnails = library.map {
                let covers = $0.isTouch ? touches.first.map(touchCovers) : nil
                return PodThumbnails(device: $0.device, songs: $0.songs, touch: covers)
            }
        }
    }
    @Published private(set) var welcomeLook: PlayerLook?
    @Published var player = PlayerAppearance(.unknown, volumeID: nil)
    @Published var busy: String?
    @Published var report: Report?
    @Published var warning: String?
    @Published var mode = Mode.folders
    @Published var trail: [FolderKey] = []
    @Published var query = ""
    @Published var showInfo = false
    @Published var showReport = false
    var demo: Bool { demoRoot != nil }
    var canEdit: Bool { library != nil && !browsingTouch && busy == nil && library?.readOnly == nil }
    var canUndo: Bool { canEdit && library?.undo != nil }
    var mounted: Bool {
        guard let device = library?.device, !browsingTouch, !demo else { return false }
        let url = device.mountPoint.standardizedFileURL
        return url.deletingLastPathComponent().path == "/Volumes" && url.path != "/Volumes/Macintosh HD" &&
               (try? url.resourceValues(forKeys: [.isVolumeKey]).isVolume) == true
    }

    func start() {
        guard !started else { return }
        started = true
        detector.onChange = { [weak self] devices in
            Task { @MainActor in self?.disks(devices) }
        }
        detector.start()
        disks(detector.currentDevices())
        touchObserver.start { [weak self] products in self?.updateTouches(products) }
    }

    func disks(_ devices: [IPodDevice]) {
        guard !demo, busy == nil, !browsingTouch else { return }
        if let device = library?.device {
            if !FileManager.default.fileExists(atPath: device.iTunesDBURL.path) { disconnect() }
        }
        if library == nil {
            if devices.count == 1, let device = devices.first { open(device.mountPoint) }
            else { welcomeLook = nil }
        }
    }

    func checkUSB() {
        if started { touchObserver.refresh() }
    }

    func updateTouches(_ devices: [TouchUSB.Connection], autoOpen: Bool = true) {
        guard touches != devices else { return }
        touches = devices
        touchNotice = devices.count > 1 ? TouchMedia.message(5) : nil
        if let read = touchRead {
            read.cancel()
            touchRead = nil
            busy = nil
        }
        if browsingTouch { disconnect() }
        if autoOpen, devices.count == 1, showingTouch, busy == nil { openTouch() }
        if started, devices.isEmpty, busy == nil { disks(detector.currentDevices()) }
    }

    func openTouch(read: @escaping @Sendable (UInt16) throws -> Library = { try TouchMedia.library($0) }) {
        guard busy == nil, touches.count == 1, let connection = touches.first else { return }
        let reload = browsingTouch
        touchNotice = nil
        busy = tr("Читаю медиатеку iPod touch…", "Reading the iPod touch library…")
        let task = Task.detached(priority: .userInitiated) { try read(connection.product) }
        touchRead = task
        Task {
            let result = await task.result
            guard !task.isCancelled else { return }
            checkUSB()
            guard !task.isCancelled, touches == [connection] else { return }
            defer {
                touchRead = nil
                busy = nil
                if started, !browsingTouch { disks(detector.currentDevices()) }
            }
            switch result {
            case .success(let snapshot):
                if !reload { navigate(.artists) }
                clearDemo()
                store = nil
                issues = nil
                report = nil
                confirmation = nil
                grouping = nil
                layoutProposal = nil
                welcomeLook = nil
                player = PlayerAppearance(PlayerLook(.touch), volumeID: nil)
                library = snapshot
                while !trail.isEmpty && snapshot.rows(mode: mode, trail: trail, search: "").isEmpty { goBack() }
            case .failure(let error):
                if library == nil { touchNotice = error.localizedDescription }
                else { warning = error.localizedDescription }
            }
        }
    }

    func openSyncApp(_ id: String) {
        let ws = NSWorkspace.shared
        guard let url = ws.urlForApplication(withBundleIdentifier: id) else {
            warning = tr("Не удалось найти приложение на Mac.", "Couldn’t find the app on this Mac.")
            return
        }
        ws.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { [weak self] _, error in
            if let error { Task { @MainActor in self?.warning = error.localizedDescription } }
        }
    }

    func selectDevice() {
        guard busy == nil else { return }
        let picker = NSOpenPanel()
        picker.canChooseFiles = false
        picker.canChooseDirectories = true
        picker.directoryURL = URL(fileURLWithPath: "/Volumes")
        picker.prompt = tr("Открыть iPod", "Open iPod")
        picker.message = tr("Выберите диск iPod в разделе «Места».", "Select the iPod drive under Locations.")
        if picker.runModal() == .OK, let url = picker.url { open(url) }
    }

    func open(_ input: URL) {
        guard busy == nil, input.isFileURL else { return }
        var root = input.standardizedFileURL
        if root.lastPathComponent.lowercased() == "itunesdb" { root.deleteLastPathComponent() }
        if root.lastPathComponent.lowercased() == "itunes" && root.deletingLastPathComponent().lastPathComponent.lowercased() == "ipod_control" { root.deleteLastPathComponent() }
        if root.lastPathComponent.lowercased() == "ipod_control" { root.deleteLastPathComponent() }
        guard FileManager.default.fileExists(atPath: root.appendingPathComponent("iPod_Control").path) else {
            warning = tr("Здесь нет папки iPod_Control. Выберите диск iPod целиком в разделе «Места».", "The iPod_Control folder is missing. Select the entire iPod drive under Locations.")
            return
        }
        load(PodStore(detector.makeDevice(at: root)))
    }

    func openDemo() {
        guard busy == nil, library == nil else { return }
        do {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("Poddrop-demo-" + UUID().uuidString)
            let device = try Fixture.make(at: root.appendingPathComponent("Demo"))
            demoRoot = root
            load(PodStore(device, storage: root.appendingPathComponent("Mac")))
        } catch { warning = error.localizedDescription }
    }

    func refresh() {
        guard busy == nil else { return }
        checkUSB()
        if browsingTouch || (showingTouch && touches.count == 1) { openTouch(); return }
        guard let store else { disks(detector.currentDevices()); return }
        if demo { load(store, reload: true) }
        else { load(PodStore(detector.makeDevice(at: store.device.mountPoint)), reload: true) }
    }

    private func load(_ next: PodStore, reload: Bool = false) {
        guard busy == nil else { return }
        busy = tr("Открываю медиатеку…", "Opening library…")
        Task {
            defer { busy = nil }
            let player = await Task.detached(priority: .userInitiated) { PlayerAppearance.detect(next.device) }.value
            if library == nil { welcomeLook = player.look }
            do {
                let snapshot = try await Task.detached(priority: .userInitiated) { try next.load() }.value
                if !reload {
                    if demo, store != nil { clearDemo() }
                    navigate(.folders)
                }
                self.player = player
                library = snapshot
                welcomeLook = nil
                issues = nil
                store = next
                report = nil
            } catch {
                if reload || library == nil {
                    disconnect()
                    // A mounted player can have a recognizable case but an unsupported music database.
                    if FileManager.default.fileExists(atPath: next.device.controlDir.path) { welcomeLook = player.look }
                }
                warning = error.localizedDescription
            }
        }
    }

    func clearDemo() {
        if let demoRoot { try? FileManager.default.removeItem(at: demoRoot) }
        demoRoot = nil
    }

    func disconnect() {
        grouping = nil
        layoutProposal = nil
        confirmation = nil
        clearDemo()
        library = nil
        welcomeLook = nil
        player = PlayerAppearance(.unknown, volumeID: nil)
        issues = nil
        store = nil
        report = nil
        navigate(.folders)
    }

    func eject() {
        guard busy == nil, let library else { return }
        if mounted {
            do { try NSWorkspace.shared.unmountAndEjectDevice(at: library.device.mountPoint) }
            catch { warning = tr("Не удалось извлечь iPod. Закройте программы, использующие плеер, и попробуйте ещё раз.", "Couldn’t eject the iPod. Close other apps using it and try again."); return }
        }
        disconnect()
    }

    func navigate(_ next: Mode) {
        navigation.reset()
        showArtwork = false
        mode = next
        trail = []
        query = ""
    }

    func pickTracks() {
        guard canEdit else { return }
        let picker = NSOpenPanel()
        picker.canChooseFiles = true
        picker.canChooseDirectories = true
        picker.allowsMultipleSelection = true
        picker.prompt = tr("Добавить", "Add")
        picker.message = demo ? tr("Добавить в деморежим", "Add to Demo") : tr("Выберите файлы или папки для переноса на iPod.", "Select files or folders to copy to your iPod.")
        if picker.runModal() == .OK { perform(.add(picker.urls)) }
    }

    func showBackups() {
        guard let store, !demo else { return }
        do {
            try FileManager.default.createDirectory(at: store.backups, withIntermediateDirectories: true)
            NSWorkspace.shared.open(store.backups)
        } catch { warning = error.localizedDescription }
    }

    func drop(_ urls: [URL]) -> Bool {
        guard !browsingTouch, !showingTouch else { return false }
        guard busy == nil, !urls.isEmpty, urls.allSatisfy(\.isFileURL) else { return false }
        guard library != nil else { if urls.count == 1 { open(urls[0]); return true }; return false }
        guard canEdit else { return false }
        perform(.add(urls))
        return true
    }

    func requestRemoval(_ rows: [BrowserRow]) {
        guard canEdit, let library, !rows.isEmpty else { return }
        let request = RemovalRequest(rows: rows, fingerprint: library.fingerprint)
        let entireArtist = mode == .artists && trail.isEmpty
        if saveAudio && rows.count == 1 && !entireArtist { perform(.remove(request.ids)) }
        else { confirmation = request }
    }

    func confirmRemoval(_ request: RemovalRequest) {
        guard library?.fingerprint == request.fingerprint else { warning = PodError.changed.localizedDescription; return }
        perform(.remove(request.ids))
    }

    func chooseCover(_ issue: ArtworkIssue) {
        guard canEdit else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.prompt = tr("Установить", "Use Artwork")
        panel.message = tr("Выберите обложку для проблемных треков альбома «\(issue.title)».", "Choose artwork for the affected tracks on “\(issue.title)”.")
        if panel.runModal() == .OK, let url = panel.url { perform(.repair([issue], url)) }
    }

    func checkArtwork() {
        guard busy == nil, let store, let snapshot = library else { return }
        showArtwork = true
        let token = UUID()
        job = token
        busy = tr("Проверяю обложки…", "Checking artwork…")
        canCancel = true
        issues = nil
        let update: ProgressText = { [weak self] text in
            Task { @MainActor in if self?.job == token, self?.busy != nil {
                self?.busy = text
            } }
        }
        let task = Task.detached(priority: .userInitiated) { try store.auditArtwork(snapshot, progress: update) }
        scan = task
        Task {
            defer { job = UUID(); busy = nil; canCancel = false; scan = nil }
            do { issues = try await task.value }
            catch is CancellationError { }
            catch { warning = error.localizedDescription }
        }
    }

    func inspectLayout() {
        guard canEdit, let store, let snapshot = library else { return }
        let token = UUID()
        job = token
        busy = tr("Анализирую порядок обложек…", "Checking the artwork order…")
        canCancel = true
        let task = Task.detached(priority: .userInitiated) { [weak self] in
            try store.previewLayout(snapshot) { [weak self] text in
                Task { @MainActor in
                    if self?.job == token { self?.busy = text }
                }
            }
        }
        planning = task
        Task {
            defer { job = UUID(); busy = nil; canCancel = false; planning = nil }
            do {
                let plan = try await task.value
                if !task.isCancelled { layoutProposal = plan }
            } catch is CancellationError {}
            catch { warning = error.localizedDescription }
        }
    }

    func findSplitAlbums() {
        guard canEdit, let store, let snapshot = library else { return }
        busy = tr("Ищу дубли альбомов в Cover Flow…", "Looking for duplicate albums in Cover Flow…")
        canCancel = true
        let task = Task.detached(priority: .userInitiated) {
            try store.splitAlbums(in: snapshot) { _ in }
        }
        albumScan = task
        Task {
            defer { busy = nil; canCancel = false; albumScan = nil }
            do {
                let albums = try await task.value
                if !task.isCancelled { grouping = AlbumReview(albums: albums) }
            } catch is CancellationError {}
            catch { warning = error.localizedDescription }
        }
    }

    func stopWork() {
        albumScan?.cancel()
        planning?.cancel()
        scan?.cancel()
        pendingWrite?.cancel()
        canCancel = false
    }

    func perform(_ operation: Operation) {
        guard canEdit, let store, let snapshot = library else { return }
        let token = UUID()
        let keepAudio = saveAudio
        let conversion = flac
        let online = onlineCovers && !demo
        job = token
        busy = tr("Проверяю медиатеку…", "Checking library…")
        report = nil
        let update: ProgressText = { [weak self] text in
            Task { @MainActor in if self?.job == token, self?.busy != nil {
                if text == tr("Записываю обложки…", "Saving artwork…") || text == tr("Обновляю медиатеку iPod…", "Updating the iPod library…") || text == CoverLayout.writing {
                    self?.canCancel = false
                }
                self?.busy = text
            } }
        }
        let task = Task.detached(priority: .userInitiated) { () throws -> (Report,Library) in
            let result: Report
            switch operation {
            case .add(let urls): result = try await store.add(urls, to: snapshot, online: online, flac: conversion, progress: update)
            case .remove(let ids): result = try store.remove(ids, from: snapshot, keepAudio: keepAudio, progress: update)
            case .undo: result = try store.undo(snapshot, progress: update)
            case .group(let albums): result = try store.groupAlbums(albums, in: snapshot, progress: update)
            case .optimize(let plan): result = try store.optimizeLayout(plan, in: snapshot, progress: update)
            case .repair(let issues, let image):
                result = try await store.repair(issues, in: snapshot, online: online, image: image, progress: update)
            }
            return (result, try store.load())
        }
        switch operation {
        case .repair, .add, .optimize: pendingWrite = task; canCancel = true
        case .remove, .undo, .group: break
        }
        Task {
            var rescan = false
            defer {
                job = UUID()
                busy = nil
                pendingWrite = nil
                canCancel = false
                if rescan { checkArtwork() }
            }
            do {
                let (result, updated) = try await task.value
                library = updated
                report = result
                if case .add = operation { navigate(.folders) }
                if snapshot.fingerprint != updated.fingerprint || snapshot.undo != updated.undo {
                    issues = nil
                    rescan = showArtwork
                }
                while !trail.isEmpty && updated.rows(mode: mode, trail: trail, search: "").isEmpty { goBack() }
            } catch is CancellationError { report = Report(text: tr("Операция отменена", "Operation canceled")) }
            catch {
                if !FileManager.default.fileExists(atPath: store.dbFile.path) { disconnect() }
                warning = error.localizedDescription
            }
        }
    }
}
