// swiftc -parse-as-library Sources/{Language,LastFMAPI}.swift Tests/LastFMAPITests.swift -o .build/LastFMAPITests
import Foundation

@main
enum LastFMAPITests {
    // Synthetic values only. Every API instance in this suite uses an in-memory transport.
    static let key = String(repeating: "a", count: 32)
    static let secret = String(repeating: "b", count: 32)
    static let ticket = String(repeating: "c", count: 32)
    static let sessionKey = String(repeating: "d", count: 32)
    static let first = ScrobbleTrack(artist: "Björk & 友", title: "Солнце + 50% = #?", album: "N°1/🧡", duration: 242, timestamp: 1700000000)
    static let second = ScrobbleTrack(artist: "B", title: "After", album: "", duration: 0, timestamp: 1700000032)
    static let accepted = #"{"scrobbles":{"@attr":{"accepted":1,"ignored":"0"},"scrobble":{"timestamp":"1700000000","ignoredMessage":{"code":"0"}}}}"#

    static func checkPrivacy(_ request: URLRequest) {
        precondition(!request.httpShouldHandleCookies && request.cachePolicy == .reloadIgnoringLocalAndRemoteCacheData)
        precondition(request.value(forHTTPHeaderField: "Cache-Control") == "no-store")
        precondition(request.value(forHTTPHeaderField: "Cookie") == nil && request.value(forHTTPHeaderField: "Authorization") == nil)
    }

    static func form(_ request: URLRequest) -> [String: String] {
        checkPrivacy(request)
        precondition(request.url?.absoluteString == "https://ws.audioscrobbler.com/2.0/")
        precondition(request.httpMethod == "POST")
        precondition(request.value(forHTTPHeaderField: "Content-Type") == "application/x-www-form-urlencoded; charset=utf-8")
        let body = String(decoding: request.httpBody!, as: UTF8.self)
        precondition(!body.contains(secret) && !body.contains("+") && !body.contains(" "))
        let pairs = body.split(separator: "&").map { argument -> (String, String) in
            let pair = argument.split(separator: "=", omittingEmptySubsequences: false)
            precondition(pair.count == 2)
            return (String(pair[0]).removingPercentEncoding!, String(pair[1]).removingPercentEncoding!)
        }
        let fields = Dictionary(uniqueKeysWithValues: pairs)
        precondition(fields["format"] == "json" && fields["api_key"] == key)
        return fields
    }

    static func mock(_ reply: String, status: Int = 200, inspect: @escaping @Sendable ([String: String]) -> Void = { _ in }) -> LastFMAPI {
        LastFMAPI(key: key, secret: secret) { request in
            inspect(form(request))
            return (status, Data(reply.utf8))
        }
    }

    static func expect<T>(_ expected: LastFMError, _ operation: () async throws -> T) async {
        do {
            _ = try await operation()
            preconditionFailure("Last.fm error expected")
        } catch {
            precondition(error as? LastFMError == expected)
            precondition(!error.localizedDescription.contains("private-marker"))
        }
    }

