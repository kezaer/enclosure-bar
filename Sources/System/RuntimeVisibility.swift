import AppKit

/// Hides third-party apps through macOS's menu bar allow-list (the restriction
/// behind assessment mode, see Visibility.m). The rule lists the apps that may
/// show, so it is refreshed whenever apps launch or quit. It belongs to this
/// process: if Enclosure Bar quits or crashes, macOS shows every app again.
///
/// Measured limits (macOS 27.2, also documented by Hidden Bar):
/// - macOS only honors the allow-list for apps inside an Applications folder.
///   Allowed apps elsewhere are hidden anyway, Enclosure Bar's own icon included,
///   so the rule is never applied while this app runs from elsewhere.
/// - While the rule is active macOS also hides the indicator that names the app
///   using the microphone or camera; see CaptureMonitor.
@MainActor
final class RuntimeVisibility {
    private let service = EBVisibility()
    private var applied: Set<String>?
    private(set) var excluded = Set<String>()
    /// While suspended the rule is lifted but remembered, and re-applied on resume.
    private(set) var isSuspended = false

    nonisolated static var isSupported: Bool { EBVisibility.isSupported() }

    /// Whether this copy of the app can use the allow-list right now.
    static var isAvailable: Bool { isSupported && isInApplicationsFolder(Bundle.main.bundleURL) }

    nonisolated static func isInApplicationsFolder(_ url: URL) -> Bool {
        let path = url.resolvingSymlinksInPath().path
        let roots = FileManager.default.urls(for: .applicationDirectory, in: [.localDomainMask, .userDomainMask])
        return roots.contains { path.hasPrefix($0.resolvingSymlinksInPath().path + "/") }
    }

    private func clear() {
        service.clear()
        applied = nil
        excluded.removeAll()
    }

    func setExcluded(_ ids: Set<String>) async throws {
        guard !ids.isEmpty else { clear(); return }
        if isSuspended { excluded = ids; return }
        guard Self.isInApplicationsFolder(Bundle.main.bundleURL) else {
            throw BarError("Move Enclosure Bar to the Applications folder to hide this item. Outside it, macOS would hide Enclosure Bar's own icon too.")
        }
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

    func setSuspended(_ suspended: Bool) async throws {
        guard suspended != isSuspended else { return }
        isSuspended = suspended
        if suspended {
            service.clear()
            applied = nil
        } else {
            try await refresh()
        }
    }

    func refresh() async throws {
        guard !excluded.isEmpty else { return }
        try await setExcluded(excluded)
    }
}
