import AppKit
import SwiftUI

/// Presents Settings and feeds its edits, one at a time, to the engine.
@MainActor
final class SettingsWindow: NSObject, NSWindowDelegate {
    private let model = SettingsModel()
    private var window: NSWindow?

    /// Shows the window and processes edits until it closes.
    func run(_ contents: SettingsContents,
             apply: (SettingsChoice) async throws -> [String],
             reload: () async throws -> SettingsContents,
             diagnostics: @escaping () async -> String) async throws {
        let window = makeWindow()
        self.window = window
        model.onDone = { [weak window] in window?.orderOut(nil) }
        model.makeDiagnostics = diagnostics
        model.maxWidth = max(640, (NSScreen.main?.visibleFrame.width ?? 1280) - 80)
        model.refreshPermissions()
        model.load(contents)
        window.center()
        bringForward()
        defer {
            window.orderOut(nil)
            self.window = nil
        }

        // Edits are consumed in order, even after the window closes, so the
        // last change always finishes.
        for await event in model.events.stream {
            switch event {
            case .refreshPreviews:
                guard !model.isClosing else { continue }
                do { model.updateIcons(from: try await reload()) } catch { model.showError(error.localizedDescription) }

            case .reloadRows:
                guard !model.isClosing, model.pending == 0 else { continue }
                // Give the menu bar a moment to add or remove the item.
                try? await Task.sleep(for: .milliseconds(600))
                do { model.load(try await reload()) } catch { model.showError(error.localizedDescription) }

            case let .edit(generation, choice):
                guard generation == model.generation else { continue }
                // Reordering drags items in the menu bar, which takes focus away
                // from this app; a normal window would drop behind other apps'
                // windows until the move ends. Float it meanwhile, then give
                // focus back.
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

    private func makeWindow() -> NSWindow {
        let controller = NSHostingController(rootView: SettingsView(model: model))
        controller.sizingOptions = [.preferredContentSize]
        let window = NSWindow(contentViewController: controller)
        window.title = "Enclosure Bar"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.delegate = self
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
