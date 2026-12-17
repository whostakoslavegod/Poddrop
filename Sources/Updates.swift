import SwiftUI

/// Only stable, numeric Poddrop versions are eligible. Compare 2.10 after 2.9 and 2.1 as 2.1.0.
struct PodVersion: Comparable {
    let text: String
    private let parts: [Int]

    init?(_ text: String) {
        let fields = text.split(separator: ".", omittingEmptySubsequences: false)
        guard (2...3).contains(fields.count),
              fields.allSatisfy({ (1...6).contains($0.count) && $0.allSatisfy { $0.isASCII && $0.isNumber } }),
              fields.allSatisfy({ $0.count == 1 || $0.first != "0" }) else { return nil }
        self.text = text
        parts = fields.compactMap { Int($0) } + (fields.count == 2 ? [0] : [])
    }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.parts == rhs.parts }
    static func < (lhs: Self, rhs: Self) -> Bool { lhs.parts.lexicographicallyPrecedes(rhs.parts) }
}

struct PublishedPoddrop: Equatable {
    let version: PodVersion
    let onReleases: Bool

    // Neither links nor display copy come from the network.
    var page: URL {
        onReleases ? URL(string: "https://github.com/whostakoslavegod/Poddrop/releases/latest")!
            : URL(string: "https://github.com/whostakoslavegod/Poddrop#readme")!
    }

    private struct Release: Decodable {
        let tag_name: String
        let draft, prerelease: Bool
    }

    static func release(_ data: Data) -> Self? {
        guard let entry = try? JSONDecoder().decode(Release.self, from: data),
              !entry.draft, !entry.prerelease else { return nil }
        let tag = entry.tag_name
        guard let version = PodVersion(tag.hasPrefix("v") ? String(tag.dropFirst()) : tag) else { return nil }
        return Self(version: version, onReleases: true)
    }

    // Poddrop 2.0 ships directly in main/docs/downloads. Require a matching pair of
    // Mac archives so that a source-only bump or a partial upload never triggers a notice.
    static func downloads(_ data: Data) -> Self? {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        var files: [String: Set<String>] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count == 2, fields[0].count == 64,
                  fields[0].allSatisfy(\.isHexDigit), fields[1].hasPrefix("Poddrop-") else { continue }
            let filename = fields[1].dropFirst("Poddrop-".count)
            for platform in ["Apple-Silicon", "Intel"] {
                let suffix = "-\(platform)-macOS.zip"
                if filename.hasSuffix(suffix) {
                    files[String(filename.dropLast(suffix.count)), default: []].insert(platform)
                }
            }
        }
        guard let version = files.compactMap({ $0.value.count == 2 ? PodVersion($0.key) : nil }).max() else { return nil }
        return Self(version: version, onReleases: false)
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    static func latest() async throws -> Self {
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 6
        config.timeoutIntervalForResource = 10
        config.httpAdditionalHeaders = ["User-Agent": "Poddrop"]
        let session = URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        return try await latest(using: session)
    }

    static func latest(using session: URLSession) async throws -> Self {
        func read(_ url: URL) async throws -> (Int, Data) {
            let (bytes, response) = try await session.bytes(from: url)
            guard let http = response as? HTTPURLResponse, http.url == url else { throw URLError(.badServerResponse) }
            var data = Data()
            for try await byte in bytes {
                guard data.count < 65536 else { throw URLError(.dataLengthExceedsMaximum) }
                data.append(byte)
            }
            return (http.statusCode, data)
        }
        let (status, data) = try await read(URL(string: "https://api.github.com/repos/whostakoslavegod/Poddrop/releases/latest")!)
        if status == 200, let published = release(data) { return published }
        if status == 404 {
            let (status, data) = try await read(URL(string: "https://raw.githubusercontent.com/whostakoslavegod/Poddrop/main/docs/downloads/SHA256SUMS.txt")!)
            if status == 200, let published = downloads(data) { return published }
        }
        throw URLError(.badServerResponse)
    }
}

