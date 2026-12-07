import AppKit

@MainActor
final class AgentsMenu: NSObject {
    private let settings = NSMenuItem(title: "Agents…", action: #selector(open), keyEquivalent: "")
    private let endItem = NSMenuItem(title: "End Test Session", action: #selector(end), keyEquivalent: "")
    private let header = NSMenuItem(title: "Test mode", action: nil, keyEquivalent: "")
    var onOpen: () -> Void = {}
    var onEnd: () -> Void = {}

    func install(in menu: NSMenu) {
        header.isHidden = true
        endItem.target = self
        endItem.isHidden = true
        menu.addItem(header)
        menu.addItem(endItem)
        settings.target = self
        menu.addItem(settings)
    }

    func display(_ session: AgentSession?) {
        settings.isHidden = session != nil
        header.title = "Test mode — " + (session?.label ?? "")
        header.isHidden = session == nil
        endItem.isHidden = session == nil
    }

    @objc private func end() { onEnd() }
    @objc private func open() { onOpen() }
}
