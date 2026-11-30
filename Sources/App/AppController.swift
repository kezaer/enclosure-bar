import AppKit

/// Wires the status item, pill, settings window and app lifecycle to the engine.
@MainActor
final class AppController: NSObject, NSApplicationDelegate {
    private let enclosure = Enclosure()
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let preferences = Preferences.shared
    private let menu = NSMenu()
    private lazy var pill = PillPanel(
        open: { [weak self] entry in self?.open(entry) },
        openSettings: { [weak self] in self?.openSettings() })
    private var settings: SettingsWindow?
    private var onboarding: OnboardingWindow?
    /// Launch skipped applying the saved choices for lack of Accessibility.
    private var savedChoicesPending = false
    private var hotKey: HotKey?
    private var barClicks: MenuBarClickMonitor?
    private let capture = CaptureMonitor()
    private var ruleSuspendedForCapture = false

    /// Running apps changed while the gate was busy; refresh the runtime rule afterwards.
    private var appsChanged = false
    private var runningAppsObservation: NSKeyValueObservation?
    /// Quit was requested while work was in progress; quit once it drains.
    private var quitRequested = false { didSet { updateStopping() } }
    /// Restoring the menu bar before terminating.
    private var quitting = false { didSet { updateStopping() } }

    private func updateStopping() { enclosure.isStopping = quitRequested || quitting }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if Relocation.offerMoveToApplications() { return }
        _ = Updater.shared
        AXUIElementSetMessagingTimeout(AX.system, 0.45)
        configureStatusItem()

        enclosure.onError = { [weak self] in self?.present($0) }
        enclosure.onGlyphsChanged = { [weak self] in
            guard let self else { return }
            pill.refresh(groups: enclosure.groups)
        }
        enclosure.gate.onIdle = { [weak self] in
            self?.handleDeferredWork()
            self?.updateCaptureMonitor()
        }
        capture.onChange = { [weak self] capturing in self?.captureChanged(capturing) }

        hotKey = HotKey.optionSpace { [weak self] in self?.togglePill() }
        if hotKey == nil { statusItem.button?.toolTip = "Enclosure Bar — ⌥Space is in use by another app" }

        // Watch the running apps list rather than the launch notifications:
        // those skip menu-bar-only apps, which would then stay off the allow-list
        // (hidden) after launching while the rule is active.
        runningAppsObservation = NSWorkspace.shared.observe(\.runningApplications, options: [.new, .old]) { [weak self] _, change in
            let launched = (change.newValue ?? []).compactMap(\.bundleIdentifier)
            let changed = !launched.isEmpty || !(change.oldValue ?? []).isEmpty
            Task { @MainActor in
                guard let self, changed else { return }
                self.runningAppsChanged(launched: launched)
            }
        }
        barClicks = MenuBarClickMonitor(open: { [weak self] in self?.togglePill() },
                                        dismiss: { [weak self] in self?.pill.hide() })

