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
    let idle = LivePillIcon.wifi(powered: true, station: false, transmitRate: 0, rssi: 0, linkActive: false)
    expect(idle?.shape == .wifi(bars: 0) && idle?.help == "Wi-Fi · Not connected", "an inactive link confirms Wi-Fi is idle")
    for (rssi, bars) in [(-60, 3), (-61, 2), (-75, 2), (-76, 1)] {
        expect(LivePillIcon.wifi(powered: true, station: true, transmitRate: 0, rssi: rssi)?.shape == .wifi(bars: bars),
               "RSSI \(rssi) maps to \(bars) bars")
    }
    expect(LivePillIcon.wifi(powered: true, station: false, transmitRate: 144, rssi: -47)?.shape == .wifi(bars: 3),
           "a positive transmit rate and RSSI provide link evidence without a station mode")

    let charging = LivePillIcon.battery(current: 36, maximum: 80, charging: true)
    expect(charging?.shape == .battery(percent: 45, charging: true) && charging?.help == "Battery · 45%, charging",
           "charging changes the symbol and keeps the actual charge in the label")
    expect(LivePillIcon.battery(current: 90, maximum: 100, charging: false)?.shape == .battery(percent: 90, charging: false),
           "battery fill follows the actual charge")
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

    func bluetoothReport(_ state: String) -> Data {
        Data(#"{"SPBluetoothDataType":[{"controller_properties":{"controller_state":"\#(state)"},"device_connected":[]}]}"#.utf8)
    }
    expect(LivePillIcon.bluetooth(bluetoothReport("attrib_off"))?.shape == .bluetooth(on: false), "Bluetooth adapter off")
    expect(LivePillIcon.bluetooth(bluetoothReport("attrib_on"))?.shape == .bluetooth(on: true), "Bluetooth adapter on")
    expect(LivePillIcon.bluetooth(bluetoothReport("unknown")) == nil, "unknown Bluetooth adapter value")
    expect(LivePillIcon.bluetooth(Data("{}".utf8)) == nil, "unavailable system report")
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

/// A read can outlive the pill. Hold each reply until the test changes the requested items.
private actor LivePillReads {
    private var pending: [LivePillItem: CheckedContinuation<LivePillIcon?, Never>] = [:]
    private let starts: AsyncStream<LivePillItem>.Continuation
    private(set) var overlapped = false

    init(_ starts: AsyncStream<LivePillItem>.Continuation) { self.starts = starts }

    func read(_ item: LivePillItem) async -> LivePillIcon? {
        await withCheckedContinuation { reply in
            if let previous = pending.updateValue(reply, forKey: item) {
                overlapped = true
                previous.resume(returning: nil)
            }
            starts.yield(item)
        }
    }

    func finish(_ item: LivePillItem, with icon: LivePillIcon?) {
        pending.removeValue(forKey: item)?.resume(returning: icon)
    }
}

@MainActor
func livePillLifetimeTests() async {
    let (started, starts) = AsyncStream<LivePillItem>.makeStream()
    var iterator = started.makeAsyncIterator()
    let reads = LivePillReads(starts)
    var updates: [PillLiveIcons.Icons] = []
    let poller = PillLiveIcons(read: { await reads.read($0) }, onChange: { updates.append($0) })
    let current = LivePillIcon(shape: .wifi(bars: 2), help: "Wi-Fi · Connected, fair signal")
    let stale = LivePillIcon(shape: .symbol("wifi.slash"), help: "Wi-Fi · Off")
    let timeout = Task {
        try? await Task.sleep(for: .seconds(20))
        starts.finish()
    }
    defer { timeout.cancel() }

    poller.request([])
    poller.request([.wifi])
    let first = await iterator.next()
    expect(first == .wifi, "only the requested item is read")

    poller.pause()
    poller.request([.wifi, .kumo])
    let parallel = await iterator.next()
    expect(parallel == .kumo, "one pending read cannot block another adapter")
    await reads.finish(.wifi, with: stale)
    let reopened = await iterator.next()
    expect(reopened == .wifi && updates.isEmpty, "the old session cannot publish to a reopened pill")

    await reads.finish(.wifi, with: current)
    let periodic = await iterator.next()
    expect(periodic == .wifi && updates == [[.wifi: current]], "Wi-Fi updates while Kumo is pending")
    poller.request([.wifi])
    await reads.finish(.kumo, with: stale)
    await reads.finish(.wifi, with: current)
    let repeated = await iterator.next()
    expect(repeated == .wifi && updates.count == 1, "unchanged or removed items do not republish")
    poller.pause()
    expect(updates.last == [.wifi: current], "a drag or spinner keeps its picture")
    await reads.finish(.wifi, with: stale)
    poller.request([.wifi])
    _ = await iterator.next()
    await reads.finish(.wifi, with: nil)
    _ = await iterator.next()
    expect(updates == [[.wifi: current], [:]], "unavailable state restores the saved picture")
    poller.request([])
    await reads.finish(.wifi, with: nil)
    let overlapped = await reads.overlapped
    expect(!overlapped, "samples for the same item never overlap")
}

func statusCommandTests() async {
    let sample = await StatusCommand.output("/bin/echo", ["ready"], timeout: .seconds(3))
    expect(sample == Data("ready\n".utf8), "read a small command response")
    let failure = await StatusCommand.output("/usr/bin/false", [])
    expect(failure == nil, "unsuccessful commands are ignored")
    let excessive = await StatusCommand.output("/usr/bin/yes", ["oversized output"])
    expect(excessive == nil, "large replies cannot hang the reader")
    let deadline = ContinuousClock.now + .seconds(2)
    let timeout = await StatusCommand.output("/bin/sleep", ["5"], timeout: .milliseconds(40))
    expect(timeout == nil && ContinuousClock.now < deadline, "command timeout returns before the child would exit")
}