    static func auth() async throws {
        // Expected signatures were independently calculated from raw, sorted fields with hashlib.md5.
        let client = mock(#"{"token":"\#(ticket)"}"#) { fields in
            precondition(fields.count == 4 && fields["method"] == "auth.getToken")
            precondition(fields["api_sig"] == "516d3f44dbfc22e69ab4d473a32e56ea")
        }
        let (token, page) = try await client.authorization()
        precondition(token == ticket)
        precondition(page.absoluteString == "https://www.last.fm/api/auth/?api_key=\(key)&token=\(ticket)")
        let exchange = mock(#"{"session":{"name":{"ignored":true},"key":"\#(sessionKey)"}}"#) { fields in
            precondition(fields.count == 5 && fields["method"] == "auth.getSession" && fields["token"] == ticket)
            precondition(fields["api_sig"] == "b33bd3b34c3425aa73ac992c9ac15ea7")
        }
        let session = try await exchange.session(token: token)
        precondition(session == sessionKey)
        await expect(.invalidResponse) { try await mock(#"{"token":"a&sk=other"}"#).authorization() }
        await expect(.invalidToken) { try await client.session(token: " ") }
        await expect(.invalidResponse) { try await mock(#"{"token":""}"#).authorization() }
        await expect(.invalidResponse) { try await mock(#"{"session":{"key":false}}"#).session(token: token) }
        for (code, error) in [(4, LastFMError.invalidToken), (9, .invalidSession), (10, .invalidCredentials), (13, .invalidCredentials),
                              (14, .authorizationPending), (15, .invalidToken), (16, .tryLater), (29, .rateLimited), (6, .rejected)] {
            let api = mock(#"{"error":\#(code),"message":"private-marker"}"#, status: 403)
            await expect(error) { try await api.session(token: token) }
        }
        let missing = LastFMAPI(key: "", secret: "") { _ in preconditionFailure("Unexpected request") }
        await expect(.invalidCredentials) { try await missing.authorization() }
    }

    static let endpoint = "https://scrobble.example.org/v1/lastfm"

    static func relayed() async throws {
        let relay = LastFMRelay(endpoint: endpoint)!
        let client = LastFMAPI(relay: relay) { request in
            checkPrivacy(request)
            precondition(request.httpMethod == "POST" && request.url?.absoluteString == endpoint)
            precondition(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
            let obj = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            precondition(Set(obj.keys) == ["method", "params"])
            let params = obj["params"] as! [String: String]
            let response: String
            switch obj["method"] as? String {
            case "auth.getToken":
                precondition(params.isEmpty)
                response = #"{"token":"\#(ticket)","api_key":"\#(key)","url":"https://other.invalid"}"#
            case "auth.getSession":
                precondition(params == ["token": ticket])
                response = #"{"session":{"key":"\#(sessionKey)","name":"private-marker"}}"#
            case "track.scrobble":
                precondition(params == ["sk": sessionKey, "track[0]": first.title, "artist[0]": first.artist,
                                        "album[0]": first.album, "duration[0]": "242", "timestamp[0]": "1700000000"])
                response = accepted
            default: preconditionFailure("Unexpected relay method")
            }
            return (200, Data(response.utf8))
        }
        precondition(client.appKeys == nil && relay.notice.contains("scrobble.example.org"))
        let (token, url) = try await client.authorization()
        precondition(url.absoluteString == "https://www.last.fm/api/auth/?api_key=\(key)&token=\(ticket)")
        let session = try await client.session(token: token)
        precondition(session == sessionKey && client.isValidSessionKey(session))
        let codes = try await client.submit([first], session: session)
        precondition(codes == [0])
        let injected = key + "&token=other"
        let badIdentifier = try JSONSerialization.data(withJSONObject: ["token": "ticket", "api_key": injected])
        for reply in [#"{"token":"ticket"}"#, #"{"token":"ticket","api_key":"bad-key"}"#,
                      String(decoding: badIdentifier, as: UTF8.self)] {
            let malformed = LastFMAPI(relay: relay) { _ in (200, Data(reply.utf8)) }
            await expect(.invalidResponse) { try await malformed.authorization() }
        }
        for (status, reply, error) in [(302, accepted, LastFMError.invalidResponse),
                                       (403, #"{"error":9}"#, .invalidSession),
                                       (429, "", .rateLimited), (502, #"{"error":8}"#, .unavailable),
                                       (503, #"{"error":11}"#, .tryLater)] {
            let broken = LastFMAPI(relay: relay) { request in
                precondition(request.url == relay.url, "No fallback to direct mode")
                return (status, Data(reply.utf8))
            }
            await expect(error) { try await broken.submit([first], session: session) }
        }
        let large = ScrobbleTrack(artist: "A", title: String(repeating: "x", count: 192 * 1024),
                                  album: "", duration: 180, timestamp: first.timestamp)
        await expect(.invalidBatch) { try await client.submit([large], session: session) }
    }

    static func restoredCredentials() throws {
        let api = mock("{}")
        let data = try JSONEncoder().encode(api.appKeys)
        let keys = try JSONDecoder().decode(LastFMAppKeys.self, from: data)
        precondition(keys == LastFMAppKeys(key: key, secret: secret))
        precondition(api.isValidSessionKey(sessionKey))
        let never: LastFMAPI.Transport = { _ in preconditionFailure("Validation should be offline") }
        for invalid in ["", " ", "bad&key", "header\n", String(repeating: "a", count: 257)] {
            precondition(!api.isValidSessionKey(invalid))
            precondition(!LastFMAPI(key: invalid, secret: secret, transport: never).isValidSessionKey(sessionKey))
            precondition(!LastFMAPI(key: key, secret: invalid, transport: never).isValidSessionKey(sessionKey))
        }
    }

    static func scrobbles() async throws {
        let reply = """
        {"scrobbles":{"@attr":{"accepted":"1","ignored":1},"scrobble":[
          {"timestamp":1700000000,"ignoredMessage":{"code":"0","#text":""},"artist":{"corrected":"1","#text":"Artist"}},
          {"timestamp":"1700000032","ignoredMessage":{"code":3}}]}}
        """
        let client = mock(reply) { fields in
            precondition(fields.count == 13 && fields["method"] == "track.scrobble" && fields["sk"] == sessionKey)
            precondition(fields["artist[0]"] == first.artist && fields["album[0]"] == first.album && fields["track[0]"] == first.title)
            precondition(fields["timestamp[0]"] == "1700000000" && fields["duration[0]"] == "242")
            precondition(fields["artist[1]"] == second.artist && fields["duration[1]"] == nil && fields["album[1]"] == nil)
            precondition(fields["api_sig"] == "2078478cdb4a3e1b2cbc91048e6dc426")
        }
        let codes = try await client.submit([second, first], session: sessionKey)
        precondition(codes == [3, 0])
        let single = try await mock(accepted).submit([first], session: sessionKey)
        precondition(single == [0])

        let batch = (0..<50).map { ScrobbleTrack(artist: "A", title: String($0), album: "", duration: 0, timestamp: 1700000000 + $0) }
        let rows = batch.enumerated().map { index, item in
            #"{"timestamp":\#(item.timestamp),"ignoredMessage":{"code":\#(index % 6)}}"#
        }.joined(separator: ",")
        let many = mock(#"{"scrobbles":{"@attr":{"accepted":9,"ignored":41},"scrobble":[\#(rows)]}}"#) { fields in
            precondition(fields["api_sig"] == "6f56192c6c876e0855d1777ac159a299")
        }
        let results = try await many.submit(batch, session: sessionKey)
        precondition(results == (0..<50).map { $0 % 6 })
        let invalid = LastFMAPI(key: key, secret: secret) { _ in preconditionFailure("Unexpected request") }
        await expect(.invalidBatch) { try await invalid.submit([], session: sessionKey) }
        await expect(.invalidBatch) { try await invalid.submit(batch + [first], session: sessionKey) }
        await expect(.invalidSession) { try await invalid.submit([first], session: "") }
        await expect(.invalidBatch) {
            try await invalid.submit([ScrobbleTrack(artist: " ", title: "T", album: "", duration: 30, timestamp: 1)], session: sessionKey)
        }
    }

    static func failures() async {
        for bad in ["", "{}", "[]", "<html>", #"{"error":null,"token":"bad"}"#,
                    accepted.replacingOccurrences(of: "1700000000", with: "1700000001"),
                    accepted.replacingOccurrences(of: #""accepted":1"#, with: #""accepted":0"#),
                    accepted.replacingOccurrences(of: #""ignored":"0""#, with: #""ignored":"1""#),
                    accepted.replacingOccurrences(of: "ignoredMessage", with: "other"),
                    accepted.replacingOccurrences(of: #""code":"0""#, with: #""code":false"#),
                    accepted.replacingOccurrences(of: #""code":"0""#, with: #""code":0.5"#),
                    #"{"scrobbles":{"@attr":{"accepted":0,"ignored":1},"scrobble":{"timestamp":1700000000,"ignoredMessage":{"code":6}}}}"#] {
            await expect(.invalidResponse) { try await mock(bad).submit([first], session: sessionKey) }
        }
        await expect(.invalidResponse) { try await mock(accepted).submit([first, second], session: sessionKey) }
        await expect(.invalidSession) { try await mock(#"{"error":"9","message":"private-marker"}"#).submit([first], session: sessionKey) }
        for (status, error) in [(302, LastFMError.invalidResponse), (400, .invalidResponse), (429, .rateLimited), (503, .unavailable)] {
            await expect(error) { try await mock(accepted, status: status).submit([first], session: sessionKey) }
        }
        let offline = LastFMAPI(key: key, secret: secret) { _ in
            throw NSError(domain: "private-marker", code: -1, userInfo: [NSLocalizedDescriptionKey: "private-marker"])
        }
        await expect(.unavailable) { try await offline.authorization() }
        for code in [URLError.Code.notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed] {
            let client = LastFMAPI(key: key, secret: secret) { _ in throw URLError(code) }
            await expect(.offline) { try await client.submit([first], session: sessionKey) }
        }
        for code in [URLError.Code.timedOut, .networkConnectionLost] {
            let client = LastFMAPI(key: key, secret: secret) { _ in throw URLError(code) }
            await expect(.unavailable) { try await client.submit([first], session: sessionKey) }
        }
        for body in [#"{"error":11}"#, #"{"error":"16"}"#] {
            for status in [200, 400, 503] {
                await expect(.tryLater) { try await mock(body, status: status).submit([first], session: sessionKey) }
            }
            await expect(.unavailable) { try await mock(body, status: 500).submit([first], session: sessionKey) }
        }
    }

    static func bundledCredentials() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".bundle")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("LastFM.plist")
        let pair = LastFMAppKeys(key: key, secret: secret)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try encoder.encode(pair).write(to: url)
        let resource = root.appendingPathComponent("PoddropScrobbling.plist")
        try encoder.encode(["endpoint": endpoint]).write(to: resource)
        guard let bundle = Bundle(url: root) else { preconditionFailure("Missing test bundle") }
        precondition(LastFMRelay.configured(in: bundle)?.url.absoluteString == endpoint)
        for invalid in ["http://example.org/v1/lastfm", "https://user@host.test/v1/lastfm",
                        "https://user:pass@host.test/v1/lastfm", endpoint + "#fragment", endpoint + "?extra",
                        endpoint + "/..", "https://host.test/wrong", "https://host.test/%761/lastfm",
                        "https://bad host.test/v1/lastfm", "https://host.test:99999/v1/lastfm"] {
            try encoder.encode(["endpoint": invalid]).write(to: resource)
            precondition(LastFMRelay.configured(in: bundle) == nil)
        }
        try encoder.encode(["endpoint": endpoint, "secret": secret]).write(to: resource)
        precondition(LastFMRelay.configured(in: bundle) == nil)
        try FileManager.default.removeItem(at: resource)
        precondition(LastFMRelay.configured(in: bundle) == nil)
        precondition(LastFMAppKeys.configured(in: bundle, environment: [:]) == pair)
        let overrides = ["PODDROP_LASTFM_KEY": ticket, "PODDROP_LASTFM_SECRET": sessionKey]
        precondition(LastFMAppKeys.configured(in: bundle, environment: overrides)
                     == LastFMAppKeys(key: ticket, secret: sessionKey))
        precondition(LastFMAppKeys.configured(in: bundle, environment: ["PODDROP_LASTFM_KEY": ticket]) == pair)
        try encoder.encode(LastFMAppKeys(key: key, secret: "")).write(to: url)
        precondition(LastFMAppKeys.configured(in: bundle, environment: [:]) == nil)
        try Data("invalid".utf8).write(to: url)
        precondition(LastFMAppKeys.configured(in: bundle, environment: [:]) == nil)
        try FileManager.default.removeItem(at: url)
        precondition(LastFMAppKeys.configured(in: bundle, environment: [:]) == nil)
    }

    static func main() async throws {
        try bundledCredentials()
        try await auth()
        try await relayed()
        try restoredCredentials()
        try await scrobbles()
        await failures()
        print("PASS Last.fm direct and relayed authorization, credential validation, Unicode, 1–50 scrobbles and safe errors")
    }
}
