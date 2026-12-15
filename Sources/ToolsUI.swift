import SwiftUI
import MinpodKit

struct PodSettings: View {
    @ObservedObject var model: PodModel
    @Environment(\.dismiss) var dismiss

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
                Label(tr("При добавлении FLAC", "When importing FLAC"), systemImage: "waveform")
                    .font(.headline)
                Picker(tr("Формат", "Format"), selection: format) {
                    Text("AAC").tag(FLACOptions.Format.aac)
                    Text("MP3").tag(FLACOptions.Format.mp3)
                    Text("Apple Lossless").tag(FLACOptions.Format.alac)
                }.pickerStyle(.segmented).labelsHidden()
                if model.flac.format == .alac {
                    Text(tr("ALAC в M4A · 16 бит, 44,1 или 48 кГц. Для iPod записи высокого разрешения приводятся к этим параметрам. Файлы занимают больше места.",
                            "ALAC in M4A · 16-bit, 44.1 or 48 kHz. Higher-resolution audio is converted to these settings for iPod compatibility. Files take up more space."))
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    HStack {
                        Text(model.flac.format == .mp3 ? tr("Файл MP3", "MP3 file") : tr("Файл M4A", "M4A file"))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Picker(tr("Битрейт", "Bitrate"), selection: rate) {
                            ForEach(FLACOptions.rates, id: \.self) { value in
                                Text(tr("\(value) кбит/с", "\(value) kbps")).tag(value)
                            }
                        }.fixedSize()
                    }
                }
                Text(tr("Оригиналы на Mac и уже добавленные треки останутся без изменений.",
                        "Your originals on this Mac and tracks already on the iPod stay unchanged."))
                    .font(.callout).foregroundStyle(.secondary)
            }
            Divider()
            VStack(alignment: .leading, spacing: 7) {
                Toggle(tr("Сохранять удаляемые треки на Mac", "Keep a copy of removed tracks on this Mac"), isOn: $model.saveAudio)
                    .toggleStyle(.switch).font(.headline)
                if model.saveAudio {
                    Text(tr("Копия позволяет отменить удаление через ⌘Z. Очистить копии можно в папке резервных копий.",
                            "Press ⌘Z to undo a removal. You can delete the copies from the Backups folder."))
                        .foregroundStyle(.secondary)
                } else {
                    Label(tr("Poddrop запросит подтверждение. Отменить удаление будет невозможно.",
                             "Poddrop will ask for confirmation. You won’t be able to undo a removal."), systemImage: "exclamationmark.triangle")
                }
                Text(tr("Копия базы сохраняется всегда. Эта настройка не удаляет прежние копии.",
                        "Poddrop always backs up the database. Existing backups are kept."))
                    .foregroundStyle(.secondary)
            }.font(.callout)
            Divider()
            VStack(alignment: .leading, spacing: 7) {
                Toggle(tr("Искать недостающие обложки в интернете", "Look up missing artwork online"), isOn: $model.onlineCovers)
                    .toggleStyle(.switch).font(.headline)
                Text(tr("Сначала Poddrop проверяет теги и папку альбома. Если обложки нет, ищет точное совпадение по альбому и исполнителю в MusicBrainz, Cover Art Archive и Deezer. Список треков остаётся на Mac.",
                        "Poddrop checks the tags and album folder first. If artwork is missing, it uses the artist and album to find an exact match via MusicBrainz, Cover Art Archive and Deezer. Track lists stay on this Mac."))
                    .font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                if model.library != nil && !model.demo && !model.browsingTouch {
                    Button(tr("Резервные копии…", "Backups…")) { model.showBackups() }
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

    var body: some View {
        let rows = filtered
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(tr("Обложки", "Artwork")).font(.system(size: 23, weight: .bold)).fixedSize()
                Spacer(minLength: 0)
                if model.issues != nil {
                    PodSearch(prompt: tr("Поиск обложек", "Search Artwork"), text: $term, focus: $searching)
                        .frame(minWidth: 128, idealWidth: 165, maxWidth: 215)
                        .help(tr("Поиск по альбому или исполнителю", "Search by album or artist"))
                }
                Button { model.inspectLayout() } label: {
                    Label("Cover Flow…", systemImage: "square.stack.3d.up").padding(.horizontal, 12).frame(height: 34)
                        .contentShape(Capsule())
                }.buttonStyle(.plain).podGlass(17).fixedSize().disabled(!model.canEdit)
                    .help(tr("Рассчитать оптимизацию Cover Flow для всей медиатеки", "Check whether Cover Flow can be optimized for this library"))
                Button { model.report = nil; model.checkArtwork() } label: {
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
                        Text(tr("Сбои (\(count(.broken)))", "Damaged (\(count(.broken)))")).tag(ArtworkProblem?.some(.broken))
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
                        }.buttonStyle(PodPrimary()).disabled(!model.canEdit || rows.isEmpty)
                    }.padding(.horizontal, 22).padding(.vertical, 12)
                    Divider()
                    if rows.isEmpty {
                        empty(tr("Нет совпадений", "No Matches"), icon: "magnifyingglass",
                              detail: tr("Измените запрос или выберите другой фильтр.", "Try another search or choose a different filter."))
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
                    empty(tr("Проблем не найдено", "No Issues Found"), icon: "checkmark.circle",
                          detail: tr("Ссылки и миниатюры альбомов прошли проверку.",
                                     "All artwork links and album thumbnails passed the check."))
                }
            } else if model.busy != nil {
                empty(tr("Идёт проверка", "Checking Artwork…"), icon: "square.stack.3d.up",
                      detail: tr("Сверяем обложки с треками и проверяем три размера миниатюр на диске.",
                                 "Poddrop is matching artwork to songs and checking all three thumbnail sizes on the iPod."))
            } else {
                empty(tr("Проверка обложек", "Check Artwork"), icon: "photo.on.rectangle.angled",
                      detail: tr("Нажмите «Проверить», чтобы найти альбомы без картинки и повреждённые миниатюры.",
                                 "Click Check Artwork to find missing album covers and damaged thumbnails."))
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
            Button(tr("Исправить", "Repair")) { model.perform(.repair(batch, nil)) }
        } message: {
            let source = model.onlineCovers && !model.demo && !batch.allSatisfy(\.recoverable)
                ? tr("Если локальной картинки нет, Poddrop поищет точное совпадение в интернете.",
                     "If artwork is missing locally, Poddrop will look for an exact match online.")
                : tr("Поиск работает только локально.", "Poddrop will only search locally.")
            Text(tr("Альбомов в списке – \(batch.count). Обновятся только проблемные треки. \(source) Изменение можно отменить через ⌘Z.",
                    "Albums selected – \(batch.count). Poddrop will update only tracks with artwork issues. \(source) Press ⌘Z to undo."))
        }
    }

    private func count(_ kind: ArtworkProblem) -> Int { model.issues?.filter { $0.kind == kind }.count ?? 0 }

    private func empty(_ name: String, icon: String, detail: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 36)).foregroundStyle(.secondary)
            Text(name).font(.title3.bold())
            Text(detail).foregroundStyle(.secondary).frame(maxWidth: 350).multilineTextAlignment(.center)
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
            }.help([issue.title,issue.artist,issue.reason].joined(separator: " · "))
            Spacer(minLength: 0)
            Button(issue.recoverable ? tr("Восстановить", "Restore") : tr("Найти", "Find")) { model.perform(.repair([issue], nil)) }
                .help(issue.recoverable
                      ? tr("Взять сохранившуюся обложку альбома", "Restore artwork from a copy on the iPod")
                      : tr("Найти и установить обложку для проблемных треков", "Find and apply artwork to affected songs"))
            Button { model.chooseCover(issue) } label: {
                Image(systemName: "folder").frame(width: 26, height: 28)
            }.buttonStyle(.borderless).help(tr("Выбрать картинку на Mac", "Choose an image on this Mac"))
                .accessibilityLabel(tr("Выбрать картинку для «\(issue.title)»", "Choose artwork for “\(issue.title)”"))
        }.padding(.vertical, 11).disabled(!model.canEdit)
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

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(tr("Оптимизация Cover Flow", "Optimize Cover Flow"), systemImage: "square.stack.3d.up")
                .font(.title2.bold())
            if plan.pairs == 0 {
                Text(tr("Для сравнения нужны хотя бы две обложки. Добавьте музыку с обложками или исправьте пропуски в медиатеке.",
                        "Poddrop needs at least two covers to compare. Add music with artwork or fill in missing covers."))
            } else {
                Text(tr("Подряд в файле миниатюр", "Consecutive thumbnail pairs")).font(.headline)
                VStack(spacing: 10) {
                    comparison(tr("Сейчас", "Now"), plan.before, color: .secondary)
                    if plan.canOptimize { comparison(tr("После записи", "After"), plan.after, color: .accentColor) }
                }
                Text(tr("Poddrop сверяет расположение миниатюр с порядком исполнителей во всей медиатеке. Если соседние картинки лежат рядом, диск может прочитать их быстрее. Скорость зависит от диска и прошивки.",
                        "Poddrop compares the order of thumbnails on disk with the artist order in your library. Storing adjacent covers together can help the iPod load them faster. Results vary by drive and firmware."))
                    .foregroundStyle(.secondary)
                Divider()
                if plan.canOptimize {
                    VStack(alignment: .leading, spacing: 7) {
                        Label(tr("Копия обложек на Mac · \(volume(plan.backupBytes))", "Artwork backup on this Mac · \(volume(plan.backupBytes))"), systemImage: "desktopcomputer")
                        Label(tr("Временно на iPod · \(volume(plan.requiredBytes))", "Temporary space on iPod · \(volume(plan.requiredBytes))"), systemImage: "externaldrive")
                        if plan.reclaimed > 0 {
                            Label(tr("Освободится на iPod · \(volume(plan.reclaimed))", "Space freed on iPod · \(volume(plan.reclaimed))"), systemImage: "arrow.down.right.and.arrow.up.left")
                        }
                    }
                    Text(tr("Музыка и качество картинок сохранятся. Для отмены нажмите ⌘Z. Дождитесь окончания записи перед отключением iPod.",
                            "Your music and artwork quality will stay the same. Press ⌘Z to undo. Wait for the update to finish before disconnecting your iPod."))
                        .foregroundStyle(.secondary)
                } else {
                    Text(tr("Повторная запись не улучшит расположение миниатюр. Файлы останутся без изменений.",
                            "Rewriting the thumbnails won’t improve their order. No files will change."))
                }
            }
            HStack {
                Spacer()
                if plan.canOptimize {
                    Button(tr("Отмена", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                    Button(tr("Оптимизировать", "Optimize")) {
                        model.layoutProposal = nil
                        model.perform(.optimize(plan))
                    }.buttonStyle(.borderedProminent).disabled(!model.canEdit)
                } else {
                    Button(tr("Готово", "Done")) { dismiss() }.keyboardShortcut(.defaultAction)
                }
            }
        }.fixedSize(horizontal: false, vertical: true).padding(25).frame(width: 480)
    }
}
