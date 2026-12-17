import Foundation

/// Offline integration tests. No USB discovery, account, Keychain or URLSession.
/// The real journal runs with synthetic observations, a fixed clock and a mock Last.fm.
@main
enum Run {
    private static let now = 1_800_000_000
    private static let oldest = now - 1_209_600
    private static let fm = FileManager.default

    private struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    private static func check(_ pass: Bool, _ why: String, line: Int = #line) throws {
        if !pass { throw Failure(description: "ScrobblingTests.swift \(line) · \(why)") }
    }

    private static func entry(_ id: UInt64, end: Int = now - 100, seconds: Int = 180,
                              count: UInt64 = 1, pending: UInt64? = 1,
                              artist: String = "  Artist  ", title: String = " Title\n") -> ListeningEntry {
        ListeningEntry(dbid: id, artist: artist, title: title, album: "Album\tSide\nB",
                       duration: seconds, count: count, playedAt: end, pendingCount: pending)
    }

    private static func snapshot(_ entries: [ListeningEntry], source: String = "Play Counts",
                                 device: String = "/Volumes/Synthetic iPod") -> ListeningSnapshot {
        ListeningSnapshot(deviceKey: device, entries: entries, source: source)
    }

    private static func plays(_ count: Int) -> ListeningSnapshot {
        snapshot((1...count).map { entry(UInt64($0), end: now - 200 * $0) })
    }

    private static func ids(_ events: [ScrobbleEvent]) -> Set<String> { Set(events.map(\.id)) }

    private actor Mock {
        enum Reply: Sendable {
            case accept, codes([Int]), failure(LastFMError), transport(URLError.Code)
        }
        private let replies: [Reply]
        private var batches = [[ScrobbleTrack]]()

        init(_ replies: Reply...) { self.replies = replies }

        func requests() -> [[ScrobbleTrack]] { batches }

        func post(_ tracks: [ScrobbleTrack]) throws -> [Int] {
            let index = batches.count
            batches.append(tracks)
            switch index < replies.count ? replies[index] : .accept {
            case .accept: return Array(repeating: 0, count: tracks.count)
            case .codes(let values): return values
            case .failure(let error): throw error
            case .transport(let code): throw URLError(code)
            }
        }
    }

    private static func send(_ snapshot: ListeningSnapshot, to journal: ScrobbleJournal,
                             via mock: Mock, selecting selection: Set<String>,
                             retry: Bool = false) async throws -> ScrobbleResult {
        try await journal.send(snapshot, selection: selection, retryUncertain: retry, clock: { now }) {
            try await mock.post($0)
        }
    }

    private static func planning() throws {
        let items = [
            entry(1, end: now, seconds: 31),
            entry(2, end: oldest + 180), entry(3, end: oldest + 179),
            entry(4, end: now + 1), entry(5, seconds: 30), entry(6, seconds: 0),
            entry(7, artist: " \t"), entry(8, title: "\n"), entry(0), entry(9, end: 0),
            entry(10, count: 0), entry(1, end: now, seconds: 31, title: "Retagged"),
            entry(11, end: now - 80, seconds: 60), entry(12, end: now - 40, seconds: 600)
        ]
        let plan = ScrobblePlan(snapshot(items), history: .init(), now: now)
        try check(plan.events.map(\.track.timestamp) == [oldest, now - 640, now - 140, now - 31],
                  "14-day window and ordering use the start, not the completion")
        try check(plan.expired == 1 && plan.future == 1 && plan.skipped == 6 && plan.sent == 1,
                  "future clock, missing tags, duration, zero count and duplicates")
        try check(plan.canSendAutomatically && !plan.summary.isEmpty, "sidecar eligibility and summary")
        let rows = ScrobblePlan.log(plan.events).split(separator: "\n").map(String.init)
        try check(rows.prefix(3) == ["#AUDIOSCROBBLER/1.1", "#TZ/UTC", "#CLIENT/Poddrop"], "UTC log header")
        try check(rows.count == 7 && rows[3] == "Artist\tAlbum Side B\tTitle\t\t180\tL\t\(oldest)\t",
                  "clean metadata and stable log columns")
        var state = ScrobbleHistory()
        state.accepted = ["old": oldest - 1, "edge": oldest]
        state.sending = state.accepted
        state.observations = state.accepted.mapValues { .init(count: 2, date: $0) }
        state.prune(now: now)
        try check(state.accepted == ["edge": oldest] && state.sending == state.accepted &&
                  Set(state.observations.keys) == ["edge"], "same boundary for all receipts")
    }

