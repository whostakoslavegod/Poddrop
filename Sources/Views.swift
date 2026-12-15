import SwiftUI
import AppKit
import MinpodKit

func volume(_ bytes: Int64) -> String {
    var n = Double(bytes), index = 0
    while n >= 1000 && index < 4 { n /= 1000; index += 1 }
    let unit = switch index {
    case 0: tr("байт", bytes == 1 ? "byte" : "bytes")
    case 1: tr("КБ", "KB")
    case 2: tr("МБ", "MB")
    case 3: tr("ГБ", "GB")
    default: tr("ТБ", "TB")
    }
    let value = n.formatted(.number.locale(AppLanguage.current.locale).precision(.fractionLength(0...(index >= 2 ? 1 : 0))))
    return value + " " + unit
}

private let accent = Color(nsColor: .systemBlue)
private let sheetColor = Color(nsColor: .textBackgroundColor)

private struct IconAction: View {
    let symbol: String
    let label: String
    var destructive = false
    var action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .frame(width: 31, height: 31)
                .foregroundStyle(hovered && destructive ? Color.red : Color.primary.opacity(0.75))
                .background(hovered ? Color.primary.opacity(0.08) : .clear, in: Circle())
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(label)
        .accessibilityLabel(label)
    }
}

struct ContentView: View {
    @ObservedObject var model: PodModel
    @State private var targeted = false

    private var dropTitle: String {
        if model.library == nil { return tr("Открыть диск iPod", "Open iPod Disk") }
        guard model.canEdit else { return tr("Запись недоступна", "Read-Only Library") }
        return model.demo ? tr("Добавить в деморежим", "Add to Demo Library") : tr("Добавить на iPod", "Add to iPod")
    }

    var body: some View {
        ZStack {
            if let library = model.library {
                BrowserView(model: model, library: library)
            } else {
                Welcome(model: model)
            }
            if targeted && !model.browsingTouch && !model.showingTouch {
                RoundedRectangle(cornerRadius: 22).fill(.regularMaterial)
                    .overlay { RoundedRectangle(cornerRadius: 22).stroke(accent, style: StrokeStyle(lineWidth: 3, dash: [8,6])) }
                    .overlay {
                        VStack(spacing: 14) {
                            Image(systemName: "arrow.down.to.line.compact").font(.system(size: 48, weight: .medium)).foregroundStyle(accent)
                            Text(dropTitle).font(.title2.bold())
                        }
                    }
                    .padding(14).allowsHitTesting(false)
            }
        }
        .frame(minWidth: 780, minHeight: 550)
        .contentShape(Rectangle())
        .dropDestination(for: URL.self) { urls, _ in model.drop(urls) } isTargeted: { targeted = $0 }
        .alert("Poddrop", isPresented: Binding(get: { model.warning != nil }, set: { if !$0 { model.warning = nil } })) {
            Button(tr("Закрыть", "Close")) { model.warning = nil }
        } message: { Text(model.warning ?? "") }
        .sheet(isPresented: $model.showInfo) { HelpView() }
        .sheet(isPresented: $model.showSettings) { PodSettings(model: model) }
        .sheet(item: $model.layoutProposal) { plan in
            CoverFlowDialog(model: model, plan: plan)
        }
        .sheet(item: $model.grouping) { review in
            AlbumReviewView(model: model, review: review)
        }
        .sheet(isPresented: $model.showReport) {
            VStack(alignment: .leading, spacing: 16) {
                Text(tr("Подробности", "Details")).font(.title2.bold())
                ScrollView {
                    Text((model.report?.details ?? []).joined(separator: "\n\n"))
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack { Spacer(); Button(tr("Готово", "Done")) { model.showReport = false }.keyboardShortcut(.defaultAction) }
            }.padding(24).frame(width: 480, height: 340)
        }
    }
}

private struct Welcome: View {
    @ObservedObject var model: PodModel
    @Environment(\.colorScheme) var scheme
    @Environment(\.accessibilityReduceTransparency) var opaque

    private var connectionTip: String {
        if model.showingTouch {
            if let message = model.touchNotice { return message }
            if model.busy != nil { return tr("Плеер подключён по USB. Загружаю список музыки для просмотра.", "Connected via USB. Loading the music library…") }
            return tr("Плеер подключён по USB. В Poddrop можно просмотреть музыку, а в Finder настроить синхронизацию.", "Browse your music in Poddrop. To set up syncing, select your iPod touch in Finder.")
        }
        if model.welcomeLook != nil {
            return model.busy != nil ? tr("Плеер найден. Дождитесь загрузки списка музыки.", "iPod detected. Loading the music library…") :
                tr("Плеер найден, но медиатеку открыть не удалось. Выберите диск с доступной базой iTunesDB.", "Poddrop found your iPod but couldn’t open its library. Select a disk with a readable iTunesDB file.")
        }
        return tr("Подключите iPod по USB. Для просмотра музыки на iPod touch разблокируйте плеер и подтвердите доверие к Mac.", "Connect your iPod via USB. To browse music on an iPod touch, unlock it and tap Trust if prompted.")
    }

