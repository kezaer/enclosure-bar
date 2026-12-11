import AppKit

enum KumoStatus {
    private static let bundlePath = "/Applications/Kumo.app"
    private static let executablePath = bundlePath + "/Contents/MacOS/Kumo"

    static func matchesInstallation(bundle: String?, executable: String?) -> Bool {
        bundle == bundlePath && executable == executablePath
    }

    static func read() async -> LivePillIcon? {
        guard !Task.isCancelled,
              let app = NSRunningApplication.runningApplications(withBundleIdentifier: LivePillItem.kumo.rawValue).only,
              !app.isTerminated,
              matchesInstallation(bundle: app.bundleURL?.path, executable: app.executableURL?.path),
              app.executableURL?.resolvingSymlinksInPath().path == executablePath,
              CaptureMonitor.executablePath(app.processIdentifier) == executablePath,
              let data = await StatusCommand.output(executablePath, ["status", "--json"]),
              !app.isTerminated else { return nil }
        return LivePillIcon.kumo(data)
    }
}