    private static func persistence(_ dir: URL) async throws {
        let journal = ScrobbleJournal(directory: dir)
        let secretMarker = "fixture-only-session-key"
        let original = snapshot([entry(42, count: 20, pending: 3, title: secretMarker)])
        let first = try journal.preview(original, now: now)
        try check(first.events.count == 1 && first.missingTimes == 2, "one timestamp for three plays")
        let selection = ids(first.events)
        // A receipt written with CommonCrypto must suppress the same play with CryptoKit.
        try check(selection == ["75c16aab91e8d786553405f279e421a641201e7f068e8e3f5863835ee527f38a"],
                  "stable event ID across legacy and modern builds")
        let mock = Mock()
        let sent = try await send(original, to: journal, via: mock, selecting: selection)
        try check(sent.accepted == 1 && sent.ignored.isEmpty, "submit the single evidenced play")
        let reopened = ScrobbleJournal(directory: dir)
        let replay = try await send(original, to: reopened, via: mock, selecting: selection)
        try check(await mock.requests().count == 1 && replay.accepted == 0, "stale selection after relaunch")
        let files = try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        try check(files.contains { $0.pathExtension == "json" }, "durable local history")
        for file in files {
            let data = try Data(contentsOf: file)
            for text in [secretMarker, "Synthetic", "Volumes", "Artist", "Album", "Play Counts", dir.path] {
                try check(!file.lastPathComponent.contains(text) && data.range(of: Data(text.utf8)) == nil,
                          "journal must not persist source paths, metadata or session details")
            }
        }
        let merged = snapshot([entry(42, count: 20, pending: nil, title: "Renamed")], source: "iTunesDB")
        let db = try reopened.preview(merged, now: now)
        try check(db.sent == 1 && db.events.isEmpty && !db.canSendAutomatically,
                  "merging the sidecar into the database must not resubmit it")
        let fresh = snapshot([entry(42, end: now, count: 22, pending: 5)], source: "PlayCounts.plist")
        let delta = try reopened.preview(fresh, now: now)
        try check(delta.events.count == 1 && delta.missingTimes == 1 && delta.canSendAutomatically,
                  "two new plays in a growing sidecar, only one new timestamp")
        let reset = snapshot([entry(42, end: now, count: 22, pending: 1)])
        try check(try reopened.preview(reset, now: now).missingTimes == 0, "fresh sidecar caps the estimate")
        let fallback = snapshot([entry(42, end: now, count: 600, pending: nil)], source: "iTunesDB")
        let manual = try reopened.preview(fallback, now: now)
        try check(!manual.canSendAutomatically && manual.events.count == 1 && manual.missingTimes == 0,
                  "lifetime play count must not turn into pending repeats")
        let other = snapshot(original.entries, device: "Second device")
        let otherID = try reopened.preview(other, now: now)
        try check(otherID.events.count == 1 && otherID.missingTimes == 2 && ids(otherID.events) != selection,
                  "identical track and time on a different iPod")
        let selectionChanged = try await send(fresh, to: reopened, via: mock, selecting: selection)
        try check(selectionChanged.accepted == 0, "a newly observed play requires its own selection")
    }

    private static func batches(_ dir: URL) async throws {
        let journal = ScrobbleJournal(directory: dir)
        let source = plays(111)
        let planned = try journal.preview(source, now: now).events
        let selected = ids(planned)
        let mock = Mock(.codes([1, 2, 3, 4] + Array(repeating: 0, count: 46)))
        let result = try await send(source, to: journal, via: mock, selecting: selected)
        let requests = await mock.requests()
        try check(requests.map(\.count) == [50, 50, 11] && requests.flatMap { $0 } == planned.map(\.track),
                  "ordered batches of at most 50 plays")
        try check(planned.map(\.track.timestamp) == source.entries.reversed().map { $0.playedAt - $0.duration },
                  "newest-first sidecar sent oldest first across batch boundaries")
        try check(result.accepted == 107 && result.ignored == [1: 1, 2: 1, 3: 1, 4: 1], "mixed statuses")
        let after = try journal.preview(source, now: now)
        try check(after.sent == 107 && after.events.map(\.id) == planned.prefix(4).map(\.id),
                  "only accepted rows receive receipts")
        let subset = Set(planned.prefix(2).map(\.id))
        let narrowed = try await send(source, to: journal, via: mock, selecting: subset)
        try check(await mock.requests().last == planned.prefix(2).map(\.track) && narrowed.accepted == 2,
                  "send just the selected plays")

        let limited = ScrobbleJournal(directory: dir.appendingPathComponent("limit"))
        let stop = Mock(.codes(Array(repeating: 0, count: 49) + [5]))
        let partial = try await send(source, to: limited, via: stop, selecting: selected)
        try check(await stop.requests().count == 1 && partial.accepted == 49 && partial.ignored == [5: 1],
                  "daily limit stops later batches")
        try check(try limited.preview(source, now: now).events.count == 62, "daily limit preserves remaining plays")
    }

