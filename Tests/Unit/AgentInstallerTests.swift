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
                                      executable: app.appendingPathComponent("enclosure-bar"),
                                      skillResource: home.appendingPathComponent("resource"), systemBinDirectories: [])
        func write(_ text: String, _ url: URL) throws {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        let bundled = try String(contentsOfFile: "Resources/enclosure-bar/SKILL.md", encoding: .utf8)
        let oldSkill = "---\nname: enclosure-bar\nversion: \"1.3.0\"\n---\nOld instructions\n"
        try write(oldSkill, installer.skillResource)
        expect(!installer.shouldOfferOnboarding && installer.detected(.agents), "shared skills are opt-in on a clean Mac")
        try fm.createDirectory(at: app.appendingPathComponent("Cursor.app"), withIntermediateDirectories: true)
        try write("", bin.appendingPathComponent("codex"))
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: bin.appendingPathComponent("codex").path)
        try fm.createDirectory(at: home.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        expect(installer.detected(.claude) && installer.detected(.codex) && installer.detected(.cursor) &&
               !installer.detected(.antigravity) && installer.shouldOfferOnboarding, "detect user directories, PATH and Cursor.app")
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
            expect(installer.status(p).complete(), "\(p) installed both supported components")
            if let config {
                let first = try Data(contentsOf: config)
                expect((try? Data(contentsOf: config.appendingPathExtension("bak"))) == Data(original.utf8), "\(p) backed up original")
                try installer.apply(.install, to: p)
                expect((try? Data(contentsOf: config)) == first, "\(p) idempotent install")
                expect((try? Data(contentsOf: config.appendingPathExtension("bak"))) == Data(original.utf8), "\(p) kept backup on no-op")
            }
        }
        try installer.apply(.remove, to: .cursor, skill: true, mcp: false)
        try installer.apply(.remove, to: .antigravity, skill: false, mcp: true)
        try installer.apply(.remove, to: .agents)
        installer.executable = home.appendingPathComponent("Moved/App/enclosure-bar")
        try write(bundled, installer.skillResource)
        expect(installer.status(.codex).needsUpdate, "older installed skill or stale executable is marked")
        installer.refreshInstalled()
        expect((try? String(contentsOf: installer.skillFile(.claude), encoding: .utf8)) == bundled, "launch upgrades the skill")
        expect(installer.status(.codex).mcpCommand == installer.executable.path, "launch repairs moved executable")
        expect(installer.status(.cursor).skillVersion == nil && installer.status(.cursor).mcpCommand == installer.executable.path, "MCP-only stays MCP-only")
        expect(installer.status(.antigravity).mcpCommand == nil && (try? String(contentsOf: installer.skillFile(.antigravity), encoding: .utf8)) == bundled, "skill-only stays skill-only")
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
        let claudeConfig = home.appendingPathComponent(".claude.json")
        try write("{broken", claudeConfig)
        let installed = try AgentSetupCLI.run(["install", "--providers", "claude", "--no-mcp"], installer: installer)
        let skillOnly = installer.status(.claude, includeMCP: false)
        expect(installed && skillOnly.complete(includeMCP: false) && skillOnly.label == "Skill installed",
               "CLI and checkbox allow a skill-only install with an invalid MCP configuration")
        expect((try? String(contentsOf: claudeConfig, encoding: .utf8)) == "{broken", "skill-only install preserves config")
        expect(installer.status(.claude).issue != nil, "MCP configuration problem is visible when MCP is selected")
        try write(json, claudeConfig)
        expect(!installer.status(.claude).complete(), "checking MCP offers install for a skill-only provider")
        try installer.apply(.install, to: .claude)
        let both = installer.status(.claude, includeMCP: false)
        expect(both.complete(includeMCP: false) && both.label == "Skill + MCP installed", "unchecking MCP retains installed status")
        try installer.apply(.remove, to: .claude)
        try installer.apply(.install, to: .agents)
        let sharedSkillDir = installer.skillFile(.agents).deletingLastPathComponent()
        let linkedSkillDir = installer.skillFile(.claude).deletingLastPathComponent()
        try fm.createSymbolicLink(at: linkedSkillDir, withDestinationURL: sharedSkillDir)
        try installer.apply(.remove, to: .claude)
        expect(installer.status(.agents).complete() && !installer.status(.claude).hasInstall,
               "removing a provider's linked skill leaves the shared copy installed")
        try write("", installer.executable)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: installer.executable.path)
        let localBin = home.appendingPathComponent(".local/bin")
        let command = localBin.appendingPathComponent("enclosure-bar")
        let alias = localBin.appendingPathComponent("enclosurebar")
        func destination(_ link: URL) -> String? { try? fm.destinationOfSymbolicLink(atPath: link.path) }

        installer.refreshInstalled()
        expect(!fm.fileExists(atPath: localBin.path), "refresh leaves the CLI uninstalled when only the skill is set up")

        installer.systemBinDirectories = [bin.path]
        let occupiedAlias = bin.appendingPathComponent("enclosurebar")
        let missingTarget = home.appendingPathComponent("missing-command")
        try fm.createSymbolicLink(at: occupiedAlias, withDestinationURL: missingTarget)
        try installer.installCommand()
        try installer.installCommand()
        expect(installer.installedCommand?.path == command.path && destination(command) == installer.executable.path &&
               destination(alias) == installer.executable.path, "CLI setup idempotently installs both names in the available directory")
        expect(destination(occupiedAlias) == missingTarget.path && destination(bin.appendingPathComponent("enclosure-bar")) == nil,
               "fresh setup skips the directory with an unrelated dangling alias")

        try fm.removeItem(at: alias)
        installer.refreshInstalled()
        expect(destination(alias) == installer.executable.path, "refresh adds the alias alongside the existing command")
        try fm.removeItem(at: alias)
        try write("other command", alias)
        installer.refreshInstalled()
        do { try installer.installCommand(); expect(false, "CLI setup reports the occupied alias") } catch {}
        expect((try? String(contentsOf: alias, encoding: .utf8)) == "other command" &&
               destination(command) == installer.executable.path, "refresh and setup preserve an unrelated file at the alias")

        try fm.removeItem(at: localBin)
        let brewPrefix = home.appendingPathComponent("brew")
        let brewBin = brewPrefix.appendingPathComponent("bin")
        try fm.createDirectory(at: brewBin, withIntermediateDirectories: true)
        try fm.createDirectory(at: brewPrefix.appendingPathComponent("Caskroom/enclosure-bar/1.3.16"), withIntermediateDirectories: true)
        let brewCommand = brewBin.appendingPathComponent("enclosure-bar")
        let brewAlias = brewBin.appendingPathComponent("enclosurebar")
        try fm.createSymbolicLink(at: brewCommand, withDestinationURL: installer.executable)
        installer.systemBinDirectories = [brewBin.path]
        installer.refreshInstalled()
        try installer.installCommand()
        expect(destination(brewCommand) == installer.executable.path && destination(brewAlias) == nil &&
               !fm.fileExists(atPath: localBin.path), "the cask supplies the alias for a Homebrew-installed command")

        // Gemini CLI installs move to where Antigravity CLI reads them.
        let geminiSkill = home.appendingPathComponent(".gemini/skills/enclosure-bar/SKILL.md")
        let oldSettings = home.appendingPathComponent(".gemini/settings.json")
        try write(bundled, geminiSkill)
        try write(#"{"theme":"dark","mcpServers":{"other":{"command":"abc"},"enclosure-bar":{"command":"/Old/enclosure-bar","args":["mcp"]}}}"#, oldSettings)
        installer.refreshInstalled()
        let moved = installer.status(.antigravity)
        expect(moved.skillVersion != nil && moved.mcpCommand == installer.executable.path, "Gemini CLI install moves to Antigravity CLI")
        expect(!fm.fileExists(atPath: geminiSkill.path), "the old skill is removed")
        let settings = try JSONSerialization.jsonObject(with: Data(contentsOf: oldSettings)) as? NSDictionary
        expect(settings == ["theme": "dark", "mcpServers": ["other": ["command": "abc"]]], "the old settings keep everything else")
        expect(AgentProvider(argument: "gemini") == .antigravity, "the gemini provider name still works")
    } catch { expect(false, "installer fixture failed: \(error)") }
}
