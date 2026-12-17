import SwiftUI
import AppKit
import MinpodKit

/// Runs without showing a window, using only generated metadata in memory.
@main
struct NavigationTests {
    @MainActor static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let model = PodModel { _ in TouchCovers(read: TouchCatalogTests.thumbnails) }
        let root = ContentView(model: model).environment(\.locale, model.language.locale)
        let view = NSHostingView(rootView: root)
        let frame = NSRect(x: 0, y: 0, width: 780, height: 550)
        // Recreate the transparent title bar from Window.hiddenTitleBar.
        // A borderless window cannot expose collisions with the traffic lights.
        let window = NSWindow(contentRect: frame,
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.contentView = view
        view.frame = frame
        let device = IPodDevice(mountPoint: FileManager.default.temporaryDirectory, volumeName: tr("Пример", "Sample"),
                                firewireGUID: nil, modelNumber: nil, serialNumber: nil, family: .classic6)
        let artistName = tr("Артист", "Artist"), albumName = tr("Диск", "Disc")
        let artistQuery = artistName.lowercased(), albumQuery = albumName.lowercased()
        func library(dropping: String? = nil) -> Library {
            let songs: [Track] = (1...700).compactMap { number in
                let artist = "\(artistName) \(number)"
                guard artist != dropping else { return nil }
                return Track(id: UInt32(number), dbid: UInt64(number), title: tr("Трек", "Track"), artist: artist,
                             album: albumName, genre: "", lengthMS: 120000, sizeBytes: UInt32(number * 1_000_000),
                             trackNumber: 1, year: 2011, ipodPath: ":iPod_Control:Music:F00:ABCD.mp3")
            }
            return Library(device: device, fingerprint: UUID().uuidString, songs: songs, folders: [:],
                           readOnly: nil, undo: nil, capacity: 160_000_000_000, free: 75_000_000)
        }
        func list(_ v: NSView) -> NSScrollView? {
            if let scroll = v as? NSScrollView, scroll.bounds.width > 350 { return scroll }
            for child in v.subviews { if let match = list(child) { return match } }
            return nil
        }
        func wait() async throws {
            try await Task.sleep(nanoseconds: 300_000_000)
            // Opening a simulated touch completes on a separate task. Wait for
            // the load itself on busy machines before asserting view state.
            for _ in 0..<100 where model.busy != nil {
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            view.layoutSubtreeIfNeeded()
        }
        func offset() throws -> CGFloat {
            guard let scroll = list(view) else { throw PodError("No matching NSScrollView") }
            return scroll.contentView.bounds.minY
        }
        let initial = library()
        model.library = initial
        try ArtistRows.run()
        try TouchCatalogTests.run()
        try await TouchCatalogTests.coverTests()
        try PlayerLooks.run()
        try await PodThumbnailsTests.run()
        for kind in LibraryIcon.Kind.allCases {
            guard NSImage(systemSymbolName: kind.rawValue, accessibilityDescription: nil) != nil
            else { throw PodError("Missing symbol \(kind.rawValue)") }
        }
        try deviceGallery()
        model.player = PlayerAppearance(.classic, volumeID: nil)
        func sidebarGlass(_ node: NSView) -> NSView? {
            if NSStringFromClass(type(of: node)) == "NSGlassEffectView", node.bounds.height > 300 { return node }
            for child in node.subviews { if let match = sidebarGlass(child) { return match } }
            return nil
        }
        func checkTitlebar(_ name: String, _ size: NSSize, _ appearance: NSAppearance.Name) async throws {
            window.setContentSize(size)
            window.appearance = NSAppearance(named: appearance)
            try await wait()
            guard let chrome = view.superview, let bitmap = chrome.bitmapImageRepForCachingDisplay(in: chrome.bounds)
            else { throw PodError.file }
            chrome.cacheDisplay(in: chrome.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: ".build/\(name).png"))
            let buttons: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
            let frames = buttons.compactMap { window.standardWindowButton($0) }.map { $0.convert($0.bounds, to: nil) }
            guard frames.count == 3, frames.allSatisfy({ !$0.isEmpty }) else { throw PodError("Missing window buttons") }
            if let glass = sidebarGlass(view) {
                let panel = glass.convert(glass.bounds, to: nil)
                let gap = frames.map { $0.minY - panel.maxY }.min()!
                print(name, "gap under buttons", gap, "pt", "panel", panel, "buttons", frames)
                guard gap >= 6 else { throw PodError("Sidebar overlaps the title bar") }
                guard panel.minY >= 6 else { throw PodError("Sidebar is clipped at the bottom") }
            } else if model.library != nil, NSClassFromString("NSGlassEffectView") != nil,
                      !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency,
                      !NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast {
                throw PodError("Missing sidebar glass")
            }
        }
        try await checkTitlebar("wide-dark", NSSize(width: 960, height: 620), .darkAqua)
        try await checkTitlebar("compact", frame.size, .aqua)
        let sampleRoot = FileManager.default.temporaryDirectory.appendingPathComponent("Poddrop-Albums-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: sampleRoot) }
        let examples = try SampleAlbums.make(at: sampleRoot)
        model.library = examples
        model.navigate(.artists)
        model.player = PlayerAppearance(PlayerLook(.classic, .black), volumeID: nil)
        let size = NSSize(width: 960, height: 658)
        try await checkTitlebar("artists", size, .aqua)
        model.player = PlayerAppearance(PlayerLook(.nano4, .orange), volumeID: nil)
        try await checkTitlebar("artists-dark", size, .darkAqua)
        model.query = "Eno"
        let artists = examples.rows(mode: .artists, trail: [], search: model.query)
        guard artists.count == 1, artists[0].kind == .artist, let key = artists.first?.folder else { throw PodError.invalid }
        model.requestRemoval(artists)
        guard model.confirmation?.ids.count == artists[0].songs.count else { throw PodError("Missing artist confirmation") }
        model.confirmation = nil
        model.openFolder(key, at: 0)
        try await checkTitlebar("artist-albums", size, .darkAqua)
        model.query = "Apollo"
        let albums = examples.rows(mode: .artists, trail: model.trail, search: model.query)
        guard albums.count == 1, albums[0].kind == .album, let album = albums.first?.folder,
              let source = model.thumbnails, let image = await source.image(for: albums[0].songs), image.width == 128
        else { throw PodError.invalid }
        model.openFolder(album, at: 0)
        guard model.query.isEmpty, model.trail == [key, album] else { throw PodError.invalid }
        try await checkTitlebar("album-tracks", size, .darkAqua)
        let tracks = examples.rows(mode: .artists, trail: model.trail, search: "")
        guard tracks.count == 12, tracks.allSatisfy({ $0.kind == .track }) else { throw PodError.invalid }
        for row in tracks {
            guard await source.image(for: row.songs[0]) === image, await source.image(forDBID: row.songs[0].dbid) === image else { throw PodError("Track artwork mismatch") }
        }
        model.goBack()
        guard model.query == "Apollo", model.trail == [key] else { throw PodError.invalid }
        model.goBack()
        guard model.query == "Eno", model.trail.isEmpty else { throw PodError.invalid }
        model.navigate(.albums)
        model.player = PlayerAppearance(.classic, volumeID: nil)
        try await checkTitlebar("albums", size, .aqua)
        let missing = examples.rows(mode: .albums, trail: [], search: "Ruins")
        guard missing.count == 1, missing[0].kind == .album, await source.image(for: missing[0].songs) == nil
        else { throw PodError("Missing art should use a placeholder") }
        model.navigate(.songs)
        try await checkTitlebar("all-tracks", size, .aqua)
        let guest = examples.rows(mode: .songs, trail: [], search: tr("Гость", "Guest"))
        guard guest.count == 1, let song = guest.first?.songs.first, song.artworkID == 0,
              await source.image(for: song) === image,
              await source.image(for: missing[0].songs[0]) == nil else { throw PodError("Filtered track artwork mismatch") }
        print("PASS · track artwork, shared album, search and missing cover")
        let selfTitled = "Duke Ellington & John Coltrane"
        let parent = examples.rows(mode: .folders, trail: [], search: selfTitled)
        let child = examples.rows(mode: .folders, trail: [FolderKey(title: selfTitled)], search: selfTitled)
        guard parent.first?.kind == .folder, child.first?.kind == .album else { throw PodError("Self-titled album") }
        let artistPath = [FolderKey(title: "Brian Eno")]
        let folders = examples.rows(mode: .folders, trail: [], search: "Brian Eno")
        let leaves = examples.rows(mode: .folders, trail: artistPath, search: "")
        guard folders.first?.kind == .folder, leaves.count == 7, leaves.allSatisfy({ $0.kind == .album }) else {
            throw PodError("Wrong thumbnail level in folders")
        }
        model.navigate(.folders)
        model.openFolder(artistPath[0], at: 0)
        try await checkTitlebar("album-folders", frame.size, .aqua)
        // A layout-only operation can reload exactly the same iTunesDB with a different ArtworkDB.
        model.library = examples
        guard let reloaded = model.thumbnails, source !== reloaded,
              await reloaded.image(for: albums[0].songs) != nil else { throw PodError("Artwork invalidation failed") }
        print("PASS · native thumbnails, album folders, no photos for artists, reload")
        print("PASS · artist levels, artist confirmation, device identification and colors")
        let touch = try TouchMedia.snapshot(product: 0x129E, songs: examples.songs, fingerprint: "test-touch")
        guard !touch.device.mountPoint.isFileURL, touch.readOnly != nil,
              !TouchUSB.products.contains(0x1297), !TouchUSB.products.contains(0x1261)
        else { throw PodError("Invalid USB device filter") }
        let first = TouchUSB.Connection(product: 0x129E, registryID: 1)
        let second = TouchUSB.Connection(product: 0x129E, registryID: 2)
        model.updateTouches([first])
        guard !model.browsingTouch, model.canEdit, model.busy == nil else { throw PodError("Touch displaced Classic") }
        model.disconnect()
        model.openTouch { _ in touch }
        try await wait()
        guard model.browsingTouch, !model.mounted, !model.canEdit, !model.canUndo,
              model.mode == .artists, !model.drop([sampleRoot]),
              model.library?.songs.count == examples.songs.count else { throw PodError("Touch must be read only") }
        model.requestRemoval(artists)
        guard model.confirmation == nil, model.busy == nil else { throw PodError("Unexpected touch edit") }
        try await checkTitlebar("touch", size, .aqua)
        guard let touchSource = model.thumbnails,
              let fallback = await touchSource.image(for: song),
              let shared = await touchSource.image(for: albums[0].songs), shared === fallback
        else { throw PodError("Missing touch album fallback") }
        model.navigate(.songs)
        try await checkTitlebar("touch-dark", frame.size, .darkAqua)
        model.eject()
        guard model.showingTouch, model.library == nil, !model.drop([sampleRoot]) else { throw PodError("Touch close") }
        try await checkTitlebar("touch-welcome", size, .aqua)
        model.openTouch { _ in throw PodError(TouchMedia.message(7)) }
        try await wait()
        guard model.touchNotice == TouchMedia.message(7) else { throw PodError("No trust prompt") }
        try await checkTitlebar("touch-locked", frame.size, .darkAqua)
        model.openTouch { _ in touch }
        model.updateTouches([])
        try await wait()
        guard !model.showingTouch, model.library == nil, model.busy == nil else { throw PodError("Stale touch session") }
        model.updateTouches([first, second])
        guard model.touchNotice == TouchMedia.message(5), model.busy == nil else { throw PodError("Multiple touches") }
        model.updateTouches([first], autoOpen: false)
        model.openTouch { _ in touch }
        try await wait()
        guard model.browsingTouch else { throw PodError("Reconnect") }
        model.updateTouches([second], autoOpen: false)
        guard model.showingTouch, model.library == nil else { throw PodError("Stale same-model library") }
        model.openTouch { _ in touch }
        try await wait()
        model.updateTouches([])
        guard !model.browsingTouch, model.library == nil, model.touchNotice == nil else { throw PodError("Detached") }
        print("PASS · touch trust, read-only browser, detach during load, multiple players, reconnect")
        model.navigate(.folders)
        model.library = initial
        window.setContentSize(frame.size)
        try await wait()
        precondition(SizeRange.parse("4", "3") == nil)
        precondition(SizeRange.parse("-1", "") == nil)
        precondition(SizeRange.parse("0,25", "0.5") == SizeRange(lower: 250000, upper: 500000))
        let opts = ListOptions(order: .largest, size: SizeRange.parse("10", "612")!)
        func rows(_ o: ListOptions) -> [BrowserRow] { initial.rows(mode: .folders, trail: [], search: artistQuery, options: o) }
        let chosen = rows(opts)
        var selection = RowSelection()
        selection.tap(chosen[2].id, in: chosen, range: false, additive: true)
        selection.tap(chosen[4].id, in: chosen, range: true, additive: false)
        precondition(selection.keys == Set(chosen[2...4].map(\.id)))
        selection.tap(chosen[7].id, in: chosen, range: false, additive: true)
        precondition(selection.keys.count == 4)
        selection.tap(chosen[2].id, in: chosen, range: false, additive: true)
        precondition(selection.keys.count == 3 && !selection.keys.contains(chosen[2].id))
        selection.selectAll(chosen)
        precondition(selection.keys.count == 603)
        model.requestRemoval(Array(chosen.prefix(3)))
        precondition(model.confirmation?.folders == 3 && model.confirmation?.ids.count == 3)
        precondition(model.confirmation?.total == 1_833_000_000)
        model.confirmation = nil
        precondition(chosen.count == 603 && chosen.first?.name == "\(artistName) 612" && chosen.last?.name == "\(artistName) 10")
        precondition(rows(ListOptions(order: .smallest)).first?.bytes == 1_000_000)
        precondition(rows(ListOptions(order: .name)).first?.name == "\(artistName) 1")
        precondition(rows(ListOptions(order: .nameReverse)).first?.name == "\(artistName) 700")
        model.query = artistQuery
        model.navigation.options = opts
        try await wait()
        guard let scroll = list(view) else { throw PodError("Missing scroll view") }
        let index = 414
        let position = CGFloat(index * 62 - 147)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: position))
        scroll.reflectScrolledClipView(scroll.contentView)
        try await wait()
        let actual = try offset()
        guard abs(actual - position) < 1 else { throw PodError("Scrolling failed · \(actual)") }
        let folder = chosen[index].folder!
        for deleted in [false, true] {
            model.openFolder(folder, at: index)
            try await wait()
            guard try offset() == 0, model.query.isEmpty, !model.navigation.options.size.active else { throw PodError("Child inherited filters") }
            model.query = albumQuery
            model.openFolder(FolderKey(title: albumName), at: 0)
            try await wait()
            model.goBack()
            try await wait()
            guard model.query == albumQuery else { throw PodError("First level query") }
            if deleted { model.library = library(dropping: folder.title) }
            model.goBack()
            try await wait()
            let restored = try offset()
            print("Deleted:", deleted, "actual:", actual, "restored:", restored)
            guard abs(restored - actual) < 1, model.query == artistQuery, model.navigation.options == opts else {
                throw PodError("Did not restore list position, search, filters and sorting")
            }
        }
        print("PASS · navigation, sorting and filters")
    }

    @MainActor static func deviceGallery() throws {
        let models = ["MB029", "MC297", "MA452", "M9436", "MB253", "MB657",
                      "MC046", "MC692", "MD477", "MB231", "MC750", "A9999"]
        let content = VStack(spacing: 30) {
            ForEach(0..<2, id: \.self) { row in
                HStack(alignment: .bottom, spacing: 12) {
                    ForEach(0..<6, id: \.self) { col in
                        let code = models[row * 6 + col]
                        let look = PlayerLook.identify(model: code, usb: nil)
                        VStack(spacing: 5) {
                            DeviceArt(look: look).frame(width: 102, height: 122)
                                .shadow(color: .black.opacity(0.16), radius: 3, y: 4).padding(.bottom, 8)
                            Text(look.title).font(.system(size: 14, weight: .semibold))
                            Text(look.detail ?? look.finish?.name ?? "").font(.system(size: 11)).foregroundStyle(.secondary)
                        }.frame(width: 136)
                    }
                }
            }
        }
        .padding(32).background(LinearGradient(colors: [Color(rgb: 0xE2F3FF), .white, Color(rgb: 0xEBECFA)],
                                              startPoint: .topLeading, endPoint: .bottomTrailing))
        .environment(\.colorScheme, .light)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        guard let image = renderer.cgImage, let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        else { throw PodError.file }
        try data.write(to: URL(fileURLWithPath: ".build/devices.png"))
    }
}