    var body: some View {
        ZStack {
            Color(nsColor: .textBackgroundColor)
            if !opaque {
                RadialGradient(colors: [Color.cyan.opacity(scheme == .dark ? 0.26 : 0.18), .clear],
                               center: UnitPoint(x: 0.17, y: 0.24), startRadius: 12, endRadius: 425)
                RadialGradient(colors: [Color.indigo.opacity(scheme == .dark ? 0.32 : 0.18), .clear],
                               center: UnitPoint(x: 0.34, y: 0.82), startRadius: 2, endRadius: 385)
            }
            HStack(spacing: 76) {
                ZStack {
                    ForEach(0..<4) { i in
                        Circle().strokeBorder(LinearGradient(colors: [
                            Color.white.opacity(scheme == .dark ? 0.24 : 0.84),
                            accent.opacity(0.06), Color.indigo.opacity(0.16)
                        ], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1)
                        .frame(width: 246 + CGFloat(i * 42), height: 246 + CGFloat(i * 42))
                    }
                    DeviceArt(look: model.showingTouch ? PlayerLook(.touch) : model.welcomeLook ?? .classic)
                        .frame(width: 190, height: 280)
                        .rotationEffect(.degrees(-10))
                        .shadow(color: Color(red: 0.03, green: 0.13, blue: 0.25).opacity(0.25), radius: 15, x: -3, y: 18)
                }.frame(width: 260, height: 320)
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 7) {
                        Image(systemName: "waveform").font(.system(size: 18, weight: .semibold)).foregroundStyle(accent)
                        Text("Poddrop").font(.system(size: 16, weight: .semibold, design: .rounded))
                    }.padding(.bottom, 14)
                    Text(model.showingTouch ? "iPod touch" : model.welcomeLook?.title ?? tr("Музыка на iPod", "Music on iPod"))
                        .font(.system(size: 35, weight: .bold)).tracking(-0.9)
                    if model.showingTouch {
                        HStack(spacing: 6) {
                            Image(systemName: "cable.connector")
                            Text(tr("Подключён по USB", "Connected via USB"))
                            if model.touches.count == 1, let pid = model.touches.first?.product, let detail = TouchMedia.detail(pid) {
                                Text("· \(detail)")
                            }
                        }.font(.callout.weight(.medium)).foregroundStyle(accent).padding(.top, 8)
                    }
                    Text(connectionTip)
                        .font(.system(size: 15)).foregroundStyle(.secondary).lineSpacing(4)
                        .fixedSize(horizontal: false, vertical: true).padding(.top, 10).padding(.bottom, 25)
                    if let busy = model.busy {
                        HStack { ProgressView().controlSize(.small); Text(busy) }
                    } else if model.showingTouch {
                        HStack(spacing: 13) {
                            Button { model.openTouch() } label: {
                                Text(model.touchNotice == nil ? tr("Открыть медиатеку", "Open Library") : tr("Повторить", "Try Again"))
                            }.buttonStyle(PodPrimary(large: true)).disabled(model.touches.count != 1)
                            Button(tr("Открыть Finder", "Open Finder")) { model.openSyncApp("com.apple.finder") }.buttonStyle(.link)
                        }
                        Button(tr("Открыть другой диск…", "Open Another Disk…")) { model.selectDevice() }.buttonStyle(.link).padding(.top, 14)
                    } else {
                        Button { model.selectDevice() } label: {
                            Label(tr("Открыть диск iPod…", "Open iPod Disk…"), systemImage: "externaldrive")
                        }.buttonStyle(PodPrimary(large: true)).keyboardShortcut("o")
                        Button(tr("Попробовать без iPod", "Try Without an iPod")) { model.openDemo() }
                            .buttonStyle(.link).padding(.top, 16)
                    }
                }.frame(width: 325, alignment: .leading)
            }
            VStack {
                HStack {
                    Spacer()
                    HStack(spacing: 3) {
                        IconAction(symbol: "gearshape", label: tr("Настройки", "Settings")) { model.showSettings = true }
                        IconAction(symbol: "questionmark.circle", label: tr("Как подключить iPod", "How to Connect Your iPod")) { model.showInfo = true }
                    }.padding(3).podGlass(18.5)
                }.padding(.top, 14).padding(.trailing, 17)
                Spacer()
                if model.showingTouch {
                    Label(tr("Для синхронизации выберите iPod touch в боковом меню Finder", "To sync, select your iPod touch in the Finder sidebar"), systemImage: "sidebar.left")
                        .foregroundStyle(.secondary).padding(.bottom, 25)
                } else {
                    Label(tr("Можно перетащить диск iPod из Finder в это окно", "You can also drag your iPod disk here from Finder"), systemImage: "arrow.down.to.line")
                        .foregroundStyle(.secondary).padding(.bottom, 25)
                }
            }
        }.ignoresSafeArea()
    }
}

private let rowHeight: CGFloat = 62

/// The viewport is deliberately unobserved. Scrolling should not invalidate the song list.
private final class ListViewport {
    weak var scroll: NSScrollView?
    var pending: FolderNavigation.Position?
}

struct FolderNavigation {
    fileprivate struct Position {
        let folder: FolderKey
        let index: Int
        let offset: CGFloat
        let query: String
        let options: ListOptions
    }
    var options = ListOptions()
    fileprivate var viewport = ListViewport()
    fileprivate var parents = [Position]()
    mutating func reset() { self = FolderNavigation() }
}

