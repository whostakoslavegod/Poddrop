import Foundation

struct LegacyCancelled: LocalizedError {
    var errorDescription: String? { tr("Операция отменена.", "Operation cancelled.") }
}

// A single serial queue owns library operations. Only the UI can request
// cancellation, and a commit already in progress is always allowed to finish.
enum LegacyCancellation {
    private static let lock = NSLock()
    private static var requested = false
    static func start() { lock.lock(); requested = false; lock.unlock() }
    static func cancel() { lock.lock(); requested = true; lock.unlock() }
    static func check() throws {
        lock.lock()
        let stop = requested
        lock.unlock()
        if stop { throw LegacyCancelled() }
    }
}
