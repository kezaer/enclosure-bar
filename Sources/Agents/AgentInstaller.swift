import Foundation
import Darwin

enum AgentProvider: String, CaseIterable, Identifiable, Codable {
    case claude, codex, cursor, antigravity, agents
    var id: Self { self }

    /// Antigravity CLI was Gemini CLI, and the old name still selects it.
    init?(argument: String) {
        self.init(rawValue: argument == "gemini" ? "antigravity" : argument == ".agents" ? "agents" : argument)
    }

    /// The folder in the home directory that holds the agent's settings.
    var folder: String { self == .antigravity ? ".gemini" : "." + rawValue }

    /// The command that runs the agent.
    var command: String { self == .antigravity ? "agy" : rawValue }

    var skillPath: String {
        (self == .antigravity ? ".gemini/config/skills" : folder + "/skills") + "/enclosure-bar/SKILL.md"
    }

    var name: String {
        switch self {
        case .claude: "Claude Code CLI"
        case .codex: "Codex CLI"
        case .cursor: "Cursor CLI"
        case .antigravity: "Antigravity CLI"
        case .agents: "Shared .agents folder"
        }
    }

    var configPath: String? {
        switch self {
        case .claude: ".claude.json"
        case .codex: ".codex/config.toml"
        case .cursor: ".cursor/mcp.json"
        case .antigravity: ".gemini/config/mcp_config.json"
        case .agents: nil
        }
    }
}

struct AgentInstallStatus: Codable, Identifiable {
    let provider: AgentProvider
    let detected: Bool
    var skillVersion: String?
    var mcpCommand: String?
    var needsUpdate = false
    var issue: String?
    var id: AgentProvider { provider }
    var hasInstall: Bool { skillVersion != nil || mcpCommand != nil }
    func complete(includeMCP: Bool = true) -> Bool {
        skillVersion != nil && (!includeMCP || mcpCommand != nil || provider == .agents) && !needsUpdate && issue == nil
    }

    var label: String {
        if issue != nil { return "Check configuration" }
        if needsUpdate { return "Update available" }
        if skillVersion != nil { return mcpCommand == nil ? "Skill installed" : "Skill + MCP installed" }
        if mcpCommand != nil { return "MCP installed" }
        return detected ? "Not installed" : "Not detected"
    }
}

enum AgentInstallAction: String { case inspect, install, remove, refresh }

