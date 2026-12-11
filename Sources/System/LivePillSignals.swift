import AudioToolbox
import CoreAudio
import CoreWLAN
import Foundation
import IOKit.ps

enum LivePillSignals {
    static func read(_ items: Set<LivePillItem>) async -> [LivePillItem: LivePillIcon] {
        if items == [.kumo] {
            if let icon = await KumoStatus.read() { return [.kumo: icon] }
            return [:]
        }
        let read = Task.detached(priority: .userInitiated) {
            var icons: [LivePillItem: LivePillIcon] = [:]
            for item in items {
                guard !Task.isCancelled else { break }
                switch item {
                case .wifi: icons[item] = wifi()
                case .battery: icons[item] = battery()
                case .sound: icons[item] = sound()
                case .bluetooth: icons[item] = bluetooth()
                case .kumo: break
                }
            }
            return icons
        }
        return await withTaskCancellationHandler { await read.value } onCancel: { read.cancel() }
    }

    private static func wifi() -> LivePillIcon? {
        guard let interface = CWWiFiClient.shared().interface() else { return nil }
        let powered = interface.powerOn()
        let station = powered && interface.interfaceMode() == .station
        return .wifi(powered: powered, station: station, transmitRate: powered && !station ? interface.transmitRate() : 0,
                     rssi: powered ? interface.rssiValue() : 0)
    }

    private static func battery() -> LivePillIcon? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() else { return nil }
        let internalBatteries = (sources as [AnyObject]).compactMap { source -> [String: Any]? in
            guard let values = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  values[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  values[kIOPSIsPresentKey] as? Bool != false else { return nil }
            return values
        }
        guard let battery = internalBatteries.only,
              let current = battery[kIOPSCurrentCapacityKey] as? Int,
              let maximum = battery[kIOPSMaxCapacityKey] as? Int,
              let charging = battery[kIOPSIsChargingKey] as? Bool else { return nil }
        return .battery(current: current, maximum: maximum, charging: charging)
    }

    private static func sound() -> LivePillIcon? {
        var device = AudioDeviceID(kAudioObjectUnknown)
        guard readAudio(&device, from: AudioObjectID(kAudioObjectSystemObject),
                        selector: kAudioHardwarePropertyDefaultOutputDevice, scope: kAudioObjectPropertyScopeGlobal) == noErr,
              device != kAudioObjectUnknown else { return nil }

        var mute: UInt32 = 0
        let muteResult = readAudio(&mute, from: device, selector: kAudioDevicePropertyMute)
        if muteResult == noErr && mute != 0 { return .sound(volume: nil, muted: true) }

        var volume: Float32 = 0
        let mainResult = readAudio(&volume, from: device, selector: kAudioDevicePropertyVolumeScalar)
        if mainResult == noErr { return .sound(volume: Double(volume), muted: false) }
        // Virtual main volume also covers devices with per-channel controls.
        let virtualResult = readAudio(&volume, from: device, selector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
        if virtualResult == noErr { return .sound(volume: Double(volume), muted: false) }
        guard [mainResult, virtualResult].allSatisfy({
            $0 == kAudioHardwareUnknownPropertyError || $0 == kAudioHardwareUnsupportedOperationError
        }) else { return nil }
        return .sound(volume: nil, muted: nil)
    }

    private static func readAudio<T>(_ value: inout T, from device: AudioObjectID, selector: AudioObjectPropertySelector,
                                     scope: AudioObjectPropertyScope = kAudioDevicePropertyScopeOutput) -> OSStatus {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        return withUnsafeMutableBytes(of: &value) { bytes in
            var size = UInt32(bytes.count)
            return AudioObjectGetPropertyData(device, &address, 0, nil, &size, bytes.baseAddress!)
        }
    }

    private static func bluetooth() -> LivePillIcon? {
        // Read the adapter's power preference only. Accessing Bluetooth devices
        // or starting a Bluetooth manager can trigger a privacy prompt.
        let key = "ControllerPowerState" as CFString
        let domain = "com.apple.Bluetooth" as CFString
        let value = CFPreferencesCopyValue(key, domain, kCFPreferencesAnyUser, kCFPreferencesCurrentHost)
            ?? CFPreferencesCopyValue(key, domain, kCFPreferencesAnyUser, kCFPreferencesAnyHost)
        guard let power = value as? NSNumber else { return nil }
        return .bluetooth(power: power.doubleValue)
    }
}
