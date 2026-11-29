import Sparkle

/// Self-update through Sparkle. The feed (appcast.xml) is attached to the latest
/// GitHub release; updates must be signed with the key in SUPublicEDKey.
@MainActor
final class Updater {
    private let controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)

    var automaticallyChecks: Bool {
        get { controller.updater.automaticallyChecksForUpdates }
        set { controller.updater.automaticallyChecksForUpdates = newValue }
    }

    func checkForUpdates() { controller.checkForUpdates(nil) }

    static let shared = Updater()
}
