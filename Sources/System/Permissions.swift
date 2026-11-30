import AppKit

/// The two privacy permissions Enclosure Bar uses, and how to ask for them.
enum Permissions {
    /// Required: reading, hiding and arranging menu bar items.
    static var accessibility: Bool { AXIsProcessTrusted() }
    /// Optional: capturing the real menu bar icons.
    static var screenCapture: Bool { CGPreflightScreenCaptureAccess() }

    /// With `prompt`, adds Enclosure Bar to the list in System Settings and shows
    /// macOS's own prompt (only the first time); otherwise opens the list.
    static func requestAccessibility(prompt: Bool) {
        if prompt {
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            if AXIsProcessTrustedWithOptions(options) { return }
        }
        openPane("Privacy_Accessibility")
    }

    static func requestScreenCapture() {
        if !screenCapture && !CGRequestScreenCaptureAccess() { openPane("Privacy_ScreenCapture") }
    }

    private static func openPane(_ pane: String) {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
    }
}
