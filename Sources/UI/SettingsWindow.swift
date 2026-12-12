import AppKit
import SwiftUI

@MainActor
final class SettingsWindow: NSObject, NSWindowDelegate {
    private let model = SettingsModel()
    private var window: NSWindow?
    private var preparedArea: CGRect?
    private var previewTask: Task<Void, Never>?
    /// Where the window's center and top edge belong, and its size then.
    private var anchor: (midX: CGFloat, top: CGFloat, size: NSSize)?
    private var placedOrigin: NSPoint?

    private var appChangesTask: Task<Void, Never>?
    private var waitingForApps = Set<String>()

    var cancelOpening: (() -> Void)?

    func prepare(cached: SettingsContents?) {
        guard window == nil else { return }
        model.isReloading = true
        if let cached { model.loadPreview(cached) }
        model.maxWidth = max(UILayout.Settings.minWidth, (NSScreen.main?.visibleFrame.width ?? 1280) - 80)
        model.refreshPermissions()
        let window = Self.makeWindow(model: model)
        window.delegate = self
        self.window = window
        window.centerOnActiveScreen()
        preparedArea = NSScreen.main?.visibleFrame
        window.displayIfNeeded()
    }

    func show(cached: SettingsContents?, diagnostics: @escaping () async -> String) {
        prepare(cached: cached)
        guard let window else { return }
        model.onDone = { [weak self, weak window] in
            if self?.model.pending == 0 { self?.cancelOpening?() }
            self?.previewTask?.cancel()
            window?.orderOut(nil)
            if let self { DockPresence.hide(for: self) }
        }
        model.maxWidth = max(UILayout.Settings.minWidth, (NSScreen.main?.visibleFrame.width ?? 1280) - 80)
        model.makeDiagnostics = diagnostics
        if preparedArea != NSScreen.main?.visibleFrame { window.centerOnActiveScreen() }
        DockPresence.show(for: self)
        bringForward()
    }

    func whenMenuBarSelected(_ handler: @escaping () -> Void) { model.onMenuBarSelected = handler }
    func selectAgents() { model.showsAgents = true }

    func dismiss() {
        model.cancelDrag()
        appChangesTask?.cancel()
        deferredRefresh?.cancel()
        previewTask?.cancel()
        window?.orderOut(nil)
        DockPresence.hide(for: self)
    }


    func appsChanged(launched: [String], quit: Bool) {
        let known = Set(model.items.values.map(\.groupID))
        let new = Set(launched).subtracting(known)
        guard !model.isClosing, !new.isEmpty || quit else { return }
        waitingForApps.formUnion(new)
        appChangesTask?.cancel()
        if quit { queueAppRefresh() }
        appChangesTask = Task {
            let deadline = ProcessInfo.processInfo.systemUptime + 5
            while !waitingForApps.isEmpty, !Task.isCancelled {
                let targets = waitingForApps
                let arrived = await Task.detached(priority: .utility) {
                    var found = Set((try? Inventory.read(owners: targets))?.keys.map { $0 } ?? [])
                    for id in targets.subtracting(found) {
                        if NSRunningApplication.runningApplications(withBundleIdentifier: id).contains(where: { Inventory.nativeExtras(of: $0) != nil }) {
                            found.insert(id)
                        }
                    }
                    return found
                }.value
                guard !Task.isCancelled, !model.isClosing else { return }
                if !arrived.isEmpty {
                    waitingForApps.subtract(arrived)
                    queueAppRefresh()
                }
                if ProcessInfo.processInfo.systemUptime >= deadline {
                    waitingForApps.removeAll()
                    break
                }
                if !waitingForApps.isEmpty { try? await Task.sleep(for: .milliseconds(200)) }
            }
        }
    }

    func queueAppRefresh() {
        model.events.continuation.yield(.reloadRows(quiet: true, attempts: 0) { _ in true })
    }

    func refreshHiddenIcons(from groups: [Group]) {
        for group in groups {
            for glyph in group.glyphs where glyph.snapshot != nil {
                let id = group.glyphs.count > 1 ? group.id + "|" + glyph.itemID : group.id
                if model.hidden.contains(id) { model.updateIcon(IconRenderer.icon(for: group, glyph: glyph), for: id) }
            }
        }
    }

    func cachedContents(copyIcons: Bool = false) -> SettingsContents {
        let rows = (model.shown + model.hidden).compactMap { id -> SettingsItem? in
            guard var item = model.item(id) else { return nil }
            // The thumbnail writer draws these on a background thread.
            if copyIcons { item.icon = item.icon.copy() as! NSImage }
            return item
        }
        var seen = Set<String>()
        let hidden = model.hidden.compactMap { model.item($0)?.groupID }.filter { seen.insert($0).inserted }
        return SettingsContents(items: rows, groups: [:], hiddenGroups: hidden, index: .unread)
    }

