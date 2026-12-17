import AppKit
import SwiftUI

/// Temporary browser tokens stay in memory. Credentials and play receipts
/// have separate stores and lifetimes. Automatic submission is per launch.
@MainActor
final class LastFM: ObservableObject {
    private var client: LastFMAPI?
    private var token: String?
    private var session: String?
    private let journal: ScrobbleJournal
    private let credentials: any LastFMCredentialStore
    let relay: LastFMRelay?
    private var remember = true
    private let clock: @Sendable () -> Int
    private var snapshot: ListeningSnapshot?
    private var automaticDevice: String?
    private var enabledAt = 0

    @Published private(set) var plan: ScrobblePlan?
    @Published private(set) var connected = false
    @Published private(set) var saved = false
    @Published private(set) var storageIssue: StorageIssue?
    @Published private(set) var authorizing = false
    @Published private(set) var working = false
    @Published private(set) var sending = false
    @Published private(set) var automatic = false
    @Published private(set) var message = ""
    @Published private(set) var problem = ""

    enum StorageIssue {
        case read, save, remove

        var description: String {
            switch self {
            case .read:
                tr("Не удалось восстановить сеанс. Разблокируйте Связку ключей и повторите попытку.",
                   "Couldn’t restore your session. Unlock your keychain and try again.")
            case .save:
                tr("Связка ключей недоступна. Сеанс завершится при выходе из Poddrop.",
                   "Keychain is unavailable. You’ll be signed out when you quit Poddrop.")
            case .remove:
                tr("Сеанс завершён. Повторите удаление из Связки ключей до выхода из Poddrop.",
                   "Disconnected. Retry removing the keychain entry before quitting Poddrop.")
            }
        }
    }

    init(directory: URL = PodStore.appHome.appendingPathComponent("Listening"),
         credentials: any LastFMCredentialStore = LastFMKeychain(),
         relay: LastFMRelay? = .configured(),
         clock: @escaping @Sendable () -> Int = { Int(Date().timeIntervalSince1970) }) {
        journal = ScrobbleJournal(directory: directory)
        self.credentials = credentials
        self.relay = relay
        self.clock = clock
    }

    var hasAutoDevice: Bool { connected && automaticDevice != nil }

    func setAutomatic(_ enabled: Bool) {
        guard !working else { return }
        guard !enabled || (connected && plan?.canSendAutomatically == true) else { return }
        automaticDevice = enabled ? plan?.deviceKey : nil
        enabledAt = clock()
        automatic = enabled
    }

    func clearDevice() {
        snapshot = nil
        plan = nil
        automatic = false
        message = ""
        problem = ""
    }

    // Load on demand, without opening a browser, making a network request or
    // prompting for Keychain access when the user is just managing music.
    func restoreConnection() async {
        guard !working, !connected, !authorizing, storageIssue != .remove else { return }
        working = true
        defer { working = false }
        let store = credentials
        do {
            storageIssue = nil
            guard let stored = try await Task.detached(operation: { try store.load() }).value else { return }
            guard let api = stored.restoredAPI(relay: relay) else {
                await eraseCredentials()
                problem = LastFMError.invalidSession.localizedDescription
                return
            }
            client = api
            session = stored.session
            saved = true
            connected = true
        } catch { storageIssue = .read }
    }

    private func persistConnection() async {
        guard let client, let session else { return }
        let value = LastFMCredentials(api: client, session: session)
        let store = credentials
        do {
            try await Task.detached { try store.save(value) }.value
            saved = true
            storageIssue = nil
        } catch { storageIssue = .save }
    }

    private func eraseCredentials() async {
        let store = credentials
        do {
            try await Task.detached { try store.remove() }.value
            storageIssue = nil
        } catch { storageIssue = .remove }
    }

    func retryStorage() async {
        guard !working, let storageIssue else { return }
        if storageIssue == .read { await restoreConnection(); return }
        working = true
        defer { working = false }
        if storageIssue == .save { await persistConnection() }
        else { await eraseCredentials() }
    }

    func clearConnection() async {
        guard !working else { return }
        working = true
        defer { working = false }
        let remove = saved || storageIssue == .read || storageIssue == .remove
        forgetSession()
        storageIssue = nil
        if remove { await eraseCredentials() }
        message = ""
        problem = ""
    }

    private func forgetSession() {
        session = nil
        token = nil
        client = nil
        connected = false
        saved = false
        authorizing = false
        automaticDevice = nil
        automatic = false
    }

