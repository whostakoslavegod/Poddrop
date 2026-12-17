import Foundation
#if PODDROP_LEGACY
import CommonCrypto
#else
import CryptoKit
#endif

struct ScrobbleTrack: Sendable, Equatable {
    let artist: String
    let title: String
    let album: String
    let duration: Int
    let timestamp: Int
}

enum LastFMError: LocalizedError, Equatable, Sendable {
    case invalidSession, invalidCredentials, authorizationPending, invalidToken
    case invalidBatch, offline, tryLater, unavailable, rateLimited, rejected, invalidResponse

    var errorDescription: String? {
        switch self {
        case .invalidSession:
            tr("Сеанс завершён. Подключите Last.fm заново.", "Your session ended. Reconnect Last.fm.")
        case .invalidCredentials:
            tr("Last.fm отклонил ключи приложения. Обновите Poddrop или укажите свои ключи.",
               "Last.fm rejected the app keys. Update Poddrop or use your own keys.")
        case .authorizationPending:
            tr("Разрешите доступ в браузере и повторите попытку.", "Grant access in your browser and try again.")
        case .invalidToken:
            tr("Ссылка устарела. Подключите Last.fm заново.", "The link expired. Reconnect Last.fm.")
        case .invalidBatch:
            tr("Проверьте названия треков, исполнителей и время прослушивания.", "Check the track names, artists and play times.")
        case .offline:
            tr("Нет связи с Last.fm. Проверьте подключение к интернету.", "Can’t reach Last.fm. Check your internet connection.")
        case .tryLater:
            tr("Last.fm временно недоступен. Попробуйте позже.", "Last.fm is temporarily unavailable. Try again later.")
        case .unavailable:
            tr("Не удалось связаться с Last.fm. Попробуйте позже.", "Couldn’t reach Last.fm. Try again later.")
        case .rateLimited:
            tr("Слишком много запросов к Last.fm. Попробуйте позже.", "Too many requests to Last.fm. Try again later.")
        case .rejected:
            tr("Last.fm отклонил запрос.", "Last.fm rejected the request.")
        case .invalidResponse:
            tr("Не удалось проверить ответ Last.fm.", "Couldn’t verify the response from Last.fm.")
        }
    }
}

struct LastFMAppKeys: Codable, Equatable, Sendable {
    let key: String
    let secret: String

    // Only new connections use the build configuration. A restored session
    // always uses its original application registration from Keychain.
    static func configured(in bundle: Bundle = .main,
                           environment: [String: String] = ProcessInfo.processInfo.environment) -> Self? {
        if let key = environment["PODDROP_LASTFM_KEY"], let secret = environment["PODDROP_LASTFM_SECRET"],
           !key.isEmpty, !secret.isEmpty {
            return Self(key: key, secret: secret)
        }
        guard let url = bundle.url(forResource: "LastFM", withExtension: "plist"),
              let data = try? Data(contentsOf: url),
              let pair = try? PropertyListDecoder().decode(Self.self, from: data),
              [pair.key, pair.secret].allSatisfy({ value in
                  value.utf8.count == 32 && value.utf8.allSatisfy {
                      (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
                  }
              }) else {
            return nil
        }
        return pair
    }
}

struct LastFMAPI: Sendable {
    typealias Transport = @Sendable (URLRequest) async throws -> (Int, Data)
    private let key: String
    private let secret: String
    private let transport: Transport

    var appKeys: LastFMAppKeys { LastFMAppKeys(key: key, secret: secret) }

    init(key: String, secret: String) {
        self.init(key: key, secret: secret) { try await Self.send($0) }
    }

    init(key: String, secret: String, transport: @escaping Transport) {
        self.key = key
        self.secret = secret
        self.transport = transport
    }

    func isValidSessionKey(_ value: String) -> Bool {
        valid(key) && valid(secret) && valid(value)
    }

    private func valid(_ value: String) -> Bool {
        (1...256).contains(value.utf8.count) && value.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }

    func token() async throws -> String {
        struct Reply: Decodable { let token: String }
        let reply: Reply = try await call("auth.getToken", [:])
        guard valid(reply.token) else { throw LastFMError.invalidResponse }
        return reply.token
    }

    func authorizationURL(token: String) throws -> URL {
        guard valid(key), valid(secret) else { throw LastFMError.invalidCredentials }
        guard valid(token) else { throw LastFMError.invalidToken }
        var page = URLComponents()
        page.scheme = "https"
        page.host = "www.last.fm"
        page.path = "/api/auth/"
        page.queryItems = [URLQueryItem(name: "api_key", value: key), URLQueryItem(name: "token", value: token)]
        guard let url = page.url else { throw LastFMError.invalidToken }
        return url
    }

