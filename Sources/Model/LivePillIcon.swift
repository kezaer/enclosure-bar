import Foundation

enum LivePillItem: String, CaseIterable, Sendable {
    case wifi = "com.apple.menuextra.wifi"
    case battery = "com.apple.menuextra.battery"
    case sound = "com.apple.menuextra.sound"
    case bluetooth = "com.apple.menuextra.bluetooth"
    case kumo = "io.kumo.KumoApp"

    init?(groupID: String, glyphCount: Int) {
        guard glyphCount == 1 else { return nil }
        self.init(rawValue: groupID)
    }
}

struct LivePillIcon: Equatable, Sendable {
    enum Shape: Hashable, Sendable {
        case symbol(String)
        case wifi(bars: Int)
        case bluetooth(on: Bool)
    }

    let shape: Shape
    let help: String

    static func wifi(powered: Bool, station: Bool, transmitRate: Double, rssi: Int, linkActive: Bool? = nil) -> Self? {
        if !powered { return Self(shape: .symbol("wifi.slash"), help: "Wi-Fi · Off") }
        // CoreWLAN uses zero and an empty mode for both errors and missing links.
        if !station, transmitRate == 0, linkActive == false, rssi == 0 {
            return Self(shape: .wifi(bars: 0), help: "Wi-Fi · Not connected")
        }
        guard station || linkActive == true || (transmitRate.isFinite && transmitRate > 0),
              (-127 ... -1).contains(rssi) else { return nil }
        if rssi >= -60 { return Self(shape: .wifi(bars: 3), help: "Wi-Fi · Connected, strong signal") }
        if rssi >= -75 { return Self(shape: .wifi(bars: 2), help: "Wi-Fi · Connected, fair signal") }
        return Self(shape: .wifi(bars: 1), help: "Wi-Fi · Connected, weak signal")
    }

    static func battery(current: Int, maximum: Int, charging: Bool) -> Self? {
        guard maximum > 0, (0...maximum).contains(current) else { return nil }
        let percent = Int((Double(current) / Double(maximum) * 100).rounded())
        let level = ((percent + 12) / 25) * 25
        let symbol = charging ? "battery.100percent.bolt" : "battery.\(level)percent"
        let status = charging ? ", charging" : ""
        return Self(shape: .symbol(symbol), help: "Battery · \(percent)%\(status)")
    }

    /// A valid output device can have no usable scalar volume (for example, HDMI).
    static func sound(volume: Double?, muted: Bool?) -> Self? {
        if muted == true { return Self(shape: .symbol("speaker.slash.fill"), help: "Sound · Muted") }
        guard let volume else {
            return Self(shape: .symbol("speaker.fill"), help: "Sound · Output volume unavailable")
        }
        guard (0...1).contains(volume) else { return nil }
        let percent = Int((volume * 100).rounded())
        let symbol: String
        switch percent {
        case 0: symbol = "speaker.fill"
        case 1...33: symbol = "speaker.wave.1.fill"
        case 34...66: symbol = "speaker.wave.2.fill"
        default: symbol = "speaker.wave.3.fill"
        }
        return Self(shape: .symbol(symbol), help: "Sound · Volume \(percent)%")
    }

    static func bluetooth(_ json: Data) -> Self? {
        // Ignore all device information. Only the adapter's power is relevant.
        struct Report: Decodable {
            struct Adapter: Decodable {
                struct Properties: Decodable { let controller_state: String }
                let controller_properties: Properties
            }
            let SPBluetoothDataType: [Adapter]
        }
        let report = try? JSONDecoder().decode(Report.self, from: json)
        switch report?.SPBluetoothDataType.only?.controller_properties.controller_state {
        case "attrib_off": return Self(shape: .bluetooth(on: false), help: "Bluetooth · Off")
        case "attrib_on": return Self(shape: .bluetooth(on: true), help: "Bluetooth · On")
        default: return nil
        }
    }

    static func kumo(_ json: Data) -> Self? {
        struct Reply: Decodable {
            struct State: Decodable {
                let state: String
                let readiness: String?
            }
            let ok: Bool
            let data: State?
        }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: json), reply.ok, let data = reply.data else { return nil }
        switch (data.state, data.readiness) {
        case ("running", "controllerReady"):
            return Self(shape: .symbol("cloud.fill"), help: "Kumo · Core ready")
        case ("stopped", _):
            return Self(shape: .symbol("cloud"), help: "Kumo · Core stopped")
        default:
            return nil
        }
    }
}
