import AppKit
import SwiftUI

@MainActor
final class SettingsWindow: NSObject, NSWindowDelegate {
    private let model = SettingsModel()
    private var window: NSWindow?

    func run(_ contents: SettingsContents,
             apply: (SettingsChoice) async throws -> [String],
             reload: () async throws -> SettingsContents,
             diagnostics: @escaping () async -> String) async throws {
        let window = Self.makeWindow(model: model)
        window.delegate = self
        self.window = window
        model.onDone = { [weak self, weak window] in
            window?.orderOut(nil)
            if let self { DockPresence.hide(for: self) }
        }
        model.makeDiagnostics = diagnostics
        model.maxWidth = max(UILayout.Settings.minWidth, (NSScreen.main?.visibleFrame.width ?? 1280) - 80)
        model.refreshPermissions()
        model.load(contents)
        window.centerOnActiveScreen()
        DockPresence.show(for: self)
        bringForward()
        defer {
            window.orderOut(nil)
            self.window = nil
            DockPresence.hide(for: self)
        }

        for await event in model.events.stream {
            switch event {
            case .refreshPreviews:
                guard !model.isClosing else { continue }
                do { model.updateIcons(from: try await reload()) } catch { model.showError(error.localizedDescription) }

            case let .reloadRows(isSettled):
                guard !model.isClosing, model.pending == 0 else { continue }
                do {
                    var contents = try await reload()
                    for _ in 0..<20 where !isSettled(contents) {
                        try await Task.sleep(for: .milliseconds(100))
                        contents = try await reload()
                    }
                    model.load(contents)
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
                    model.load(try await reload())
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
