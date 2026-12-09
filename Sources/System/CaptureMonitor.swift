import AppKit
import CoreAudio
import CoreMediaIO

/// While the allow-list is active, macOS hides the menu bar indicator that names
/// the app recording, even when that app is allowed; the orange dot by the clock
/// stays. Show who is recording puts RecordingIndicator in its place.
@MainActor
final class CaptureMonitor {
    struct Capture: Equatable {
        struct App: Equatable {
            var name: String
            var url: URL?
        }
        /// The apps reading the microphone.
        var apps: [App]
        var camera: Bool
        var microphone: [String] { apps.map(\.name) }

        init(apps: [App], camera: Bool) {
            self.apps = apps
            self.camera = camera
        }

        init(microphone: [String], camera: Bool) {
            self.init(apps: microphone.map { App(name: $0, url: nil) }, camera: camera)
        }
    }

    private var timer: Timer?
    /// nil while nothing records.
    private(set) var capture: Capture?
    var isCapturing: Bool { capture != nil }
    /// When polls began to disagree with `isCapturing`. Some apps open and close
    /// the microphone every few seconds; the indicator follows only a change
    /// that lasts: briefly for a start, longer for a stop.
    private var disagreeingSince: TimeInterval?
    /// Polls run quickly until then, after audio or camera hardware changed.
    private var fastUntil: TimeInterval = 0
    private var listeners = HardwareListeners()
    var onChange: (Capture?) -> Void = { _ in }

    static let startDelay: TimeInterval = 0.4
    static let stopDelay: TimeInterval = 3

    func setRunning(_ running: Bool) {
        guard running != listeners.isRunning else { return }
        timer?.invalidate()
        timer = nil
        disagreeingSince = nil
        listeners.stop()
        guard running else { capture = nil; return }
        // Event-driven, so a start is seen at once even while App Nap
        // stretches the polling timer.
        listeners.start { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.hardwareChanged() } }
        }
        poll()
    }

    private func hardwareChanged() {
        guard listeners.isRunning else { return }
        fastUntil = ProcessInfo.processInfo.systemUptime + 4
        poll()
    }

    private func schedule() {
        timer?.invalidate()
        let now = ProcessInfo.processInfo.systemUptime
        let fast = disagreeingSince != nil || now < fastUntil
        let timer = Timer(timeInterval: fast ? 0.2 : 1.5, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        timer.tolerance = fast ? 0.05 : 0.5
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func poll() {
        defer { if listeners.isRunning { schedule() } }
        let microphone = Self.appsRecordingAudio().filter { !Self.ignored.contains($0) }
        let now = Capture(apps: Self.apps(microphone), camera: Self.cameraInUse())
        let capturing = !now.microphone.isEmpty || now.camera
        guard capturing != isCapturing else {
            disagreeingSince = nil
            // Another app joining or leaving updates the names at once.
            if capturing, now != capture { capture = now; onChange(now) }
            return
        }
        let time = ProcessInfo.processInfo.systemUptime
        let since = disagreeingSince ?? time
        disagreeingSince = since
        guard time - since >= (capturing ? Self.startDelay : Self.stopDelay) else { return }
        disagreeingSince = nil
        capture = capturing ? now : nil
        onChange(capture)
    }

    nonisolated static func processName(_ pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 256)
        guard proc_name(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
    }

    /// App names, or the bundle ID when the app can't be found. A helper
    /// process inside an app's bundle (Granola Helper) is named by that app.
    nonisolated static func names(_ ids: [String]) -> [String] {
        apps(ids).map(\.name)
    }

    nonisolated static func apps(_ ids: [String]) -> [Capture.App] {
        var seen = Set<String>()
        return ids.compactMap { id in
            let pid = id.hasPrefix("pid ") ? pid_t(id.dropFirst(4)) : nil
            let path = pid.flatMap(executablePath)
                ?? NSRunningApplication.runningApplications(withBundleIdentifier: id).first?.bundleURL?.path
                ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)?.path
            let url = path.flatMap(outermostApp)
            let name = url.map(appName)
                ?? pid.flatMap { NSRunningApplication(processIdentifier: $0)?.localizedName ?? processName($0) }
                ?? id
            return seen.insert(name).inserted ? Capture.App(name: name, url: url) : nil
        }
    }

    nonisolated static func executablePath(_ pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
    }

    /// The first `.app` in the path: the app a helper belongs to.
    nonisolated static func outermostApp(_ path: String) -> URL? {
        var url = URL(fileURLWithPath: "/")
        for component in URL(fileURLWithPath: path).pathComponents.dropFirst() {
            url.appendPathComponent(component)
            if component.hasSuffix(".app") { return url }
        }
        return nil
    }

    nonisolated static func appName(_ url: URL) -> String {
        let info = Bundle(url: url)?.localizedInfoDictionary ?? [:]
        let base = Bundle(url: url)?.infoDictionary ?? [:]
        let name = (info["CFBundleDisplayName"] ?? base["CFBundleDisplayName"] ?? info["CFBundleName"] ?? base["CFBundleName"]) as? String
        return name.flatMap { $0.isEmpty ? nil : $0 } ?? url.deletingPathExtension().lastPathComponent
    }

    /// macOS's own listeners, which read the microphone without the recording
    /// indicator naming them: Siri's speech detection runs during media playback.
    nonisolated static let ignored: Set<String> = ["com.apple.CoreSpeech"]

    /// Apps reading microphone input, as macOS's recording indicator counts them.
    /// A device can report itself running while nothing records: an app that
    /// keeps the audio engine open without reading input holds it on.
    nonisolated static func appsRecordingAudio() -> [String] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else { return [] }
        var processes = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &processes) == noErr else { return [] }
        return processes.compactMap { process in
            var input = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyIsRunningInput,
                                                   mScope: kAudioObjectPropertyScopeGlobal,
                                                   mElement: kAudioObjectPropertyElementMain)
            var value: UInt32 = 0
            var valueSize = UInt32(MemoryLayout<UInt32>.size)
            guard AudioObjectGetPropertyData(process, &input, 0, nil, &valueSize, &value) == noErr, value != 0 else { return nil }
            var bundle = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyBundleID,
                                                    mScope: kAudioObjectPropertyScopeGlobal,
                                                    mElement: kAudioObjectPropertyElementMain)
            var id: Unmanaged<CFString>?
            var idSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            guard AudioObjectGetPropertyData(process, &bundle, 0, nil, &idSize, &id) == noErr,
                  let name = id?.takeRetainedValue() as String?, !name.isEmpty else {
                var pidAddress = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyPID,
                                                            mScope: kAudioObjectPropertyScopeGlobal,
                                                            mElement: kAudioObjectPropertyElementMain)
                var pid: pid_t = 0
                var pidSize = UInt32(MemoryLayout<pid_t>.size)
                guard AudioObjectGetPropertyData(process, &pidAddress, 0, nil, &pidSize, &pid) == noErr else { return "pid ?" }
                return "pid \(pid)"
            }
            return name
        }
    }

    nonisolated static func cameraInUse() -> Bool {
        var address = CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
                                                mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                                mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(CMIOObjectID(kCMIOObjectSystemObject), &address, 0, nil, &size) == noErr else { return false }
        var devices = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(CMIOObjectID(kCMIOObjectSystemObject), &address, 0, nil, size, &used, &devices) == noErr else { return false }
        return devices.contains { device in
            var running = CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere),
                                                    mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeWildcard),
                                                    mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementWildcard))
            var value: UInt32 = 0
            var valueUsed: UInt32 = 0
            return CMIOObjectGetPropertyData(device, &running, 0, nil, UInt32(MemoryLayout<UInt32>.size), &valueUsed, &value) == noErr && value != 0
        }
    }
}

