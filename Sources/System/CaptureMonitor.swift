import AppKit
import CoreAudio
import CoreMediaIO

/// While the allow-list is active, macOS hides the menu bar indicator that names
/// the app recording, even when that app is allowed; the orange dot by the clock
/// stays. Show who is recording lifts the rule while capture runs.
@MainActor
final class CaptureMonitor {
    private var timer: Timer?
    private(set) var isCapturing = false
    /// Polls in a row that disagreed with `isCapturing`. Some apps open and close
    /// the microphone every few seconds; hiding follows only a change that lasts.
    private var disagreements = 0
    var onChange: (Bool) -> Void = { _ in }

    func setRunning(_ running: Bool) {
        guard running != (timer != nil) else { return }
        timer?.invalidate()
        timer = nil
        disagreements = 0
        guard running else { isCapturing = false; return }
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        poll()
    }

    private func poll() {
        let capturing = !Self.appsRecordingAudio().filter { !Self.ignored.contains($0) }.isEmpty || Self.cameraInUse()
        guard capturing != isCapturing else { disagreements = 0; return }
        disagreements += 1
        guard disagreements >= 3 else { return }
        disagreements = 0
        isCapturing = capturing
        onChange(capturing)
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
                  let name = id?.takeRetainedValue() as String?, !name.isEmpty else { return "pid \(process)" }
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
