import AppKit

/// Shows Enclosure Bar in the Dock and ⌘Tab while one of its windows is open,
/// so a window that went behind other apps can be brought back.
@MainActor
enum DockPresence {
    private static var owners = Set<ObjectIdentifier>()

    static func show(for owner: AnyObject) {
        owners.insert(ObjectIdentifier(owner))
        update()
    }

    static func hide(for owner: AnyObject) {
        owners.remove(ObjectIdentifier(owner))
        update()
    }

    private static func update() {
        let policy: NSApplication.ActivationPolicy = owners.isEmpty ? .accessory : .regular
        if NSApp.activationPolicy() != policy { NSApp.setActivationPolicy(policy) }
    }
}
