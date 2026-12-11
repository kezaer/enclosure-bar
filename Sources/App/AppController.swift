import AppKit

@MainActor
final class AppController: NSObject, NSApplicationDelegate {
    var launchStart = ProcessInfo.processInfo.systemUptime
    private let enclosure = Enclosure()
    private lazy var agents = AgentControl(enclosure)
    private let agentsMenu = AgentsMenu()
    private var controlServer: ControlServer?
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let preferences = Preferences.shared
    private let menu = NSMenu()
    private let pauseItem = NSMenuItem(title: "Pause Enclosure Bar", action: #selector(togglePaused), keyEquivalent: "")
    private let settingsItem = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
    private let iconItem = NSMenuItem(title: "Hide Menu Bar Icon", action: #selector(toggleStatusIcon), keyEquivalent: "")
    private lazy var pill = PillPanel(
        open: { [weak self] entry in self?.open(entry) },
        openMenu: { [weak self] entry in self?.open(entry, secondary: true) },
        openSettings: { [weak self] in self?.openSettings() },
        drop: { [weak self] entry, point in self?.showOnBar(entry, at: point) },
        reorder: { [weak self] entry, before in self?.reorderPill(entry, before: before) })
    private var pillPreviews: Task<Void, Never>?
    private var settings: SettingsWindow?
    private var didReadRowCache = false
    private var preparedSettings: SettingsWindow?
    private var cacheWrite: Task<Void, Never>?
    private var cachedSettings: SettingsContents?
    private var onboarding: OnboardingWindow?
    private var savedChoicesPending = false
    private var hotKey: HotKey?
    private var barClicks: MenuBarClickMonitor?
    private let capture = CaptureMonitor()
    private let recordingIndicator = RecordingIndicator()

    private var runtimeRuleStale = false
    private var fingerprintTask: Task<Void, Never>?
    private var runningAppsObservation: NSKeyValueObservation?
    private enum QuitState { case running, waitingForWork, restoring }
    private var quitState = QuitState.running { didSet { enclosure.isStopping = quitState != .running } }


    func applicationDidFinishLaunching(_ notification: Notification) {
        // Sparkle's windows show NSImageNameApplicationIcon, which can come back
        // generic right after the app was replaced on disk.
        if let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"), let icon = NSImage(contentsOf: url) {
            NSApp.applicationIconImage = icon
        }
        configureMainMenu()
        if Relocation.offerMoveToApplications() == .relaunching { return }
        _ = Updater.shared
        AXUIElementSetMessagingTimeout(AX.system, 0.45)
        configureStatusItem()
        agents.changed = { [weak self] in self?.agentSessionChanged() }
        agentsMenu.onOpen = { [weak self] in self?.openAgents() }
        preferences.onAgentControlDisabled = { [weak self] in
            if self?.agents.session != nil { self?.endAgentSession() }
        }
        agentsMenu.onEnd = { [weak self] in self?.endAgentSession() }
        do { controlServer = try ControlServer() }
        catch ControlServerError.alreadyRunning { exit(0) }
        catch { Diagnostics.log("Agent control unavailable: " + error.localizedDescription) }

        Task.detached(priority: .utility) { AgentInstaller().refreshInstalled() }

        enclosure.onError = { [weak self] in self?.present($0) }
        enclosure.onGlyphsChanged = { [weak self] in
            guard let self else { return }
            pill.refresh(groups: enclosure.pillGroups)
            settings?.refreshHiddenIcons(from: enclosure.groups)
        }
        enclosure.gate.onIdle = { [weak self] in
            self?.handleDeferredWork()
            self?.updateCaptureMonitor()
            Task { self?.prepareSettings() }
        }
        capture.onChange = { [weak self] in self?.updateRecordingIndicator($0) }
        recordingIndicator.onTurnOff = { [weak self] in self?.preferences.showsRecordingIndicator = false }

        hotKey = HotKey.optionSpace { [weak self] in self?.togglePill() }
        if hotKey == nil { statusItem.button?.toolTip = "Enclosure Bar — ⌥Space is in use by another app" }

        // Watch the running apps list rather than the launch notifications:
        // those skip menu-bar-only apps, which would then stay off the allow-list
        // (hidden) after launching while the rule is active.
        runningAppsObservation = NSWorkspace.shared.observe(\.runningApplications, options: [.new, .old]) { [weak self] _, change in
            let old = change.oldValue ?? [], new = change.newValue ?? []
            let oldPIDs = Set(old.map(\.processIdentifier)), newPIDs = Set(new.map(\.processIdentifier))
            let launched = new.filter { !oldPIDs.contains($0.processIdentifier) }.compactMap(\.bundleIdentifier)
            let quit = !oldPIDs.isSubset(of: newPIDs)
            Task { @MainActor in
                guard let self, !launched.isEmpty || quit else { return }
                Inventory.invalidate()
                if self.quitState == .running, !self.enclosure.agentSessionActive, quit && self.enclosure.groups.contains(where: { $0.hiding == .systemSwitch }),
                   old.contains(where: { $0.bundleIdentifier == "com.apple.systempreferences" && !newPIDs.contains($0.processIdentifier) }) {
                    MenuSettings.prepare()
                }
                self.runningAppsChanged(launched: launched, quit: quit)
            }
        }
        barClicks = MenuBarClickMonitor(open: { [weak self] in self?.togglePill() },
                                        dismiss: { [weak self] in self?.pill.hide() })
        barClicks?.onBarDrag = { [weak self] in self?.barDrag($0) }
        startIdleIconRefresh()

        Task {
            let diskRows = await Task.detached(priority: .utility) { SettingsRowCache.read() }.value
            didReadRowCache = true
            if cachedSettings == nil { cachedSettings = diskRows?.contents() }
            prepareSettings()
        }
        if let server = controlServer {
            func listen() {
                server.serve(handler: { [self] name, args, owner in try await agents.call(name, args, owner: owner) },
                             disconnect: { [self] owner in await agents.disconnected(owner) })
            }
            if FileManager.default.fileExists(atPath: AgentJournal().url.path) {
                Task {
                    do { try await enclosure.gate.run { try await agents.recover() } }
                    catch { present(error) }
                    listen()
                }
                return
            }
            listen()
        }
        if OnboardingWindow.isNeeded {
            savedChoicesPending = !enclosure.groups.isEmpty
            showOnboarding()
        } else if !enclosure.groups.isEmpty {
            enclosure.perform { [self] in
                try await enclosure.applySaved()
                Diagnostics.duration("Launch to saved visibility applied", since: launchStart)
                if enclosure.groups.contains(where: { $0.hiding == .systemSwitch }) { MenuSettings.prepare() }
                pill.prepare(groups: enclosure.pillGroups)
            }
        } else if !enclosure.store.hasOnboarded {
            showOnboarding(agentsOnly: true)
        }
    }

    private func showOnboarding(agentsOnly: Bool = false) {
        let window = onboarding ?? OnboardingWindow()
        onboarding = window
        window.show(agentsOnly: agentsOnly) { [weak self] in
            guard let self else { return }
            onboarding = nil
            openSettings()
        }
    }

    private func applySavedChoicesIfPending() {
        guard !enclosure.agentSessionActive, savedChoicesPending, Permissions.accessibility, !preferences.isPaused else { return }
        savedChoicesPending = false
        enclosure.perform { [enclosure] in try await enclosure.applySaved() }
    }

    /// The menu bar while Settings is open and Enclosure Bar is in the Dock.
    private func configureMainMenu() {
        let main = NSMenu()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About Enclosure Bar", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",").target = self
        appMenu.addItem(withTitle: "Agents…", action: #selector(openAgents), keyEquivalent: "").target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Enclosure Bar", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "Quit Enclosure Bar", action: #selector(quit), keyEquivalent: "q").target = self
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        for (title, menu) in [("Enclosure Bar", appMenu), ("Window", windowMenu)] {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.submenu = menu
            main.addItem(item)
        }
        NSApp.mainMenu = main
        NSApp.windowsMenu = windowMenu
    }

    private func configureStatusItem() {
        statusItem.autosaveName = "Enclosure"
        guard let button = statusItem.button else { return }
        button.toolTip = "Enclosure Bar — click to open, right-click for options"
        button.target = self
        button.action = #selector(statusItemClicked)
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button.imagePosition = .imageOnly

        settingsItem.target = self
        menu.addItem(settingsItem)
        menu.addItem(withTitle: "Check for Updates…", action: #selector(checkForUpdates), keyEquivalent: "").target = self
        iconItem.target = self
        menu.addItem(iconItem)
        menu.addItem(.separator())
        agentsMenu.install(in: menu)
        pauseItem.target = self
        menu.addItem(pauseItem)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Enclosure Bar", action: #selector(quit), keyEquivalent: "q").target = self
        // The same options on a right-click in Enclosure Bar, for when the icon is hidden.
        pill.menu = menu

        preferences.onChange = { [weak self] in self?.applyPreferences() }
        preferences.onPauseChange = { [weak self] in self?.pauseChanged() }
        applyPreferences()
    }

    private func agentSessionChanged() {
        let session = agents.session
        agentsMenu.display(session)
        pauseItem.isHidden = session != nil
        // Settings stays closed during a test session, so don’t offer it.
        settingsItem.isHidden = session != nil
        iconItem.isHidden = session != nil
        if session != nil {
            pill.hide()
            pillPreviews?.cancel()
            settings?.finish()
            capture.setRunning(false)
            indicatorPlacement?.cancel()
            recordingIndicator.hide()
        } else {
            updateCaptureMonitor()
        }
        statusItem.length = session == nil ? preferences.iconStyle.itemLength : 22
        statusItem.isVisible = session != nil || preferences.showsStatusIcon
        statusItem.button?.image = session == nil ? preferences.iconStyle.image : NSImage(systemSymbolName: "testtube.2", accessibilityDescription: "Test mode")
        statusItem.button?.toolTip = session.map { "Test mode — " + $0.label } ?? "Enclosure Bar — click to open, right-click for options"
    }

    private func endAgentSession() {
        Task {
            do {
                let result = try await enclosure.gate.run { try await agents.end() }
                if let diff = result["unrestored"] as? [String], !diff.isEmpty { present(BarError(diff.joined(separator: "\n"))) }
            } catch { present(error) }
        }
    }

    @objc private func togglePaused() { preferences.isPaused.toggle() }

    /// Pausing puts every hidden item back in the menu bar, as quitting does;
    /// resuming hides them again. The queued work reads the switch when it runs,
    /// so quick toggles end in the state last chosen.
    private func pauseChanged() {
        Diagnostics.log(preferences.isPaused ? "Paused" : "Resumed")
        pill.hide()
        pauseItem.state = preferences.isPaused ? .on : .off
        statusItem.button?.appearsDisabled = preferences.isPaused
        enclosure.perform { [enclosure, preferences] in
            if preferences.isPaused {
                try await enclosure.restoreAll()
            } else if Permissions.accessibility && !OnboardingWindow.isNeeded {
                try await enclosure.applySaved()
            }
        }
    }

    /// Only needed while the allow-list hides macOS's own indicator.
    private func updateCaptureMonitor() {
        guard !enclosure.agentSessionActive else { return }
        recordingIndicator.setInstalled(preferences.showsRecordingIndicator)
        if preferences.showsRecordingIndicator, !recordingIndicator.isPlaced { placeRecordingIndicator() }
        capture.setRunning(preferences.showsRecordingIndicator && enclosure.hasRuntimeRule)
        updateRecordingIndicator(capture.capture)
    }

    private func updateRecordingIndicator(_ capture: CaptureMonitor.Capture?) {
        // For checking the indicator's placement without recording.
        let capture = capture ?? (UserDefaults.standard.bool(forKey: "PreviewRecordingIndicator")
            ? CaptureMonitor.Capture(microphone: ["Preview"], camera: false) : nil)
        if let capture, !enclosure.agentSessionActive, preferences.showsRecordingIndicator, enclosure.hasRuntimeRule {
            if !recordingIndicator.isShown {
                Diagnostics.log("Recording started: showing the indicator")
                recordingIndicator.show(capture)
                placeRecordingIndicator()
            } else {
                recordingIndicator.show(capture)
            }
        } else if recordingIndicator.isShown {
            Diagnostics.log("Recording stopped: hiding the indicator")
            recordingIndicator.hide()
        }
    }

    private var indicatorPlacement: Task<Void, Never>?

    /// New status items appear at the left end, and macOS 27 ignores a preferred
    /// position, so the indicator is dragged beside the clock once, ahead of the
    /// first recording. It then stays in the bar at zero width, which keeps its
    /// place, also across launches. The drag waits for a pause in the user's
    /// input, as it briefly takes over the pointer; checking needs no pause.
    private func placeRecordingIndicator() {
        guard indicatorPlacement == nil else { return }
        indicatorPlacement = Task { [weak self, enclosure, recordingIndicator] in
            defer { self?.indicatorPlacement = nil }
            let deadline = ProcessInfo.processInfo.systemUptime + 600
            if recordingIndicator.isShown {
                // Let the widened item settle into the bar first.
                try? await Task.sleep(for: .milliseconds(300))
                let placed = (try? await Task.detached(priority: .userInitiated) {
                    try MenuBarOrder.isBesideClock(ownItemLabeled: RecordingIndicator.label)
                }.value) == true
                if placed { recordingIndicator.isPlaced = true; return }
            }
            while !Task.isCancelled, ProcessInfo.processInfo.systemUptime < deadline {
                let idle = [CGEventType.mouseMoved, .leftMouseDown, .leftMouseDragged, .rightMouseDown, .keyDown, .flagsChanged, .scrollWheel]
                    .map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }.min() ?? 0
                if idle >= 1.5, !enclosure.gate.isBusy {
                    let placed = try? await enclosure.gate.run {
                        let widened = !recordingIndicator.isShown
                        if widened {
                            recordingIndicator.widenForPlacement()
                            try? await Task.sleep(for: .milliseconds(300))
                        }
                        defer { if widened, !recordingIndicator.isShown { recordingIndicator.hide() } }
                        return try await Task.detached(priority: .userInitiated) {
                            try MenuBarOrder.placeBesideClock(ownItemLabeled: RecordingIndicator.label)
                        }.value
                    }
                    if placed == true {
                        Diagnostics.log("Recording indicator placed beside the clock")
                        recordingIndicator.isPlaced = true
                        return
                    }
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func applyPreferences() {
        guard !enclosure.agentSessionActive else { return }
        updateCaptureMonitor()
        statusItem.button?.image = preferences.iconStyle.image
        statusItem.length = preferences.iconStyle.itemLength
        statusItem.isVisible = preferences.showsStatusIcon
        iconItem.title = preferences.showsStatusIcon ? "Hide Menu Bar Icon" : "Show Menu Bar Icon"
    }

    @objc private func checkForUpdates() { Updater.shared.checkForUpdates() }

    @objc private func toggleStatusIcon() {
        pill.hide()
        if preferences.showsStatusIcon { hideStatusIcon() } else { preferences.showsStatusIcon = true }
    }

    private func hideStatusIcon() {
        preferences.showsStatusIcon = false
        let skipKey = "SkipHiddenIconNotice"
        guard !UserDefaults.standard.bool(forKey: skipKey) else { return }
        let alert = NSAlert()
        alert.messageText = "Menu Bar Icon Hidden"
        alert.informativeText = "Open Enclosure Bar by clicking an empty spot in the menu bar or pressing ⌥Space. To show the icon again, right-click Enclosure Bar and choose Show Menu Bar Icon."
        alert.addButton(withTitle: "OK")
        alert.showsSuppressionButton = true
        EBActivateApp()
        alert.runModal()
        if alert.suppressionButton?.state == .on { UserDefaults.standard.set(true, forKey: skipKey) }
    }

    @objc private func statusItemClicked() {
        let event = NSApp.currentEvent
        if enclosure.agentSessionActive || event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            pill.hide()
            if let button = statusItem.button { menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -3), in: button) }
        } else {
            togglePill()
        }
    }

    private func togglePill() {
        guard quitState == .running else { return }
        if enclosure.agentSessionActive {
            if let button = statusItem.button { menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -3), in: button) }
            return
        }
        if pill.isVisible { pill.hide(); return }
        // While paused the pill has nothing to open; Settings holds the switch
        // to resume Enclosure Bar, even with the menu bar icon hidden.
        if enclosure.groups.isEmpty || OnboardingWindow.isNeeded || preferences.isPaused { openSettings(); return }
        applySavedChoicesIfPending()
        let start = ProcessInfo.processInfo.systemUptime
        pill.show(groups: enclosure.pillGroups)
        Diagnostics.duration("Pill shown", since: start)
        if enclosure.groups.contains(where: { $0.hiding == .systemSwitch }) { MenuSettings.prepare() }
        schedulePillPreviews()
        if preferences.iconRefresh == .popout {
            enclosure.refreshIcons(olderThan: 120) { [weak self] in self?.pill.wantsPreviews == true }
        }
        watchBarWhileVisible()
    }

    private func watchBarWhileVisible() {
        guard fingerprintTask == nil else { return }
        fingerprintTask = Task {
            defer { fingerprintTask = nil }
            var previous: [[String]]?
            while pill.isVisible || settings != nil {
                try? await Task.sleep(for: .seconds(2))
                guard pill.isVisible || settings != nil else { return }
                if enclosure.gate.isBusy { continue }
                let current = await Task.detached(priority: .utility) {
                    try? Inventory.bars(includeOwn: true, useCache: true).map { bar in
                        MenuBarOrder.slots(in: bar.groups).map(\.id)
                    }
                }.value
                if let current {
                    if let previous, previous != current {
                        Inventory.invalidate()
                        settings?.queueAppRefresh()
                    }
                    previous = current
                }
            }
        }
    }

    private func schedulePillPreviews() {
        pillPreviews?.cancel()
        pillPreviews = Task { [weak self] in
            // Give the item the user is about to choose priority over revealing
            // unrelated items solely to photograph them.
            try? await Task.sleep(for: .milliseconds(500))
            guard let self, !Task.isCancelled, pill.wantsPreviews else { return }
            enclosure.fetchMissingPreviews { [weak self] in self?.pill.wantsPreviews == true }
        }
    }

    /// The pill stays up with a spinner on the item until it opens or fails,
    /// since showing a hidden item can take a moment.
    private func open(_ entry: PillEntry, secondary: Bool = false) {
        let start = ProcessInfo.processInfo.systemUptime
        pillPreviews?.cancel()
        pill.showOpening(entry.id)
        enclosure.perform { [enclosure, pill] in
            defer {
                pill.hide()
                Diagnostics.duration("Open " + entry.groupID + " finished", since: start)
            }
            try await enclosure.open(groupID: entry.groupID, glyphIndex: entry.glyphIndex, secondary: secondary,
                                     clickedAt: start, beforePress: { pill.hide() })
        }
    }

    private func prepareSettings() {
        guard didReadRowCache, !enclosure.gate.isBusy, settings == nil, preparedSettings == nil, quitState == .running else { return }
        let window = SettingsWindow()
        window.prepare(cached: cachedSettings)
        preparedSettings = window
    }

    private var idleRefreshTimer: Timer?

    /// With the idle setting, refreshes hidden icons every few minutes once
    /// the person has left the Mac alone for a while, stopping when they return.
    private func startIdleIconRefresh() {
        idleRefreshTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.quitState == .running, !self.preferences.isPaused,
                      !self.pill.isVisible, self.settings == nil, !self.enclosure.gate.isBusy else { return }
                switch self.preferences.iconRefresh {
                case .idle:
                    guard AppController.secondsSinceInput() >= 30 else { return }
                    self.enclosure.refreshIcons(olderThan: 300) { AppController.secondsSinceInput() >= 1 }
                case .periodic:
                    // Runs while the user works; it only holds off while the
                    // pointer is near the menu bar or a button is held, where
                    // the shuffling items could catch a click.
                    guard AppController.barIsUndisturbed() else { return }
                    self.enclosure.refreshIcons(olderThan: 110) { AppController.barIsUndisturbed() }
                case .popout, .off:
                    return
                }
            }
        }
    }

    /// No mouse button is held and the pointer is clear of every menu bar.
    private static func barIsUndisturbed() -> Bool {
        guard NSEvent.pressedMouseButtons == 0 else { return false }
        let point = NSEvent.mouseLocation
        return !NSScreen.screens.contains { screen in
            screen.frame.contains(point) && point.y > screen.frame.maxY - 80
        }
    }

    private static func secondsSinceInput() -> TimeInterval {
        [CGEventType.mouseMoved, .leftMouseDown, .leftMouseDragged, .rightMouseDown, .keyDown, .scrollWheel]
            .map { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) }.min() ?? 0
    }

    private var pillShownForBarDrag = false

    /// Command-dragging a menu bar item opens the pill, so the item can be
    /// dropped into it.
    private func barDrag(_ drag: MenuBarClickMonitor.BarDrag) {
        switch drag {
        case .began:
            guard quitState == .running, !preferences.isPaused, !enclosure.agentSessionActive else { return }
            pillShownForBarDrag = true
            pill.show(groups: enclosure.pillGroups, focus: false)
        case .moved(let point):
            if pillShownForBarDrag { pill.showDrop(at: point) }
        case .ended(let slot, let item, let point):
            guard pillShownForBarDrag else { return }
            pillShownForBarDrag = false
            let position = pill.dropPosition(at: point)
            pill.hide()
            if let position { hideFromBar(slot: slot, element: item, before: position?.groupID) }
            else { slot.cancel() }
        }
    }

    /// Hides the dragged menu bar item, in the pill before `before`. The item
    /// is the slot read at the press, else the one whose element was pressed.
    private func hideFromBar(slot slotRead: Task<String?, Never>, element: AXUIElement?, before: String?) {
        enclosure.perform { [self] in
            try await enclosure.endReveal()
            let slotID = await slotRead.value
            var contents = try await enclosure.settingsContents(using: .unread)
            let pressed = Array(sequence(first: element) { $0.flatMap { AX.element($0, "AXParent") } }.prefix(3).compactMap { $0 })
            func dragged() -> SettingsItem? {
                if let slotID, let item = contents.items.first(where: { $0.id == slotID }) { return item }
                var slot = contents.slots.first { slot in pressed.contains { CFEqual($0, slot.item.element) } }
                // Otherwise the app's only item.
                if slot == nil, let pid = pressed.first.map(AX.pid) {
                    let own = contents.slots.filter { AX.pid($0.item.element) == pid }
                    if own.count == 1 { slot = own[0] }
                }
                return slot.flatMap { slot in contents.items.first { $0.id == slot.id } }
            }
            guard var item = dragged() else {
                let pid = pressed.first.map(AX.pid) ?? 0
                Diagnostics.log("Drop into pill: no item for slot \(slotID ?? "nil"), pressed pid \(pid) \(pressed.first.map { AX.string($0, "AXTitle") } ?? "nil"); slots \(contents.slots.map { "\($0.id)/\(AX.pid($0.item.element))" }); items \(contents.items.map(\.id))")
                throw BarError("Enclosure Bar couldn’t tell which item was dragged. Try again, or use Settings.")
            }
            // Whether a macOS item can be hidden depends on its System Settings switch.
            if item.lockReason != nil, item.groupID.hasPrefix("com.apple.") {
                contents = try await enclosure.settingsContents()
                item = dragged() ?? item
            }
            if let reason = item.lockReason { throw BarError("\(item.name): \(reason)") }
            guard !contents.hiddenGroups.contains(item.groupID) else { return }
            var hidden = contents.hiddenGroups
            hidden.insert(item.groupID, at: before.flatMap { hidden.firstIndex(of: $0) } ?? hidden.count)
            let onBar = Set(contents.slots.map(\.id))
            let shown = contents.items.filter { !hidden.contains($0.groupID) && onBar.contains($0.id) }.map(\.id)
            _ = try await enclosure.apply(SettingsChoice(hiddenGroups: hidden, shown: shown, moved: []), to: contents)
            settings?.queueAppRefresh()
        }
    }

    /// Moves an app within the pill. The pill stays open to show the new order.
    private func reorderPill(_ entry: PillEntry, before: PillEntry?) {
        enclosure.perform { [self] in
            enclosure.moveHidden(entry.groupID, before: before?.groupID)
            pill.refresh(groups: enclosure.pillGroups)
            settings?.queueAppRefresh()
        }
    }

    /// Shows an app dragged out of the pill, placed where it was dropped.
    private func showOnBar(_ entry: PillEntry, at point: CGPoint) {
        pill.hide()
        guard quitState == .running, !preferences.isPaused else { return }
        enclosure.perform { [self] in
            try await enclosure.endReveal()
            // Only the dropped app's switch matters, and `apply` reads it if needed.
            let contents = try await enclosure.settingsContents(using: .unread)
            let moving = contents.items.filter { $0.groupID == entry.groupID }
            guard !moving.isEmpty else { throw BarError("\(entry.name) is no longer available.") }
            if let reason = moving.lazy.compactMap(\.lockReason).first { throw BarError(reason) }
            let hidden = Set(contents.hiddenGroups)
            let onBar = Set(contents.slots.map(\.id))
            var shown = contents.items.filter { !hidden.contains($0.groupID) && onBar.contains($0.id) }.map(\.id)
            let x = Dictionary(contents.slots.map { ($0.id, $0.rect.midX) }, uniquingKeysWith: { first, _ in first })
            let index = PillDrag.anchor(in: contents.slots, at: point).flatMap { anchor in
                shown.firstIndex { x[$0, default: 0] >= anchor.rect.midX }
            } ?? shown.firstIndex { SettingsItem.pinnedGroups.contains($0) } ?? shown.count
            shown.insert(contentsOf: moving.map(\.id), at: index)
            let choice = SettingsChoice(hiddenGroups: contents.hiddenGroups.filter { $0 != entry.groupID },
                                        shown: shown, moved: Set(moving.map(\.id)))
            _ = try await enclosure.apply(choice, to: contents)
            settings?.queueAppRefresh()
        }
    }

    @objc private func openAgents() { showSettings(agentsFirst: true) }

    @objc private func openSettings() { showSettings(agentsFirst: false) }

    private func showSettings(agentsFirst: Bool) {
        guard !enclosure.agentSessionActive, quitState == .running else { return }
        pill.hide()
        if let settings {
            if agentsFirst { settings.selectAgents() }
            settings.bringForward()
            return
        }
        if !agentsFirst && OnboardingWindow.isNeeded { showOnboarding(); return }
        let start = ProcessInfo.processInfo.systemUptime
        let window = preparedSettings ?? SettingsWindow()
        preparedSettings = nil
        settings = window
        if agentsFirst { window.selectAgents() }
        window.show(cached: cachedSettings, diagnostics: { await self.enclosure.diagnosticsReport() })
        Diagnostics.duration("Settings window shown", since: start)
        if agentsFirst {
            // Managing local files is independent of Accessibility and live inventory.
            window.cancelOpening = { [weak self] in
                self?.settings = nil
                self?.handleDeferredWork()
                Task { self?.prepareSettings() }
            }
            window.whenMenuBarSelected { [weak self, weak window] in
                guard let self, let window else { return }
                if OnboardingWindow.isNeeded { window.finish(); showOnboarding(); return }
                loadMenuBarSettings(window, start: ProcessInfo.processInfo.systemUptime)
            }
        } else {
            loadMenuBarSettings(window, start: start)
        }
    }

    private func loadMenuBarSettings(_ window: SettingsWindow, start: TimeInterval) {
        applySavedChoicesIfPending()
        watchBarWhileVisible()
        let opening = Task {
            try await enclosure.gate.run {
                try Task.checkCancellation()
                try await enclosure.endReveal()
                return try await enclosure.settingsContents()
            }
        }
        window.cancelOpening = { [weak self] in
            opening.cancel()
            self?.settings = nil
        }
        Task { [window] in
            defer {
                window.dismiss()
                if settings === window { settings = nil }
                handleDeferredWork()
                Task { prepareSettings() }
            }
            do {
                var contents = try await opening.value
                window.cancelOpening = nil
                guard !opening.isCancelled, quitState == .running else { return }
                enclosure.store.hasOnboarded = true
                Diagnostics.duration("Settings live inventory ready", since: start)
                defer {
                    cachedSettings = window.cachedContents()
                    let display = window.cachedContents(copyIcons: true)
                    let prior = cacheWrite
                    cacheWrite = Task.detached(priority: .utility) {
                        await prior?.value
                        try? SettingsRowCache(display).write()
                    }
                }
                try await window.run(contents, apply: { choice in
                    try await self.enclosure.gate.run {
                        guard !self.enclosure.agentSessionActive else { throw BarError("End the test session to change Settings.") }
                        try await self.enclosure.endReveal()
                        return try await self.enclosure.apply(choice, to: contents)
                    }
                }, reload: {
                    contents = try await self.enclosure.gate.run {
                        try await self.enclosure.settingsContents(using: contents.index)
                    }
                    return contents
                }, previews: { contents, update in
                    await self.enclosure.loadPreviews(for: contents, update: update)
                    guard !Task.isCancelled else { return }
                    self.enclosure.fetchMissingPreviews { [weak window] in window?.wantsPreviews == true }
                })
            } catch {
                if !opening.isCancelled { present(error) }
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openSettings()
        return false
    }

    private func runningAppsChanged(launched: [String], quit: Bool) {
        if enclosure.agentSessionActive { agents.appsChanged(); return }
        for id in launched { enclosure.appLaunched(id) }
        settings?.appsChanged(launched: launched, quit: quit)
        pill.refresh(groups: enclosure.pillGroups)
        if !launched.isEmpty, pill.isVisible {
            schedulePillPreviews()
        }
        refreshRuntimeRule()
    }

    private func refreshRuntimeRule() {
        guard enclosure.hasRuntimeRule, quitState != .restoring else { return }
        if enclosure.gate.isBusy { runtimeRuleStale = true; return }
        enclosure.perform { [enclosure] in try await enclosure.refreshRuntimeRule() }
    }

    private func handleDeferredWork() {
        guard !enclosure.gate.isBusy, quitState != .restoring else { return }
        if quitState == .waitingForWork {
            if settings == nil {
                quitState = .running
                // Terminating can wait on main-actor work (restoring the menu bar),
                // so it must not run inside a main-queue job like this one.
                NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0)
            }
        } else if runtimeRuleStale {
            runtimeRuleStale = false
            refreshRuntimeRule()
        }
    }

    private func present(_ error: Error) {
        Diagnostics.log("Error: \(error.localizedDescription)")
        if OnboardingWindow.isNeeded { showOnboarding(); return }
        // Not from inside this task: a modal loop there holds the main queue, so
        // main-actor work (opening, quitting) would wait for OK, and a Quit
        // that waits for that work would lock the alert.
        RunLoop.main.perform(inModes: [.default]) {
            let alert = NSAlert()
            alert.messageText = "Enclosure Bar"
            alert.informativeText = error.localizedDescription
            alert.addButton(withTitle: "OK")
            EBActivateApp()
            alert.runModal()
        }
    }

    @objc private func quit() { NSApp.terminate(nil) }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if quitState == .restoring { return .terminateLater }
        if enclosure.gate.isBusy || settings != nil {
            quitState = .waitingForWork
            settings?.finish()
            return .terminateCancel
        }
        guard enclosure.hasChangesToRestore || enclosure.agentSessionActive, enclosure.gate.claimIfIdle() else { return .terminateNow }
        quitState = .restoring
        pill.hide()
        Task {
            do {
                if enclosure.agentSessionActive {
                    let result = try await agents.end()
                    guard agents.session == nil else { throw BarError("Session restoration is pending: \(result)") }
                }
                try await enclosure.restoreAll()
                await MenuSettings.returnNow()
                sender.reply(toApplicationShouldTerminate: true)
            } catch {
                present(error)
                quitState = .running
                enclosure.gate.release()
                sender.reply(toApplicationShouldTerminate: false)
            }
        }
        return .terminateLater
    }
}
