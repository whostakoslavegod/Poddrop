// swiftc -parse-as-library Sources/{Language,Updates}.swift Tests/UpdatesTests.swift -o .build/UpdatesTests
import Foundation

private final class GitHubStub: URLProtocol {
    static var replies: [(Int, String)] = []
    static var hosts: [String] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        precondition(url.scheme == "https" && url.query == nil && request.httpMethod == "GET" && request.httpBody == nil)
        precondition(url.path == "/repos/whostakoslavegod/Poddrop/releases/latest" ||
                     url.path == "/whostakoslavegod/Poddrop/main/docs/downloads/SHA256SUMS.txt")
        Self.hosts.append(url.host!)
        let (status, body) = Self.replies.removeFirst()
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@main
enum UpdatesTests {
    @MainActor static func main() async throws {
        precondition(PodVersion("2.1") == PodVersion("2.1.0"))
        precondition(PodVersion("2.10")! > PodVersion("2.9.9")!)
        precondition(PodVersion("2.1.1")! > PodVersion("2.1")!)
        for invalid in ["", "2", "v2.1", "3.0-beta", ".1", "3.1.", "3.0.0.1", "2.-3", "02.2", "1.999999999", "2.3 "] {
            precondition(PodVersion(invalid) == nil)
        }

        let json = #"{"tag_name":"v2.10","draft":false,"prerelease":false,"html_url":"https://example.invalid"}"#
        let newer = PublishedPoddrop.release(Data(json.utf8))!
        precondition(newer.version.text == "2.10" && newer.page.absoluteString == "https://github.com/whostakoslavegod/Poddrop/releases/latest")
        for invalid in [json.replacingOccurrences(of: "false", with: "true"),
                        json.replacingOccurrences(of: "v2.10", with: "v2.10-beta"), "{}", "[]", "not JSON"] {
            precondition(PublishedPoddrop.release(Data(invalid.utf8)) == nil)
        }
        let digest = String(repeating: "a", count: 64)
        let intel = "\(digest)  Poddrop-2.0-Intel-macOS.zip\n"
        let arm = "\(digest)  Poddrop-2.0-Apple-Silicon-macOS.zip\n"
        let published = PublishedPoddrop.downloads(Data((intel + arm).utf8))!
        precondition(published.version.text == "2.0" && published.page.absoluteString == "https://github.com/whostakoslavegod/Poddrop#readme")
        for invalid in [intel, intel + intel, arm + intel.replacingOccurrences(of: "2.0", with: "2.1"),
                        (arm + intel).replacingOccurrences(of: "2.0", with: "2.2-beta"), arm + String(intel.dropFirst())] {
            precondition(PublishedPoddrop.downloads(Data(invalid.utf8)) == nil)
        }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [GitHubStub.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        GitHubStub.replies = [(404, "{}"), (200, intel + arm), (200, json)]
        let fallback = try await PublishedPoddrop.latest(using: session)
        let release = try await PublishedPoddrop.latest(using: session)
        precondition(fallback == published && release == newer)
        precondition(GitHubStub.hosts == ["api.github.com", "raw.githubusercontent.com", "api.github.com"])
        for invalid in [[(503, "{}")], [(404, "{}"), (404, intel + arm)], [(200, "bad JSON")],
                        [(200, json + String(repeating: " ", count: 65536))]] {
            GitHubStub.replies = invalid
            let result = try? await PublishedPoddrop.latest(using: session)
            precondition(result == nil)
        }

        let suite = "PoddropTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = PoddropUpdates(version: "2.0", defaults: defaults) { published }
        first.start(automatic: false)
        first.start(automatic: true)
        precondition(first.notice == nil && first.request == nil)
        first.check()
        await first.request?.value
        precondition(first.notice == .current)
        let upgrade = PoddropUpdates(version: "2.1", defaults: defaults) { throw URLError(.notConnectedToInternet) }
        upgrade.start(automatic: true)
        await upgrade.request?.value
        precondition(upgrade.notice == .upgraded)
        upgrade.dismiss()
        upgrade.check()
        await upgrade.request?.value
        precondition(upgrade.notice == .failed)
        let offline = PoddropUpdates(version: "2.1", defaults: defaults) { throw URLError(.notConnectedToInternet) }
        offline.start(automatic: true)
        await offline.request?.value
        precondition(offline.notice == nil)
        let online = PoddropUpdates(version: "2.1", defaults: defaults) { newer }
        online.start(automatic: true)
        await online.request?.value
        precondition(online.notice == .available(newer))
        online.dismiss()
        let restarted = PoddropUpdates(version: "2.1", defaults: defaults) { newer }
        restarted.start(automatic: true)
        await restarted.request?.value
        precondition(restarted.notice == nil)
        restarted.check()
        await restarted.request?.value
        precondition(restarted.notice == .available(newer))
        let next = PublishedPoddrop(version: PodVersion("2.11")!, onReleases: true)
        let subsequent = PoddropUpdates(version: "2.1", defaults: defaults) { next }
        subsequent.start(automatic: true)
        await subsequent.request?.value
        precondition(subsequent.notice == .available(next))
        subsequent.check()
        subsequent.dismiss()
        await subsequent.request?.value
        precondition(subsequent.notice == nil)
        print("PASS Poddrop update sources, version comparison, offline mode, upgrades, opt-out, manual checks and dismissal")
        if CommandLine.arguments.contains("--live") {
            let live = try await PublishedPoddrop.latest()
            print("GitHub reports \(live.version.text) at \(live.page.absoluteString)")
        }
    }
}