struct AgentInstaller {
    var home = ProcessInfo.processInfo.environment["HOME"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        ?? FileManager.default.homeDirectoryForCurrentUser
    var searchPath = ProcessInfo.processInfo.environment["PATH"] ?? ""
    var applications = URL(fileURLWithPath: "/Applications", isDirectory: true)
    var executable = Bundle.main.executableURL!.resolvingSymlinksInPath()
    var skillResource = AgentTools.appBundle.resourceURL!.appendingPathComponent("enclosure-bar/SKILL.md")
    var systemBinDirectories = ["/opt/homebrew/bin", "/usr/local/bin"]
    private var fm: FileManager { .default }

    func detected(_ provider: AgentProvider) -> Bool {
        if provider == .agents { return true }
        func directory(_ url: URL) -> Bool {
            var isDirectory: ObjCBool = false
            return fm.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
        }
        if directory(home.appendingPathComponent(provider.folder)) { return true }
        if provider == .cursor { return directory(applications.appendingPathComponent("Cursor.app")) }
        return searchPath.split(separator: ":").contains { dir in
            fm.isExecutableFile(atPath: String(dir) + "/" + provider.command)
        }
    }

    var shouldOfferOnboarding: Bool {
        AgentProvider.allCases.contains { $0 != .agents && detected($0) } ||
            fm.fileExists(atPath: home.appendingPathComponent(".agents").path)
    }

    func skillFile(_ provider: AgentProvider) -> URL {
        home.appendingPathComponent(provider.skillPath)
    }

    private func skillVersion(_ file: URL) throws -> String? {
        guard let data = try read(file) else { return nil }
        let lines = String(decoding: data, as: UTF8.self).components(separatedBy: "\n")
        let front = lines.dropFirst().prefix(while: { $0 != "---" })
        guard lines.first == "---", front.contains("name: enclosure-bar"),
              let line = front.first(where: { $0.hasPrefix("version: ") }) else {
            throw BarError("A different skill already exists at \(file.path).")
        }
        return String(line.dropFirst(9)).trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
    }

    private func read(_ url: URL) throws -> Data? {
        do { return try Data(contentsOf: url) }
        catch let e as CocoaError where e.code == .fileReadNoSuchFile { return nil }
    }

    private func configEdit(_ data: Data?, provider: AgentProvider, action: AgentInstallAction) throws -> (command: String?, replacement: Data?) {
        if provider == .codex {
            guard let source = String(data: data ?? Data(), encoding: .utf8) else { throw BarError("Expected UTF-8 TOML.") }
            let edit = try EBCodexConfig.edit(source, command: executable.path, action: action.rawValue)
            return (edit["command"], edit["replacement"].map { Data($0.utf8) })
        }

        let parsed = try data.map { try JSONSerialization.jsonObject(with: $0) } ?? JSONObject()
        guard var root = parsed as? JSONObject, var servers = (root["mcpServers"] ?? JSONObject()) as? JSONObject else {
            throw BarError("Expected a JSON object with an optional mcpServers object.")
        }
        var entry = servers["enclosure-bar"] as? JSONObject ?? [:]
        let command = entry["command"] as? String
        if servers["enclosure-bar"] != nil {
            guard command.map({ URL(fileURLWithPath: $0).lastPathComponent }) == "enclosure-bar",
                  entry["args"] as? [String] == ["mcp"] else {
                throw BarError("The name enclosure-bar is used by a different MCP server.")
            }
        }
        switch action {
        case .inspect: return (command, nil)
        case .refresh where command == nil: return (nil, nil)
        case .install, .refresh:
            if command == executable.path { return (command, nil) }
            entry["command"] = executable.path
            entry["args"] = ["mcp"]
            servers["enclosure-bar"] = entry
        case .remove:
            guard command != nil else { return (nil, nil) }
            servers.removeValue(forKey: "enclosure-bar")
        }
        root["mcpServers"] = servers
        var output = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        output.append(10)
        return (command, output)
    }

    func status(_ provider: AgentProvider, includeMCP: Bool = true) -> AgentInstallStatus {
        var row = AgentInstallStatus(provider: provider, detected: detected(provider))
        do {
            row.skillVersion = try skillVersion(skillFile(provider))
            row.needsUpdate = try row.skillVersion.map(isOlder) ?? false
            if let path = provider.configPath {
                do {
                    let data = try read(home.appendingPathComponent(path))
                    row.mcpCommand = try configEdit(data, provider: provider, action: .inspect).command
                    if includeMCP, let command = row.mcpCommand, command != executable.path { row.needsUpdate = true }
                } catch where !includeMCP {
                    // A skill-only install can proceed independently of the client's MCP configuration.
                }
            }
        } catch { row.issue = error.localizedDescription }
        return row
    }

    private func isOlder(_ installed: String) throws -> Bool {
        guard let version = try skillVersion(skillResource) else { throw BarError("Bundled Enclosure Bar skill is missing.") }
        return installed.compare(version, options: .numeric) == .orderedAscending
    }

    // The GUI, launch repair and headless installer share this advisory lock,
    // including across processes. Opening the directory leaves no lock file.
    private func withLock(_ body: () throws -> Void) throws {
        let fd = open(home.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(.EACCES) }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw POSIXError(.EBUSY) }
        try body()
    }

