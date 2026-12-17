import Foundation
import Security

struct LastFMCredentials: Codable, Equatable, Sendable {
    // Older direct sessions have appKeys and no endpoint. A relay session
    // carries just the session and its exact endpoint, never any app keys.
    let appKeys: LastFMAppKeys?
    let endpoint: String?
    let session: String

    init(api: LastFMAPI, session: String) {
        appKeys = api.appKeys
        endpoint = api.relay?.url.absoluteString
        self.session = session
    }

    func restoredAPI(relay: LastFMRelay?) -> LastFMAPI? {
        let api: LastFMAPI
        switch (appKeys, endpoint) {
        case (let keys?, nil):
            api = LastFMAPI(key: keys.key, secret: keys.secret)
        case (nil, let address?):
            guard let relay, relay.url.absoluteString == address else { return nil }
            api = LastFMAPI(relay: relay)
        default:
            return nil
        }
        return api.isValidSessionKey(session) ? api : nil
    }
}

protocol LastFMCredentialStore: Sendable {
    func load() throws -> LastFMCredentials?
    func save(_ value: LastFMCredentials) throws
    func remove() throws
}

struct LastFMKeychain: LastFMCredentialStore {
    private struct Failure: Error {
        let status: OSStatus
    }

    #if PODDROP_LEGACY
    private let service = "local.poddrop.legacy.lastfm"
    private let label = "Poddrop Legacy (Last.fm)"
    #else
    private let service = "local.poddrop.mac.lastfm"
    private let label = "Poddrop (Last.fm)"
    #endif

    // Ad hoc builds use the Mac's file-based keychain with its default app ACL.
    // The account attribute is a fixed identifier, never the Last.fm username.
    private var item: [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "session",
            kSecAttrSynchronizable as String: false
        ]
        if #available(macOS 10.15, *) {
            query[kSecUseDataProtectionKeychain as String] = false
        }
        return query
    }

    func load() throws -> LastFMCredentials? {
        var query = item
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw Failure(status: status) }
        guard let data = result as? Data,
              let value = try? JSONDecoder().decode(LastFMCredentials.self, from: data)
        else { throw Failure(status: errSecDecode) }
        return value
    }

    func save(_ value: LastFMCredentials) throws {
        let data = try JSONEncoder().encode(value)
        var record = item
        record[kSecAttrLabel as String] = label
        record[kSecValueData as String] = data
        var status = SecItemAdd(record as CFDictionary, nil)
        if status == errSecDuplicateItem {
            // Replace the payload atomically. A denied update leaves the old session intact.
            status = SecItemUpdate(item as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        }
        guard status == errSecSuccess else { throw Failure(status: status) }
    }

    func remove() throws {
        let status = SecItemDelete(item as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure(status: status) }
    }
}
