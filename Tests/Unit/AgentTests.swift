import AppKit

private final class FakeVisibility: EBVisibility {
    var assertions: [Set<String>] = []
    override func apply(_ apps: [String], completion: @escaping (Error?) -> Void) {
        assertions.append(Set(apps))
        completion(nil)
    }
    override func clear() {}
}

@MainActor
func agentTests() async {
    let bad = AgentRPC.respond(Data("{".utf8), mcp: true) { _, _ in [:] }
    expect((bad?["error"] as? JSONObject)?["code"] as? Int == -32700, "invalid JSON returns a parse error")
    let notification = AgentRPC.respond(Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8), mcp: true) { _, _ in [:] }
    expect(notification == nil, "notifications do not produce output")
    let reply = AgentRPC.respond(Data(#"{"jsonrpc":"2.0","id":"a","method":"tools/call","params":{"name":"begin_test_session","arguments":{"ttl_seconds":true}}}"#.utf8), mcp: true) { _, _ in [:] }
    expect(reply?["id"] as? String == "a" && (reply?["result"] as? JSONObject)?["isError"] as? Bool == true, "invalid arguments preserve id and return tool errors")
    var pair: [Int32] = [-1, -1]
    guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { return expect(false, "socketpair") }
    defer { close(pair[0]); close(pair[1]) }
    expect(ControlSocket.sameUser(pair[0]), "kernel peer uid accepted")
    expect(!ControlSocket.sameUser(pair[0], expected: geteuid() &+ 1), "different kernel peer uid rejected")
    expect(!ControlSocket.sameUser(-1), "unreadable peer uid rejected")
    do {
        let bytes = Data("one\ntw".utf8), rest = Data("o\n".utf8)
        _ = bytes.withUnsafeBytes { write(pair[0], $0.baseAddress, bytes.count) }
        let lines = JSONLines(pair[1])
        let first = try lines.next()
        _ = rest.withUnsafeBytes { write(pair[0], $0.baseAddress, rest.count) }
        let second = try lines.next()
        expect(first == Data("one".utf8) && second == Data("two".utf8), "partial and coalesced JSON lines")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let journal = AgentJournal(url: dir.appendingPathComponent("session"))
        let a = Group(id: "test.a", name: "A", settingsNames: [], glyphs: [])
        let b = Group(id: "test.b", name: "B", settingsNames: [], glyphs: [])
        let element = AXUIElementCreateApplication(getpid())
        func row(_ g: Group, _ key: String) -> AgentItem {
            AgentItem(id: g.id + "|" + key, group: g, name: g.name, element: element, frame: nil)
        }
        let inventory = AgentInventory(rows: [row(a, "one"), row(a, "two"), row(b, "only")], order: [])
        let where_: [String: Bool] = ["app.installed": false, "app.build": true]
        expect(!AgentControl.needsSwitches(["app.installed", "com.apple.Safari"], isOutside: { where_[$0] }), "apps in /Applications keep the allow-list")
        expect(AgentControl.needsSwitches(["app.installed", "app.build"], isOutside: { where_[$0] }), "a build outside /Applications needs switches")
        expect(AgentControl.needsSwitches(["app.unknown"], isOutside: { where_[$0] }), "an app macOS doesn't know yet is treated as a fresh build")
        expect(inventory.matches("test.a").count == 2 && inventory.matches("test.a|one").count == 1, "resolve item and bundle selectors")
        UserDefaults.standard.register(defaults: ["ClearedCutOffSnapshots": true, "FlattenedTransparentSnapshots": true])
        let service = FakeVisibility()
        let runtime = RuntimeVisibility(service: service, bundleURL: URL(fileURLWithPath: "/Applications/Test.app"))
        let enclosure = Enclosure(runtime: runtime)
        let control = AgentControl(enclosure, journal: journal, inventoryReader: { _, _, _ in inventory }, locate: { _ in false })
        let owner = UUID()
        try await runtime.setExcluded([a.id])
        let appliesBefore = service.assertions.count
        let result = try await control.call("begin_test_session", ["keep_visible": ["test.future"], "new_items": "hide"], owner: owner)
        expect(service.assertions.count == appliesBefore + 1, "one assertion for a multi-icon batch")
        expect(result["session_id"] != nil && enclosure.agentSessionActive, "begin freezes the regular manager")
        let snapshot = try journal.load()
        expect(snapshot?.excluded == [a.id] && snapshot?.futureVisible.contains("test.future") == true, "original policy and future bundle persisted")
        let policy = snapshot?.runtimePolicy(running: ["test.future", "test.new"], own: "test.enclosure")
        expect(policy?.excluded.contains("test.new") == true && policy?.only?.contains("test.future") == true, "new owner policy honors future exceptions")
        do {
            _ = try await control.call("set_items", ["items": [["item": a.id, "visible": true], ["item": "invalid", "visible": true]]], owner: owner)
            expect(false, "unknown item must fail")
        } catch { expect(runtime.excluded.contains(a.id), "invalid batch leaves previous policy in place") }
        _ = try await control.call("set_items", ["items": [["item": "test.a|one", "visible": true]]], owner: owner)
        expect(!runtime.excluded.contains(a.id) && runtime.excluded.contains(b.id), "per-icon selector controls owner visibility")
        _ = try await control.call("save_preset", ["name": "sample"], owner: owner)
        let names = try await control.call("list_presets", [:], owner: owner)
        expect(names["presets"] as? [String] == ["sample"], "list saved visibility preset")
        do {
            _ = try await control.call("begin_test_session", [:], owner: UUID())
            expect(false, "second session should be rejected")
        } catch { expect(control.session?.id == snapshot?.id, "concurrent begin preserves the first session") }
        await control.disconnected(owner)
        expect(control.session != nil, "default sessions survive EOF")
        do {
            _ = try await control.call("end_test_session", ["session_id": UUID().uuidString], owner: owner)
            expect(false, "cleanup for a different session must fail")
        } catch { expect(control.session?.id == snapshot?.id, "stale cleanup preserves the active session") }
        let ended = try await control.call("end_test_session", ["session_id": result["session_id"]!], owner: owner)
        expect((ended["unrestored"] as? [String])?.isEmpty == true && runtime.excluded == [a.id], "restore exact original exclusions")
        expect(!enclosure.agentSessionActive && !FileManager.default.fileExists(atPath: journal.url.path), "end unfreezes and clears recovery journal")
        _ = try await control.end()
        _ = try await control.call("apply_preset", ["name": "sample"], owner: owner)
        expect(runtime.excluded == [b.id], "applying a preset creates a restorable session")
        _ = try await control.call("delete_preset", ["name": "sample"], owner: owner)
        _ = try await control.end()
        if let snapshot {
            try journal.save(snapshot)
            let recovered = AgentControl(enclosure, journal: journal, inventoryReader: { _, _, _ in inventory }, locate: { _ in false })
            try await recovered.recover()
            expect(recovered.session == nil && !FileManager.default.fileExists(atPath: journal.url.path), "relaunch restores a journal even before TTL")
        }
        _ = try await control.call("begin_test_session", ["ttl_seconds": 1], owner: owner)
        for _ in 0..<40 where control.session != nil { try await Task.sleep(for: .milliseconds(50)) }
        expect(control.session == nil && runtime.excluded == [a.id], "TTL runs restoration")
        _ = try await control.call("begin_test_session", ["end_on_disconnect": true], owner: owner)
        await control.disconnected(UUID())
        expect(control.session != nil, "another client's EOF cannot end the session")
        await control.disconnected(owner)
        expect(control.session == nil, "opt-in owner EOF restores")
        expect(MenuBarOrder.displaced(in: ["b", "c", "a"], desired: ["a", "b", "c"]) == ["a"], "restore only displaced slots")
    } catch { expect(false, "agent tests: \(error)") }
}