extension PodModel {
    func openFolder(_ key: FolderKey, at index: Int) {
        let y = navigation.viewport.scroll?.contentView.bounds.minY ?? CGFloat(index) * rowHeight
        navigation.parents.append(.init(folder: key, index: index, offset: y, query: query, options: navigation.options))
        navigation.viewport = ListViewport()
        navigation.options = ListOptions()
        query = ""
        trail.append(key)
    }

    func goBack() {
        guard let last = trail.popLast() else { return }
        guard let position = navigation.parents.popLast(), position.folder == last else {
            navigation.reset()
            query = ""
            return
        }
        navigation.viewport = ListViewport()
        navigation.viewport.pending = position
        navigation.options = position.options
        query = position.query
    }
}

/// A SwiftUI scroll proxy can restore a row but not a partially scrolled row's exact inset.
private struct ScrollAnchor: NSViewRepresentable {
    let viewport: ListViewport
    let rows: [BrowserRow]

    final class Marker: NSView {
        weak var viewport: ListViewport?
        var destination: CGFloat?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { attach() }
        }

        func attach(attempt: Int = 0) {
            guard let viewport else { return }
            if let scroll = enclosingScrollView {
                viewport.scroll = scroll
                guard let destination, viewport.pending != nil else { return }
                if attempt > 0, let document = scroll.documentView, document.frame.height > 0, scroll.contentView.bounds.height > 0 {
                    let maxY = max(0, document.frame.height - scroll.contentView.bounds.height)
                    if destination <= maxY || attempt >= 4 {
                        let point = NSPoint(x: 0, y: max(0, min(destination, maxY)))
                        scroll.contentView.scroll(to: point)
                        scroll.reflectScrolledClipView(scroll.contentView)
                        viewport.pending = nil
                        self.destination = nil
                        return
                    }
                }
            }
            guard attempt < 6 else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(attempt == 0 ? 0 : 16)) { [weak self] in
                self?.attach(attempt: attempt + 1)
            }
        }
    }

    func makeNSView(context: Context) -> Marker { Marker() }
    func updateNSView(_ view: Marker, context: Context) {
        view.viewport = viewport
        if let position = viewport.pending {
            // If a folder moved after an edit, keep it under the cursor. If it disappeared,
            // return to the same part of the list so its neighbour takes its place.
            let index = rows.firstIndex { $0.folder == position.folder } ?? position.index
            view.destination = position.offset + CGFloat(index - position.index) * rowHeight
        }
        view.attach()
    }
}

private struct SizeEditor: View {
    @Binding var size: SizeRange
    @Environment(\.dismiss) private var dismiss
    @State private var minimum: String
    @State private var maximum: String

    init(size: Binding<SizeRange>) {
        _size = size
        let limits = size.wrappedValue
        _minimum = State(initialValue: limits.display(limits.lower))
        _maximum = State(initialValue: limits.display(limits.upper))
    }

    var body: some View {
        let range = SizeRange.parse(minimum, maximum)
        VStack(alignment: .leading, spacing: 12) {
            Text(tr("Размер, МБ", "Size (MB)")).font(.headline)
            HStack {
                TextField(tr("От", "Min"), text: $minimum).accessibilityLabel(tr("Минимум, МБ", "Minimum size in megabytes"))
                Text("–").foregroundStyle(.secondary)
                TextField(tr("До", "Max"), text: $maximum).accessibilityLabel(tr("Максимум, МБ", "Maximum size in megabytes"))
            }.textFieldStyle(.roundedBorder)
            Text(range == nil ? tr("Проверьте границы диапазона.", "Check the size range.") : tr("Можно указать одну границу.", "You can leave either field blank."))
                .foregroundStyle(range == nil ? Color.red : Color.secondary).font(.callout)
            HStack {
                Button(tr("Сбросить", "Reset")) { size = SizeRange(); dismiss() }
                Spacer()
                Button(tr("Применить", "Apply")) { if let range { size = range; dismiss() } }
                    .disabled(range == nil).keyboardShortcut(.defaultAction)
            }
        }.frame(width: 224).padding(17)
    }
}

private struct BrowserView: View {
    @ObservedObject var model: PodModel
    let library: Library
    @FocusState private var searching: Bool
    @State private var rowCache = RowCache()
    @State private var editingSize = false
    @State private var selection = RowSelection()

    private var displayed: [BrowserRow] {
        rowCache.display(library, mode: model.mode, trail: model.trail, query: model.query, options: model.navigation.options)
    }

    private func tap(_ row: BrowserRow, in rows: [BrowserRow], checkbox: Bool = false) {
        let flags = NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags
        let range = flags.contains(.shift), additive = flags.contains(.command)
        searching = false
        if !checkbox, !range, !additive, selection.empty, let key = row.folder,
           let index = rows.firstIndex(where: { $0.id == row.id }) {
            model.openFolder(key, at: index)
        } else {
            selection.tap(row.id, in: rows, range: range, additive: additive)
        }
    }

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var opaque

