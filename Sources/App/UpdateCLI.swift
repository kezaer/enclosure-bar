import Foundation
import Sparkle

struct UpdateCLI {
    static let help = """
    Usage: enclosurebar update [--check] [--json]
    Install the latest compatible Enclosure Bar release and restart a running copy.
    Use --check to report availability without installing. Also available as enclosure-bar update.
    """

    struct Version: Equatable {
        let version: String
        let build: String

        // Bundle caches Info.plist for the lifetime of this process, including after replacement.
        static func read(at bundle: URL) throws -> Version {
            let data = try Data(contentsOf: bundle.appendingPathComponent("Contents/Info.plist"))
            guard let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  let version = info["CFBundleShortVersionString"] as? String,
                  let build = info["CFBundleVersion"] as? String else {
                throw BarError("Cannot read the installed Enclosure Bar version.")
            }
            return Version(version: version, build: build)
        }
    }

    let check: Bool
    let json: Bool

    init(_ arguments: [String]) throws {
        for option in arguments where !["--check", "--json"].contains(option) {
            throw BarError("Unknown update option '\(option)'. \(Self.help)")
        }
        check = arguments.contains("--check")
        json = arguments.contains("--json")
    }

    func requireIdle(journal: AgentJournal = AgentJournal()) throws {
        if !check, FileManager.default.fileExists(atPath: journal.url.path) {
            throw BarError("An Enclosure Bar test session is active or awaiting recovery. Retry after it ends.")
        }
    }

    func report(current: Version, available: Version?, installed: Version?) throws -> (JSONObject, String) {
        var result: JSONObject = ["version": current.version, "build": current.build]
        guard let available else {
            result["status"] = "up_to_date"
            return (result, "Enclosure Bar \(current.version) is up to date.")
        }
        if check {
            result["status"] = "available"
            result["available_version"] = available.version
            result["available_build"] = available.build
            return (result, "Enclosure Bar \(available.version) is available. Installed version is \(current.version).")
        }
        guard installed == available, current.build != available.build else {
            throw BarError("Could not confirm installation of Enclosure Bar \(available.version).")
        }
        return (["status": "updated", "version": available.version, "build": available.build,
                 "previous_version": current.version], "Updated Enclosure Bar from \(current.version) to \(available.version).")
    }

    @MainActor
    static func run(_ arguments: [String]) throws {
        if arguments.contains("--help") || arguments.contains("-h") { print(help); return }
        let command = try UpdateCLI(arguments)
        try command.requireIdle()
        // Sparkle also reads Bundle.main to identify the installer client.
        // macOS can treat the symlink's bin directory as that bundle.
        if let entry = Bundle.main.executableURL, Bundle.main.bundleIdentifier == nil {
            let binary = entry.resolvingSymlinksInPath()
            if entry.path != binary.path && AgentTools.appBundle.bundleIdentifier != nil {
                var argv = Array(UnsafeBufferPointer(start: CommandLine.unsafeArgv, count: Int(CommandLine.argc) + 1))
                let first = strdup(binary.path)
                defer { free(first) }
                argv[0] = first
                execv(binary.path, &argv)
                throw BarError("Cannot run the Enclosure Bar updater from its app bundle.")
            }
        }
        let bundle = AgentTools.appBundle
        let url = bundle.bundleURL
        let lock = open(url.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard lock >= 0 else { throw BarError("Cannot access the Enclosure Bar app bundle.") }
        defer { close(lock) }
        guard flock(lock, (command.check ? LOCK_SH : LOCK_EX) | LOCK_NB) == 0 else {
            throw BarError("Another Enclosure Bar update is in progress.")
        }
        let current = try Version.read(at: url)
        let available = try UpdateDriver(command: command).run(bundle: bundle)
        let installed = try !command.check && available != nil ? Version.read(at: url) : nil
        let (object, message) = try command.report(current: current, available: available, installed: installed)
        if command.json { try JSONLines.send(object, to: STDOUT_FILENO) }
        else { print(message) }
    }
}

/// Sparkle owns feed selection, signature validation, replacement and relaunch.
/// The CLI supplies decisions instead of opening the standard updater windows.
@MainActor
private final class UpdateDriver: NSObject, SPUUpdaterDelegate, SPUUserDriver {
    private let command: UpdateCLI
    private var available: UpdateCLI.Version?
    private var failure: Error?
    private var finished = false

    init(command: UpdateCLI) { self.command = command }

    func run(bundle: Bundle) throws -> UpdateCLI.Version? {
        let updater = SPUUpdater(hostBundle: bundle, applicationBundle: bundle, userDriver: self, delegate: self)
        try updater.start()
        if command.check { updater.checkForUpdateInformation() }
        else { updater.checkForUpdates() }
        let deadline = ProcessInfo.processInfo.systemUptime + (command.check ? 60 : 300)
        try withExtendedLifetime(updater) {
            while !finished {
                guard ProcessInfo.processInfo.systemUptime < deadline else {
                    throw BarError("Update timed out. Run enclosurebar update --check before retrying.")
                }
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
            }
        }
        if let failure { throw failure }
        return available
    }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        available = .init(version: item.displayVersionString, build: item.versionString)
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        if let error = error as NSError? {
            if error.domain == SUSparkleErrorDomain && error.code == SUError.noUpdateError.rawValue {
                available = nil
            } else if failure == nil {
                failure = error
            }
        } else if available == nil && failure == nil {
            failure = BarError("Sparkle returned no update result.")
        }
        finished = true
    }

    func showUpdateFound(with item: SUAppcastItem, state: SPUUserUpdateState, reply: @escaping (SPUUserUpdateChoice) -> Void) {
        do {
            try command.requireIdle()
            guard !command.check, !item.isInformationOnlyUpdate, !item.isMajorUpgrade, item.installationType == "application" else {
                throw BarError("This release requires a manual update from Enclosure Bar.")
            }
            let url = AgentTools.appBundle.bundleURL
            guard [url, url.deletingLastPathComponent()].allSatisfy({ FileManager.default.isWritableFile(atPath: $0.path) }) else {
                throw BarError("Cannot write to \(url.path). Update from Enclosure Bar instead.")
            }
            reply(.install)
        } catch {
            failure = error
            reply(.dismiss)
        }
    }

    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        do { try command.requireIdle(); reply(.install) }
        catch {
            failure = error
            reply(.skip) // At this stage, dismiss would install on quit.
        }
    }

    func updaterShouldPromptForPermissionToCheck(forUpdates updater: SPUUpdater) -> Bool { false }
    func updater(_ updater: SPUUpdater, shouldDownloadReleaseNotesForUpdate updateItem: SUAppcastItem) -> Bool { false }
    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        failure = BarError("Open Enclosure Bar to configure automatic updates.")
        finished = true
    }
    func showUpdaterError(_ error: Error, acknowledgement: @escaping () -> Void) { acknowledgement() }
    func showUpdateNotFoundWithError(_ error: Error, acknowledgement: @escaping () -> Void) { acknowledgement() }
    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) { acknowledgement() }
    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {}
    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}
    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: Error) {}
    func showDownloadInitiated(cancellation: @escaping () -> Void) {}
    func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {}
    func showDownloadDidReceiveData(ofLength length: UInt64) {}
    func showDownloadDidStartExtractingUpdate() {}
    func showExtractionReceivedProgress(_ progress: Double) {}
    func showInstallingUpdate(withApplicationTerminated applicationTerminated: Bool, retryTerminatingApplication: @escaping () -> Void) {}
    func dismissUpdateInstallation() {}
}
