import SwiftUI
import AppKit
import MinpodKit

@main
struct Preview {
    // The preview executable has its own process-local registration domain. Avoid
    // assigning settings on the model, which would call its persistent setters.
    @MainActor private static func settingsModel(_ format: FLACOptions.Format, saveAudio: Bool) throws -> PodModel {
        UserDefaults.standard.register(defaults: [
            "saveRemovedAudio": saveAudio, "onlineCovers": true,
            "flacFormat": format.rawValue, "flacRate.MP3": 320
        ])
        let model = PodModel()
        guard model.saveAudio == saveAudio, model.onlineCovers, model.flac.format == format,
              format != .mp3 || model.flac.bitrate == 320
        else { throw PodError("Unexpected preview settings") }
        return model
    }

    @MainActor private static func snapshotPanel<V: View>(_ panel: V, _ name: String, dark: Bool = false) async throws {
        let view = NSHostingView(rootView: panel.environment(\.locale, AppLanguage.current.locale)
            .background(Color(nsColor: .windowBackgroundColor)))
        let frame = NSRect(origin: .zero, size: view.fittingSize)
        guard !frame.isEmpty else { throw PodError("Empty panel \(name)") }
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = view
        defer { window.contentView = nil }
        try await Task.sleep(nanoseconds: 300_000_000)
        view.layoutSubtreeIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw PodError.file }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]), !data.isEmpty else { throw PodError.file }
        try data.write(to: URL(fileURLWithPath: ".build/\(name).png"))
    }

    @MainActor static func main() async throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let alac = try settingsModel(.alac, saveAudio: false)
        let model = try settingsModel(.mp3, saveAudio: true)
        try await snapshotPanel(PodSettings(model: model), "settings")
        try await snapshotPanel(PodSettings(model: alac), "settings-alac", dark: true)
        print("PASS · settings, MP3 at 320 kbps with backups, ALAC without audio backups")
        let root = ContentView(model: model).environment(\.locale, model.language.locale)
        let view = NSHostingView(rootView: root)
        let frame = NSRect(x: 0, y: 0, width: 900, height: 580)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = view
        view.frame = frame
        func snapshot(_ name: String, dark: Bool = false) async throws {
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            try await Task.sleep(nanoseconds: 300_000_000)
            view.layoutSubtreeIfNeeded()
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw PodError.file }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            guard let data = bitmap.representation(using: .png, properties: [:]) else { throw PodError.file }
            try data.write(to: URL(fileURLWithPath: ".build/\(name).png"))
        }
        func waitForResult() async throws {
            for _ in 0..<300 {
                if model.busy == nil { break }
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            if let issue = model.warning { throw PodError(issue) }
            guard model.busy == nil else { throw PodError("Timed out") }
        }
        try await snapshot("start")
        try await snapshot("start-dark", dark: true)
        guard !model.drop([URL(string: "https://example.invalid/")!]),
              model.busy == nil else { throw PodError("Unexpected web link handler") }
        model.openDemo()
        defer { model.clearDemo() }
        try await waitForResult()
        guard let library = model.library, model.demo, model.canEdit else { throw PodError.invalid }
        guard model.player.look == PlayerLook(.classic, .silver), model.welcomeLook == nil else { throw PodError.invalid }
        try await snapshot("folders")
        func glassCount(_ parent: NSView) -> Int {
            let own = NSStringFromClass(type(of: parent)) == "NSGlassEffectView" ? 1 : 0
            return own + parent.subviews.map(glassCount).reduce(0, +)
        }
        let glass = glassCount(view)
        print("AppKit glass views", glass)
        if NSClassFromString("NSGlassEffectView") != nil,
           !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency,
           !NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast, glass < 3 {
            throw PodError("Missing glass in the Classic window")
        }
        model.findSplitAlbums()
        try await waitForResult()
        guard model.grouping?.albums.isEmpty == true else { throw PodError("Unexpected demo album grouping") }
        model.grouping = nil
        let atlas = tr("Атлас", "Atlas"), shore = tr("Берег", "Shore")
        let credits = [atlas, tr("Атлас feat. Луна", "Atlas feat. Luna"), tr("Атлас & Вектор", "Atlas & Vector")]
        let examples = credits.enumerated().map { i, artist -> Track in
            var t = library.songs[i]
            t.artist = artist
            t.albumArtist = atlas
            t.album = shore
            return t
        }
        guard let exampleGroup = GuestCredits.propose(examples, fingerprint: "", additionalReview: false) else { throw PodError.invalid }
        try await snapshotPanel(AlbumReviewView(model: model, review: AlbumReview(albums: [exampleGroup])), "groups")
        if let commandA = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                           context: nil, characters: "a", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0) {
            guard window.performKeyEquivalent(with: commandA) else { throw PodError(tr("Не сработало ⌘A", "⌘A failed")) }
            try await snapshot("selection")
        }
        model.checkArtwork()
        try await waitForResult()
        guard model.issues?.count == 2 else { throw PodError(tr("Не найдены альбомы без обложки", "Missing artwork not detected")) }
        try await snapshot("covers")
        let example = CoverLayout(fingerprint: "", original: Data(repeating: 0, count: 800_000), updated: Data(),
                                  sources: [LayoutFile(name: "demo", size: 252_000_000, hash: "")],
                                  outputs: [LayoutOutput(name: "demo", size: 245_000_000)],
                                  count: 1020, before: 310, after: 1000, canOptimize: true)
        try await snapshotPanel(CoverFlowDialog(model: model, plan: example), "layout")
        model.inspectLayout()
        try await waitForResult()
        guard model.layoutProposal?.canOptimize == false else { throw PodError("Empty artwork layout") }
        model.layoutProposal = nil
        let rowsToRemove = library.rows(mode: .folders, trail: [], search: "")
        model.navigate(.folders)
        model.requestRemoval(rowsToRemove)
        guard let batch = model.confirmation, batch.folders == 2, batch.ids.count == 3 else { throw PodError.invalid }
        model.confirmation = nil
        model.confirmRemoval(batch)
        try await waitForResult()
        guard model.library?.songs.isEmpty == true, model.canUndo else { throw PodError.invalid }
        model.perform(.undo)
        try await waitForResult()
        guard model.library?.fingerprint == library.fingerprint else { throw PodError.invalid }
        model.navigate(.folders)
        let rows = library.rows(mode: .folders, trail: [], search: "")
        guard rows.count == 2, let key = rows.first(where: { $0.name == atlas })?.folder else { throw PodError.invalid }
        model.trail = [key]
        let artistRows = library.rows(mode: .folders, trail: model.trail, search: "")
        guard let album = artistRows.first, let albumKey = album.folder, album.name == shore, album.songs.count == 2 else { throw PodError.invalid }
        model.trail.append(albumKey)
        try await snapshot("tracks", dark: true)
        model.perform(.remove(Set(album.songs.map(\.id))))
        try await waitForResult()
        guard model.canUndo, model.library?.songs.count == 1, model.trail.isEmpty else { throw PodError.invalid }
        try await snapshot("undo")
        model.perform(.undo)
        try await waitForResult()
        guard model.library?.songs.count == 3 else { throw PodError.invalid }
        let source = URL(fileURLWithPath: ".build/DemoInput")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let audio = source.appendingPathComponent("01 Test.wav")
        let samples = ByteWriter()
        samples.appendMagic("RIFF"); samples.appendUInt32(88236); samples.appendMagic("WAVE"); samples.appendMagic("fmt ")
        samples.appendUInt32(16); samples.appendUInt16(1); samples.appendUInt16(1); samples.appendUInt32(44100)
        samples.appendUInt32(88200); samples.appendUInt16(2); samples.appendUInt16(16); samples.appendMagic("data")
        samples.appendUInt32(88200); samples.appendZeros(88200)
        try samples.data.write(to: audio)
        guard model.drop([source]) else { throw PodError.invalid }
        try await waitForResult()
        guard let changed = model.library, changed.songs.count == 4,
              changed.rows(mode: .folders, trail: [], search: "demoinput").count == 1 else { throw PodError(model.report?.details.joined() ?? "Drop failed") }
        model.perform(.undo)
        try await waitForResult()
        guard model.library?.fingerprint == library.fingerprint else { throw PodError.invalid }
        model.eject()
        guard model.library == nil, !model.demo else { throw PodError.invalid }
        let other = FileManager.default.temporaryDirectory.appendingPathComponent("Appearance-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: other) }
        let device = try Fixture.make(at: other)
        func changeModel(_ code: String) throws {
            let info = "FirewireGuid: 0x000A2700123456AB\nModelNumStr: \(code)\n"
            try Data(info.utf8).write(to: device.sysInfoURL)
        }
        try changeModel("xMB257xx")
        model.open(other)
        try await waitForResult()
        guard model.player.look == PlayerLook(.nano3, .red) else { throw PodError.invalid }
        try changeModel("M9436")
        model.refresh()
        try await waitForResult()
        guard model.player.look == PlayerLook(.mini, .blue) else { throw PodError.invalid }
        model.disconnect()
        guard model.player.look == .unknown, model.welcomeLook == nil else { throw PodError.invalid }
        try changeModel("MC692")
        try FileManager.default.removeItem(at: device.iTunesDBURL)
        model.open(other)
        for _ in 0..<200 where model.busy != nil { try await Task.sleep(nanoseconds: 20_000_000) }
        guard model.warning != nil, model.library == nil, model.welcomeLook == PlayerLook(.nano6, .pink)
        else { throw PodError("Missing device on incompatible library") }
        model.warning = nil
        try await snapshot("unavailable")
        model.disks([])
        guard model.welcomeLook == nil else { throw PodError("Stale device after unplug") }
        print("PASS · player swap, refresh, disconnect and unreadable database")
        print("PASS · demo, ⌘A, cover scan, batch deletion, undo, navigation, folder drop, search, close")
    }
}
