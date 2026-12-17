import SwiftUI
import AppKit

struct LastFMPanel: View {
    @ObservedObject var model: PodModel
    @ObservedObject private var fm: LastFM
    private let appKeys: LastFMAppKeys?
    @State private var details = false
    @State private var keys = false
    @State private var remember = true
    @State private var confirmRetry = false
    @State private var selection = Set<String>()
    @State private var held = false
    @State private var exportFailed = false

    init(model: PodModel, appKeys: LastFMAppKeys? = .configured()) {
        self.model = model
        fm = model.lastFM
        self.appKeys = appKeys
    }

    private var waiting: Bool { fm.working || model.busy != nil }
    private var supported: Bool { model.library != nil && !model.demo && !model.browsingTouch }
    private var rows: [ScrobbleEvent] { held ? fm.plan?.uncertain ?? [] : fm.plan?.events ?? [] }

    private func scan() async {
        await model.readListeningHistory()
        held = false
        selection = fm.plan?.canSendAutomatically == true ? Set(fm.plan?.events.map(\.id) ?? []) : []
    }

    private func connect() {
        if let relay = fm.relay {
            Task { await fm.begin(LastFMAPI(relay: relay), remember: remember) }
        } else if let appKeys {
            Task { await fm.begin(LastFMAPI(key: appKeys.key, secret: appKeys.secret), remember: remember) }
        } else {
            keys = true
        }
    }

    private func send() {
        let chosen = selection, retry = held
        Task {
            await fm.send(chosen, retry: retry)
            if fm.plan?.uncertain.isEmpty != false { held = false }
            selection.formIntersection(rows.map(\.id))
        }
    }

    private func exportLog() {
        let chosen = rows.filter { selection.contains($0.id) }
        guard !chosen.isEmpty else { return }
        let dialog = NSSavePanel()
        dialog.nameFieldStringValue = "Poddrop.scrobbler.log"
        dialog.message = tr("Экспорт не отмечает прослушивания как отправленные.", "Exported plays stay in the queue.")
        guard dialog.runModal() == .OK, let url = dialog.url else { return }
        do { try ScrobblePlan.log(chosen).write(to: url, atomically: true, encoding: .utf8) }
        catch { exportFailed = true }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            account.padding(.horizontal, 22).frame(minHeight: 72)
            if let busy = model.busy, model.canCancel {
                HStack {
                    Text(busy).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button(tr("Остановить", "Stop")) { model.stopWork() }
                }.padding(.horizontal, 22).padding(.bottom, 12)
            }
            feedback.padding(.horizontal, 22)
            if supported {
                history
            } else {
                empty(model.browsingTouch
                      ? tr("История iPod touch недоступна", "iPod touch history isn’t supported")
                      : tr("Подключите iPod classic или nano", "Connect an iPod classic or nano"), icon: "ipod")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: model.thumbnails.map(ObjectIdentifier.init)) {
            if supported { await scan() }
            if !Task.isCancelled { await fm.restoreConnection() }
        }
        .sheet(isPresented: $keys) { LastFMKeys { api in Task { await fm.begin(api, remember: remember) } } }
        .alert(tr("Повторить отправку?", "Send again?"), isPresented: $confirmRetry) {
            Button(tr("Отмена", "Cancel"), role: .cancel) {}
            Button(tr("Повторить", "Retry")) { send() }
        } message: {
            Text(tr("Сначала проверьте профиль Last.fm. Повторная отправка может создать дубли.",
                    "Check your Last.fm profile first. Sending again can create duplicates."))
        }
        .alert(tr("Не удалось сохранить файл.", "Couldn’t save the file."), isPresented: $exportFailed) {
            Button("OK") {}
        }
    }

    private var account: some View {
        HStack(spacing: 10) {
            if model.library == nil {
                IconAction(symbol: "chevron.left", label: tr("Назад", "Back")) { model.navigate(.folders) }
                    .keyboardShortcut(.cancelAction)
            }
            Text("Last.fm").font(.system(size: 23, weight: .bold)).accessibilityAddTraits(.isHeader)
            if waiting { ProgressView().controlSize(.small) }
            Spacer(minLength: 4)
            Group {
                if fm.connected {
                    Menu {
                        Button(tr("Отключить", "Disconnect")) { Task { await fm.clearConnection() } }
                    } label: {
                        Label(fm.saved ? tr("Подключено", "Connected") : tr("До выхода из Poddrop", "Until you quit Poddrop"),
                              systemImage: "checkmark.circle")
                    }.menuStyle(.borderlessButton).fixedSize()
                     .help(tr("Управление подключением Last.fm", "Manage Last.fm connection"))
                } else if fm.authorizing {
                    Button(tr("Отмена", "Cancel")) { Task { await fm.clearConnection() } }
                    Button(tr("Проверить доступ", "Check Access")) { Task { await fm.complete() } }
                        .buttonStyle(PodPrimary())
                } else if fm.storageIssue == .read {
                    Button(tr("Забыть подключение", "Forget Connection")) { Task { await fm.clearConnection() } }
                } else if fm.storageIssue == nil {
                    Toggle(tr("Запомнить на этом Mac", "Remember on this Mac"), isOn: $remember)
                        .toggleStyle(.checkbox)
                        .help(tr("Сохранить сеанс в Связке ключей без логина и пароля", "Save the session in Keychain without your username or password"))
                    Button(tr("Подключить", "Connect")) { connect() }.buttonStyle(PodPrimary())
                    if fm.relay != nil || appKeys != nil {
                        IconAction(symbol: "key", label: tr("Свой ключ Last.fm", "Use My Last.fm API Key")) {
                            keys = true
                        }
                    }
                }
            }.disabled(waiting)
        }
    }

