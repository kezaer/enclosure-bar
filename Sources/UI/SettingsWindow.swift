import AppKit
import SwiftUI

@MainActor
final class SettingsWindow: NSObject, NSWindowDelegate {
    private let model = SettingsModel()
    private var window: NSWindow?
    private var previewTask: Task<Void, Never>?

    var cancelOpening: (() -> Void)?

    func show(cached: SettingsContents?, diagnostics: @escaping () async -> String) {
        let window = Self.makeWindow(model: model)
        window.delegate = self
        self.window = window
        model.onDone = { [weak self, weak window] in
            self?.cancelOpening?()
            self?.previewTask?.cancel()
            window?.orderOut(nil)
            if let self { DockPresence.hide(for: self) }
        }
        model.maxWidth = max(UILayout.Settings.minWidth, (NSScreen.main?.visibleFrame.width ?? 1280) - 80)
        model.makeDiagnostics = diagnostics
        model.refreshPermissions()
        if let cached { model.load(cached) }
        model.isReloading = true
        window.centerOnActiveScreen()
        DockPresence.show(for: self)
        bringForward()
    }

    func dismiss() {
        previewTask?.cancel()
        window?.orderOut(nil)
        DockPresence.hide(for: self)
    }

    var wantsPreviews: Bool { !model.isClosing && model.pending == 0 }

    func appsChanged(launched: [String], quit: Bool) {
        model.appsChanged(launched: launched, quit: quit)
    }

    func refreshHiddenIcons(from groups: [Group]) {
        for group in groups {
            for glyph in group.glyphs where glyph.snapshot != nil {
                let id = group.glyphs.count > 1 ? group.id + "|" + glyph.itemID : group.id
                if model.hidden.contains(id) { model.updateIcon(IconRenderer.icon(for: group, glyph: glyph), for: id) }
            }
        }
    }

    func cachedContents() -> SettingsContents {
        let rows = (model.shown + model.hidden).compactMap(model.item)
        var seen = Set<String>()
        let hidden = model.hidden.compactMap { model.item($0)?.groupID }.filter { seen.insert($0).inserted }
        return SettingsContents(items: rows, groups: [:], hiddenGroups: hidden, index: .unread)
    }

    func run(_ contents: SettingsContents,
             apply: (SettingsChoice) async throws -> [String],
             reload: () async throws -> SettingsContents,
             previews: @escaping (SettingsContents, @escaping (String, NSImage) -> Void) async -> Void) async throws {
        guard let window, !model.isClosing else { return }
        model.isReloading = false
        func refreshIcons(_ contents: SettingsContents) {
            previewTask?.cancel()
            previewTask = Task { [model] in
                await previews(contents) { id, icon in
                    guard !Task.isCancelled else { return }
                    model.updateIcon(icon, for: id)
                }
            }
        }
        model.load(contents)
        refreshIcons(contents)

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
                guard !model.isClosing, model.pending == 0 else { continue }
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
                    guard model.pending == 0, model.drag == nil else { continue }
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

    static func makeWindow(model: SettingsModel) -> NSWindow {
        let controller = NSHostingController(rootView: SettingsView(model: model))
        controller.sizingOptions = [.preferredContentSize]
        let window = NSWindow(contentViewController: controller)
        window.title = "Enclosure Bar"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        return window
    }

    func bringForward() {
        guard !model.isClosing else { return }
        EBActivateApp()
        window?.makeKeyAndOrderFront(nil)
    }

    func finish() { model.finish() }

    func windowDidBecomeKey(_ notification: Notification) { model.refreshPermissions() }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        model.finish()
        return false
    }
}