    private var browserBackground: some View {
        ZStack(alignment: .leading) {
            sheetColor
            if !opaque {
                LinearGradient(colors: [accent.opacity(scheme == .dark ? 0.13 : 0.085), .clear],
                               startPoint: .leading, endPoint: .trailing).frame(width: 320)
                RadialGradient(colors: [Color.cyan.opacity(scheme == .dark ? 0.15 : 0.14), .clear],
                               center: UnitPoint(x: 0.06, y: 0.14), startRadius: 4, endRadius: 250)
                RadialGradient(colors: [Color.indigo.opacity(0.12), .clear],
                               center: UnitPoint(x: 0.05, y: 0.92), startRadius: 6, endRadius: 230)
            }
        }
    }

    private var browserPanel: some View {
        VStack(spacing: 0) {
            if !model.showArtwork { toolbar }
            if library.isTouch {
                Label(tr("Только просмотр. Для синхронизации выберите iPod touch в Finder.", "Read-only. To sync, select your iPod touch in Finder."), systemImage: "lock")
                    .font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 22).padding(.vertical, 6)
            } else if let reason = library.readOnly {
                Label(reason, systemImage: "lock").frame(maxWidth: .infinity, alignment: .leading).padding(14)
                    .background(Color.orange.opacity(0.13))
            } else if model.demo {
                Label(tr("Деморежим. Изменения исчезнут при выходе.", "Demo mode. Changes are discarded when you exit."), systemImage: "testtube.2")
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 22).padding(.vertical, 6)
            }
            if model.showArtwork {
                ArtworkPanel(model: model)
            } else {
                location
                Divider().padding(.horizontal, 22)
                contents
            }
            if model.busy != nil || !selection.empty || model.report != nil || model.canUndo {
                status.frame(minHeight: 44).padding(.horizontal, 16)
                    .podGlass(22).padding(.horizontal, 15).padding(.vertical, 10)
            } else {
                status.frame(height: 44).padding(.horizontal, 23)
            }
        }
    }

    private struct ListContext: Equatable {
        let trail: [FolderKey]
        let mode: Mode
        let query: String
        let options: ListOptions
        let artwork: Bool
        let fingerprint, device: String
    }

    var body: some View {
        let context = ListContext(trail: model.trail, mode: model.mode, query: model.query,
                                  options: model.navigation.options, artwork: model.showArtwork,
                                  fingerprint: library.fingerprint, device: library.device.id)
        HStack(spacing: 0) {
            sidebar.frame(width: 212)
                .podGlass(21, sidebar: true)
                // The hidden title bar still draws the three standard window buttons.
                .padding(.top, 32).padding(.leading, 10).padding(.bottom, 10)
            browserPanel
        }
        .background { browserBackground }
        .ignoresSafeArea()
        .onChange(of: context) { selection = RowSelection() }
        .alert(item: $model.confirmation) { request in
            let count = request.folders
            let unit = model.mode == .artists && model.trail.isEmpty
                ? tr("Артистов", count == 1 ? "artist" : "artists")
                : model.mode == .folders ? tr("Папок", count == 1 ? "folder" : "folders")
                                         : tr("Альбомов", count == 1 ? "album" : "albums")
            let group = count > 0 ? tr("\(unit) – \(count) · ", "\(count) \(unit) · ") : ""
            let summary = "\(group)\(songCount(request.ids.count)) · \(volume(request.total))"
            let note = model.saveAudio
                ? tr("Копия останется на Mac. Удаление можно отменить через ⌘Z.", "Poddrop will keep a copy on your Mac. Press ⌘Z to undo the deletion.")
                : tr("Копия музыки на Mac не сохранится. Отменить удаление будет невозможно.", "Poddrop won’t save a copy on your Mac. You can’t undo this deletion.")
            let title = request.rows.count == 1
                ? tr("Удалить «\(request.rows[0].name)» с iPod?", "Delete “\(request.rows[0].name)” from your iPod?")
                : tr("Удалить выбранное с iPod?", "Delete the selected items from your iPod?")
            return Alert(title: Text(title),
                         message: Text(summary + "\n\n" + note),
                         primaryButton: .destructive(Text(tr("Удалить", "Delete"))) { model.confirmRemoval(request) },
                         secondaryButton: .cancel(Text(tr("Отмена", "Cancel"))))
        }
    }

    var sidebar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                DeviceBadge(player: $model.player)
                    .id(library.device.id)
                VStack(alignment: .leading, spacing: 3) {
                    Text(deviceName)
                        .font(.system(size: 15, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.85)
                    if library.isTouch, let pid = model.touches.first?.product, let detail = TouchMedia.detail(pid) {
                        Text(detail).font(.caption).foregroundStyle(.secondary)
                    }
                    Text(songCount(library.songs.count)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.9)
                }
                Spacer(minLength: 0)
                IconAction(symbol: model.mounted ? "eject" : "xmark", label: model.mounted ? tr("Извлечь iPod", "Eject iPod") : tr("Закрыть медиатеку", "Close Library")) {
                    model.eject()
                }.disabled(model.busy != nil)
            }.padding(.leading, 13).padding(.trailing, 10).padding(.top, 15)
            if !model.demo && library.capacity > 0 {
                VStack(alignment: .leading, spacing: 8) {
                    ProgressView(value: Double(max(0,library.capacity - library.free)), total: Double(library.capacity))
                        .accessibilityLabel(tr("Занято на диске", "Disk space used")).tint(accent)
                    Text(tr("Свободно \(volume(library.free)) из \(volume(library.capacity))", "\(volume(library.free)) free of \(volume(library.capacity))")).font(.system(size: 11)).foregroundStyle(.secondary)
                        .lineLimit(1).minimumScaleFactor(0.9)
                }.padding(.horizontal, 16).padding(.top, 15)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(tr("Медиатека", "Library")).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                    .padding(.leading, 10).padding(.bottom, 4)
                ForEach(Mode.allCases, id: \.self) { mode in
                    let active = !model.showArtwork && mode == model.mode
                    Button { model.navigate(mode) } label: {
                        HStack(spacing: 9) {
                            LibraryIcon(.init(mode), selected: active)
                            Text(mode.label).font(.system(size: 14, weight: active ? .medium : .regular))
                            Spacer()
                        }.padding(.horizontal, 9).frame(height: 35)
                            .contentShape(Rectangle())
                    }.buttonStyle(PodSidebarStyle(selected: active)).accessibilityAddTraits(active ? .isSelected : [])
                }
                if !library.isTouch {
                    classicTools
                }
            }.padding(.horizontal, 9).padding(.top, 14)
            Spacer(minLength: 7)
            VStack(alignment: .leading, spacing: 2) {
                if !model.demo {
                    if library.isTouch {
                        Button { model.openSyncApp("com.apple.Music") } label: { Label(tr("Открыть «Музыку»", "Open Music"), systemImage: "music.note") }
                    } else {
                        if model.touches.count == 1 {
                            Button { model.openTouch() } label: { Label(tr("Открыть iPod touch", "Open iPod touch"), systemImage: "ipodtouch") }
                                .disabled(model.busy != nil)
                        }
                        Button { model.showBackups() } label: { Label(tr("Резервные копии", "Backups"), systemImage: "clock.arrow.circlepath") }
                            .help(tr("Открыть папку на Mac", "Open the backups folder on your Mac"))
                    }
                    Button { model.selectDevice() } label: { Label(tr("Открыть другой диск…", "Open Another Disk…"), systemImage: "externaldrive") }
                        .disabled(model.busy != nil)
                } else {
                    Button { model.disconnect() } label: { Label(tr("Выйти из деморежима", "Exit Demo"), systemImage: "rectangle.portrait.and.arrow.right") }
                        .disabled(model.busy != nil)
                }
                Button { model.showSettings = true } label: { Label(tr("Настройки", "Settings"), systemImage: "gearshape") }
                    .disabled(model.busy != nil).help(tr("Настройки (⌘,)", "Settings (⌘,)"))
                Button { model.showInfo = true } label: { Label(tr("Как пользоваться", "Poddrop Help"), systemImage: "questionmark.circle") }
            }.buttonStyle(SidebarUtilityStyle()).frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 9).padding(.bottom, 12)
        }
    }

    @ViewBuilder private var classicTools: some View {
        Button {
            if model.issues == nil { model.report = nil; model.checkArtwork() }
            else { model.showArtwork = true }
        } label: {
            HStack(spacing: 9) {
                LibraryIcon(.photo, selected: model.showArtwork)
                Text(tr("Обложки", "Artwork")).font(.system(size: 14, weight: model.showArtwork ? .medium : .regular))
                Spacer()
                if let count = model.issues?.count, count > 0 { Text("\(count)").foregroundStyle(.secondary) }
            }.padding(.horizontal, 9).frame(height: 35)
                .contentShape(Rectangle())
        }.buttonStyle(PodSidebarStyle(selected: model.showArtwork)).accessibilityAddTraits(model.showArtwork ? .isSelected : []).disabled(model.busy != nil)
        Button { model.findSplitAlbums() } label: {
            HStack(spacing: 9) {
                LibraryIcon(.copies)
                Text(tr("Дубли альбомов", "Duplicate Albums")).font(.system(size: 14)).lineLimit(1).minimumScaleFactor(0.92)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
            }.padding(.horizontal, 9).frame(height: 35).contentShape(Rectangle())
        }.buttonStyle(PodSidebarStyle()).disabled(!model.canEdit)
            .help(tr("Найти альбомы, которые Cover Flow разделяет из-за приглашённых исполнителей", "Find albums that appear more than once in Cover Flow because of guest credits"))
    }


    private var deviceName: String {
        if model.demo { return tr("Демо iPod", "Demo iPod") }
        let name = library.device.volumeName
        return name.isEmpty || name == "iPod" ? model.player.look.title : name
    }

    private var searchPrompt: String {
        switch model.mode {
        case .artists:
            return model.trail.isEmpty ? tr("Поиск артистов", "Search artists") : model.trail.count == 1 ? tr("Поиск альбомов", "Search albums") : tr("Поиск треков", "Search tracks")
        case .albums where model.trail.isEmpty: return tr("Альбом или исполнитель", "Album or artist")
        case .albums, .songs: return tr("Трек или исполнитель", "Track or artist")
        default: return tr("Поиск по имени", "Search by name")
        }
    }

    var toolbar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 2) {
                IconAction(symbol: "chevron.left", label: tr("Назад", "Back")) { model.goBack() }
                    .disabled(model.trail.isEmpty).keyboardShortcut("[")
                IconAction(symbol: "arrow.clockwise", label: tr("Обновить список", "Refresh Library")) { model.refresh() }
                    .disabled(model.busy != nil)
            }.padding(2).podGlass(17.5)
            Spacer(minLength: 0)
            PodSearch(prompt: searchPrompt,
                      text: $model.query, focus: $searching)
                .frame(minWidth: 152, idealWidth: 216, maxWidth: 265)
            if library.isTouch {
                Button { model.openSyncApp("com.apple.finder") } label: {
                    Label("Finder", systemImage: "arrow.up.forward.app")
                }.buttonStyle(PodPrimary()).help(tr("Открыть Finder и выбрать iPod touch в боковом меню", "Open Finder, then select your iPod touch in the sidebar"))
            } else {
                Button { model.pickTracks() } label: { Label(tr("Добавить", "Add"), systemImage: "plus") }
                    .buttonStyle(PodPrimary()).disabled(!model.canEdit)
            }
        }.padding(.horizontal, 20).frame(height: 64)
    }

    var location: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 4) {
                if !model.trail.isEmpty {
                    Button(model.trail.count == 1 ? model.mode.label : model.trail[model.trail.count-2].title) {
                        model.goBack()
                    }.buttonStyle(.link).lineLimit(1)
                }
                Text(model.trail.last?.title ?? model.mode.label).font(.system(size: 23, weight: .bold)).lineLimit(1)
            }
            Spacer()
            if model.mode == .albums, let album = model.trail.last, !album.artist.isEmpty { Text(album.artist).foregroundStyle(.secondary).lineLimit(1) }
            Menu {
                Picker(tr("Сортировка", "Sort By"), selection: $model.navigation.options.order) {
                    ForEach(RowOrder.allCases, id: \.self) { order in Text(order.title).tag(order) }
                }.pickerStyle(.inline)
            } label: {
                Label(model.navigation.options.order.label, systemImage: model.navigation.options.order.icon)
                    .fixedSize()
            }.menuStyle(.borderlessButton).fixedSize().help(tr("Сортировка по имени или размеру", "Sort by name or size"))
            let size = model.navigation.options.size
            Button { editingSize.toggle() } label: {
                Label(size.active ? size.label : tr("Фильтр", "Filter"), systemImage: size.active ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                    .lineLimit(1).foregroundStyle(size.active ? accent : Color.primary)
            }.buttonStyle(.borderless).help(tr("Фильтр по размеру в МБ", "Filter by size in MB"))
                .popover(isPresented: $editingSize, arrowEdge: .bottom) { SizeEditor(size: $model.navigation.options.size) }
            if size.active {
                IconAction(symbol: "xmark.circle.fill", label: tr("Сбросить фильтр по размеру", "Clear Size Filter")) { model.navigation.options.size = SizeRange() }
            }
            IconAction(symbol: "checklist", label: tr("Выбрать все строки в списке (⌘A)", "Select All (⌘A)")) {
                searching = false
                selection.selectAll(displayed)
            }.keyboardShortcut(searching || editingSize ? nil : KeyboardShortcut("a"))
                .disabled(displayed.isEmpty || model.busy != nil)
        }.frame(height: 54).padding(.horizontal, 22).padding(.bottom, 3)
    }

    var contents: some View {
        let rows = displayed
        let filtered = !model.query.isEmpty || model.navigation.options.size.active
        return Group {
            if rows.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: filtered ? "magnifyingglass" : "music.note")
                        .font(.system(size: 30)).foregroundStyle(.secondary)
                    Text(filtered ? tr("Совпадений нет", "No Results") : tr("Здесь пока нет музыки", "No Music Yet")).font(.headline)
                    if filtered {
                        Button(tr("Сбросить поиск и фильтр", "Clear Search and Filter")) {
                            model.query = ""
                            model.navigation.options.size = SizeRange()
                        }.buttonStyle(.link)
                    } else if model.canEdit { Text(tr("Перетащите сюда папку или треки из Finder.", "Drag a folder or tracks here from Finder.")).foregroundStyle(.secondary) }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(rows) { row in
                            MusicRow(model: model, row: row, selected: selection.keys.contains(row.id),
                                     selecting: !selection.empty,
                                     toggle: { tap(row, in: rows, checkbox: true) },
                                     open: { tap(row, in: rows) })
                                .frame(height: rowHeight)
                                .overlay(alignment: .bottom) {
                                    Divider().padding(.leading, row.kind == .artist ? 9 : row.kind == .folder ? 85 : 95)
                                        .padding(.trailing, 9)
                                }
                        }
                    }.padding(.horizontal, 13)
                        .background { ScrollAnchor(viewport: model.navigation.viewport, rows: rows) }
                }.id(model.trail).id(model.mode).id(model.navigation.options).id(model.query)
            }
        }
    }

    var status: some View {
        HStack(spacing: 8) {
            if let busy = model.busy {
                ProgressView().controlSize(.small)
                Text(busy).lineLimit(1).truncationMode(.middle)
                Spacer()
                if model.canCancel { Button(tr("Остановить", "Stop")) { model.stopWork() } }
            } else if !selection.empty && !model.showArtwork {
                let rows = displayed.filter { selection.keys.contains($0.id) }
                let count = rows.reduce(0) { $0 + $1.songs.count }
                let size = rows.reduce(Int64(0)) { $0 + $1.bytes }
                Text(tr("Выбрано \(rows.count) · \(songCount(count)) · \(volume(size))", "\(rows.count) selected · \(songCount(count)) · \(volume(size))")).lineLimit(1).monospacedDigit()
                Spacer()
                Button(tr("Снять выделение", "Deselect All")) { selection = RowSelection() }.buttonStyle(.link)
                if !library.isTouch {
                    Button(role: .destructive) { model.requestRemoval(rows) } label: {
                        Label(tr("Удалить", "Delete"), systemImage: "trash")
                    }.disabled(!model.canEdit || rows.isEmpty)
                }
            } else {
                if let report = model.report {
                    Image(systemName: report.details.isEmpty ? "checkmark.circle" : "info.circle").foregroundStyle(accent)
                    Text(report.text).lineLimit(1).help(report.text)
                    if !report.details.isEmpty {
                        Button(tr("Подробнее (\(report.details.count))", "Details (\(report.details.count))")) { model.showReport = true }.buttonStyle(.link)
                    }
                } else if model.showArtwork {
                    Label(tr("Проверка обложек работает без интернета", "Artwork scans run offline"), systemImage: "externaldrive").foregroundStyle(.secondary)
                } else if !model.saveAudio && library.readOnly == nil {
                    Label(tr("Удаление без копии музыки на Mac", "Deleted music won’t be backed up on your Mac"), systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                } else if library.readOnly == nil {
                    let lowSpace = library.free > 0 && library.free < 100_000_000 && !model.demo
                    Label(lowSpace
                        ? tr("Свободно всего \(volume(library.free)). Удалите ненужную музыку.", "Only \(volume(library.free)) free. Delete some music to make room.")
                        : tr("Перетащите сюда треки или папки из Finder", "Drag tracks or folders here from Finder"),
                          systemImage: lowSpace ? "externaldrive.badge.exclamationmark" : "arrow.down.doc")
                        .foregroundStyle(.secondary).lineLimit(1)
                } else if library.isTouch {
                    Label(tr("iPod touch подключён по USB", "iPod touch connected via USB"), systemImage: "cable.connector").foregroundStyle(.secondary)
                } else { Label(tr("Только чтение", "Read-only"), systemImage: "lock") }
                Spacer(minLength: 5)
                if model.canUndo {
                    Button { model.perform(.undo) } label: {
                        Label(library.undoIsLayout ? tr("Отменить оптимизацию", "Undo Optimization") : tr("Отменить", "Undo"), systemImage: "arrow.uturn.backward")
                    }.fixedSize()
                        .help(tr("Отменить последнее изменение (⌘Z)", "Undo Last Change (⌘Z)"))
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct MusicRow: View {
    @ObservedObject var model: PodModel
    let row: BrowserRow
    let selected: Bool
    let selecting: Bool
    let toggle: () -> Void
    let open: () -> Void
    @State private var hover = false

    private var selectionButton: some View {
        let symbol = row.kind == .artist ? (selected ? "checkmark.square.fill" : "square")
                                         : (selected ? "checkmark.circle.fill" : "circle")
        return Button(action: toggle) {
            Image(systemName: symbol)
                .font(.system(size: 16)).foregroundStyle(selected ? accent : Color.secondary.opacity(0.62))
                .frame(width: 22, height: 45).contentShape(Rectangle())
        }.buttonStyle(.plain)
            .accessibilityLabel(selected ? tr("Снять выделение с «\(row.name)»", "Deselect “\(row.name)”") : tr("Выбрать «\(row.name)»", "Select “\(row.name)”"))
            .accessibilityAddTraits(selected ? .isSelected : [])
            .help(tr("Выбрать несколько · Shift для диапазона · ⌘A для всего списка", "Select multiple items. Shift-click to select a range, or press ⌘A to select all."))
    }

    @ViewBuilder private var leadingImage: some View {
        switch row.kind {
        case .artist:
            EmptyView()
        case .album, .track:
            if let source = model.thumbnails {
                MusicThumbnail(source: source, row: row, enabled: model.busy == nil)
                    .id(ObjectIdentifier(source))
            }
        case .folder:
            Image(systemName: "folder")
                .font(.system(size: 23, weight: .regular))
                .foregroundStyle(accent)
                .frame(width: 32, height: 36)
                .accessibilityHidden(true)
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            if row.kind != .artist { selectionButton }
            Button(action: open) {
                HStack(spacing: 12) {
                    leadingImage
                    VStack(alignment: .leading, spacing: 4) {
                        Text(row.name).font(.system(size: 14, weight: .medium)).lineLimit(1)
                        if !row.subtitle.isEmpty { Text(row.subtitle).foregroundStyle(.secondary).font(.callout).lineLimit(1) }
                    }
                    Spacer(minLength: 4)
                    if row.folder == nil { Text(row.songs[0].durationText).monospacedDigit().foregroundStyle(.secondary) }
                    Text(volume(row.bytes)).monospacedDigit().foregroundStyle(.secondary).frame(width: 78, alignment: .trailing)
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.tertiary).opacity(row.folder == nil || selecting ? 0 : 1)
                }.contentShape(Rectangle()).frame(height: 56)
            }.buttonStyle(.plain).help([row.name,row.subtitle].joined(separator: " · "))
            if row.kind == .artist {
                selectionButton.opacity(hover || selecting ? 1 : 0)
            }
            if selecting && !model.browsingTouch {
                Color.clear.frame(width: 31, height: 31)
            } else if !model.browsingTouch {
                let hint = model.saveAudio ? tr("Копия останется на Mac", "A copy will stay on your Mac.") : tr("Без копии музыки и без отмены", "No backup will be saved. You can’t undo this deletion.")
                IconAction(symbol: "trash", label: tr("Удалить с iPod «\(row.name)» (\(songCount(row.songs.count))). \(hint)", "Delete “\(row.name)” from your iPod (\(songCount(row.songs.count))). \(hint)"), destructive: true) {
                    model.requestRemoval([row])
                }.disabled(!model.canEdit)
                    .opacity(row.kind == .artist && !hover ? 0 : 1)
            }
        }.padding(.horizontal, 9).frame(height: 61)
            .background(selected ? accent.opacity(0.13) : hover ? Color.primary.opacity(0.045) : .clear, in: RoundedRectangle(cornerRadius: 13))
            .onHover { hover = $0 }
    }
}

private struct HelpView: View {
    @Environment(\.dismiss) var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(tr("Poddrop и iPod", "Using Poddrop with Your iPod")).font(.title2.bold())
            tip("cable.connector", "iPod touch",
                tr("Подключите плеер по USB, разблокируйте и при необходимости подтвердите доверие к Mac. Poddrop открывает музыку для просмотра. После синхронизации в Finder обновите список через ⌘R.",
                   "Connect via USB, unlock your iPod, and tap Trust if prompted. You can browse music in Poddrop. After syncing in Finder, press ⌘R to refresh."))
            tip("externaldrive", "iPod Classic",
                tr("Дождитесь появления диска в Finder. Перед добавлением и удалением музыки отключите автосинхронизацию, чтобы она не заменила изменения.",
                   "Wait for your iPod disk to appear in Finder. Before adding or deleting music, turn off automatic syncing to keep it from overwriting your changes."))
            tip("folder", tr("Папки и артисты", "Folders and Artists"),
                tr("Poddrop запоминает структуру новых папок на этом Mac. В «Артистах» откройте исполнителя, затем альбом. Если в тегах указан исполнитель альбома, все его треки будут вместе.",
                   "Poddrop remembers imported folders on this Mac. In Artists, open an artist, then an album. The Album Artist tag keeps tracks from the same album together."))
            tip("plus", tr("Добавление", "Adding Music"),
                tr("Перетащите папку или файлы MP3, M4A, WAV, AIFF, AAC или FLAC в окно. В настройках выберите, во что преобразовать FLAC – AAC, MP3 или Apple Lossless. Оригиналы на Mac останутся без изменений.",
                   "Drag a folder or MP3, M4A, WAV, AIFF, AAC, or FLAC files into the window. In Settings, choose AAC, MP3, or Apple Lossless for FLAC imports. The originals stay on your Mac."))
            tip("checklist", tr("Выделение", "Selecting Items"),
                tr("Нажмите ⌘ и кликните по строке или используйте отметку рядом с ней. В «Артистах» она появится справа при наведении. Shift выделит диапазон, ⌘A – весь текущий список.",
                   "Command-click a row or use its checkbox. In Artists, hover over a row to see the checkbox on the right. Shift-click to select a range or press ⌘A to select all."))
            tip("trash", tr("Удаление и отмена", "Deleting and Undoing"),
                tr("Корзина удаляет музыку с iPod и из плейлистов. Для отмены нажмите ⌘Z. Если отключить копии в настройках, удаление будет необратимым.",
                   "Click the trash icon to delete music from your iPod and its playlists. Press ⌘Z to undo. If you turn off backups in Settings, deletions are permanent."))
            tip("photo", tr("Обложки", "Artwork"),
                tr("В разделе «Обложки» можно проверить медиатеку и исправить пропуски. Кнопка с папкой открывает выбор картинки. «Cover Flow…» упорядочивает миниатюры.",
                   "Open Artwork to check your library and fill in missing covers. Click the folder icon to choose an image. Use Cover Flow to reorder thumbnails."))
            tip("eject", tr("Отключение", "Ejecting Your iPod"),
                tr("Дождитесь окончания записи и нажмите ⏏ рядом с названием плеера. После извлечения можно отсоединить кабель.",
                   "Wait for Poddrop to finish writing, then click ⏏ next to your iPod’s name. Once it’s ejected, you can unplug the cable."))
            HStack { Spacer(); Button(tr("Готово", "Done")) { dismiss() }.keyboardShortcut(.defaultAction) }
        }.padding(22).frame(width: 552)
    }
    func tip(_ icon: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 11) {
            Image(systemName: icon).foregroundStyle(accent).frame(width: 21)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(text).fixedSize(horizontal: false, vertical: true).foregroundStyle(.secondary)
            }
        }
    }
}