    @ViewBuilder private var feedback: some View {
        if let relay = fm.relay, !fm.connected, !fm.authorizing, fm.storageIssue == nil {
            Text(relay.notice).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true).padding(.bottom, 12)
        }
        if let issue = fm.storageIssue {
            HStack {
                Text(issue.description).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button(tr("Повторить", "Retry")) { Task { await fm.retryStorage() } }.disabled(waiting)
            }.padding(.bottom, 12)
        }
        if !fm.problem.isEmpty || !fm.message.isEmpty || fm.authorizing {
            VStack(alignment: .leading, spacing: 4) {
                if !fm.message.isEmpty { Text(fm.message) }
                if !fm.problem.isEmpty { Text(fm.problem).foregroundStyle(.red) }
                else if fm.authorizing {
                    Text(tr("Разрешите доступ на Last.fm и вернитесь в Poddrop.",
                            "Allow access on Last.fm, then return to Poddrop."))
                }
            }.textSelection(.enabled).fixedSize(horizontal: false, vertical: true).padding(.bottom, 12)
        }
    }

    @ViewBuilder private var history: some View {
        let list = rows
        HStack(spacing: 8) {
            if !list.isEmpty {
                Toggle(tr("Выбрать все", "Select All"), isOn: Binding(
                    get: { selection.count == list.count },
                    set: { selection = $0 ? Set(list.map(\.id)) : [] }))
                    .toggleStyle(.checkbox).labelsHidden().disabled(waiting)
                    .help(tr("Выбрать все", "Select All"))
                    .background {
                        Button(tr("Выбрать все", "Select All")) { selection = Set(list.map(\.id)) }
                            .keyboardShortcut("a").disabled(waiting).opacity(0).accessibilityHidden(true)
                    }
            }
            Text(tr("Последние 14 дней", "Last 14 days")).font(.headline)
            if let plan = fm.plan {
                Button { details.toggle() } label: {
                    Image(systemName: "info.circle").frame(width: 22, height: 24)
                }.buttonStyle(.plain).foregroundStyle(.secondary)
                    .help(tr("Как учитываются прослушивания", "How plays are counted"))
                    .accessibilityLabel(tr("Об истории прослушиваний", "About listening history"))
                    .popover(isPresented: $details) { historyDetails(plan) }
            }
            Spacer()
            IconAction(symbol: "arrow.clockwise", label: tr("Обновить историю", "Refresh History")) {
                Task { await scan() }
            }.disabled(waiting)
        }.padding(.horizontal, 22).padding(.bottom, 6)
        if let plan = fm.plan {
            if !plan.uncertain.isEmpty {
                Picker(tr("Прослушивания", "Plays"), selection: $held) {
                    Text(tr("Новые (\(plan.events.count))", "New (\(plan.events.count))")).tag(false)
                    Text(tr("Нет ответа (\(plan.uncertain.count))", "Unconfirmed (\(plan.uncertain.count))")).tag(true)
                }.labelsHidden().pickerStyle(.segmented).disabled(waiting)
                    .onChange(of: held) { selection = [] }
                    .padding(.horizontal, 22).padding(.bottom, 10)
            }
            if !list.isEmpty && (held || !plan.canSendAutomatically) {
                Text(held
                     ? tr("Перед повторной отправкой проверьте профиль Last.fm.", "Check your Last.fm profile before retrying.")
                     : tr("В истории могут быть треки с Mac. Выберите прослушивания с iPod.",
                          "This history may include plays from your Mac. Select the ones from your iPod."))
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 22).padding(.bottom, 10)
            }
            Divider().padding(.horizontal, 22)
            if list.isEmpty {
                VStack(spacing: 8) {
                    Text(tr("Нет новых прослушиваний", "No new plays")).font(.headline)
                    if plan.sent == 0, plan.uncertain.isEmpty, let time = plan.lastExpired {
                        let date = Date(timeIntervalSince1970: TimeInterval(time))
                            .formatted(.dateTime.day().month(.wide).year().locale(AppLanguage.current.locale))
                        Text(tr("Последнее прослушивание – \(date)", "Last played on \(date)")).foregroundStyle(.secondary)
                    } else if !plan.summary.isEmpty {
                        Text(plan.summary).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                }.padding(.horizontal, 32).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                playList(list)
            }
            if !list.isEmpty || canAutomate(plan) { actions(plan) }
        } else if !waiting && fm.problem.isEmpty {
            empty(tr("История недоступна", "History unavailable"), icon: "clock")
        } else {
            Spacer()
        }
    }

    private func empty(_ message: String, icon: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 34)).foregroundStyle(.secondary).accessibilityHidden(true)
            Text(message).font(.headline).multilineTextAlignment(.center)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func historyDetails(_ plan: ScrobblePlan) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(tr("История прослушиваний", "Listening History")).font(.headline)
            Text(tr("Last.fm принимает прослушивания за 14 дней. iPod хранит время только последнего повтора. Начало трека рассчитывается по его длительности.",
                    "Last.fm accepts plays from the last 14 days. The iPod timestamps only the most recent play of each song. Poddrop estimates the start time from its duration."))
            if !plan.summary.isEmpty { Text(plan.summary) }
            Text(plan.source).foregroundStyle(.secondary)
        }.frame(width: 294, alignment: .leading).fixedSize(horizontal: false, vertical: true).padding(16)
    }

    private func canAutomate(_ plan: ScrobblePlan) -> Bool {
        model.mounted && fm.connected && plan.canSendAutomatically
    }

    private func actions(_ plan: ScrobblePlan) -> some View {
        HStack(spacing: 12) {
            if canAutomate(plan) {
                Toggle(tr("Автоотправка до выхода", "Auto-scrobble until you quit"),
                       isOn: Binding(get: { fm.automatic }, set: fm.setAutomatic))
                    .toggleStyle(.checkbox)
                    .help(tr("Отправлять новые прослушивания при подключении этого iPod, пока открыт Poddrop",
                             "Submit new plays when this iPod reconnects while Poddrop is open"))
            }
            Spacer(minLength: 0)
            if !rows.isEmpty {
                Button(tr("Экспорт…", "Export…")) { exportLog() }
                    .help(tr("Сохранить выбранные треки в .scrobbler.log", "Save selected plays as a .scrobbler.log file"))
                    .disabled(selection.isEmpty)
                if fm.connected {
                    Button(held ? tr("Повторить (\(selection.count))", "Retry (\(selection.count))") :
                                   tr("Отправить (\(selection.count))", "Scrobble (\(selection.count))")) {
                        if held { confirmRetry = true } else { send() }
                    }.buttonStyle(PodPrimary()).disabled(selection.isEmpty)
                }
            }
        }.disabled(waiting).padding(.horizontal, 22).frame(minHeight: 64)
         .overlay(alignment: .top) { Divider().padding(.horizontal, 22) }
    }

    private func playList(_ list: [ScrobbleEvent]) -> some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(list) { item in
                    HStack(spacing: 12) {
                        Toggle("", isOn: Binding(get: { selection.contains(item.id) }, set: {
                            if $0 { selection.insert(item.id) } else { selection.remove(item.id) }
                        })).labelsHidden().toggleStyle(.checkbox)
                           .accessibilityLabel("\(item.track.artist) – \(item.track.title)")
                        if let source = model.thumbnails {
                            MusicThumbnail(source: source, item: .play(item.dbid), enabled: model.busy == nil)
                                .id(ObjectIdentifier(source))
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.track.title).font(.system(size: 14, weight: .medium))
                            Text(item.track.artist).foregroundStyle(.secondary).font(.callout)
                        }.lineLimit(1).truncationMode(.tail)
                        Spacer(minLength: 4)
                        Text(Date(timeIntervalSince1970: TimeInterval(item.track.timestamp)),
                             format: .dateTime.day().month(.abbreviated).hour().minute())
                            .monospacedDigit().foregroundStyle(.secondary).fixedSize()
                    }.frame(height: 62)
                     .overlay(alignment: .bottom) { Divider().padding(.leading, 80) }
                }
            }.padding(.horizontal, 22)
        }.disabled(waiting)
    }
}

