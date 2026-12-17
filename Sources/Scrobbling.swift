import Foundation
#if !PODDROP_LEGACY
import CryptoKit
#endif
import Darwin

struct ScrobbleEvent: Identifiable, Sendable {
    let id: String
    let dbid: UInt64
    let track: ScrobbleTrack

    static func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

struct ScrobblePlan: Sendable {
    static let lifetime = 14 * 24 * 60 * 60
    let deviceKey: String
    let source: String
    var events = [ScrobbleEvent]()
    var uncertain = [ScrobbleEvent]()
    var expired = 0, skipped = 0, sent = 0, future = 0
    var lastExpired: Int?
    var missingTimes: UInt64 = 0

    var canSendAutomatically: Bool {
        source == "Play Counts" || source == "PlayCounts.plist"
    }

    init(_ snapshot: ListeningSnapshot, history: ScrobbleHistory, now: Int) {
        deviceKey = snapshot.deviceKey
        source = snapshot.source
        var seen = Set<String>()
        for item in snapshot.entries {
            guard item.count > 0 else { continue }
            let artist = item.artist.trimmingCharacters(in: .whitespacesAndNewlines)
            let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard item.dbid != 0, item.playedAt > 0, item.duration > 30, !artist.isEmpty, !title.isEmpty else {
                skipped += 1
                continue
            }
            guard item.playedAt <= now else { future += 1; continue }
            // The iPod records a completion. Last.fm wants the start, not the USB connect time.
            let start = item.playedAt - item.duration
            guard start >= now - Self.lifetime else {
                lastExpired = max(lastExpired ?? start, start)
                expired += 1
                continue
            }
            let id = ScrobbleEvent.digest("\(deviceKey)/\(item.dbid)/\(item.playedAt)")
            guard seen.insert(id).inserted, history.accepted[id] == nil else { sent += 1; continue }
            let track = ScrobbleTrack(artist: artist, title: title, album: item.album,
                                       duration: item.duration, timestamp: start)
            let event = ScrobbleEvent(id: id, dbid: item.dbid, track: track)
            if history.sending[id] != nil {
                uncertain.append(event)
            } else {
                events.append(event)
                if let pending = item.pendingCount, pending > 1 {
                    // A count is not evidence that the earlier plays are within 14 days.
                    // Subtract previously observed plays in this same sidecar when possible.
                    let key = ScrobbleEvent.digest("\(deviceKey)/\(item.dbid)")
                    let previous = history.observations[key]
                    if let previous, previous.count < item.count {
                        missingTimes += min(pending, item.count - previous.count) - 1
                    } else {
                        missingTimes += pending - 1
                    }
                }
            }
        }
        events.sort { ($0.track.timestamp, $0.id) < ($1.track.timestamp, $1.id) }
        uncertain.sort { $0.track.timestamp < $1.track.timestamp }
    }

    var summary: String {
        var items = [String]()
        if expired > 0 { items.append(tr("\(expired) старше 14 дней", "\(expired) over 14 days old")) }
        if skipped > 0 { items.append(tr("\(skipped) до 30 с или без данных", "\(skipped) too short or missing details")) }
        if sent > 0 { items.append(tr("\(sent) уже учтено", "\(sent) already counted")) }
        if missingTimes > 0 {
            items.append(tr("\(missingTimes) без времени повтора",
                            missingTimes == 1 ? "1 repeat without a timestamp" : "\(missingTimes) repeats without timestamps"))
        }
        if future > 0 { items.append(tr("\(future) с датой в будущем. Проверьте часы iPod.", "\(future) dated in the future. Check the iPod clock.")) }
        return items.joined(separator: ", ")
    }

    static func log(_ events: [ScrobbleEvent]) -> String {
        func field(_ text: String) -> String {
            text.components(separatedBy: .newlines.union(.controlCharacters)).joined(separator: " ")
        }
        let rows = events.map {
            let t = $0.track
            return [field(t.artist), field(t.album), field(t.title), "", String(t.duration), "L", String(t.timestamp), ""].joined(separator: "\t")
        }
        return (["#AUDIOSCROBBLER/1.1", "#TZ/UTC", "#CLIENT/Poddrop"] + rows).joined(separator: "\n") + "\n"
    }
}

// Deduplicate on this Mac, including after a relaunch. No accounts, sessions,
// paths or metadata go in this file. Keep only the scrobbling window.
struct ScrobbleHistory: Codable, Sendable {
    struct Observation: Codable, Sendable {
        let count: UInt64
        let date: Int
    }
    var accepted = [String: Int]()
    var sending = [String: Int]()
    var observations = [String: Observation]()