    private func write(_ data: Data, to url: URL, mode: mode_t = 0o600) throws {
        let parent = url.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var template = Array(parent.appendingPathComponent(".enclosure-bar.XXXXXX").path.utf8CString)
        let fd = mkstemp(&template)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { unlink(template); close(fd) }
        try FileHandle(fileDescriptor: fd, closeOnDealloc: false).write(contentsOf: data)
        guard fchmod(fd, mode) == 0, rename(template, url.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    func apply(_ action: AgentInstallAction, to provider: AgentProvider, skill: Bool = true, mcp: Bool = true) throws {
        try withLock {
            let file = skillFile(provider)
            let installed = skill ? try skillVersion(file) : nil
            let wantsSkill = try skill && ((action == .install && installed == nil) ||
                ((action == .refresh || action == .install) && installed.map(isOlder) == true))
            let skillData = wantsSkill ? try Data(contentsOf: skillResource) : nil

            if mcp, let path = provider.configPath {
                let config = home.appendingPathComponent(path).resolvingSymlinksInPath()
                let original = try read(config)
                let edit = try configEdit(original, provider: provider, action: action)
                if let replacement = edit.replacement {
                    var mode: mode_t = 0o600
                    if let original {
                        mode = mode_t((try fm.attributesOfItem(atPath: config.path)[.posixPermissions] as? NSNumber)?.uint16Value ?? 0o600)
                        try write(original, to: config.appendingPathExtension("bak"))
                    }
                    guard try read(config) == original else { throw BarError("\(path) changed during installation. Try again.") }
                    try write(replacement, to: config, mode: mode)
                }
            }

            if let skillData { try write(skillData, to: file) }
            if action == .remove, installed != nil {
                let dir = file.deletingLastPathComponent()
                if try dir.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true {
                    try fm.removeItem(at: dir)
                    return
                }
                try fm.removeItem(at: file)
                if rmdir(dir.path) != 0 && errno != ENOTEMPTY { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            }
        }
    }

    func refreshInstalled() {
        do {
            try withLock {
                if let command = installedCommand { try installCommandAlias(beside: command) }
            }
        } catch { Diagnostics.log("enclosurebar alias update: \(error.localizedDescription)") }
        do { try moveGeminiInstall() }
        catch { Diagnostics.log("Antigravity CLI move: \(error.localizedDescription)") }
        for provider in AgentProvider.allCases {
            do { try apply(.refresh, to: provider, mcp: false) }
            catch { Diagnostics.log("\(provider.name) skill update: \(error.localizedDescription)") }
            if provider.configPath != nil {
                do { try apply(.refresh, to: provider, skill: false) }
                catch { Diagnostics.log("\(provider.name) MCP update: \(error.localizedDescription)") }
            }
        }
    }

    /// Gemini CLI became Antigravity CLI, which reads its skills and MCP
    /// servers from ~/.gemini/config. Moves what Enclosure Bar put in the old
    /// places there, leaving anything that isn't Enclosure Bar's alone.
    func moveGeminiInstall() throws {
        let oldSkill = home.appendingPathComponent(".gemini/skills/enclosure-bar/SKILL.md")
        let oldConfig = home.appendingPathComponent(".gemini/settings.json")
        let hadSkill = (try? skillVersion(oldSkill)) != nil
        let configData = try read(oldConfig)
        let hadMCP = configData != nil && (try? configEdit(configData, provider: .antigravity, action: .inspect).command) != nil
        guard hadSkill || hadMCP else { return }
        try apply(.install, to: .antigravity, skill: hadSkill, mcp: hadMCP)
        try withLock {
            if hadSkill {
                try fm.removeItem(at: oldSkill)
                _ = rmdir(oldSkill.deletingLastPathComponent().path)
            }
            if hadMCP, let configData, let replacement = try configEdit(configData, provider: .antigravity, action: .remove).replacement {
                try write(replacement, to: oldConfig)
            }
        }
    }

    private var binDirectories: [URL] {
        systemBinDirectories.map { URL(fileURLWithPath: $0) } + [home.appendingPathComponent(".local/bin")]
    }

    var installedCommand: URL? {
        binDirectories.lazy.map { $0.appendingPathComponent("enclosure-bar") }.first(where: linksToExecutable)
    }

    private func linksToExecutable(_ link: URL) -> Bool {
        (try? fm.destinationOfSymbolicLink(atPath: link.path)) != nil &&
            fm.isExecutableFile(atPath: link.path) &&
            link.resolvingSymlinksInPath().path == executable.resolvingSymlinksInPath().path
    }

    private func hasEntry(_ url: URL) -> Bool {
        // lstat also finds dangling links, which still occupy the name.
        var info = stat()
        return lstat(url.path, &info) == 0 || errno != ENOENT
    }

    private func hasHomebrewCask(in directory: URL) -> Bool {
        let cask = directory.deletingLastPathComponent().appendingPathComponent("Caskroom/enclosure-bar")
        var isDirectory: ObjCBool = false
        return fm.fileExists(atPath: cask.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    private func installCommandAlias(beside command: URL) throws {
        let directory = command.deletingLastPathComponent()
        // The cask owns both links in its prefix, including on upgrade.
        guard !hasHomebrewCask(in: directory) else { return }
        let alias = directory.appendingPathComponent("enclosurebar")
        guard !linksToExecutable(alias) else { return }
        guard !hasEntry(alias) else { throw BarError("Cannot install enclosurebar because \(alias.path) is already in use.") }
        try fm.createSymbolicLink(at: alias, withDestinationURL: executable)
    }

    func installCommand() throws {
        try withLock {
            if let command = installedCommand {
                try installCommandAlias(beside: command)
                return
            }
            let localBin = home.appendingPathComponent(".local/bin")
            guard let directory = binDirectories.first(where: { directory in
                guard directory == localBin || fm.isWritableFile(atPath: directory.path),
                      !hasHomebrewCask(in: directory) else { return false }
                let alias = directory.appendingPathComponent("enclosurebar")
                return !hasEntry(directory.appendingPathComponent("enclosure-bar")) &&
                    (!hasEntry(alias) || linksToExecutable(alias))
            }) else {
                throw BarError("No available directory for the enclosure-bar and enclosurebar commands.")
            }
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            let link = directory.appendingPathComponent("enclosure-bar")
            try fm.createSymbolicLink(at: link, withDestinationURL: executable)
            try installCommandAlias(beside: link)
        }
    }
}
