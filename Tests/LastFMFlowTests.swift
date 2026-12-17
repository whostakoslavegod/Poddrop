import Foundation
import SwiftUI
import MinpodKit

/// No real player, Last.fm account, browser, persistent defaults, network or Keychain.
@main
enum LastFMFlowTests {
    private final class MemoryStore: LastFMCredentialStore, @unchecked Sendable {
        private let lock = NSLock()
        private var value: LastFMCredentials?
        private var failing = false
        func fail(_ enabled: Bool) { lock.withLock { failing = enabled } }
        func load() throws -> LastFMCredentials? {
            try lock.withLock { if failing { throw PodError.file }; return value }
        }
        func save(_ newValue: LastFMCredentials) throws {
            try lock.withLock { if failing { throw PodError.file }; value = newValue }
        }
        func remove() throws {
            try lock.withLock { if failing { throw PodError.file }; value = nil }
        }
    }

    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var value = Int(Date().timeIntervalSince1970)
        func read() -> Int { lock.withLock { value } }
        func advance() { lock.withLock { value += 600 } }
    }

    private static let api = LastFMAPI(key: String(repeating: "A", count: 32), secret: "testSigningSecret") { request in
        let text = String(decoding: request.httpBody!, as: UTF8.self)
        let fields = Dictionary(uniqueKeysWithValues: URLComponents(string: "?" + text)!.queryItems!.map { ($0.name, $0.value!) })
        let json: String
        switch fields["method"] {
        case "auth.getToken":
            json = #"{"token":"temporaryTicket"}"#
        case "auth.getSession":
            precondition(fields["token"] == "temporaryTicket")
            json = #"{"session":{"name":"neverSaved","key":"temporarySession"}}"#
        case "track.scrobble":
            precondition(fields["sk"] == "temporarySession")
            let times = fields.filter { $0.key.hasPrefix("timestamp[") }.sorted { $0.key < $1.key }
            let rows = times.map { #"{"timestamp":"\#($0.value)","ignoredMessage":{"code":"0"}}"# }.joined(separator: ",")
            json = #"{"scrobbles":{"@attr":{"accepted":\#(times.count),"ignored":0},"scrobble":[\#(rows)]}}"#
        default: fatalError("Unknown request")
        }
        return (200, Data(json.utf8))
    }

    private static let relay = LastFMRelay(endpoint: "https://scrobble.example.org/v1/lastfm")!

    @MainActor private static func relayPersistence(_ directory: URL) async throws {
        let vault = MemoryStore()
        let remote = LastFMAPI(relay: relay) { request in
            precondition(request.url == relay.url)
            let obj = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            switch obj["method"] as? String {
            case "auth.getToken":
                return (200, try JSONSerialization.data(withJSONObject: ["token": "temporaryTicket", "api_key": String(repeating: "a", count: 32)]))
            case "auth.getSession":
                return (200, Data(#"{"session":{"name":"neverSaved","key":"relaySession"}}"#.utf8))
            default:
                preconditionFailure("Only authorization calls are expected")
            }
        }
        let first = LastFM(directory: directory, credentials: vault, relay: relay)
        await first.begin(remote, remember: true) { $0.host == "www.last.fm" }
        await first.complete()
        guard let stored = try vault.load() else { preconditionFailure("Missing relay session") }
        let data = try JSONEncoder().encode(stored)
        let record = try JSONDecoder().decode([String: String].self, from: data)
        precondition(record == ["endpoint": relay.url.absoluteString, "session": "relaySession"])
        let reloaded = try JSONDecoder().decode(LastFMCredentials.self, from: data)
        try vault.save(reloaded)
        let same = LastFM(directory: directory, credentials: vault, relay: relay)
        await same.restoreConnection()
        precondition(same.connected && same.saved && !same.hasAutoDevice)
        precondition(reloaded.restoredAPI(relay: relay)?.relay == relay && reloaded.restoredAPI(relay: nil) == nil)
        let different = LastFMRelay(endpoint: "https://other.example.org/v1/lastfm")!
        let changed = LastFM(directory: directory, credentials: vault, relay: different)
        await changed.restoreConnection()
        let afterChange = try vault.load()
        precondition(!changed.connected && afterChange == nil)
        await first.clearConnection()
        await first.begin(remote, remember: false) { _ in true }
        await first.complete()
        let temporary = try vault.load()
        precondition(first.connected && !first.saved && temporary == nil)
        let older = Data(#"{"appKeys":{"key":"personal","secret":"localOnly"},"session":"directSession"}"#.utf8)
        let original = try JSONDecoder().decode(LastFMCredentials.self, from: older).restoredAPI(relay: relay)
        precondition(original?.relay == nil && original?.appKeys?.key == "personal")
        let mixed = Data(#"{"appKeys":{"key":"private","secret":"local"},"endpoint":"\#(relay.url.absoluteString)","session":"ambiguous"}"#.utf8)
        let unsafe = try JSONDecoder().decode(LastFMCredentials.self, from: mixed)
        precondition(unsafe.restoredAPI(relay: relay) == nil)
    }

    @MainActor static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PoddropHistory-" + UUID().uuidString)
        let device = try Fixture.make(at: root.appendingPathComponent("Player"))
        defer { try? FileManager.default.removeItem(at: root) }
        let clock = Clock()
        let directory = root.appendingPathComponent("Receipts")
        try await relayPersistence(directory)
        let vault = MemoryStore()
        func makeConnection() -> LastFM {
            LastFM(directory: directory, credentials: vault, relay: relay, clock: { clock.read() })
        }
        let fm = makeConnection()
        let model = PodModel(lastFM: fm)
        let store = PodStore(device, storage: root.appendingPathComponent("Backups"))
        let library = try store.load()
        let plist = device.iTunesDir.appendingPathComponent("PlayCounts.plist")
        func setPlays() throws {
            let times = [clock.read() - 300, clock.read() - 600, clock.read() - 21 * 86400]
            let values: [[String:Any]] = zip(library.songs, times).map { track, time in
                ["persistentID": track.dbid, "playCount": 2, "playMacOSDate": time + 2_082_844_800]
            }
            try PropertyListSerialization.data(fromPropertyList: ["tracks": values], format: .binary, options: 0).write(to: plist)
        }
        try setPlays()
        model.library = library
        await model.readListeningHistory()
        precondition(fm.plan?.events.count == 2 && fm.plan?.expired == 1 && fm.plan?.missingTimes == 2)
        precondition(!fm.connected && !fm.hasAutoDevice && !FileManager.default.fileExists(atPath: directory.path))
        try await render(model, suffix: "-Connect")
        precondition(!fm.authorizing && !fm.working && !fm.connected && fm.problem.isEmpty)
        // A cancelled browser prompt cannot be completed by returning to the app.
        await fm.begin(api) { url in
            precondition(url.host == "www.last.fm" && url.path(percentEncoded: false) == "/api/auth/")
            return true
        }
        precondition(fm.authorizing && !fm.connected)
        await fm.clearConnection()
        await fm.complete()
        let cancelled = try vault.load()
        precondition(cancelled == nil)
        precondition(!fm.authorizing && !fm.connected && !fm.working && fm.problem.isEmpty)
        await fm.begin(api) { url in
            precondition(url.host == "www.last.fm" && !url.absoluteString.contains("testSigningSecret"))
            return true
        }
        precondition(fm.authorizing && !fm.connected)
        await fm.complete()
        precondition(fm.connected && fm.saved && !fm.hasAutoDevice && !fm.authorizing)
        let stored = try vault.load()
        precondition(stored == LastFMCredentials(api: api, session: "temporarySession"))
        let encoded = String(decoding: try JSONEncoder().encode(stored), as: UTF8.self)
        precondition(!encoded.contains("neverSaved") && !encoded.contains("temporaryTicket"))
        try await render(model)

        fm.setAutomatic(true)
        let backlog = await fm.sendNewPlays()
        precondition(backlog == nil && fm.hasAutoDevice)
        let selection = Set(fm.plan!.events.map(\.id))
        await fm.send(selection)
        precondition(fm.plan?.sent == 2 && fm.plan?.events.isEmpty == true && fm.problem.isEmpty)
        clock.advance()
        try setPlays()
        let newer = try store.listeningSnapshot(library)
        fm.clearDevice()
        try await fm.prepare(ListeningSnapshot(deviceKey: "other", entries: newer.entries, source: newer.source))
        let other = await fm.sendNewPlays()
        precondition(other == nil && !fm.automatic)
        try await fm.prepare(ListeningSnapshot(deviceKey: newer.deviceKey, entries: newer.entries, source: "iTunesDB"))
        let fallback = await fm.sendNewPlays()
        precondition(fallback == nil && !fm.automatic)
        try await fm.prepare(newer)
        let result = await fm.sendNewPlays()
        // Only the first new play began after enabling automatic submission.
        precondition(result != nil && fm.plan?.sent == 1 && fm.plan?.events.count == 1)
        let restored = makeConnection()
        await restored.restoreConnection()
        precondition(restored.connected && restored.saved && !restored.authorizing && !restored.hasAutoDevice)
        vault.fail(true)
        await restored.clearConnection()
        precondition(!restored.connected && restored.storageIssue == .remove)
        await restored.restoreConnection()
        precondition(!restored.connected && restored.storageIssue == .remove)
        vault.fail(false)
        await restored.retryStorage()
        precondition(restored.storageIssue == nil)
        let removed = try vault.load()
        precondition(removed == nil)
        await fm.clearConnection()
        precondition(!fm.hasAutoDevice && !fm.connected && !fm.automatic)
        let restarted = makeConnection()
        await restarted.restoreConnection()
        try await restarted.prepare(newer)
        precondition(!restarted.connected && restarted.plan?.sent == 1)
        await restarted.begin(api, remember: false) { _ in true }
        await restarted.complete()
        let transient = try vault.load()
        precondition(restarted.connected && !restarted.saved && transient == nil)
        await restarted.clearConnection()
        vault.fail(true)
        await restarted.restoreConnection()
        precondition(restarted.storageIssue == .read && !restarted.connected)
        vault.fail(false)
        await restarted.retryStorage()
        await restarted.begin(api) { _ in true }
        vault.fail(true)
        await restarted.complete()
        precondition(restarted.connected && !restarted.saved && restarted.storageIssue == .save)
        vault.fail(false)
        await restarted.retryStorage()
        precondition(restarted.saved && restarted.storageIssue == nil)
        await restarted.clearConnection()
        try vault.save(LastFMCredentials(api: api, session: "bad token"))
        await restarted.restoreConnection()
        let damaged = try vault.load()
        precondition(!restarted.connected && damaged == nil)

        let keys = api.appKeys!
        let revoked = LastFMAPI(key: keys.key, secret: keys.secret) { request in
            precondition(request.url?.host == "ws.audioscrobbler.com")
            let body = String(decoding: request.httpBody!, as: UTF8.self)
            if body.contains("auth.getToken") { return (200, Data(#"{"token":"temporaryTicket"}"#.utf8)) }
            if body.contains("auth.getSession") { return (200, Data(#"{"session":{"key":"expiredSession"}}"#.utf8)) }
            return (403, Data(#"{"error":9}"#.utf8))
        }
        await restarted.begin(revoked) { _ in true }
        await restarted.complete()
        precondition(restarted.connected && restarted.saved)
        await restarted.send(Set(restarted.plan!.events.map(\.id)))
        let invalid = try vault.load()
        precondition(invalid == nil && !restarted.connected && !restarted.problem.isEmpty)
        let history = try String(contentsOf: directory.appendingPathComponent("scrobbles-v1.json"), encoding: .utf8)
        for word in ["temporaryTicket", "temporarySession", "neverSaved", "testSigningSecret", "TEST0000001", library.songs[0].artist] {
            precondition(!history.contains(word))
        }
        print("PASS · Last.fm browser auth, endpoint isolation, restore, disconnect, revocation, keychain errors, opt out and receipt replay")
    }

    @MainActor static func render(_ model: PodModel, suffix: String = "") async throws {
        let compact = AppLanguage.current.russian
        let size = compact ? CGSize(width: 780, height: 550) : CGSize(width: 960, height: 620)
        model.section = .lastFM
        let panel = ContentView(model: model).environment(\.locale, model.language.locale)
        let view = NSHostingView(rootView: panel.frame(width: size.width, height: size.height))
        let frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = view
        defer { window.contentView = nil }
        window.appearance = NSAppearance(named: AppLanguage.current.russian ? .aqua : .darkAqua)
        try await Task.sleep(nanoseconds: 300_000_000)
        for _ in 0..<100 where model.busy != nil { try await Task.sleep(nanoseconds: 20_000_000) }
        precondition(model.section == .lastFM && model.lastFM.plan?.events.count == 2)
        precondition(Set(model.lastFM.plan!.events.map(\.dbid)).isSubset(of: Set(model.library!.songs.map(\.dbid))))
        view.layoutSubtreeIfNeeded()
        let selectAll = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                          context: nil, characters: "a", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0)
        guard let selectAll, window.performKeyEquivalent(with: selectAll) else { throw PodError("Last.fm select all") }
        guard view.bounds.size == size,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw PodError.file }
        view.cacheDisplay(in: view.bounds, to: rep)
        let url = Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent("LastFM-\(AppLanguage.current.rawValue)\(suffix).png")
        try rep.representation(using: .png, properties: [:])!.write(to: url)
        model.navigate(.albums)
        precondition(model.section == .music && model.mode == .albums)
    }
}
