import Foundation

/// A Model Context Protocol server for `SheetTools`: one JSON-RPC message in, at most one out. It keeps no
/// state between messages, so it can sit behind any transport (stdin and stdout in `lean-sheets-mcp`).
///
/// It answers both generations of the protocol. Clients up to 2025-11-25 open with `initialize`; from
/// 2026-07-28 there's no handshake, each request says its version in `_meta`, and the client asks
/// `server/discover` what the server speaks.
public enum MCPServer {
    public static let name = "lean-sheets"
    public static let version = "0.1.0"
    static let modernVersions = ["2026-07-28"]
    static let handshakeVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    static let versionKey = "io.modelcontextprotocol/protocolVersion"

    static let instructions = "Reads and edits spreadsheet files (.csv, .tsv, .xlsx) on this computer by path, and "
        + "reads .ods and .xls. Start with describe_workbook and read with read_range. Change cells with "
        + "write_cells, and whole rows and columns with insert, delete and sort. Each change is saved in the "
        + "file's own format and leaves everything else in it as it was."

    /// Answers one line of input. Nil for a notification, which gets no reply.
    public static func handle(line: String) -> String? {
        guard let message = JSON.parse(line), message.object != nil else {
            return error(id: .null, code: -32700, "That line isn't a JSON object.").line
        }
        return handle(message)?.line
    }

    public static func handle(_ message: JSON) -> JSON? {
        guard let id = message["id"], id != .null else { return nil }  // a notification
        guard let method = message["method"]?.string else { return nil }  // a reply to something we never asked
        let params = message["params"] ?? .object([:])

        // A request that names its version is from a client without the handshake.
        let asked = params["_meta"]?[versionKey]?.string
        if let asked, !modernVersions.contains(asked) {
            return error(id: id, code: -32022, "Protocol version \(asked) isn't supported.",
                         data: ["supported": .array(modernVersions.map(JSON.string)), "requested": .string(asked)])
        }
        let modern = asked != nil || method == "server/discover"
        func result(_ fields: [String: JSON]) -> JSON {
            var fields = fields
            if modern { fields["resultType"] = "complete" }
            return ["jsonrpc": "2.0", "id": id, "result": .object(fields)]
        }

        switch method {
        case "initialize":
            let wanted = params["protocolVersion"]?.string ?? ""
            return result([
                "protocolVersion": .string(handshakeVersions.contains(wanted) ? wanted : handshakeVersions[0]),
                "capabilities": ["tools": [:]],
                "serverInfo": ["name": .string(name), "title": "Lean Sheets", "version": .string(version)],
                "instructions": .string(instructions),
            ])
        case "server/discover":
            return result([
                "supportedVersions": .array(modernVersions.map(JSON.string)),
                "capabilities": ["tools": [:]],
                "_meta": ["io.modelcontextprotocol/serverInfo": ["name": .string(name), "version": .string(version)]],
                "instructions": .string(instructions),
                "ttlMs": 3_600_000,
                "cacheScope": "public",
            ])
        case "ping":
            return result([:])
        case "tools/list":
            var fields: [String: JSON] = ["tools": .array(SheetTools.tools.map(describe))]
            if modern { fields["ttlMs"] = 3_600_000; fields["cacheScope"] = "public" }
            return result(fields)
        case "tools/call":
            guard let tool = params["name"]?.string, SheetTools.tools.contains(where: { $0.name == tool }) else {
                return error(id: id, code: -32602, "Unknown tool: \(params["name"]?.string ?? "")")
            }
            do {
                let text = try SheetTools.call(tool, params["arguments"] ?? .object([:]))
                return result(["content": [["type": "text", "text": .string(text)]]])
            } catch let failure as SheetTools.Failure {
                return result(["content": [["type": "text", "text": .string(failure.message)]], "isError": true])
            } catch {
                return result(["content": [["type": "text", "text": .string("The tool failed: \(error)")]], "isError": true])
            }
        default:
            return error(id: id, code: -32601, "Method not found: \(method)")
        }
    }

    static func describe(_ tool: SheetTools.Tool) -> JSON {
        [
            "name": .string(tool.name),
            "title": .string(tool.title),
            "description": .string(tool.description),
            "inputSchema": tool.inputSchema,
            "annotations": [
                "title": .string(tool.title),
                "readOnlyHint": .bool(tool.readOnly),
                // A write replaces what the cells held, and writing the same cells twice changes nothing more.
                "destructiveHint": .bool(!tool.readOnly),
                "idempotentHint": true,
                "openWorldHint": false,
            ],
        ]
    }

    static func error(id: JSON, code: Int, _ message: String, data: JSON? = nil) -> JSON {
        var body: [String: JSON] = ["code": .number(Double(code)), "message": .string(message)]
        if let data { body["data"] = data }
        return ["jsonrpc": "2.0", "id": id, "error": .object(body)]
    }
}
