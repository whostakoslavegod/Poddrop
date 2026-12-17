import SwiftUI
import MinpodKit

struct PodSettings: View {
    @ObservedObject var model: PodModel
    @Environment(\.dismiss) var dismiss
    #if !PODDROP_SPARKLE
    static let autoCheckKey = "checkForUpdatesAtLaunch"
    @AppStorage(autoCheckKey) private var checkAtLaunch = true
    #endif

    private var format: Binding<FLACOptions.Format> {
        Binding(get: { model.flac.format }, set: { model.flac = FLACOptions.saved($0) })
    }

    private var rate: Binding<Int> {
        Binding(get: { model.flac.bitrate }, set: { model.flac = FLACOptions(format: model.flac.format, bitrate: $0) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Text(tr("Настройки", "Settings")).font(.title2.bold())
                Spacer()
                Picker(tr("Язык", "Language"), selection: $model.language) {
                    ForEach(AppLanguage.allCases, id: \.self) { Text($0.name).tag($0) }
                }.fixedSize()
            }
            Divider()
            VStack(alignment: .leading, spacing: 9) {
                Text(tr("Импорт FLAC", "FLAC Import")).font(.headline)
                Picker(tr("Формат", "Format"), selection: format) {
                    Text("AAC").tag(FLACOptions.Format.aac)
                    Text("MP3").tag(FLACOptions.Format.mp3)
                    Text("Apple Lossless").tag(FLACOptions.Format.alac)
                }.pickerStyle(.segmented).labelsHidden()
                HStack {
                    if model.flac.format == .alac {
                        Text(tr("M4A, 16 бит, 44,1 или 48 кГц", "M4A, 16-bit, 44.1 or 48 kHz"))
                            .foregroundStyle(.secondary)
                    } else {
                        Picker(tr("Битрейт", "Bitrate"), selection: rate) {
                            ForEach(FLACOptions.rates, id: \.self) { value in
                                Text(tr("\(value) кбит/с", "\(value) kbps")).tag(value)
                            }
                        }.fixedSize()
                    }
                    Spacer()
                    Text(tr("Оригиналы останутся на Mac.", "Originals stay on your Mac."))
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 7) {
                Toggle(isOn: $model.saveAudio) {
                    Text(tr("Копии удалённых треков на Mac", "Back up deleted songs on this Mac"))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.toggleStyle(.switch).font(.headline)
                if model.saveAudio {
                    Text(tr("Чтобы вернуть треки на iPod, нажмите ⌘Z.",
                            "Press ⌘Z to restore the songs to your iPod."))
                        .foregroundStyle(.secondary)
                } else {
                    Label(tr("После подтверждения удаление нельзя отменить.",
                             "Once you confirm, you can’t undo the deletion."), systemImage: "exclamationmark.triangle")
                    Text(tr("Poddrop продолжит копировать базу iPod. Прежние копии останутся на Mac.",
                            "Poddrop still backs up the iPod database and keeps existing backups."))
                        .foregroundStyle(.secondary)
                }
            }.font(.callout)
            Divider()
            VStack(alignment: .leading, spacing: 7) {
                Toggle(isOn: $model.onlineCovers) {
                    Text(tr("Искать обложки в интернете", "Find missing artwork online"))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.toggleStyle(.switch).font(.headline)
                    .help(tr("Poddrop ищет альбомы в MusicBrainz и Deezer, а обложки загружает из Cover Art Archive и Deezer. Список треков остаётся на Mac.",
                             "Poddrop looks up albums on MusicBrainz and Deezer and downloads artwork from Cover Art Archive and Deezer. Track lists stay on this Mac."))
                Text(model.onlineCovers
                     ? tr("Сначала поиск в тегах и папке альбома, затем в MusicBrainz и Deezer по точному совпадению альбома и исполнителя.",
                          "After checking tags and the album folder, Poddrop looks for an exact artist and album match on MusicBrainz and Deezer.")
                     : tr("Poddrop ищет обложки только в тегах, папке альбома и на iPod.",
                          "Poddrop only checks the tags, album folder and iPod for artwork."))
                    .font(.callout).foregroundStyle(.secondary)
            }
            Divider()
            #if PODDROP_SPARKLE
            UpdatePreferences()
            #else
            Toggle(isOn: $checkAtLaunch) {
                Text(tr("Проверять обновления при запуске", "Check for updates at launch"))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.toggleStyle(.switch).font(.headline)
                .help(tr("Poddrop проверяет версию на GitHub. Обновления устанавливаются вручную.",
                         "Poddrop checks GitHub for new versions. You install updates manually."))
            #endif
            HStack {
                if model.library != nil && !model.demo && !model.browsingTouch {
                    Button(tr("Открыть папку с копиями", "Open Backups Folder")) { model.showBackups() }
                }
                Spacer()
                Button(tr("Готово", "Done")) { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.fixedSize(horizontal: false, vertical: true).padding(24).frame(width: 508)
    }
}

struct ArtworkPanel: View {
    @ObservedObject var model: PodModel
    @State private var term = ""
    @FocusState private var searching: Bool
    @State private var problem: ArtworkProblem?
    @State private var localOnly = false
    @State private var batch: [ArtworkIssue] = []
    @State private var confirm = false

    private var filtered: [ArtworkIssue] {
        let q = term.trimmingCharacters(in: .whitespacesAndNewlines)
        return (model.issues ?? []).filter {
            (!localOnly || $0.recoverable) && (problem == nil || $0.kind == problem) &&
            (q.isEmpty || $0.artist.localizedStandardContains(q) || $0.title.localizedStandardContains(q))
        }
    }

    private func scan() {
        model.report = nil
        model.checkArtwork()
    }

    var body: some View {
        let rows = filtered
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(tr("Обложки", "Artwork")).font(.system(size: 23, weight: .bold)).fixedSize()
                Spacer(minLength: 0)
                if model.issues != nil {
                    PodSearch(prompt: tr("Альбом или артист", "Album or Artist"), text: $term, focus: $searching)
                        .frame(minWidth: 128, idealWidth: 165, maxWidth: 215)
                        .help(tr("Поиск по альбому или исполнителю", "Search by album or artist"))
                }
                Button { model.inspectLayout() } label: {
                    Label("Cover Flow…", systemImage: "square.stack.3d.up").padding(.horizontal, 12).frame(height: 34)
                        .contentShape(Capsule())
                }.buttonStyle(.plain).podGlass(17).fixedSize().disabled(!model.canOptimize)
                    .help(tr("Проверить порядок обложек в Cover Flow", "Check artwork order in Cover Flow"))
                Button(action: scan) {
                    Image(systemName: "arrow.clockwise").frame(width: 34, height: 34).contentShape(Circle())
                }.buttonStyle(.plain).podGlass(17).disabled(model.busy != nil)
                    .accessibilityLabel(tr("Проверить обложки", "Check Artwork")).help(tr("Проверить обложки", "Check Artwork"))
            }.padding(.horizontal, 22).frame(height: 68)
            if let issues = model.issues {
                if !issues.isEmpty {
                    Picker(tr("Состояние", "Status"), selection: $problem) {
                        Text(tr("Все (\(issues.count))", "All (\(issues.count))")).tag(ArtworkProblem?.none)
                        Text(tr("Нет обложки (\(count(.missing)))", "Missing (\(count(.missing)))")).tag(ArtworkProblem?.some(.missing))
                        Text(tr("Частично (\(count(.partial)))", "Partial (\(count(.partial)))")).tag(ArtworkProblem?.some(.partial))
                        Text(tr("Повреждены (\(count(.broken)))", "Damaged (\(count(.broken)))")).tag(ArtworkProblem?.some(.broken))
                    }.pickerStyle(.segmented).labelsHidden().padding(.horizontal, 22)
                    HStack(spacing: 10) {
                        let available = issues.filter(\.recoverable).count
                        Toggle(tr("Можно восстановить с iPod (\(available))", "Recoverable from iPod (\(available))"), isOn: $localOnly)
                            .disabled(available == 0 && !localOnly)
                            .help(tr("Показать только альбомы с сохранившейся обложкой или миниатюрой",
                                     "Show only albums that still have artwork or a thumbnail on the iPod"))
                        Spacer(minLength: 0)
                        Button(tr("Исправить (\(rows.count))", "Repair (\(rows.count))")) {
                            batch = rows
                            confirm = true
                        }.buttonStyle(PodPrimary()).disabled(!model.canRepair || rows.isEmpty)
                    }.padding(.horizontal, 22).padding(.vertical, 12)
                    Divider()
                    if rows.isEmpty {
                        empty(tr("Совпадений нет", "No Results"), icon: "magnifyingglass",
                              action: (tr("Сбросить поиск и фильтры", "Clear Search and Filters"), {
                                  term = ""
                                  problem = nil
                                  localOnly = false
                              }))
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(rows) { issue in
                                    issueRow(issue)
                                    Divider().padding(.leading, 50)
                                }
                            }.padding(.horizontal, 20)
                        }
                    }
                } else {
                    empty(tr("Все обложки в порядке", "No Artwork Issues"), icon: "checkmark.circle")
                }
            } else if model.busy != nil {
                empty(tr("Проверка обложек…", "Checking Artwork…"), icon: "square.stack.3d.up")
            } else {
                empty(tr("Обложки на iPod", "Artwork on iPod"), icon: "photo.on.rectangle.angled",
                      action: (tr("Проверить обложки", "Check Artwork"), scan))
            }
        }
        .onChange(of: model.issues?.map(\.id)) {
            if let current = model.issues {
                if !current.contains(where: \.recoverable) { localOnly = false }
                if let problem, !current.contains(where: { $0.kind == problem }) { self.problem = nil }
            }
        }
        .alert(tr("Исправить обложки выбранных альбомов?", "Repair artwork for the selected albums?"), isPresented: $confirm) {
            Button(tr("Отмена", "Cancel"), role: .cancel) {}
            Button(tr("Исправить (\(batch.count))", "Repair (\(batch.count))")) { model.perform(.repair(batch, nil)) }
        } message: {
            let source = model.onlineCovers && !model.demo && !batch.allSatisfy(\.recoverable)
                ? tr("Сначала поиск на iPod, затем в интернете.", "Poddrop checks the iPod first, then searches online.")
                : tr("Поиск только на iPod.", "Poddrop will search the iPod only.")
            Text(tr("Poddrop добавит недостающие обложки и заменит повреждённые. \(source) Для отмены нажмите ⌘Z.",
                    "Only songs with missing or damaged artwork will change. \(source) Press ⌘Z to undo."))
        }
    }

    private func count(_ kind: ArtworkProblem) -> Int { model.issues?.filter { $0.kind == kind }.count ?? 0 }

    private func empty(_ name: String, icon: String, action: (title: String, run: () -> Void)? = nil) -> some View {
        VStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 36)).foregroundStyle(.secondary)
            Text(name).font(.headline)
            if let action { Button(action.title, action: action.run).buttonStyle(.link) }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func issueRow(_ issue: ArtworkIssue) -> some View {
        HStack(spacing: 11) {
            Image(systemName: issue.kind == .missing ? "photo" : issue.kind == .partial ? "square.stack" : "exclamationmark.triangle")
                .font(.system(size: 18)).foregroundStyle(issue.recoverable ? Color.accentColor : Color.secondary)
                .frame(width: 38, height: 38).background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7))
            VStack(alignment: .leading, spacing: 3) {
                Text(issue.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                Text(issue.artist).lineLimit(1)
                Text(issue.reason).font(.callout).foregroundStyle(.secondary).lineLimit(2)
            }.help([issue.title, issue.artist, issue.reason].filter { !$0.isEmpty }.joined(separator: "\n"))
            Spacer(minLength: 0)
            Button(issue.recoverable ? tr("Восстановить", "Restore") : tr("Найти", "Find")) { model.perform(.repair([issue], nil)) }
                .help(issue.recoverable
                      ? tr("Восстановить обложку с iPod", "Restore artwork from the iPod")
                      : tr("Найти и добавить обложку", "Find and apply artwork"))
            Button { model.chooseCover(issue) } label: {
                Image(systemName: "folder").frame(width: 26, height: 28)
            }.buttonStyle(.borderless).help(tr("Выбрать картинку на Mac", "Choose an image on this Mac"))
                .accessibilityLabel(tr("Выбрать картинку для «\(issue.title)»", "Choose artwork for “\(issue.title)”"))
        }.padding(.vertical, 11).disabled(!model.canRepair)
    }
}

struct CoverFlowDialog: View {
    @ObservedObject var model: PodModel
    let plan: CoverLayout
    @Environment(\.dismiss) private var dismiss