    func session(token: String) async throws -> String {
        struct Reply: Decodable {
            struct Session: Decodable { let key: String }
            let session: Session
        }
        guard valid(token) else { throw LastFMError.invalidToken }
        let reply: Reply = try await call("auth.getSession", ["token": token])
        guard valid(reply.session.key) else { throw LastFMError.invalidResponse }
        return reply.session.key
    }

    /// Send oldest first, but return the individual codes in the caller's original order.
    func submit(_ tracks: [ScrobbleTrack], session: String) async throws -> [Int] {
        guard valid(session) else { throw LastFMError.invalidSession }
        guard (1...50).contains(tracks.count) else { throw LastFMError.invalidBatch }
        let order = tracks.indices.sorted { tracks[$0].timestamp < tracks[$1].timestamp }
        var fields = ["sk": session]
        for (i, index) in order.enumerated() {
            let track = tracks[index]
            guard track.timestamp > 0, !track.artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !track.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw LastFMError.invalidBatch }
            fields["artist[\(i)]"] = track.artist
            fields["track[\(i)]"] = track.title
            fields["timestamp[\(i)]"] = String(track.timestamp)
            if !track.album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { fields["album[\(i)]"] = track.album }
            if track.duration > 0 { fields["duration[\(i)]"] = String(track.duration) }
        }
        let reply: ScrobbleReply = try await call("track.scrobble", fields)
        let result = reply.scrobbles
        guard result.rows.count == tracks.count else { throw LastFMError.invalidResponse }
        var codes = [Int](repeating: 0, count: tracks.count)
        for (row, index) in zip(result.rows, order) {
            let code = row.ignoredMessage.code
            guard (0...5).contains(code), row.timestamp == tracks[index].timestamp else { throw LastFMError.invalidResponse }
            codes[index] = code
        }
        let accepted = codes.filter { $0 == 0 }.count
        guard result.totals.accepted == accepted,
              result.totals.ignored == tracks.count - accepted else { throw LastFMError.invalidResponse }
        return codes
    }

    private func call<Reply: Decodable>(_ method: String, _ parameters: [String: String]) async throws -> Reply {
        guard valid(key), valid(secret) else { throw LastFMError.invalidCredentials }
        var fields = parameters
        fields["api_key"] = key
        fields["method"] = method
        // Last.fm signs raw UTF-8 before form encoding. Sort ASCII field names lexically
        // (artist[10] before artist[1]) and omit format and api_sig from the signed bytes.
        let raw = fields.keys.sorted().map { $0 + fields[$0]! }.joined() + secret
        #if PODDROP_LEGACY
        let bytes = Data(raw.utf8)
        guard let size = CC_LONG(exactly: bytes.count) else { throw LastFMError.invalidBatch }
        var digest = [UInt8](repeating: 0, count: Int(CC_MD5_DIGEST_LENGTH))
        _ = bytes.withUnsafeBytes { CC_MD5($0.baseAddress, size, &digest) }
        #else
        let digest = Insecure.MD5.hash(data: Data(raw.utf8))
        #endif
        fields["api_sig"] = digest.map { String(format: "%02x", $0) }.joined()
        fields["format"] = "json"
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        let form = try fields.keys.sorted().map { name -> String in
            guard let field = name.addingPercentEncoding(withAllowedCharacters: allowed),
                  let value = fields[name]?.addingPercentEncoding(withAllowedCharacters: allowed) else { throw LastFMError.invalidBatch }
            return field + "=" + value
        }.joined(separator: "&")
        var request = URLRequest(url: URL(string: "https://ws.audioscrobbler.com/2.0/")!, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData)
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        request.setValue("Poddrop", forHTTPHeaderField: "User-Agent")
        request.httpBody = Data(form.utf8)

        do {
            try Task.checkCancellation()
            let (status, data) = try await transport(request)
            try Task.checkCancellation()
            if status == 429 { throw LastFMError.rateLimited }
            let response = try? JSONDecoder().decode(Response<Reply>.self, from: data)
            if status >= 500 {
                if status != 500, case .failure(11) = response { throw LastFMError.tryLater }
                if status != 500, case .failure(16) = response { throw LastFMError.tryLater }
                throw LastFMError.unavailable
            }
            guard status == 200 || (400...499).contains(status), let response else { throw LastFMError.invalidResponse }
            switch response {
            case .success(let value):
                guard status == 200 else { throw LastFMError.invalidResponse }
                return value
            case .failure(let code):
                switch code {
                case 9: throw LastFMError.invalidSession
                case 10, 13, 26: throw LastFMError.invalidCredentials
                case 14: throw LastFMError.authorizationPending
                case 4 where method == "auth.getSession", 15: throw LastFMError.invalidToken
                case 11, 16: throw LastFMError.tryLater
                case 8: throw LastFMError.unavailable
                case 29: throw LastFMError.rateLimited
                default: throw LastFMError.rejected
                }
            }
        } catch let error as LastFMError {
            throw error
        } catch {
            #if PODDROP_LEGACY
            if error is LegacyCancelled { throw error }
            try LegacyCancellation.check()
            #else
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            #endif
            if let urlError = error as? URLError {
                switch urlError.code {
                case .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed: throw LastFMError.offline
                default: break
                }
            }
            throw LastFMError.unavailable
        }
    }

