import AppKit

/// Hides third-party apps through macOS's menu bar allow-list (the restriction
/// behind assessment mode, see Visibility.m). The rule lists the apps that may
/// show, so it is refreshed whenever apps launch or quit. It belongs to this
/// process: if Enclosure Bar quits or crashes, macOS shows every app again.
///
/// Measured limits (macOS 27.2, also documented by Hidden Bar):
/// - macOS only honors the allow-list for apps inside /Applications (subfolders too, not ~/Applications).
///   Allowed apps elsewhere are hidden anyway, Enclosure Bar's own icon included,
///   so the rule is never applied while this app runs from elsewhere.
/// - While the rule is active macOS also hides the indicator that names the app
///   using the microphone or camera, even an allowed one; the orange dot by the
///   clock stays. See CaptureMonitor.
@MainActor
final class RuntimeVisibility {
    private let service: EBVisibility
    private let bundleURL: URL

    init(service: EBVisibility = EBVisibility(), bundleURL: URL = Bundle.main.bundleURL) {
        self.service = service
        self.bundleURL = bundleURL
    }
    private var applied: Set<String>?
    private(set) var excluded = Set<String>()
    private(set) var isSuspended = false

    nonisolated static var isSupported: Bool { EBVisibility.isSupported() }

    static var isAvailable: Bool { isSupported && isInApplicationsFolder(Bundle.main.bundleURL) }

    /// macOS honors the allow-list for /Applications and its subfolders, not ~/Applications.
    nonisolated static func isInApplicationsFolder(_ url: URL) -> Bool {
        url.resolvingSymlinksInPath().path.hasPrefix("/Applications/")
    }

    /// Whether macOS hides this app's menu bar items while the rule is active,
    /// whatever the rule allows. macOS's own apps live under /System.
    nonisolated static func isOutsideAllowList(_ app: NSRunningApplication) -> Bool {
        guard let url = app.bundleURL else { return false }
        return !isInApplicationsFolder(url) && !url.resolvingSymlinksInPath().path.hasPrefix("/System/")
    }

    var isActive: Bool { applied != nil && !isSuspended }

    private func clear() {
        service.clear()
        applied = nil
        excluded.removeAll()
    }

    func setExcluded(_ ids: Set<String>, allowing future: Set<String> = [], only allowedOwners: Set<String>? = nil) async throws {
        guard !ids.isEmpty || allowedOwners != nil else { clear(); return }
        if isSuspended { excluded = ids; return }
        guard Self.isInApplicationsFolder(bundleURL) else {
            throw BarError("Move Enclosure Bar to the Applications folder to hide this item. Outside it, macOS would hide Enclosure Bar's own icon too.")
        }
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        let allowed = (allowedOwners ?? running).union(future).subtracting(ids)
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
