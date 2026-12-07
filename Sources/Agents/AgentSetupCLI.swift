import Foundation

enum AgentSetupCLI {
    static let help = """
    Usage: enclosure-bar agents status|install|uninstall [--providers claude,codex,cursor,gemini,agents] [--no-mcp] [--no-skill] [--json]
    Status lists all providers. Install defaults to detected providers and .agents.
    Uninstall defaults to all providers. Use --no-mcp or --no-skill to manage one component.
    """

    static func run(_ arguments: [String], installer: AgentInstaller = AgentInstaller()) throws -> Bool {
        if arguments.contains("--help") { print(help); return true }
        guard let command = arguments.first, ["status", "install", "uninstall"].contains(command) else { throw BarError(help) }
        var skill = true, mcp = true, json = false
        var providers: Set<AgentProvider>?
        var tokens = arguments.dropFirst().makeIterator()
        while let token = tokens.next() {
            switch token {
            case "--json": json = true
            case "--no-skill": skill = false
            case "--no-mcp": mcp = false
            case "--providers":
                guard let list = tokens.next() else { throw BarError("Missing provider list.") }
                providers = try Set(list.components(separatedBy: ",").map { id in
                    guard let provider = AgentProvider(rawValue: id == ".agents" ? "agents" : id) else {
                        throw BarError("Unknown provider '\(id)'.")
                    }
                    return provider
                })
            default: throw BarError("Unknown option '\(token)'.")
            }
        }
        guard skill || mcp else { throw BarError("Select at least one of skill and MCP.") }
        var rows: [AgentInstallStatus] = []
        var success = true
        for provider in AgentProvider.allCases where providers?.contains(provider) ?? (command != "install" || installer.detected(provider)) {
            var failure: String?
            if command != "status" {
                do { try installer.apply(command == "install" ? .install : .remove, to: provider, skill: skill, mcp: mcp) }
                catch { failure = error.localizedDescription }
            }
            var row = installer.status(provider, includeMCP: command == "status" || mcp)
            if let failure { row.issue = failure }
            if failure != nil || (command == "status" && row.issue != nil) { success = false }
            rows.append(row)
        }
        if json {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            print(String(decoding: try encoder.encode(rows), as: UTF8.self))
        } else {
            for row in rows { print("\(row.provider.name)\t\(row.issue ?? row.label)") }
        }
        return success
    }
}
