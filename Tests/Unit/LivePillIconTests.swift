import AppKit

@MainActor
func livePillIconTests() {
    let supported: [(String, LivePillItem)] = [
        ("com.apple.menuextra.wifi", .wifi),
        ("com.apple.menuextra.battery", .battery),
        ("com.apple.menuextra.sound", .sound),
        ("com.apple.menuextra.bluetooth", .bluetooth),
        ("io.kumo.KumoApp", .kumo),
    ]
    for (id, item) in supported {
        expect(LivePillItem(groupID: id, glyphCount: 1) == item, "\(id) has a live adapter")
        expect(LivePillItem(groupID: id, glyphCount: 0) == nil, "\(id) is absent")
        expect(LivePillItem(groupID: id, glyphCount: 2) == nil, "\(id) is ambiguous")
    }
    for id in ["com.apple.menuextra.WiFi", "com.apple.menuextra.clock", "io.kumo.KumoApp.helper", "com.example.app"] {
        expect(LivePillItem(groupID: id, glyphCount: 1) == nil, "\(id) uses its existing icon")
    }

    let off = LivePillIcon.wifi(powered: false, station: false, transmitRate: 0, rssi: 0)
    expect(off?.shape == .symbol("wifi.slash") && off?.help == "Wi-Fi · Off", "Wi-Fi radio off")
    expect(LivePillIcon.wifi(powered: true, station: false, transmitRate: 0, rssi: 0) == nil,
           "empty Wi-Fi metrics cannot distinguish redaction from a missing link")
    expect(LivePillIcon.wifi(powered: true, station: true, transmitRate: 0, rssi: 0) == nil,
           "zero RSSI does not turn into strong signal")
    for (rssi, bars) in [(-60, 3), (-61, 2), (-75, 2), (-76, 1)] {
        expect(LivePillIcon.wifi(powered: true, station: true, transmitRate: 0, rssi: rssi)?.shape == .wifi(bars: bars),
               "RSSI \(rssi) maps to \(bars) bars")
    }
    expect(LivePillIcon.wifi(powered: true, station: false, transmitRate: 144, rssi: -47)?.shape == .wifi(bars: 3),
           "a positive transmit rate and RSSI provide link evidence without a station mode")

    let charging = LivePillIcon.battery(current: 36, maximum: 80, charging: true)
    expect(charging?.shape == .symbol("battery.100percent.bolt") && charging?.help == "Battery · 45%, charging",
           "charging changes the symbol and keeps the actual charge in the label")
    expect(LivePillIcon.battery(current: 90, maximum: 100, charging: false)?.shape == .symbol("battery.100percent"),
           "battery charge maps to the nearest quarter")
    expect(LivePillIcon.battery(current: 0, maximum: 0, charging: false) == nil, "zero capacity is unknown")
    expect(LivePillIcon.battery(current: 11, maximum: 10, charging: false) == nil, "invalid charge is unknown")

    let muted = LivePillIcon.sound(volume: 0.9, muted: true)
    expect(muted?.shape == .symbol("speaker.slash.fill") && muted?.help == "Sound · Muted", "mute overrides the volume")
    let volumeSymbols: [(Double, String)] = [
        (0, "speaker.fill"), (0.1, "speaker.wave.1.fill"), (0.5, "speaker.wave.2.fill"), (0.9, "speaker.wave.3.fill"),
    ]
    for (volume, symbol) in volumeSymbols {
        expect(LivePillIcon.sound(volume: volume, muted: false)?.shape == .symbol(symbol), "volume \(volume) uses \(symbol)")
    }
    expect(LivePillIcon.sound(volume: nil, muted: nil)?.help == "Sound · Output volume unavailable",
           "a fixed-volume output does not report zero")
    expect(LivePillIcon.sound(volume: .nan, muted: false) == nil, "invalid volume is unknown")

    expect(LivePillIcon.bluetooth(power: 0)?.shape == .bluetooth(on: false), "Bluetooth adapter off")
    expect(LivePillIcon.bluetooth(power: 1)?.shape == .bluetooth(on: true), "Bluetooth adapter on")
    expect(LivePillIcon.bluetooth(power: 2) == nil, "unknown Bluetooth adapter value")
    expect(LivePillImage.image(for: .bluetooth(on: true))?.isTemplate == true, "Bluetooth uses a template glyph")

    let ready = Data(#"{"ok":true,"data":{"state":"running","readiness":"controllerReady"}}"#.utf8)
    let stopped = Data(#"{"ok":true,"data":{"state":"stopped"}}"#.utf8)
    expect(LivePillIcon.kumo(ready) == LivePillIcon(shape: .symbol("cloud.fill"), help: "Kumo · Core ready"), "Kumo core readiness")
    expect(LivePillIcon.kumo(stopped) == LivePillIcon(shape: .symbol("cloud"), help: "Kumo · Core stopped"), "Kumo core stopped")
    for json in [
        #"{"ok":true,"data":{"state":"running"}}"#,
        #"{"ok":true,"data":{"state":"running","readiness":"starting"}}"#,
        #"{"ok":false,"data":{"state":"stopped"}}"#,
        #"{"ok":true,"data":null}"#,
        "invalid JSON",
    ] {
        expect(LivePillIcon.kumo(Data(json.utf8)) == nil, "unknown Kumo reply uses fallback: \(json)")
    }
    let bundle = "/Applications/Kumo.app"
    let executable = bundle + "/Contents/MacOS/Kumo"
    expect(KumoStatus.matchesInstallation(bundle: bundle, executable: executable), "the exact Kumo installation is accepted")
    expect(!KumoStatus.matchesInstallation(bundle: "/Users/test" + bundle, executable: executable), "a different bundle is ignored")
    expect(!KumoStatus.matchesInstallation(bundle: bundle, executable: executable + "-helper"), "a different binary is ignored")
    expect(!KumoStatus.matchesInstallation(bundle: bundle, executable: nil), "a missing executable is ignored")

    let saved = NSImage(size: NSSize(width: 50, height: 16))
    let entry = PillEntry(groupID: LivePillItem.kumo.rawValue, glyphIndex: 0, name: "Kumo", icon: saved, liveItem: .kumo)
    let fallback = entry.visual(using: [:])
    expect(fallback.image === saved && fallback.help == "Kumo", "unknown state retains the existing picture and label")
    let missingSymbol = LivePillIcon(shape: .symbol("enclosure.invalid.symbol"), help: "Unavailable")
    expect(entry.visual(using: [.kumo: missingSymbol]).image === saved, "a missing symbol also falls back")
    let live = entry.visual(using: [.kumo: LivePillIcon.kumo(ready)!])
    expect(live.image !== saved && live.image.isTemplate && live.help == "Kumo · Core ready", "live picture and label take priority")
    expect(entry.id == "io.kumo.KumoApp#0" && entry.liveSlotWidth == 28, "live and fallback share an entry and slot")
}

/// Lets cancellation race with a read that returns its result anyway.
private actor LivePillReads {
    private var pending = [CheckedContinuation<PillLiveIcons.Icons, Never>]()
    private var started = [Set<LivePillItem>]()
    private var waiting: CheckedContinuation<Set<LivePillItem>, Never>?
    private(set) var peak = 0

    func read(_ items: Set<LivePillItem>) async -> PillLiveIcons.Icons {
        await withCheckedContinuation { result in
            pending.append(result)
            peak = max(peak, pending.count)
            if let waiting {
                self.waiting = nil
                waiting.resume(returning: items)
            } else {
                started.append(items)
            }
        }
    }

    func next() async -> Set<LivePillItem> {
        if !started.isEmpty { return started.removeFirst() }
        return await withCheckedContinuation { waiting = $0 }
    }

    func finish(_ icons: PillLiveIcons.Icons) {
        pending.removeFirst().resume(returning: icons)
    }
}

@MainActor
func livePillLifetimeTests() async {
    let reads = LivePillReads()
    var updates: [PillLiveIcons.Icons] = []
    let poller = PillLiveIcons(read: { await reads.read($0) }, onChange: { updates.append($0) })
    let current = LivePillIcon(shape: .wifi(bars: 2), help: "Wi-Fi · Connected, fair signal")
    let stale = LivePillIcon(shape: .symbol("wifi.slash"), help: "Wi-Fi · Off")

    poller.request([])
    poller.request([.wifi])
    let first = await reads.next()
    expect(first == [.wifi], "the first visible sample only requests the present entry")

    poller.request([])
    poller.request([.wifi, .kumo])
    await reads.finish([.wifi: stale])
    let reopened = await reads.next()
    expect(reopened == [.wifi] && updates.isEmpty, "the old session cannot publish to a reopened pill")

    await reads.finish([.wifi: current])
    let kumo = await reads.next()
    expect(kumo == [.kumo] && updates == [[.wifi: current]], "system icons publish before querying Kumo")

    poller.request([.wifi])
    await reads.finish([.kumo: LivePillIcon(shape: .symbol("cloud"), help: "Kumo · Core stopped")])
    let changed = await reads.next()
    expect(changed == [.wifi] && updates == [[.wifi: current]], "removing Kumo discards its pending result")

    await reads.finish([.wifi: current])
    let periodic = await reads.next()
    expect(periodic == [.wifi] && updates.count == 1, "unchanged state does not republish")

    poller.request([])
    await reads.finish([.wifi: stale])
    let peak = await reads.peak
    expect(updates == [[.wifi: current], [:]], "hiding clears the transient icons")
    expect(peak == 1, "samples never overlap")
}