    func run(_ contents: SettingsContents,
             apply: (SettingsChoice) async throws -> [String],
             reload: () async throws -> SettingsContents,
             previews: @escaping (SettingsContents, @escaping (String, NSImage) -> Void) async -> Void) async throws {
        guard let window, !model.isClosing || model.pending > 0 else { return }
        func refreshIcons(_ contents: SettingsContents) {
            previewTask?.cancel()
            previewTask = Task { [model] in
                await previews(contents) { id, icon in
                    guard !Task.isCancelled else { return }
                    model.updateIcon(icon, for: id)
                }
            }
        }
        model.reconcile(contents)
        if !model.isClosing { refreshIcons(contents) }

        for await event in model.events.stream {
            switch event {
            case .refreshPreviews:
                guard !model.isClosing else { continue }
                do {
                    let contents = try await reload()
                    model.updateIcons(from: contents)
                    refreshIcons(contents)
                } catch { model.showError(error.localizedDescription) }

            case let .reloadRows(quiet, attempts, isSettled):
                guard !model.isClosing else { continue }
                if quiet, model.pending > 0 || model.drag != nil {
                    refreshAfterInteraction()
                    continue
                }
                guard model.pending == 0 else { continue }
                if !quiet { model.isReloading = true }
                defer { if !quiet { model.isReloading = false } }
                do {
                    var contents = try await reload()
                    for _ in 0..<attempts where !isSettled(contents) {
                        // A quiet wait for a launched app's item yields to the user's edits.
                        if quiet && (model.pending > 0 || model.drag != nil || model.isClosing) { break }
                        try await Task.sleep(for: .milliseconds(quiet ? 200 : 100))
                        contents = try await reload()
                    }
                    // Don't pull rows out from under an edit or a drag started meanwhile.
                    guard model.pending == 0, model.drag == nil else {
                        if quiet { refreshAfterInteraction() }
                        continue
                    }
                    model.load(contents)
                    refreshIcons(contents)
                } catch {
                    model.showError(error.localizedDescription)
                }

            case let .edit(generation, choice):
                guard generation == model.generation else { continue }
                // Reordering drags items in the menu bar, which takes focus away
                // from this app; a normal window would drop behind other apps'
                // windows until the move ends.
                let wasActive = NSApp.isActive && window.isKeyWindow
                window.level = .floating
                defer {
                    window.level = .normal
                    if wasActive && !NSApp.isActive { bringForward() }
                }
                do {
                    model.editSucceeded(nativeOrder: try await apply(choice))
                } catch {
                    Diagnostics.log("Edit failed: \(error.localizedDescription)")
                    if model.isClosing { throw error }
                    model.editFailed(error)
                    model.isReloading = true
                    defer { model.isReloading = false }
                    let contents = try await reload()
                    model.load(contents)
                    refreshIcons(contents)
                    if model.isClosing { throw error }
                }
            }
        }
    }

    private var deferredRefresh: Task<Void, Never>?

    private func refreshAfterInteraction() {
        guard deferredRefresh == nil else { return }
        deferredRefresh = Task {
            defer { deferredRefresh = nil }
            while model.pending > 0 || model.drag != nil {
                guard !model.isClosing, !Task.isCancelled else { return }
                try? await Task.sleep(for: .milliseconds(80))
            }
            if !model.isClosing { queueAppRefresh() }
        }
    }

    static func makeWindow(model: SettingsModel) -> NSWindow {
        let controller = NSHostingController(rootView: SettingsView(model: model))
        controller.sizingOptions = [.preferredContentSize]
        let window = NSWindow(contentViewController: controller)
        window.title = "Enclosure Bar"
        window.styleMask = [.titled, .closable]
        window.animationBehavior = .none
        window.isReleasedWhenClosed = false
        model.outsidePointer = { [weak window] in
            guard let window else { return nil }
            let point: NSPoint
            if let event = NSApp.currentEvent, event.window === window,
               event.type == .leftMouseDragged || event.type == .leftMouseUp {
                point = window.convertPoint(toScreen: event.locationInWindow)
            } else {
                point = NSEvent.mouseLocation
            }
            return window.frame.contains(point) ? nil : point
        }
        return window
    }

    func bringForward() {
        guard !model.isClosing else { return }
        EBActivateApp()
        window?.makeKeyAndOrderFront(nil)
    }

    func finish() { model.finish() }

    /// Switching sections resizes the window to fit, which AppKit anchors at
    /// the top-left corner. Keep the horizontal center and the top edge
    /// instead, so a centered window stays centered and the tabs stay put.
    /// The anchor only follows the user's own moves: deriving it from each
    /// pixel-aligned frame would walk the window sideways.
    func windowDidMove(_ notification: Notification) {
        guard let frame = window?.frame else { return }
        // A resize in progress, or the origin set below.
        if frame.size != anchor?.size { return }
        if let placed = placedOrigin, abs(placed.x - frame.minX) <= 1, abs(placed.y - frame.minY) <= 1 { return }
        anchor = (frame.midX, frame.maxY, frame.size)
    }

    func windowDidResize(_ notification: Notification) {
        guard let window else { return }
        var frame = window.frame
        guard let old = anchor else { anchor = (frame.midX, frame.maxY, frame.size); return }
        anchor?.size = frame.size
        guard old.size != frame.size else { return }
        frame.origin = NSPoint(x: old.midX - frame.width / 2, y: old.top - frame.height)
        if let area = (window.screen ?? NSScreen.main)?.visibleFrame {
            frame.origin.x = min(max(frame.origin.x, area.minX), max(area.minX, area.maxX - frame.width))
            frame.origin.y = min(max(frame.origin.y, area.minY), max(area.minY, area.maxY - frame.height))
        }
        placedOrigin = frame.origin
        window.setFrameOrigin(frame.origin)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        Task { if !model.isClosing { model.refreshPermissions() } }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        model.finish()
        return false
    }
}