    func begin(_ api: LastFMAPI, remember: Bool = true, open: (URL) -> Bool = { NSWorkspace.shared.open($0) }) async {
        guard !working, !connected, !authorizing, storageIssue == nil else { return }
        forgetSession()
        message = ""
        problem = ""
        working = true
        defer { working = false }
        do {
            let authorization = try await api.authorization()
            guard !Task.isCancelled else { return }
            guard open(authorization.url) else {
                problem = tr("Не удалось открыть Last.fm в браузере.", "Couldn’t open Last.fm in your browser.")
                return
            }
            self.remember = remember
            client = api
            token = authorization.token
            authorizing = true
        } catch { problem = Self.describe(error) }
    }

    func complete() async {
        guard !working, let token, let client else { return }
        working = true
        defer { working = false }
        problem = ""
        do {
            session = try await client.session(token: token)
            self.token = nil
            authorizing = false
            connected = true
            if remember { await persistConnection() }
        } catch {
            if let error = error as? LastFMError, [.invalidToken, .invalidCredentials].contains(error) { forgetSession() }
            problem = Self.describe(error)
        }
    }

    static func describe(_ error: Error) -> String {
        if let typed = error as? LastFMError { return typed.localizedDescription }
        if let typed = error as? PodError { return typed.message }
        return tr("Не удалось обновить историю. Проверьте подключение и доступ к файлам.",
                  "Couldn’t update listening history. Check the connection and file access.")
    }

    func showError(_ error: Error) {
        problem = Self.describe(error)
    }

    func prepare(_ newSnapshot: ListeningSnapshot) async throws {
        guard !sending else { return }
        let journal = journal, now = clock()
        let result = try await Task.detached {
            try journal.preview(newSnapshot, now: now)
        }.value
        snapshot = newSnapshot
        plan = result
        automatic = result.canSendAutomatically && automaticDevice == newSnapshot.deviceKey
    }

    /// Enabling automatic submission never uploads an existing backlog.
    func sendNewPlays() async -> String? {
        guard let plan, automatic, plan.canSendAutomatically, connected, !working else { return nil }
        let ids = Set(plan.events.filter { $0.track.timestamp >= enabledAt }.map(\.id))
        guard !ids.isEmpty else { return nil }
        await send(ids)
        return problem.isEmpty ? message : [message, problem].filter { !$0.isEmpty }.joined(separator: ". ")
    }

    func send(_ selection: Set<String>, retry: Bool = false) async {
        guard !working, !selection.isEmpty, let snapshot, let client, let session else { return }
        working = true
        sending = true
        problem = ""
        message = ""
        defer { working = false; sending = false }
        do {
            let result = try await journal.send(snapshot, selection: selection, retryUncertain: retry, clock: clock,
                progress: { [weak self] total in
                    Task { @MainActor in
                        guard let self, self.sending, self.snapshot?.deviceKey == snapshot.deviceKey else { return }
                        self.message = tr("Отправлено \(total)", "Sent \(total)")
                    }
                }, submit: { try await client.submit($0, session: session) })
            if self.snapshot?.deviceKey == snapshot.deviceKey { message = result.message }
        } catch {
            if let error = error as? LastFMError, [.invalidSession, .invalidCredentials].contains(error) {
                await invalidateConnection()
            }
            if self.snapshot?.deviceKey == snapshot.deviceKey { problem = Self.describe(error) }
        }
        guard self.snapshot?.deviceKey == snapshot.deviceKey else { return }
        do {
            plan = try journal.preview(snapshot, now: clock())
        } catch {
            plan = nil
            problem = Self.describe(error)
        }
    }

    private func invalidateConnection() async {
        let remove = saved
        forgetSession()
        storageIssue = nil
        if remove { await eraseCredentials() }
    }
}

extension PodModel {
    func readListeningHistory(automatic: Bool = false) async {
        guard busy == nil, !demo, let library, library.device.mountPoint.isFileURL,
              !browsingTouch, !lastFM.working else { return }
        if automatic && (!mounted || !lastFM.hasAutoDevice) { return }
        lastFM.clearDevice()
        busy = tr("Чтение истории…", "Reading play history…")
        defer { busy = nil }
        do {
            let snapshot = try await Task.detached(priority: .userInitiated) {
                try PodStore(library.device).listeningSnapshot(library)
            }.value
            guard self.library?.device.id == library.device.id, self.library?.fingerprint == library.fingerprint else { return }
            try await lastFM.prepare(snapshot)
            if automatic, let status = await lastFM.sendNewPlays(), self.library?.device.id == library.device.id {
                report = Report(text: status)
            }
        } catch {
            lastFM.showError(error)
            if automatic {
                report = Report(text: tr("Не удалось прочитать историю iPod для Last.fm", "Couldn’t read iPod history for Last.fm"),
                                details: [lastFM.problem])
            }
        }
    }
}
