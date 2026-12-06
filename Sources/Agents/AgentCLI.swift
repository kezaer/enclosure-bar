import Foundation

enum AgentCLI {
    static func run(_ argv: [String]) throws {
        let client = ControlClient()
        if argv.first == "mcp" {
            let input = JSONLines(STDIN_FILENO)
            while let line = try input.next() {
                if let response = AgentRPC.respond(line, mcp: true, call: client.call) { try JSONLines.send(response, to: STDOUT_FILENO) }
            }
            return
        }
        guard argv.count >= 2 else { throw BarError("Usage: enclosure-bar ctl COMMAND [JSON object or --flags]. Use ctl --help for commands.") }
        let aliases = ["test-begin": "begin_test_session", "test-end": "end_test_session", "list": "list_items", "status": "get_status"]
        if argv[1] == "--help" {
            try JSONLines.send(["commands": AgentTools.definitions, "aliases": aliases], to: STDOUT_FILENO)
            return
        }
        let name = aliases[argv[1]] ?? argv[1].replacingOccurrences(of: "-", with: "_")
        let tokens = Array(argv.dropFirst(2))
        var args: JSONObject = [:]
        if tokens.count == 1, tokens[0].hasPrefix("{") {
            guard let object = try JSONSerialization.jsonObject(with: Data(tokens[0].utf8)) as? JSONObject else { throw BarError("Expected a JSON object.") }
            args = object
        } else {
            var i = 0
            while i < tokens.count {
                let flag = tokens[i]
                i += 1
                if flag == "--json" { continue }
                guard flag.hasPrefix("--") else { throw BarError("Expected an option, got \(flag)") }
                let key = flag == "--show" ? "keep_visible" : String(flag.dropFirst(2)).replacingOccurrences(of: "-", with: "_")
                guard i < tokens.count, !tokens[i].hasPrefix("--") else { args[key] = true; continue }
                let raw = tokens[i]
                i += 1
                if key == "keep_visible" || (key == "hide" && !["none", "all"].contains(raw)) {
                    let ids = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String] ?? raw.components(separatedBy: ",")
                    args[key] = (args[key] as? [String] ?? []) + ids
                } else if ["name", "label", "bundle_id", "preset"].contains(key) { args[key] = raw }
                else { args[key] = (try? JSONSerialization.jsonObject(with: Data(raw.utf8), options: .fragmentsAllowed)) ?? raw }
            }
        }
        try AgentTools.validate(name, args)
        try JSONLines.send(try client.call(name, args), to: STDOUT_FILENO)
        if name == "begin_test_session", args["end_on_disconnect"] as? Bool == true {
            // Keep the lease while a script holds stdin open. SIGTERM also closes the socket.
            withExtendedLifetime(client) { while readLine() != nil {} }
        }
    }
}