    private func comparison(_ title: String, _ amount: Int, color: Color) -> some View {
        HStack(spacing: 12) {
            Text(title).frame(width: 94, alignment: .leading)
            ProgressView(value: Double(amount), total: Double(max(1, plan.pairs)))
                .tint(color).accessibilityLabel(title)
            Text(tr("\(amount) из \(plan.pairs)", "\(amount) of \(plan.pairs)")).monospacedDigit().frame(minWidth: 100, alignment: .trailing)
        }
    }

    private func storage(_ title: String, bytes: Int64, icon: String) -> some View {
        LabeledContent {
            Text(volume(bytes)).monospacedDigit()
        } label: {
            Label(title, systemImage: icon)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(tr("Оптимизация Cover Flow", "Optimize Cover Flow"), systemImage: "square.stack.3d.up")
                .font(.title2.bold())
            if plan.pairs == 0 {
                Text(tr("Для оптимизации нужны хотя бы две обложки.",
                        "Cover Flow needs at least two covers for optimization."))
            } else {
                Text(tr("Сколько пар обложек записано подряд", "Adjacent cover pairs stored together")).font(.headline)
                VStack(spacing: 10) {
                    comparison(tr("Сейчас", "Now"), plan.before, color: .secondary)
                    if plan.canOptimize { comparison(tr("После записи", "After"), plan.after, color: .accentColor) }
                }
                if plan.canOptimize {
                    Text(tr("Poddrop отсортирует миниатюры по исполнителям. Так обложки могут загружаться быстрее при прокрутке.",
                            "Poddrop will sort thumbnails by artist so covers can load faster as you scroll."))
                        .foregroundStyle(.secondary)
                    Divider()
                    VStack(alignment: .leading, spacing: 7) {
                        storage(tr("Копия обложек на Mac", "Artwork backup on this Mac"), bytes: plan.backupBytes, icon: "desktopcomputer")
                        storage(tr("Временно потребуется на iPod", "Temporary space on iPod"), bytes: plan.requiredBytes, icon: "externaldrive")
                        if plan.reclaimed > 0 {
                            storage(tr("Освободится на iPod", "Space freed on iPod"), bytes: plan.reclaimed, icon: "arrow.down.right.and.arrow.up.left")
                        }
                    }
                    Text(tr("Не отключайте iPod до конца записи. Музыка и качество обложек не изменятся. Для отмены нажмите ⌘Z.",
                            "Keep the iPod connected until writing finishes. Music and artwork quality stay the same. Press ⌘Z to undo."))
                } else {
                    Text(tr("Повторная запись не улучшит порядок обложек.",
                            "Rewriting the thumbnails won’t improve their order."))
                        .foregroundStyle(.secondary)
                }
            }
            HStack {
                Spacer()
                if plan.canOptimize {
                    Button(tr("Отмена", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                    Button(tr("Оптимизировать", "Optimize")) {
                        model.layoutProposal = nil
                        model.perform(.optimize(plan))
                    }.buttonStyle(.borderedProminent).disabled(!model.canOptimize)
                } else {
                    Button(tr("Готово", "Done")) { dismiss() }.keyboardShortcut(.defaultAction)
                }
            }
        }.fixedSize(horizontal: false, vertical: true).padding(25).frame(width: 480)
    }
}
