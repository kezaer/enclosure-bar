import Foundation

func updateCLITests() {
    do {
        let probe = try UpdateCLI(["--json", "--check"])
        let install = try UpdateCLI([])
        expect(probe.json && probe.check && !install.json && !install.check, "checking is opt-in and can return JSON")
        do { _ = try UpdateCLI(["--chek"]); expect(false, "typo must not trigger installation") } catch {}

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let contents = directory.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let journal = AgentJournal(url: directory.appendingPathComponent("session"))
        try install.requireIdle(journal: journal)
        try Data().write(to: journal.url)
        try probe.requireIdle(journal: journal)
        do { try install.requireIdle(journal: journal); expect(false, "an existing session blocks an update") } catch {}

        func putVersion(_ version: String, _ build: String) throws -> UpdateCLI.Version {
            let info = ["CFBundleShortVersionString": version, "CFBundleVersion": build]
            let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            try data.write(to: contents.appendingPathComponent("Info.plist"), options: .atomic)
            return try UpdateCLI.Version.read(at: directory)
        }
        let original = try putVersion("1.0", "10")
        let target = try putVersion("1.1", "11")
        let current = try install.report(current: original, available: nil, installed: nil).0
        expect(current["status"] as? String == "up_to_date" && current["version"] as? String == "1.0", "current version reported")
        let available = try probe.report(current: original, available: target, installed: nil).0
        expect(available["status"] as? String == "available" && available["available_build"] as? String == "11" &&
               available["version"] as? String == "1.0", "probe distinguishes installed and available builds")
        let updated = try install.report(current: original, available: target, installed: target).0
        expect(updated["status"] as? String == "updated" && updated["version"] as? String == "1.1", "updated version reflects replacement")
        for unchanged in [nil, original, UpdateCLI.Version(version: "1.1", build: "10")] {
            do {
                _ = try install.report(current: original, available: target, installed: unchanged)
                expect(false, "missing or mismatched installations must fail")
            } catch {}
        }
    } catch { expect(false, "unexpected CLI update error \(error)") }
}
