import AudioToolbox
import CoreAudio
import CoreWLAN
import Foundation
import IOKit.ps
import SystemConfiguration

enum LivePillSignals {
    /// Native reads and command execution stay off the main actor.
    @concurrent static func read(_ item: LivePillItem) async -> LivePillIcon? {
        guard !Task.isCancelled else { return nil }
        switch item {
        case .wifi: return wifi()
        case .battery: return battery()
        case .sound: return sound()
        case .kumo: return await KumoStatus.read()
        case .bluetooth:
            // The power preference is absent on macOS 27. Read the controller
            // state without starting a Bluetooth manager or connecting to devices.
            let arguments = ["SPBluetoothDataType", "-json", "-detailLevel", "mini"]
            // A cold report can take over a second under load. It runs
            // independently of the other adapters and is cancelled on close.
            guard let data = await StatusCommand.output("/usr/sbin/system_profiler", arguments, timeout: .seconds(3)) else { return nil }
            return .bluetooth(data)
        }
    }

    private static func wifi() -> LivePillIcon? {
        guard let interface = CWWiFiClient.shared().interface() else { return nil }
        let powered = interface.powerOn()
        let station = powered && interface.interfaceMode() == .station
        let rate = powered && !station ? interface.transmitRate() : 0
        var linkActive: Bool?
        if powered, !station, rate == 0, let name = interface.interfaceName {
            let key = SCDynamicStoreKeyCreateNetworkInterfaceEntity(nil, kSCDynamicStoreDomainState, name as CFString, kSCEntNetLink)
            let link = SCDynamicStoreCopyValue(nil, key) as? [String: Any]
            linkActive = link?[kSCPropNetLinkActive as String] as? Bool
        }
        return .wifi(powered: powered, station: station, transmitRate: rate, rssi: powered ? interface.rssiValue() : 0,
                     linkActive: linkActive)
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
}