private struct LastFMKeys: View {
    let connect: (LastFMAPI) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var key = ""
    @State private var secret = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text(tr("Ключи приложения Last.fm", "Last.fm app keys")).font(.title2.bold())
            Text(tr("С вашими ключами Poddrop отправляет прослушивания напрямую в Last.fm.",
                    "With your own keys, Poddrop sends plays directly to Last.fm."))
                .fixedSize(horizontal: false, vertical: true)
            SecureField("API key", text: $key)
            SecureField("Shared secret", text: $secret)
            HStack {
                Link(tr("Мои ключи", "My API keys"), destination: URL(string: "https://www.last.fm/api/accounts")!)
                Spacer()
                Link(tr("Создать ключ (Pro)", "Create an API key (Pro)"), destination: URL(string: "https://www.last.fm/api/account/create")!)
            }
            HStack {
                Spacer()
                Button(tr("Отмена", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(tr("Открыть Last.fm", "Open Last.fm")) {
                    let api = LastFMAPI(key: key.trimmingCharacters(in: .whitespacesAndNewlines),
                                        secret: secret.trimmingCharacters(in: .whitespacesAndNewlines))
                    key = ""
                    secret = ""
                    dismiss()
                    connect(api)
                }.keyboardShortcut(.defaultAction).disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                                                          secret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.textFieldStyle(.roundedBorder).padding(22).frame(width: 410)
    }
}
