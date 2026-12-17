#if PODDROP_LEGACY
import Foundation

/// All calls run synchronously on the test worker. No Keychain, browser or network.
enum LegacyFMTests {
    private final class Fixture: LastFMCredentialStore, @unchecked Sendable {
        var credentials: LastFMCredentials?
        var now = 1_700_000_000
        var submissions = [Int]()

        func load() -> LastFMCredentials? { credentials }
        func save(_ value: LastFMCredentials) { credentials = value }
        func remove() { credentials = nil }

        func reply(_ request: URLRequest) throws -> (Int, Data) {
            guard let body = request.httpBody,
                  let items = URLComponents(string: "?" + String(decoding: body, as: UTF8.self))?.queryItems
            else { throw LastFMError.invalidBatch }
            let fields = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
            let json: String
            switch fields["method"] {
            case "auth.getToken":
                json = #"{"token":"temporaryTicket"}"#
            case "auth.getSession":
                guard fields["token"] == "temporaryTicket" else { throw LastFMError.invalidToken }
                json = #"{"session":{"name":"neverSaved","key":"temporarySession"}}"#
            case "track.scrobble":
                guard fields["sk"] == "temporarySession", fields["timestamp[1]"] == nil,
                      let start = Int(fields["timestamp[0]"] ?? "") else { throw LastFMError.invalidBatch }
                submissions.append(start)
                json = #"{"scrobbles":{"@attr":{"accepted":1,"ignored":0},"scrobble":{"timestamp":\#(start),"ignoredMessage":{"code":0}}}}"#
            default:
                throw LastFMError.rejected
            }
            return (200, Data(json.utf8))
        }
    }

    private static func check(_ condition: @autoclosure () throws -> Bool,
                              _ message: String, line: Int = #line) throws {
        if try !condition() { throw PodError("LegacyFMTests.swift \(line) \(message)") }
    }

    static func run() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = Fixture()
        let api = LastFMAPI(key: "sampleKey", secret: "sampleSecret") { try fixture.reply($0) }
        func makeConnection() -> LegacyScrobbler {
            LegacyScrobbler(directory: directory, store: fixture, clock: { fixture.now })
        }
        let fm = makeConnection()
        try fm.restore()
        try check(!fm.connected && !fm.authorizing, "empty store")
        let page = try fm.begin(api, remember: true)
        try check(page.host == "www.last.fm" && !page.absoluteString.contains(api.appKeys!.secret), "authorization URL")
        try check(fm.authorizing && !fm.connected, "waiting for authorization")
        fm.cancelAuthorization()
        try check(!fm.authorizing && !fm.connected && fixture.credentials == nil, "cancel authorization")
        _ = try fm.begin(api, remember: true)
        try fm.finish()
        try check(fm.connected && fm.remembered && !fm.authorizing, "remembered connection")
        try check(fixture.credentials == LastFMCredentials(api: api, session: "temporarySession"), "session")

        let enabledAt = fixture.now
        func entry(_ id: UInt64, _ start: Int) -> ListeningEntry {
            ListeningEntry(dbid: id, artist: "Synthetic Artist", title: "Test \(id)", album: "Album",
                           duration: 180, count: 1, playedAt: start + 180, pendingCount: 1)
        }
        let manual = entry(1, enabledAt - 900)
        let backlog = entry(2, enabledAt - 400)
        let expired = entry(3, enabledAt - 21 * 86400)
        let original = [manual, backlog, expired]
        try fm.load(ListeningSnapshot(deviceKey: "player-A", entries: original, source: "Play Counts"))
        try check(fm.plan?.events.count == 2 && fm.plan?.expired == 1, "14-day window")
        fm.setAuto(true)
        try check(try fm.sendNew() == nil, "automatic submission must skip backlog")
        guard let id = fm.plan?.events.first?.id else { throw PodError.file }
        try check(try fm.send([id]).accepted == 1, "manual selection")
        try check(fm.plan?.events.map(\.dbid) == [2] && fm.plan?.sent == 1, "manual receipt")

        fixture.now += 600
        let recent = entry(4, enabledAt + 120)
        let entries = original + [recent, recent]
        try fm.load(ListeningSnapshot(deviceKey: "player-B", entries: entries, source: "PlayCounts.plist"))
        try check(try fm.sendNew() == nil, "another player cannot inherit consent")
        try fm.load(ListeningSnapshot(deviceKey: "player-A", entries: entries, source: "iTunesDB"))
        try check(try fm.sendNew() == nil, "database history is manual only")
        let returned = ListeningSnapshot(deviceKey: "player-A", entries: entries, source: "PlayCounts.plist")
        try fm.load(returned)
        try check(try fm.sendNew()?.accepted == 1, "new play on returning device")
        try fm.load(returned)
        try check(try fm.sendNew() == nil, "reload cannot replay receipts")
        try check(fixture.submissions == [enabledAt - 900, enabledAt + 120], "timestamps and no duplicates")
        try check(fm.plan?.events.map(\.dbid) == [2], "unselected backlog retained")

        // The restored client has no mock transport. Only inspect its local state.
        let restored = makeConnection()
        try restored.restore()
        try check(restored.connected && restored.remembered && !restored.authorizing, "restore")
        try restored.load(returned)
        try check(restored.plan?.events.map(\.dbid) == [2], "receipts survive restart")
        try restored.disconnect()
        try check(!restored.connected && !restored.remembered && fixture.credentials == nil, "disconnect")
        let transient = makeConnection()
        try transient.restore()
        try check(!transient.connected, "disconnected session stays removed")
        _ = try transient.begin(api, remember: false)
        try transient.finish()
        try check(transient.connected && !transient.remembered && fixture.credentials == nil, "session only")
        try transient.disconnect()
        let relay = LastFMRelay(endpoint: "https://scrobble.example.org/v1/lastfm")!
        let remote = LastFMAPI(relay: relay) { request in
            precondition(request.url == relay.url)
            let obj = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            switch obj["method"] as? String {
            case "auth.getToken":
                return (200, try JSONSerialization.data(withJSONObject: ["token": "temporaryTicket", "api_key": String(repeating: "a", count: 32)]))
            case "auth.getSession":
                return (200, Data(#"{"session":{"key":"temporarySession"}}"#.utf8))
            default: throw LastFMError.rejected
            }
        }
        let newSession = LegacyScrobbler(directory: directory, store: fixture, relay: relay)
        _ = try newSession.begin(remote, remember: true)
        try newSession.finish()
        try check(fixture.credentials?.appKeys == nil && fixture.credentials?.endpoint == relay.url.absoluteString,
                  "relay session stores no app keys")
        let same = LegacyScrobbler(directory: directory, store: fixture, relay: relay)
        try same.restore()
        try check(same.connected && same.remembered, "same endpoint")
        let changed = LegacyScrobbler(directory: directory, store: fixture,
                                       relay: LastFMRelay(endpoint: "https://other.example.org/v1/lastfm"))
        do {
            try changed.restore()
            throw PodError("Reused session across domains")
        } catch LastFMError.invalidSession {}
        try check(!changed.connected && fixture.credentials == nil, "changed endpoint")
        print("PASS Legacy Last.fm authorization, endpoint isolation, restore, manual and device-specific auto send, receipts and disconnect")
    }
}
#endif