        if OnboardingWindow.isNeeded {
            savedChoicesPending = !enclosure.groups.isEmpty
            showOnboarding()
        } else if !enclosure.groups.isEmpty {
            enclosure.perform { [enclosure] in try await enclosure.applySaved() }
        } else if !enclosure.store.hasOnboarded {
            openSettings()
        }
    }

    /// Lists the permissions to grant; once Accessibility is allowed, applies
    /// any saved choices and opens Settings.
    private func showOnboarding() {
        let window = onboarding ?? OnboardingWindow()
        onboarding = window
        window.show { [weak self] in
            guard let self else { return }
            onboarding = nil
            openSettings()
        }
    }

    /// Applies the saved choices launch had to skip, once Accessibility is allowed.
    private func applySavedChoicesIfPending() {
        guard savedChoicesPending, Permissions.accessibility else { return }
        savedChoicesPending = false
        enclosure.perform { [enclosure] in try await enclosure.applySaved() }
    }

    private func configureStatusItem() {
        statusItem.autosaveName = "Enclosure"
        guard let button = statusItem.button else { return }
        button.toolTip = "Enclosure Bar — click to open, right-click for options"
        button.target = self
        button.action = #selector(statusItemClicked)
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button.imagePosition = .imageOnly

        menu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",").target = self
        menu.addItem(withTitle: "Check for Updates…", action: #selector(checkForUpdates), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Hide Menu Bar Icon", action: #selector(hideStatusIcon), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Enclosure Bar", action: #selector(quit), keyEquivalent: "q").target = self

        preferences.onChange = { [weak self] in self?.applyPreferences() }
        applyPreferences()
    }

    /// Watches the microphone and camera only while a hiding rule could hide
    /// macOS's recording indicator.
    private func updateCaptureMonitor() {
        capture.setRunning(preferences.revealsDuringCapture && enclosure.hasRuntimeRule)
        captureChanged(capture.isCapturing)
    }

    /// Only acts on a change, so the gate's idle callback can't loop.
    private func captureChanged(_ capturing: Bool) {
        let suspend = capturing && preferences.revealsDuringCapture
        guard suspend != ruleSuspendedForCapture else { return }
        ruleSuspendedForCapture = suspend
        enclosure.perform { [enclosure] in try await enclosure.setCaptureActive(suspend) }
    }

    private func applyPreferences() {
        updateCaptureMonitor()
        statusItem.button?.image = preferences.iconStyle.image
        statusItem.length = preferences.iconStyle.itemLength
        statusItem.isVisible = preferences.showsStatusIcon
    }

    @objc private func checkForUpdates() { Updater.shared.checkForUpdates() }

    @objc private func hideStatusIcon() {
        preferences.showsStatusIcon = false
        let skipKey = "SkipHiddenIconNotice"
        guard !UserDefaults.standard.bool(forKey: skipKey) else { return }
        let alert = NSAlert()
        alert.messageText = "Menu Bar Icon Hidden"
        alert.informativeText = "Open Enclosure Bar by clicking an empty spot in the menu bar or pressing ⌥Space. To show the icon again, click the settings button at the end of Enclosure Bar and turn on Menu bar icon."
        alert.addButton(withTitle: "OK")
        alert.showsSuppressionButton = true
        EBActivateApp()
        alert.runModal()
        if alert.suppressionButton?.state == .on { UserDefaults.standard.set(true, forKey: skipKey) }
    }

    // MARK: Pill

    @objc private func statusItemClicked() {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            pill.hide()
            if let button = statusItem.button { menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -3), in: button) }
        } else {
            togglePill()
        }
    }

    private func togglePill() {
        guard !quitting, !quitRequested else { return }
        if pill.isVisible { pill.hide(); return }
        if enclosure.groups.isEmpty || OnboardingWindow.isNeeded { openSettings(); return }
        applySavedChoicesIfPending()
        pill.show(groups: enclosure.groups)
        enclosure.fetchMissingPreviews { [weak self] in self?.pill.isVisible == true }
    }

    private func open(_ entry: PillEntry) {
        pill.hide()
        enclosure.perform { [enclosure] in
            try await enclosure.open(groupID: entry.groupID, glyphIndex: entry.glyphIndex)
        }
    }

    // MARK: Settings

    @objc private func openSettings() {
        pill.hide()
        if let settings { settings.bringForward(); return }
        guard !quitting, !quitRequested else { return }
        if OnboardingWindow.isNeeded { showOnboarding(); return }
        applySavedChoicesIfPending()
        let window = SettingsWindow()
        settings = window
        Task {
            defer {
                settings = nil
                handleDeferredWork()
            }
            do {
                var contents = try await enclosure.gate.run {
                    try await enclosure.endReveal()
                    return try await enclosure.settingsContents()
                }
                guard !quitRequested else { return }
                enclosure.store.hasOnboarded = true
                try await window.run(contents, apply: { choice in
                    try await self.enclosure.gate.run {
                        try await self.enclosure.endReveal()
                        return try await self.enclosure.apply(choice, to: contents)
                    }
                }, reload: {
                    contents = try await self.enclosure.gate.run {
                        try await self.enclosure.settingsContents(using: contents.index)
                    }
                    return contents
                }, diagnostics: { await self.enclosure.diagnosticsReport() })
            } catch {
                present(error)
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openSettings()
        return false
    }

    // MARK: Running apps

    private func runningAppsChanged(launched: [String]) {
        for id in launched { enclosure.appLaunched(id) }
        if !launched.isEmpty, pill.isVisible {
            enclosure.fetchMissingPreviews { [weak self] in self?.pill.isVisible == true }
        }
        refreshRuntimeRule()
    }

    private func refreshRuntimeRule() {
        guard enclosure.hasRuntimeRule, !quitting else { return }
        if enclosure.gate.isBusy { appsChanged = true; return }
        enclosure.perform { [enclosure] in try await enclosure.refreshRuntimeRule() }
    }

    private func handleDeferredWork() {
        guard !enclosure.gate.isBusy, !quitting else { return }
        if quitRequested {
            if settings == nil {
                quitRequested = false
                // Terminating can wait on main-actor work (restoring the menu bar),
                // so it must not run inside a main-queue job like this one.
                NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0)
            }
        } else if appsChanged {
            appsChanged = false
            refreshRuntimeRule()
        }
    }

    // MARK: Errors

    private func present(_ error: Error) {
        Diagnostics.log("Error: \(error.localizedDescription)")
        // Without Accessibility the fix is granting it, not an error message.
        if OnboardingWindow.isNeeded { showOnboarding(); return }
        let alert = NSAlert()
        alert.messageText = "Enclosure Bar"
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: "OK")
        EBActivateApp()
        alert.runModal()
    }

    // MARK: Quitting

    @objc private func quit() { NSApp.terminate(nil) }

    /// Every hidden item is shown again before the app exits.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if quitting { return .terminateLater }
        if enclosure.gate.isBusy || settings != nil {
            quitRequested = true
            settings?.finish()
            return .terminateCancel
        }
        guard enclosure.hasOwnedChanges, enclosure.gate.hold() else { return .terminateNow }
        quitting = true
        pill.hide()
        Task {
            do {
                try await enclosure.restoreAll()
                sender.reply(toApplicationShouldTerminate: true)
            } catch {
                present(error)
                quitting = false
                enclosure.gate.release()
                sender.reply(toApplicationShouldTerminate: false)
            }
        }
        return .terminateLater
    }
}
