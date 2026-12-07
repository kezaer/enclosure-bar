import Foundation

func agentInstallerTests() {
    let fm = FileManager.default
    let home = fm.temporaryDirectory.appendingPathComponent("agent-install-" + UUID().uuidString)
    do {
        try fm.createDirectory(at: home, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: home) }
        let bin = home.appendingPathComponent("bin")
        let app = home.appendingPathComponent("Apps With Spaces")
        var installer = AgentInstaller(home: home, searchPath: bin.path, applications: app,
                                      executable: app.appendingPathComponent("enclosure-bar"), version: "1.0",
                                      skillResource: home.appendingPathComponent("resource"), systemBinDirectories: [])
        func write(_ text: String, _ url: URL) throws {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        let template = try String(contentsOfFile: "Resources/enclosure-bar/SKILL.md", encoding: .utf8)
        try write(template.replacingOccurrences(of: "@APP_VERSION@", with: "1.0"), installer.skillResource)
        expect(!installer.shouldOfferOnboarding && installer.detected(.agents), "shared skills are opt-in on a clean Mac")
        try fm.createDirectory(at: app.appendingPathComponent("Cursor.app"), withIntermediateDirectories: true)
        try write("", bin.appendingPathComponent("codex"))
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: bin.appendingPathComponent("codex").path)
        try fm.createDirectory(at: home.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        expect(installer.detected(.claude) && installer.detected(.codex) && installer.detected(.cursor) &&
               !installer.detected(.gemini) && installer.shouldOfferOnboarding, "detect user directories, PATH and Cursor.app")
        let json = #"{"owner":{"dark":true},"mcpServers":{"other":{"command":"abc","args":[]}}}"#
        let toml = "# keep exactly\nnote = '''\n[mcp_servers.enclosure-bar]\n'''\n[mcp_servers.other] # keep\ncommand = 'abc'\n"
        for p in AgentProvider.allCases {
            let config = p.configPath.map { home.appendingPathComponent($0) }
            let original = p == .codex ? toml : json
            if let config {
                try write(p == .codex ? "unrelated = [broken" : "{bad", config)
                let invalid = try Data(contentsOf: config)
                do { try installer.apply(.install, to: p); expect(false, "\(p) rejected malformed config") } catch {}
                expect((try? Data(contentsOf: config)) == invalid, "\(p) preserved malformed config")
                expect(!fm.fileExists(atPath: installer.skillFile(p).path), "\(p) validated config before installing skill")
                try write(original, config)
            }
            try installer.apply(.install, to: p)
            expect(installer.status(p).complete, "\(p) installed both supported components")
            if let config {
                let first = try Data(contentsOf: config)
                expect((try? Data(contentsOf: config.appendingPathExtension("bak"))) == Data(original.utf8), "\(p) backed up original")
                try installer.apply(.install, to: p)
                expect((try? Data(contentsOf: config)) == first, "\(p) idempotent install")
                expect((try? Data(contentsOf: config.appendingPathExtension("bak"))) == Data(original.utf8), "\(p) kept backup on no-op")
            }
        }
        try installer.apply(.remove, to: .cursor, skill: true, mcp: false)
        try installer.apply(.remove, to: .gemini, skill: false, mcp: true)
        try installer.apply(.remove, to: .agents)
        installer.version = "1.10"
        installer.executable = home.appendingPathComponent("Moved/App/enclosure-bar")
        try write(template.replacingOccurrences(of: "@APP_VERSION@", with: installer.version), installer.skillResource)
        expect(installer.status(.codex).needsUpdate, "older installed skill or stale executable is marked")
        installer.refreshInstalled()
        expect(installer.status(.claude).skillVersion == "1.10", "launch upgrades the skill")
        expect(installer.status(.codex).mcpCommand == installer.executable.path, "launch repairs moved executable")
        expect(installer.status(.cursor).skillVersion == nil && installer.status(.cursor).mcpCommand == installer.executable.path, "MCP-only stays MCP-only")
        expect(installer.status(.gemini).mcpCommand == nil && installer.status(.gemini).skillVersion == "1.10", "skill-only stays skill-only")
        expect(!installer.status(.agents).hasInstall, "refresh skips uninstalled skills")
        for p in AgentProvider.allCases {
            try installer.apply(.remove, to: p)
            try installer.apply(.remove, to: p)
            expect(!installer.status(p).hasInstall, "\(p) clean idempotent removal")
            guard let path = p.configPath else { continue }
            let bytes = try Data(contentsOf: home.appendingPathComponent(path))
            if p == .codex {
                expect(bytes == Data(toml.utf8), "Codex preserves other TOML byte-for-byte")
            } else {
                let actual = try JSONSerialization.jsonObject(with: bytes) as? NSDictionary
                let original = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? NSDictionary
                expect(actual == original, "\(p) preserves all unrelated JSON")
            }
        }
        try installer.apply(.install, to: .agents)
        let sharedSkillDir = installer.skillFile(.agents).deletingLastPathComponent()
        let linkedSkillDir = installer.skillFile(.claude).deletingLastPathComponent()
        try fm.createSymbolicLink(at: linkedSkillDir, withDestinationURL: sharedSkillDir)
        try installer.apply(.remove, to: .claude)
        expect(installer.status(.agents).complete && !installer.status(.claude).hasInstall,
               "removing a provider's linked skill leaves the shared copy installed")
        try write("", installer.executable)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: installer.executable.path)
        try installer.installCommand()
        try installer.installCommand()
        expect(installer.installedCommand?.lastPathComponent == "enclosure-bar", "user-local CLI symlink")
    } catch { expect(false, "installer fixture failed: \(error)") }
}
