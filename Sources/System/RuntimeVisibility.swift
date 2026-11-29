import AppKit

/// Hides apps that have no System Settings switch, through the system menu bar
/// visibility service (see Visibility.m). The rule lists the apps that may
/// show, so it is refreshed whenever apps launch or quit.
@MainActor
final class RuntimeVisibility {
    private let service = EBVisibility()
    private var applied: Set<String>?
    private(set) var excluded = Set<String>()

    static var isSupported: Bool { EBVisibility.isSupported() }

    private func clear() {
        service.clear()
        applied = nil
        excluded.removeAll()
    }

    func setExcluded(_ ids: Set<String>) async throws {
        guard !ids.isEmpty else { clear(); return }
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        let allowed = running.subtracting(ids)
        if allowed != applied {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                service.apply(Array(allowed)) { error in
                    if let error { continuation.resume(throwing: error) } else { continuation.resume() }
                }
            }
            applied = allowed
        }
        excluded = ids
    }

    func refresh() async throws {
        guard !excluded.isEmpty else { return }
        try await setExcluded(excluded)
    }
}
