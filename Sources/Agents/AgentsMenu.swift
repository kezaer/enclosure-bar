import AppKit

@MainActor
final class AgentsMenu: NSObject {
    private let permission = NSMenuItem(title: "Allow agents to control Enclosure Bar", action: #selector(toggle), keyEquivalent: "")
    private let endItem = NSMenuItem(title: "End Test Session", action: #selector(end), keyEquivalent: "")
    private let header = NSMenuItem(title: "Test mode", action: nil, keyEquivalent: "")
    var onEnd: () -> Void = {}

    func install(in menu: NSMenu) {
        header.isHidden = true
        endItem.target = self
        endItem.isHidden = true
        menu.addItem(header)
        menu.addItem(endItem)
        let agents = NSMenu()
        permission.target = self
        permission.state = Preferences.shared.allowAgents ? .on : .off
        agents.addItem(permission)
        agents.addItem(withTitle: "Copy MCP config for Claude Code", action: #selector(copyClaude), keyEquivalent: "").target = self
        agents.addItem(withTitle: "Copy MCP config for Codex", action: #selector(copyCodex), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Agents", action: nil, keyEquivalent: "").submenu = agents
    }

    func display(_ session: AgentSession?) {
        header.title = "Test mode — " + (session?.label ?? "")
        header.isHidden = session == nil
        endItem.isHidden = session == nil
    }

    @objc private func end() { onEnd() }
    @objc private func toggle() {
        Preferences.shared.allowAgents.toggle()
        permission.state = Preferences.shared.allowAgents ? .on : .off
        if !Preferences.shared.allowAgents { onEnd() }
    }

    private var path: String { Bundle.main.executableURL?.path ?? "/Applications/EnclosureBar.app/Contents/MacOS/enclosure-bar" }
    private func copy(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
    }
    @objc private func copyClaude() {
        let config = ["mcpServers": ["enclosure-bar": ["command": path, "args": ["mcp"]] as JSONObject]]
        if let data = try? JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted, .withoutEscapingSlashes]) {
            copy(String(decoding: data, as: UTF8.self))
        }
    }
    @objc private func copyCodex() {
        let command = String(decoding: (try? JSONEncoder().encode(path)) ?? Data(), as: UTF8.self).replacingOccurrences(of: "\\/", with: "/")
        copy("[mcp_servers.enclosure-bar]\ncommand = \(command)\nargs = [\"mcp\"]\n")
    }
}
