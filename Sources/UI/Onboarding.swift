import AppKit
import SwiftUI

@MainActor @Observable
final class PermissionsModel {
    private let readAccessibility: () -> Bool
    private let readScreenCapture: () -> Bool
    private(set) var accessibility: Bool
    private(set) var screenCapture: Bool
    private var askedForAccessibility = false
    var onAccessibilityGranted: () -> Void = {}

    init(accessibility: @escaping () -> Bool = { Permissions.accessibility },
         screenCapture: @escaping () -> Bool = { Permissions.screenCapture }) {
        readAccessibility = accessibility
        readScreenCapture = screenCapture
        self.accessibility = accessibility()
        self.screenCapture = screenCapture()
    }

    func refresh() {
        let wasTrusted = accessibility
        accessibility = readAccessibility()
        screenCapture = readScreenCapture()
        if accessibility && !wasTrusted { onAccessibilityGranted() }
    }

    func requestAccessibility() {
        Permissions.openAccessibilitySettings(showingPrompt: !askedForAccessibility)
        askedForAccessibility = true
    }

    func requestScreenCapture() {
        Permissions.requestScreenCapture()
        refresh()
    }
}

@MainActor
final class OnboardingWindow: NSObject, NSWindowDelegate {
    static var isNeeded: Bool { !Permissions.accessibility }

    private let model = PermissionsModel()
    private var window: NSWindow?
    private var timer: Timer?
    private var onContinue: () -> Void = {}

    func show(agentsOnly: Bool = false, onContinue: @escaping () -> Void) {
        self.onContinue = onContinue
        if let window {
            EBActivateApp()
            window.makeKeyAndOrderFront(nil)
            return
        }
        let window = Self.makeWindow(model: model) { [weak self] in self?.offerAgentSetup() }
        window.delegate = self
        window.centerOnActiveScreen()
        self.window = window

        if agentsOnly { offerAgentSetup(); return }

        model.onAccessibilityGranted = { [weak self] in
            EBActivateApp()
            self?.window?.makeKeyAndOrderFront(nil)
        }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.model.refresh() }
        }
        DockPresence.show(for: self)
        EBActivateApp()
        window.makeKeyAndOrderFront(nil)
    }

    static func makeWindow(model: PermissionsModel, onContinue: @escaping () -> Void) -> NSWindow {
        let controller = NSHostingController(rootView: OnboardingView(model: model, onContinue: onContinue))
        controller.sizingOptions = [.preferredContentSize]
        let window = NSWindow(contentViewController: controller)
        window.title = "Welcome to Enclosure Bar"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        return window
    }

    private func offerAgentSetup() {
        guard let window else { return }
        Task { [self] in
            let detected = await Task.detached { AgentInstaller().shouldOfferOnboarding }.value
            guard self.window === window else { return }
            guard detected else { finish(); return }
            timer?.invalidate()
            timer = nil
            let controller = NSHostingController(rootView: AgentSetupView(onContinue: { [weak self] in self?.finish() })
                .padding(UILayout.Onboarding.padding).frame(width: UILayout.Settings.minWidth))
            controller.sizingOptions = [.preferredContentSize]
            window.contentViewController = controller
            window.centerOnActiveScreen()
            DockPresence.show(for: self)
            EBActivateApp()
            window.makeKeyAndOrderFront(nil)
        }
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
        DockPresence.hide(for: self)
    }

    func windowDidBecomeKey(_ notification: Notification) { model.refresh() }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if Permissions.accessibility { finish() } else { close() }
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
                Divider().padding(.leading, UILayout.Onboarding.permissionDividerInset)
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
        .padding(UILayout.Onboarding.padding)
        .frame(width: UILayout.Onboarding.width)
    }
}

private struct PermissionRow: View {
    let symbol: String
    let title: String
    let detail: String
    let granted: Bool
    let action: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: UILayout.Onboarding.permissionColumnSpacing) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(.tint)
                .frame(width: UILayout.Onboarding.permissionIconWidth)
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