/// Calls back when an app starts or stops using audio input or a camera:
/// the audio process list, the audio devices, whether each is running, and
/// whether each camera is running.
private struct HardwareListeners {
    private var audio: [(AudioObjectID, AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
    private var cameras: [(CMIOObjectID, CMIOObjectPropertyAddress, CMIOObjectPropertyListenerBlock)] = []
    private var changed: (() -> Void)?
    var isRunning: Bool { changed != nil }

    mutating func start(_ changed: @escaping () -> Void) {
        stop()
        self.changed = changed
        let block: AudioObjectPropertyListenerBlock = { _, _ in changed() }
        let system = AudioObjectID(kAudioObjectSystemObject)
        for selector in [kAudioHardwarePropertyProcessObjectList, kAudioHardwarePropertyDevices] {
            addAudio(system, selector, block)
        }
        for device in Self.audioDevices() {
            addAudio(device, kAudioDevicePropertyDeviceIsRunningSomewhere, block)
        }
        let cameraBlock: CMIOObjectPropertyListenerBlock = { _, _ in changed() }
        for device in Self.cameraDevices() {
            var address = CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere),
                                                    mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeWildcard),
                                                    mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementWildcard))
            if CMIOObjectAddPropertyListenerBlock(device, &address, DispatchQueue.global(qos: .userInitiated), cameraBlock) == noErr {
                cameras.append((device, address, cameraBlock))
            }
        }
    }

    mutating func stop() {
        for (object, address, block) in audio {
            var address = address
            AudioObjectRemovePropertyListenerBlock(object, &address, DispatchQueue.global(qos: .userInitiated), block)
        }
        for (object, address, block) in cameras {
            var address = address
            CMIOObjectRemovePropertyListenerBlock(object, &address, DispatchQueue.global(qos: .userInitiated), block)
        }
        audio = []
        cameras = []
        changed = nil
    }

    private mutating func addAudio(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ block: @escaping AudioObjectPropertyListenerBlock) {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        if AudioObjectAddPropertyListenerBlock(object, &address, DispatchQueue.global(qos: .userInitiated), block) == noErr {
            audio.append((object, address, block))
        }
    }

    private static func audioDevices() -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else { return [] }
        var devices = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &devices) == noErr else { return [] }
        return devices
    }

    private static func cameraDevices() -> [CMIOObjectID] {
        var address = CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
                                                mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                                mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(CMIOObjectID(kCMIOObjectSystemObject), &address, 0, nil, &size) == noErr else { return [] }
        var devices = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(CMIOObjectID(kCMIOObjectSystemObject), &address, 0, nil, size, &used, &devices) == noErr else { return [] }
        return devices
    }
}
