import Foundation

/// Check immediately, then sample at display-frame intervals during insertion.
struct MenuBarPoll {
    let start = ProcessInfo.processInfo.systemUptime
    let timeout: TimeInterval
    let backoff: Int

    var expired: Bool { ProcessInfo.processInfo.systemUptime - start >= timeout }

    func delay(elapsed: TimeInterval) -> Duration {
        .milliseconds(elapsed < 0.3 ? 12 : backoff)
    }

    func wait() async throws {
        try await Task.sleep(for: delay(elapsed: ProcessInfo.processInfo.systemUptime - start))
    }
}
