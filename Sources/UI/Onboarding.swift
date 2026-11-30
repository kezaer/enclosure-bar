import AppKit
import SwiftUI

/// The permissions Enclosure Bar asks for, re-read while the window is open
/// because they are granted in System Settings.
@MainActor @Observable
final class PermissionsModel {
    private(set) var accessibility = AXIsProcessTrusted()
    private(set) var screenCapture = CGPreflightScreenCaptureAccess()
    private var askedForAccessibility = false
    var onAccessibilityGranted: () -> Void = {}

    func refresh() {
        let wasTrusted = accessibility
        accessibility = AXIsProcessTrusted()
        screenCapture = CGPreflightScreenCaptureAccess()
        if accessibility && !wasTrusted { onAccessibilityGranted() }
    }

    /// The first request adds Enclosure Bar to the list in System Settings and
    /// shows macOS's own prompt; later ones open the list directly.
    func requestAccessibility() {
        if askedForAccessibility {
            open("Privacy_Accessibility")
        } else {
            askedForAccessibility = true
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            if !AXIsProcessTrustedWithOptions(options) { open("Privacy_Accessibility") }
        }
    }

    func requestScreenCapture() {
        if !CGRequestScreenCaptureAccess() { open("Privacy_ScreenCapture") }
        refresh()
    }

    private func open(_ pane: String) {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
    }
}

/// First-run window: lists each permission with a button that starts granting it.
@MainActor
final class OnboardingWindow: NSObject, NSWindowDelegate {
    static var isNeeded: Bool { !AXIsProcessTrusted() }

    private let model = PermissionsModel()
    private var window: NSWindow?
    private var timer: Timer?
    private var onContinue: () -> Void = {}

    func show(onContinue: @escaping () -> Void) {
        self.onContinue = onContinue
        if let window {
            EBActivateApp()
            window.makeKeyAndOrderFront(nil)
            return
        }
        let controller = NSHostingController(rootView: OnboardingView(model: model) { [weak self] in self?.finish() })
        controller.sizingOptions = [.preferredContentSize]
        let window = NSWindow(contentViewController: controller)
        window.title = "Welcome to Enclosure Bar"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        self.window = window

        // Granting happens in System Settings; come back to the front once the
        // required permission is in place.
        model.onAccessibilityGranted = { [weak self] in
            EBActivateApp()
            self?.window?.makeKeyAndOrderFront(nil)
        }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.model.refresh() }
        }
        EBActivateApp()
        window.makeKeyAndOrderFront(nil)
    }

    private func finish() {
        close()
        onContinue()
    }

    private func close() {
        timer?.invalidate()
        timer = nil
        window?.orderOut(nil)
        window = nil
    }

    func windowDidBecomeKey(_ notification: Notification) { model.refresh() }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        close()
        return false
    }
}

private struct OnboardingView: View {
    let model: PermissionsModel
    let onContinue: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 64, height: 64)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Welcome to Enclosure Bar").font(.title2.weight(.semibold))
                    Text("Allow these in System Settings, then come back here.")
                        .foregroundStyle(.secondary)
                }
            }

            VStack(spacing: 0) {
                PermissionRow(
                    symbol: "hand.raised.fill",
                    title: "Accessibility",
                    detail: "Required. Lets Enclosure Bar read, hide and arrange menu bar items. In System Settings, turn on Enclosure Bar under Privacy & Security → Device Control and Data Access.",
                    granted: model.accessibility,
                    action: model.requestAccessibility)
                Divider().padding(.leading, 44)
                PermissionRow(
                    symbol: "rectangle.dashed.badge.record",
                    title: "Screen Recording",
                    detail: "Optional. Shows the real menu bar icons instead of app icons. macOS may ask to reopen Enclosure Bar afterwards.",
                    granted: model.screenCapture,
                    action: model.requestScreenCapture)
            }
            .padding(.horizontal, 14)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))

            HStack {
                Text(model.accessibility ? "You’re all set." : "Waiting for Accessibility…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Continue", action: onContinue)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.accessibility)
            }
        }
        .padding(24)
        .frame(width: 520)
    }
}

private struct PermissionRow: View {
    let symbol: String
    let title: String
    let detail: String
    let granted: Bool
    let action: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(.tint)
                .frame(width: 30)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            if granted {
                Label("Allowed", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .labelStyle(.titleAndIcon)
            } else {
                Button("Allow…", action: action)
                    .accessibilityLabel("Allow \(title)")
            }
        }
        .padding(.vertical, 12)
    }
}