    private static func failures(_ dir: URL) async throws {
        let journal = ScrobbleJournal(directory: dir)
        let source = plays(111)
        let planned = try journal.preview(source, now: now).events
        let selected = ids(planned)
        let timeout = Mock(.accept, .transport(.timedOut))
        do {
            _ = try await send(source, to: journal, via: timeout, selecting: selected)
            throw Failure(description: "timeout should reach the caller")
        } catch URLError.timedOut {}
        let next = ScrobbleJournal(directory: dir)
        let held = try next.preview(source, now: now)
        try check(held.sent == 50 && held.uncertain.map(\.id) == planned[50..<100].map(\.id) &&
                  held.events.map(\.id) == planned.suffix(11).map(\.id), "only timed-out batch held")
        let fresh = Mock()
        _ = try await send(source, to: next, via: fresh, selecting: selected)
        try check(await fresh.requests() == [planned.suffix(11).map(\.track)], "no implicit retry of uncertain plays")
        do {
            _ = try await send(source, to: next, via: Mock(.failure(.offline)), selecting: selected, retry: true)
            throw Failure(description: "offline retry swallowed")
        } catch LastFMError.offline {}
        try check(try next.preview(source, now: now).uncertain.count == 50,
                  "refused manual retry must not clear an earlier uncertainty")
        let retry = try await send(source, to: next, via: fresh, selecting: selected, retry: true)
        try check(retry.accepted == 50 && (try next.preview(source, now: now)).sent == 111,
                  "explicit retry only acts on uncertain plays")

        let single = plays(1)
        let refusals = ScrobbleJournal(directory: dir.appendingPathComponent("refused"))
        let one = ids(try refusals.preview(single, now: now).events)
        for error in [LastFMError.invalidSession, .invalidCredentials, .invalidBatch, .rateLimited, .rejected, .tryLater, .offline] {
            let mock = Mock(.failure(error))
            do {
                _ = try await send(single, to: refusals, via: mock, selecting: one)
                throw Failure(description: "refusal swallowed")
            } catch let problem as LastFMError where problem == error {}
            let remaining = try refusals.preview(single, now: now)
            try check(remaining.uncertain.isEmpty && ids(remaining.events) == one, "definite refusal \(error)")
        }
        do {
            _ = try await send(single, to: refusals, via: Mock(.failure(.unavailable)), selecting: one)
            throw Failure(description: "unknown delivery status swallowed")
        } catch LastFMError.unavailable {}
        try check(try refusals.preview(single, now: now).uncertain.count == 1, "ambiguous API failure held")
        for (index, codes) in [[], [0, 0], [-1], [6]].enumerated() {
            let invalid = ScrobbleJournal(directory: dir.appendingPathComponent("invalid-\(index)"))
            do {
                _ = try await send(single, to: invalid, via: Mock(.codes(codes)), selecting: one)
                throw Failure(description: "malformed response accepted")
            } catch LastFMError.invalidResponse {}
            try check(try invalid.preview(single, now: now).uncertain.count == 1, "invalid response held")
        }
    }

    private static func safety(_ dir: URL) async throws {
        let journal = ScrobbleJournal(directory: dir)
        let source = plays(1)
        let selection = ids(try journal.preview(source, now: now).events)
        let never = Mock()
        _ = try await journal.send(source, selection: selection, clock: { now }) { _ in
            let second = ScrobbleJournal(directory: dir)
            let plan = try second.preview(source, now: now)
            try check(plan.uncertain.count == 1, "receipt reservation must precede submission")
            do {
                _ = try await send(source, to: second, via: never, selecting: selection, retry: true)
                throw Failure(description: "concurrent retry acquired lock")
            } catch is PodError {}
            return [0]
        }
        let file = dir.appendingPathComponent("scrobbles-v1.json")
        for malformed in ["{", "{}", #"{"accepted":[],"sending":{},"observations":{}}"#] {
            let bytes = Data(malformed.utf8)
            try bytes.write(to: file)
            do {
                _ = try journal.preview(source, now: now)
                throw Failure(description: "corrupt preview silently reset")
            } catch is DecodingError {}
            do {
                _ = try await send(source, to: journal, via: never, selecting: selection)
                throw Failure(description: "corrupt history allowed delivery")
            } catch is DecodingError {}
            try check(try Data(contentsOf: file) == bytes, "corrupt history must remain intact")
        }
        try check(await never.requests().isEmpty, "concurrent or corrupt history must block all deliveries")
    }

    static func main() async throws {
        let root = fm.temporaryDirectory.appendingPathComponent("Poddrop-scrobble-" + UUID().uuidString)
        do {
            try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? fm.removeItem(at: root) }
            try planning()
            try await persistence(root.appendingPathComponent("reopen"))
            try await batches(root.appendingPathComponent("batches"))
            try await failures(root.appendingPathComponent("failures"))
            try await safety(root.appendingPathComponent("safety"))
            print("PASS · offline scrobbling, UTC window, repeat counts, privacy, batching, retries and journal safety")
        } catch {
            print("FAIL · \(error)")
            exit(1)
        }
    }
}