    mutating func prune(now: Int) {
        let lower = now - ScrobblePlan.lifetime
        accepted = accepted.filter { $0.value >= lower }
        sending = sending.filter { $0.value >= lower }
        observations = observations.filter { $0.value.date >= lower }
    }
}

struct ScrobbleResult: Sendable {
    var accepted = 0
    var ignored = [Int:Int]()
    var message: String {
        var lines = [tr("Last.fm принял \(accepted)", "Sent \(accepted) to Last.fm")]
        for (code, count) in ignored.sorted(by: { $0.key < $1.key }) {
            let reason: String
            switch code {
            case 1: reason = tr("Исполнитель отклонён", "Artist rejected")
            case 2: reason = tr("Трек отклонён", "Track rejected")
            case 3: reason = tr("Слишком старая дата", "Too old")
            case 4: reason = tr("Дата в будущем", "Future date")
            case 5: reason = tr("Суточный лимит", "Daily limit")
            default: reason = tr("Не принято", "Ignored")
            }
            lines.append("\(reason) (\(count))")
        }
        return lines.joined(separator: ". ")
    }
}

struct ScrobbleJournal: Sendable {
    let directory: URL
    private var file: URL { directory.appendingPathComponent("scrobbles-v1.json") }

    // Keep the lock across a POST. Two copies of the app must never race a
    // request, or turn the same in-flight batch back into pending entries.
    private func lock() throws -> Int32 {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        let fd = Darwin.open(directory.appendingPathComponent("scrobbles.lock").path,
                             O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw PodError.file }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            throw PodError(tr("Другая копия Poddrop уже отправляет треки.", "Another copy of Poddrop is already scrobbling."))
        }
        return fd
    }

    private func read(now: Int) throws -> ScrobbleHistory {
        guard FileManager.default.fileExists(atPath: file.path) else { return ScrobbleHistory() }
        var state = try JSONDecoder().decode(ScrobbleHistory.self, from: Data(contentsOf: file))
        state.prune(now: now)
        return state
    }

    private func write(_ state: ScrobbleHistory) throws {
        let data = try JSONEncoder().encode(state)
        try data.write(to: file, options: .atomic)
    }

    func preview(_ snapshot: ListeningSnapshot, now: Int) throws -> ScrobblePlan {
        try ScrobblePlan(snapshot, history: read(now: now), now: now)
    }

    typealias Submit = @Sendable ([ScrobbleTrack]) async throws -> [Int]

    func send(_ snapshot: ListeningSnapshot, selection: Set<String>, retryUncertain: Bool = false,
              clock: @Sendable () -> Int = { Int(Date().timeIntervalSince1970) },
              progress: @Sendable (Int) -> Void = { _ in }, submit: Submit) async throws -> ScrobbleResult {
        let fd = try lock()
        defer { close(fd) }
        var state = try read(now: clock())
        let plan = ScrobblePlan(snapshot, history: state, now: clock())
        let requested = (retryUncertain ? plan.uncertain : plan.events).filter { selection.contains($0.id) }
        var counts = [String: (String, UInt64)]()
        for item in snapshot.entries where item.pendingCount != nil && item.playedAt >= clock() - ScrobblePlan.lifetime {
            counts[ScrobbleEvent.digest("\(snapshot.deviceKey)/\(item.dbid)/\(item.playedAt)")] =
                (ScrobbleEvent.digest("\(snapshot.deviceKey)/\(item.dbid)"), item.count)
        }
        var result = ScrobbleResult()
        for start in stride(from: 0, to: requested.count, by: 50) {
            try Task.checkCancellation()
            let now = clock()
            let batch = requested[start..<min(start + 50, requested.count)].filter {
                $0.track.timestamp >= now - ScrobblePlan.lifetime && $0.track.timestamp <= now
            }
            guard !batch.isEmpty else { continue }
            let before = state
            for event in batch { state.sending[event.id] = event.track.timestamp }
            try write(state)
            let statuses: [Int]
            do {
                statuses = try await submit(batch.map(\.track))
                guard statuses.count == batch.count, statuses.allSatisfy({ (0...5).contains($0) }) else {
                    throw LastFMError.invalidResponse
                }
            } catch {
                // A failed HTTP exchange may have reached Last.fm. Reserve those plays
                // for a manual retry. A definite refusal can be retried normally.
                switch error {
                case LastFMError.invalidSession, LastFMError.invalidCredentials, LastFMError.invalidBatch,
                     LastFMError.rateLimited, LastFMError.rejected, LastFMError.offline, LastFMError.tryLater,
                     URLError.notConnectedToInternet, URLError.cannotFindHost, URLError.cannotConnectToHost:
                    try write(before)
                default: break
                }
                throw error
            }
            for (event, code) in zip(batch, statuses) {
                state.sending.removeValue(forKey: event.id)
                if code == 0 {
                    state.accepted[event.id] = event.track.timestamp
                    if let (key, value) = counts[event.id] {
                        state.observations[key] = .init(count: value, date: event.track.timestamp)
                    }
                    result.accepted += 1
                } else {
                    result.ignored[code, default: 0] += 1
                }
            }
            try write(state)
            progress(result.accepted)
            if statuses.contains(5) { break }
        }
        return result
    }
}
