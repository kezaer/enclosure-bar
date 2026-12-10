import Foundation

typealias JSONObject = [String: Any]

enum AgentTools {
    static let version = "2025-06-18"
    // Foundation can identify the CLI symlink's bin directory as Bundle.main.
    static let appBundle: Bundle = {
        guard let binary = Bundle.main.executableURL?.resolvingSymlinksInPath() else { return .main }
        let url = binary.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return url.pathExtension == "app" ? Bundle(url: url) ?? .main : .main
    }()
    static let appVersion = appBundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development"
    static let definitions: [JSONObject] = {
        let string: JSONObject = ["type": "string", "minLength": 1]
        let bool: JSONObject = ["type": "boolean"]
        let ids: JSONObject = ["type": "array", "items": string, "examples": [["com.example.myapp"]]]
        func flag(_ value: Bool) -> JSONObject { ["type": "boolean", "default": value] }
        func object(_ properties: JSONObject, _ required: [String] = []) -> JSONObject {
            ["type": "object", "properties": properties, "required": required, "additionalProperties": false]
        }
        func tool(_ name: String, _ description: String, _ properties: JSONObject = [:], _ required: [String] = []) -> JSONObject {
            ["name": name, "description": description, "inputSchema": object(properties, required)]
        }
        return [
            tool("list_items", "List known status items, visibility policy and hit-tested screen frames (Quartz points).", ["include_macos": flag(true)]),
            tool("begin_test_session", "Snapshot the menu bar and temporarily control visibility. keep_visible accepts future bundle IDs. Ordinary apps share one visibility setting across their icons. Example: hide all and keep com.example.myapp visible.", [
                "hide": ["oneOf": [["enum": ["all", "none"]], ids], "default": "all"] as JSONObject,
                "keep_visible": ids, "new_items": ["enum": ["show", "hide"], "default": "show"],
                "include_macos": flag(false), "label": string, "preset": string, "replace": flag(false),
                "end_on_disconnect": flag(false), "ttl_seconds": ["type": "integer", "minimum": 1, "maximum": 86400, "default": 3600]
            ]),
            tool("set_items", "Change an active session in one batch. Use a list_items ID or bundle ID.", [
                "items": ["type": "array", "minItems": 1, "items": object(["item": string, "visible": bool], ["item", "visible"])] as JSONObject
            ], ["items"]),
            tool("end_test_session", "Restore the original menu bar. Returns unrestored differences. Pass session_id to end only your session. Retry if active is still true.", ["session_id": string]),
            tool("get_status", "Read version, privacy permissions, pause state and active session."),
            tool("wait_for_item", "Wait for a live icon by bundle_id or name. ensure_visible can expand overflow and reveal a hidden item in a session.", [
                "bundle_id": string, "name": string, "timeout_seconds": ["type": "integer", "minimum": 0, "maximum": 300, "default": 15], "ensure_visible": flag(true)
            ]),
            tool("click_item", "In an active test session, click the status item of bundle_id once, as a person would. Hidden or overflowed items are shown first. Fails if the app has several items. Returns the item and its frame.", [
                "bundle_id": string, "session_id": string, "timeout_seconds": ["type": "integer", "minimum": 0, "maximum": 300, "default": 15]
            ], ["bundle_id"]),
            tool("save_preset", "Save current visibility under a name, replacing any previous preset.", ["name": string], ["name"]),
            tool("apply_preset", "Apply saved visibility in the active session, or start a restorable session.", ["name": string], ["name"]),
            tool("list_presets", "List saved visibility preset names."),
            tool("delete_preset", "Delete a named visibility preset.", ["name": string], ["name"])
        ]
    }()

    static func validate(_ name: String, _ args: JSONObject) throws {
        guard let tool = definitions.first(where: { $0["name"] as? String == name }),
              let schema = tool["inputSchema"] as? JSONObject else { throw BarError("Unknown tool: \(name)") }
        try check(args, schema, "arguments")
        if name == "begin_test_session", args["hide"] != nil && args["preset"] != nil { throw BarError("Choose hide or preset.") }
        if name == "wait_for_item", (args["bundle_id"] == nil) == (args["name"] == nil) { throw BarError("Specify one bundle_id or name.") }
    }