@MainActor
final class PoddropUpdates: ObservableObject {
    enum Notice: Equatable {
        case upgraded, checking, current, failed
        case available(PublishedPoddrop)
    }

    @Published private(set) var notice: Notice?
    private(set) var request: Task<Void, Never>?
    private let defaults: UserDefaults
    private let load: () async throws -> PublishedPoddrop
    private var started = false
    let installed: PodVersion?

    init(version: String? = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
         defaults: UserDefaults = .standard, load: @escaping () async throws -> PublishedPoddrop = PublishedPoddrop.latest) {
        installed = version.flatMap(PodVersion.init)
        self.defaults = defaults
        self.load = load
    }

    func start(automatic: Bool) {
        guard !started, let installed else { return }
        started = true
        let previous = defaults.string(forKey: "lastPoddropVersion").flatMap(PodVersion.init)
        if previous.map({ $0 < installed }) ?? true {
            if previous != nil { notice = .upgraded }
            defaults.set(installed.text, forKey: "lastPoddropVersion")
        }
        if automatic { check(manual: false) }
    }

    func check(manual: Bool = true) {
        guard let installed else { notice = .failed; return }
        request?.cancel()
        if manual { notice = .checking }
        request = Task {
            let published = try? await load()
            guard !Task.isCancelled else { return }
            if let published, installed < published.version {
                let skipped = defaults.string(forKey: "dismissedPoddropVersion").flatMap(PodVersion.init)
                if manual || skipped != published.version { notice = .available(published) }
            } else if manual {
                notice = published == nil ? .failed : .current
            }
        }
    }

    func dismiss() {
        if case .available(let published) = notice {
            defaults.set(published.version.text, forKey: "dismissedPoddropVersion")
        }
        if notice == .checking { request?.cancel() }
        notice = nil
    }

    func stopAutomaticCheck() {
        if notice != .checking { request?.cancel() }
    }
}

struct UpdateBanner: View {
    let notice: PoddropUpdates.Notice
    let installed: String
    let dismiss: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 12) {
                switch notice {
                case .available(let published):
                    Image(systemName: "arrow.down.circle.fill").foregroundStyle(.tint)
                    Text(tr("Доступна версия Poddrop \(published.version.text)", "Poddrop \(published.version.text) is available")).bold()
                    Spacer()
                    Link(tr("Открыть на GitHub", "View on GitHub"), destination: published.page)
                case .upgraded:
                    Image(systemName: "sparkles").foregroundStyle(.tint)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(tr("Что нового в Poddrop \(installed)", "What’s new in Poddrop \(installed)")).bold()
                        #if PODDROP_SPARKLE
                        Text(tr("Обновления можно устанавливать прямо в Poddrop. В настройках можно включить установку при выходе.",
                                "Updates now install directly in Poddrop. You can turn on installation at quit in Settings."))
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        #else
                        Text(tr("Poddrop проверяет обновления при запуске. Отключите проверку в настройках или проверьте вручную в меню Poddrop.",
                                "Poddrop now checks for updates at launch. Turn this off in Settings or check manually from the Poddrop menu."))
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        #endif
                    }
                    Spacer()
                case .checking:
                    ProgressView().controlSize(.small)
                    Text(tr("Проверяю обновления…", "Checking for updates…"))
                    Spacer()
                case .current:
                    Image(systemName: "checkmark.circle").foregroundStyle(.secondary)
                    Text(tr("Обновлений для Poddrop \(installed) нет.", "No updates are available for Poddrop \(installed)."))
                    Spacer()
                case .failed:
                    Image(systemName: "exclamationmark.circle").foregroundStyle(.secondary)
                    Text(tr("Не удалось проверить обновления. Попробуйте позже.", "Couldn’t check for updates. Please try again later."))
                    Spacer()
                }
                Button(action: dismiss) {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tr("Закрыть", "Dismiss"))
                .help(tr("Закрыть", "Dismiss"))
            }.padding(.horizontal, 18).padding(.vertical, 8)
        }.background(.regularMaterial)
    }
}
