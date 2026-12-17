import Foundation

/// All I/O runs on the serial library worker. The UI only reads these values
/// between jobs. No Last.fm username or password enters the app.
final class LegacyScrobbler {
    private let store: any LastFMCredentialStore
    private let journal: ScrobbleJournal
    private let clock: @Sendable () -> Int
    private var pending: (api: LastFMAPI, token: String, remember: Bool)?
    private var connection: (api: LastFMAPI, session: String)?
    private var automatic: (device: String, since: Int)?
    private var snapshot: ListeningSnapshot?
    private(set) var plan: ScrobblePlan?
    private(set) var remembered = false
    private(set) var needsRemoval = false
    var connected: Bool { connection != nil }
    var authorizing: Bool { pending != nil }
    var hasAutoDevice: Bool { connected && automatic != nil }
    var autoEnabled: Bool {
        guard let plan, plan.canSendAutomatically else { return false }
        return connected && automatic?.device == plan.deviceKey
    }

    init(directory: URL = PodStore.appHome.appendingPathComponent("Listening"),
         store: any LastFMCredentialStore = LastFMKeychain(),
         clock: @escaping @Sendable () -> Int = { Int(Date().timeIntervalSince1970) }) {
        journal = ScrobbleJournal(directory: directory)
        self.store = store
        self.clock = clock
    }

    func restore() throws {
        guard !connected, !authorizing, !needsRemoval else { return }
        let stored: LastFMCredentials
        do {
            guard let item = try store.load() else { return }
            stored = item
        } catch {
            throw PodError(tr("Не удалось прочитать сеанс Last.fm из Связки ключей.",
                              "Couldn’t read the Last.fm session from Keychain."))
        }
        let api = LastFMAPI(key: stored.appKeys.key, secret: stored.appKeys.secret)
        remembered = true
        guard api.isValidSessionKey(stored.session) else {
            try disconnect()
            throw LastFMError.invalidSession
        }
        connection = (api,stored.session)
    }

    func begin(_ api: LastFMAPI, remember: Bool) throws -> URL {
        guard !connected, !needsRemoval else { throw LastFMError.invalidSession }
        pending = nil
        let token = try api.token()
        let url = try api.authorizationURL(token: token)
        pending = (api,token,remember)
        return url
    }

    func cancelAuthorization() { pending = nil }

    func finish() throws {
        guard let pending else { throw LastFMError.invalidToken }
        let session: String
        do { session = try pending.api.session(token: pending.token) }
        catch {
            if let reason = error as? LastFMError, [.invalidToken, .invalidCredentials].contains(reason) {
                cancelAuthorization()
            }
            throw error
        }
        connection = (pending.api,session)
        cancelAuthorization()
        if pending.remember {
            do {
                try store.save(LastFMCredentials(appKeys: pending.api.appKeys, session: session))
                remembered = true
            } catch {
                throw PodError(tr("Last.fm подключён до выхода. Сохранить сеанс в Связке ключей не удалось.",
                                  "Connected until you quit. Couldn’t save the session in Keychain."))
            }
        }
    }

    func disconnect() throws {
        connection = nil
        pending = nil
        automatic = nil
        guard remembered || needsRemoval else { return }
        remembered = false
        do {
            try store.remove()
            needsRemoval = false
        } catch {
            needsRemoval = true
            throw PodError(tr("Сеанс остался в Связке ключей. Повторите отключение Last.fm.",
                              "The session is still in Keychain. Try disconnecting Last.fm again."))
        }
    }

    func clearDevice() {
        snapshot = nil
        plan = nil
    }

    func load(_ snapshot: ListeningSnapshot) throws {
        clearDevice()
        plan = try journal.preview(snapshot, now: clock())
        self.snapshot = snapshot
    }

    func setAuto(_ enabled: Bool) {
        guard enabled, connected, let plan, plan.canSendAutomatically else { automatic = nil; return }
        automatic = (plan.deviceKey,clock())
    }

    func sendNew() throws -> ScrobbleResult? {
        guard autoEnabled, let automatic, let plan else { return nil }
        let ids = Set(plan.events.filter { $0.track.timestamp >= automatic.since }.map(\.id))
        return ids.isEmpty ? nil : try send(ids)
    }

    func send(_ ids: Set<String>, retry: Bool = false,
              progress: @Sendable (Int) -> Void = { _ in }) throws -> ScrobbleResult {
        guard let connection else { throw LastFMError.invalidSession }
        guard let snapshot, plan != nil else { throw PodError.changed }
        let result: ScrobbleResult
        do {
            result = try journal.send(snapshot, selection: ids, retryUncertain: retry,
                                      clock: clock, progress: progress) {
                try connection.api.submit($0,session: connection.session)
            }
        } catch {
            // Unknown outcomes must not be sent again without manual review.
            plan = try? journal.preview(snapshot, now: clock())
            if let reason = error as? LastFMError, [.invalidSession, .invalidCredentials].contains(reason) {
                try disconnect()
            }
            throw error
        }
        try load(snapshot)
        return result
    }
}