    private static func check(_ value: Any, _ schema: JSONObject, _ path: String) throws {
        let error = BarError("Invalid \(path). Check the tool's input schema.")
        if let options = schema["oneOf"] as? [JSONObject] {
            guard options.contains(where: { (try? check(value, $0, path)) != nil }) else { throw error }
            return
        }
        if let choices = schema["enum"] as? [String] {
            guard let s = value as? String, choices.contains(s) else { throw error }
            return
        }
        switch schema["type"] as? String {
        case "object":
            guard let obj = value as? JSONObject, let props = schema["properties"] as? [String: JSONObject],
                  (schema["required"] as? [String] ?? []).allSatisfy({ obj[$0] != nil }) else { throw error }
            for (key, v) in obj {
                guard let p = props[key] else { throw BarError("Unknown argument: \(path).\(key)") }
                try check(v, p, path + "." + key)
            }
        case "array":
            guard let list = value as? [Any], list.count >= (schema["minItems"] as? Int ?? 0),
                  let shape = schema["items"] as? JSONObject else { throw error }
            for item in list { try check(item, shape, path + "[]") }
        case "boolean":
            guard let n = value as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { throw error }
        case "integer":
            guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), let i = value as? Int,
                  i >= (schema["minimum"] as? Int ?? 0), i <= (schema["maximum"] as? Int ?? Int.max) else { throw error }
        case "string":
            guard let s = value as? String, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw error }
        default: throw error
        }
    }
}

enum AgentRPC {
    static func encode(_ json: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    static func failure(_ id: Any?, _ code: Int, _ message: String) -> JSONObject {
        ["jsonrpc": "2.0", "id": id ?? NSNull(), "error": ["code": code, "message": message] as JSONObject]
    }

    static func respond(_ line: Data, mcp: Bool, call: (String, JSONObject) throws -> JSONObject) -> JSONObject? {
        guard let json = try? JSONSerialization.jsonObject(with: line, options: .fragmentsAllowed) else { return failure(nil, -32700, "Parse error") }
        guard let req = json as? JSONObject, req["jsonrpc"] as? String == "2.0", let method = req["method"] as? String else {
            return failure(nil, -32600, "Invalid Request")
        }
        guard let id = req["id"] else { return nil } // Includes notifications/initialized.
        guard id is String || (id as? NSNumber).map({ CFGetTypeID($0) != CFBooleanGetTypeID() }) == true else {
            return failure(nil, -32600, "Invalid request ID")
        }
        guard req["params"] == nil || req["params"] is JSONObject else { return failure(id, -32602, "Expected named parameters") }
        let params = req["params"] as? JSONObject ?? [:]
        func success(_ value: JSONObject) -> JSONObject { ["jsonrpc": "2.0", "id": id, "result": value] }
        do {
            if !mcp {
                try AgentTools.validate(method, params)
                return success(try call(method, params))
            }
            switch method {
            case "initialize":
                return success(["protocolVersion": AgentTools.version, "capabilities": ["tools": JSONObject()], "serverInfo": ["name": "enclosure-bar", "version": AgentTools.appVersion]])
            case "ping": return success([:])
            case "tools/list": return success(["tools": AgentTools.definitions])
            case "tools/call":
                guard let name = params["name"] as? String, params["arguments"] == nil || params["arguments"] is JSONObject else { return failure(id, -32602, "Expected tool name and arguments") }
                let args = params["arguments"] as? JSONObject ?? [:]
                try AgentTools.validate(name, args)
                let value = try call(name, args)
                let content = String(decoding: try encode(value), as: UTF8.self)
                return success(["content": [["type": "text", "text": content]], "structuredContent": value])
            default: return failure(id, -32601, "Method not found")
            }
        } catch {
            if mcp { return success(["isError": true, "content": [["type": "text", "text": error.localizedDescription]]]) }
            return failure(id, -32000, error.localizedDescription)
        }
    }
}
