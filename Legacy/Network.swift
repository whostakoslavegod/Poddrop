#if PODDROP_LEGACY
import Foundation

// Called only by the Legacy worker. Split long Retry-After delays into
// short intervals so a cancelled lookup releases its gate promptly.
func legacyPause(_ seconds: TimeInterval) throws {
    let end = ProcessInfo.processInfo.systemUptime + seconds
    while true {
        try LegacyCancellation.check()
        let remaining = end - ProcessInfo.processInfo.systemUptime
        if remaining <= 0 { return }
        Thread.sleep(forTimeInterval: min(0.05, remaining))
    }
}

enum LegacyDownload {
    // URLSession publishes exactly once, and the worker only reads the result
    // after the matching semaphore acquire. Cancelled requests hold no temp URL.
    private final class Reply: @unchecked Sendable {
        let ready = DispatchSemaphore(value: 0)
        var result: Result<(HTTPURLResponse, Data?), Error>?
    }

    static func run(session: URLSession, url: URL, maxBytes: Int) throws -> (HTTPURLResponse, Data?) {
        try LegacyCancellation.check()
        let reply = Reply()
        let task = session.downloadTask(with: url) { file, response, error in
            reply.result = Result {
                if let error { throw error }
                return try CoverSearch.payload(file: file, response: response, maxBytes: maxBytes)
            }
            reply.ready.signal()
        }
        task.resume()
        do {
            while reply.ready.wait(timeout: .now() + .milliseconds(50)) == .timedOut {
                try LegacyCancellation.check()
            }
        } catch {
            task.cancel()
            throw error
        }
        try LegacyCancellation.check()
        guard let result = reply.result else { throw URLError(.badServerResponse) }
        return try result.get()
    }
}
#endif
