import Foundation

/// A small, synchronous stdio MCP server. The dispatcher has no access to the
/// filesystem or a shell. Only typed display queries and GUI actions are exposed.
public enum ToolProtocol {
    private static let supportedVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    private static let actions = [
        "light", "dim", "temperature", "gamma", "redGamma", "greenGamma", "blueGamma", "contrast", "tint", "red",
        "green", "blue", "boost", "nits", "ambient",
        "night", "tone", "hdr", "mode", "preset", "reset", "profile", "virtual",
    ]
    private static let queries = ["displays", "modes", "signal", "status", "profiles", "state", "virtuals"]
    typealias Object = [String: Any]

    private static func tool(_ name: String, _ description: String, _ operations: [String], writes: Bool) -> Object {
        let properties: Object = [
            "operation": ["type": "string", "enum": operations],
            "target": ["type": "string", "description": "Display ID or saved profile / virtual display UUID"],
            "value": [
                "type": "string",
                "description":
                    "Setting as a string, e.g. 50 for percent, 5000 for kelvin, on/off for flags, or an exact mode ID",
            ],
        ]
        return [
            "name": name, "description": description,
            "inputSchema": [
                "type": "object", "properties": properties, "required": ["operation"], "additionalProperties": false,
            ] as Object,
            "annotations": ["readOnlyHint": !writes, "destructiveHint": writes, "openWorldHint": false],
        ]
    }

    private static var tools: [Object] {
        [
            tool(
                "display_query",
                "List displays and modes, inspect session status, display state and saved profiles or virtual displays.",
                queries, writes: false),
            tool(
                "display_change",
                "Apply a setting to an explicit target. Requires opt-in in the app. Display layout changes must be confirmed on the Mac.",
                actions, writes: true),
        ]
    }

    public static func response(to data: Data, run: ([String]) throws -> String) -> Data? {
        var id: Any = NSNull()
        func encode(_ name: String, _ body: Object) -> Data? {
            try? JSONSerialization.data(
                withJSONObject: ["jsonrpc": "2.0", "id": id, name: body], options: [.withoutEscapingSlashes])
        }
        func error(_ code: Int, _ message: String) -> Data? { encode("error", ["code": code, "message": message]) }
        guard data.count <= 131072, let json = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
        else { return error(-32700, "Parse error") }
        guard let request = json as? Object, request["jsonrpc"] as? String == "2.0",
            let method = request["method"] as? String
        else { return error(-32600, "Invalid request") }
        guard let rawID = request["id"] else { return nil }
        guard rawID is String || (rawID is NSNumber && CFGetTypeID(rawID as CFTypeRef) != CFBooleanGetTypeID()) else {
            return error(-32600, "Invalid id")
        }
        id = rawID
        let params = request["params"] as? Object ?? [:]
        switch method {
        case "initialize":
            let requested = params["protocolVersion"] as? String ?? ""
            let version = supportedVersions.contains(requested) ? requested : supportedVersions[0]
            return encode(
                "result",
                [
                    "protocolVersion": version, "capabilities": ["tools": ["listChanged": false]],
                    "serverInfo": ["name": "LumaDeck", "version": "0.6.0"],
                ])
        case "ping": return encode("result", [:])
        case "tools/list": return encode("result", ["tools": tools])
        case "tools/call":
            guard let name = params["name"] as? String, let args = params["arguments"] as? [String: String],
                args.keys.allSatisfy({ ["operation", "target", "value"].contains($0) }),
                let op = args["operation"],
                (name == "display_change" && actions.contains(op)) || (name == "display_query" && queries.contains(op))
            else { return error(-32602, "Invalid tool or operation") }
            let noTarget = ["displays", "status", "profiles", "virtuals"].contains(op)
            let needsValue = name == "display_change" && !["profile", "reset", "virtual"].contains(op)
            guard noTarget == (args["target"] == nil), needsValue == (args["value"] != nil),
                args.values.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 512 })
            else { return error(-32602, "Invalid arguments") }
            do {
                let text = try run([op] + [args["target"], args["value"]].compactMap { $0 })
                return encode("result", ["content": [["type": "text", "text": text]], "isError": false])
            } catch {
                return encode(
                    "result", ["content": [["type": "text", "text": error.localizedDescription]], "isError": true])
            }
        default: return error(-32601, "Method not found")
        }
    }
}