    private final class ResponseDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }

        #if PODDROP_LEGACY
        // URLSession delivers callbacks on its serial delegate queue. Only the
        // worker reads the final result, after the completion signal.
        private let finished = DispatchSemaphore(value: 0)
        private var body = Data()
        private var oversized = false
        private var result: Result<(Int, Data), Error>?

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            guard !oversized, data.count <= 1_048_576 - body.count else {
                oversized = true
                dataTask.cancel()
                return
            }
            body.append(data)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            result = Result {
                guard !oversized else { throw LastFMError.invalidResponse }
                if let error { throw error }
                guard let http = task.response as? HTTPURLResponse,
                      http.url == task.originalRequest?.url else { throw LastFMError.invalidResponse }
                return (http.statusCode, body)
            }
            finished.signal()
        }

        func waitForReply() throws -> (Int, Data) {
            let deadline = DispatchTime.now() + .seconds(32)
            while finished.wait(timeout: .now() + .milliseconds(50)) == .timedOut {
                try LegacyCancellation.check()
                if DispatchTime.now() >= deadline { throw LastFMError.unavailable }
            }
            guard let result else { throw LastFMError.invalidResponse }
            return try result.get()
        }
        #endif
    }

    private static func send(_ request: URLRequest) async throws -> (Int, Data) {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        let delegate = ResponseDelegate()
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        #if PODDROP_LEGACY
        guard !Thread.isMainThread else { throw LastFMError.unavailable }
        session.dataTask(with: request).resume()
        return try delegate.waitForReply()
        #else
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.url == request.url else { throw LastFMError.invalidResponse }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 1_048_576 else { throw LastFMError.invalidResponse }
            data.append(byte)
        }
        return (http.statusCode, data)
        #endif
    }

    // Last.fm sends integer fields both as JSON numbers and as decimal strings.
    @propertyWrapper private struct Number: Decodable {
        let wrappedValue: Int
        init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer()
            if let number = try? value.decode(Int.self), number >= 0 {
                wrappedValue = number
            } else {
                let string = try value.decode(String.self)
                guard let number = Int(string), number >= 0, String(number) == string else { throw LastFMError.invalidResponse }
                wrappedValue = number
            }
        }
    }

    private enum Response<Value: Decodable>: Decodable {
        case success(Value), failure(Int)
        private enum Keys: CodingKey { case error }
        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: Keys.self)
            if fields.contains(.error) {
                self = .failure(try fields.decode(Number.self, forKey: .error).wrappedValue)
            } else {
                self = .success(try Value(from: decoder))
            }
        }
    }

    private struct ScrobbleReply: Decodable {
        let scrobbles: Batch
        struct Batch: Decodable {
            struct Totals: Decodable { @Number var accepted: Int; @Number var ignored: Int }
            struct Row: Decodable {
                struct Message: Decodable { @Number var code: Int }
                @Number var timestamp: Int
                let ignoredMessage: Message
            }
            let totals: Totals
            let rows: [Row]
            private enum Keys: String, CodingKey { case totals = "@attr", scrobble }
            init(from decoder: Decoder) throws {
                let fields = try decoder.container(keyedBy: Keys.self)
                totals = try fields.decode(Totals.self, forKey: .totals)
                if let single = try? fields.decode(Row.self, forKey: .scrobble) {
                    rows = [single]
                } else {
                    rows = try fields.decode([Row].self, forKey: .scrobble)
                }
            }
        }
    }
}
