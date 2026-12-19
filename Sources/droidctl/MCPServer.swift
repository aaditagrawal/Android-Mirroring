import AgentProtocol
import Foundation

final class MCPServer {
    private static let version = "2026-07-28"
    private static let legacyVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    private static let supported = [version] + legacyVersions
    private static let logLevels = ["debug", "info", "notice", "warning", "error", "critical", "alert", "emergency"]
    private static let serverInfo = ["name": "android-mirroring",
                                     "version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.1.0"]
    private static let capabilities = ["tools": ["listChanged": false]]
    private static let instructions = """
        Control the Android phone mirrored by Android Mirroring. Start with screenshot. Actions wait for the screen \
        to settle and return the next screenshot unless you pass screenshot:false. Prefer tap_element for visible \
        text and launch_app for app names. Use batch for known sequences, screen_text to read without an image, \
        and wait_for to wait for text. If you resize a screenshot, pass the same max_dimension with coordinates.
        """

    // Only a legacy handshake allows tools without per-request metadata. Modern requests never set this.
    private var legacyInitialized = false
    private let calls = MCPToolCalls()
    private let outputLock = NSLock()

    static var tools: [[String: Any]] {
        AgentTools.all.map { ["name": $0.name, "description": $0.description, "inputSchema": $0.schema] }
    }

    // The catalog and discovery data are identical for every client. Never cache phone data.
    private static let toolList = Result { try encode(["tools": tools]) }
    private static let discovery = Result {
        try encode(["supportedVersions": supported, "capabilities": capabilities, "instructions": instructions])
    }
    private static let complete = Result {
        try encode(["resultType": "complete", "_meta": ["io.modelcontextprotocol/serverInfo": serverInfo]])
    }

    private static func encode(_ value: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .withoutEscapingSlashes, .sortedKeys])
    }

    func run() {
        var reader = SocketLineReader()
        while let line = reader.nextLine(from: STDIN_FILENO, acceptFinalLine: true) {
            autoreleasepool { respond(to: line) }
        }
        calls.finish()
    }

    private static func identifier(_ value: Any?) -> Data? {
        if let string = value as? String { return try? encode(string) }
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              let integer = number as? Int else { return nil }
        return Data(String(integer).utf8)
    }

    private func respond(to line: Data) {
        guard let json = try? JSONSerialization.jsonObject(with: line, options: .fragmentsAllowed) else {
            return fail(nil, -32700, "Parse error")
        }
        guard let msg = json as? [String: Any] else { return fail(nil, -32600, "Invalid request") }
        let id = Self.identifier(msg["id"])
        guard msg["jsonrpc"] as? String == "2.0", let method = msg["method"] as? String else {
            return fail(id, -32600, "Invalid request")
        }
        if msg["id"] == nil {
            if method == "notifications/cancelled", let params = msg["params"] as? [String: Any],
               let target = Self.identifier(params["requestId"]), params["reason"] == nil || params["reason"] is String {
                calls.cancel(target)
            }
            return
        }
        guard let id else { return fail(nil, -32600, "Expected a string or integer request ID") }
        guard let params = (msg["params"] ?? [:]) as? [String: Any],
              let meta = (params["_meta"] ?? [:]) as? [String: Any] else {
            return fail(id, -32602, "Expected objects for params and _meta")
        }
        do {
            try dispatch(id, method, params, meta)
        } catch {
            fail(id, -32603, "Could not encode response")
        }
    }

    private func dispatch(_ id: Data, _ method: String, _ params: [String: Any], _ meta: [String: Any]) throws {
        let version = meta["io.modelcontextprotocol/protocolVersion"]
        let capabilities = meta["io.modelcontextprotocol/clientCapabilities"]
        let info = meta["io.modelcontextprotocol/clientInfo"]
        let level = meta["io.modelcontextprotocol/logLevel"]
        let modern = method == "server/discover" || version != nil || capabilities != nil || info != nil || level != nil
            || (!legacyInitialized && method != "initialize" && method != "ping")
        if modern {
            guard let version = version as? String, capabilities is [String: Any] else {
                return fail(id, -32602, "Expected protocolVersion and clientCapabilities in params._meta")
            }
            guard version == Self.version else {
                return fail(id, -32022, "Unsupported protocol version", ["requested": version, "supported": Self.supported])
            }
            if let info {
                guard let client = info as? [String: Any], client["name"] is String, client["version"] is String else {
                    return fail(id, -32602, "Expected clientInfo with a name and version")
                }
            }
            if let level, !Self.logLevels.contains(level as? String ?? "") { return fail(id, -32602, "Invalid logLevel") }
            if let token = meta["progressToken"], Self.identifier(token) == nil { return fail(id, -32602, "Invalid progressToken") }
        }

        switch method {
        case "initialize" where !modern:
            guard let requested = params["protocolVersion"] as? String else {
                return fail(id, -32602, "Expected protocolVersion")
            }
            let version = Self.legacyVersions.contains(requested) ? requested : Self.legacyVersions[0]
            try send(id, Self.encode(["protocolVersion": version, "capabilities": Self.capabilities,
                                      "serverInfo": Self.serverInfo, "instructions": Self.instructions]))
            legacyInitialized = true
        case "ping" where !modern:
            try send(id, Data("{}".utf8))
        case "server/discover":
            try send(id, Self.discovery.get(), modern: true, cacheable: true)
        case "tools/list":
            guard params["cursor"] == nil else { return fail(id, -32602, "Invalid cursor: tools/list has one page") }
            try send(id, Self.toolList.get(), modern: modern, cacheable: true)
        case "tools/call":
            guard let name = params["name"] as? String, var args = (params["arguments"] ?? [:]) as? [String: Any] else {
                return fail(id, -32602, "Expected a tool name and optional arguments object")
            }
            guard params["requestState"] == nil, params["inputResponses"] == nil else {
                return fail(id, -32602, "No tool requested additional input")
            }
            guard let tool = AgentTools.named(name) else {
                if modern { return fail(id, -32602, "Unknown tool: \(name)") }
                return try send(id, Self.toolError("Unknown tool \(name)"))
            }
            if let problem = tool.inputError(args) {
                return try send(id, Self.toolError(problem), modern: modern)
            }
            if tool.isAction, args["screenshot"] == nil { args["screenshot"] = true }
            if modern { args["_stateless"] = true }
            calls.submit(id, name, args) { result in
                do {
                    switch result {
                    case .success(let data): try self.send(id, data, modern: modern)
                    case .failure(let error): try self.send(id, Self.toolError("Error: \(error)"), modern: modern)
                    }
                } catch {
                    self.fail(id, -32603, "Could not encode tool result")
                }
            }
        default:
            fail(id, -32601, "Method not found: \(method)")
        }
    }

    private static func toolError(_ message: String) throws -> Data {
        try encode(["content": [["type": "text", "text": message]], "isError": true])
    }

    private func fail(_ id: Data?, _ code: Int, _ message: String, _ data: [String: Any]? = nil) {
        var error: [String: Any] = ["code": code, "message": message]
        error["data"] = data
        var response = Data(#"{"jsonrpc":"2.0","error":"#.utf8)
        response.append((try? Self.encode(error)) ?? Data(#"{"code":-32603,"message":"Internal error"}"#.utf8))
        if let id { response.append(contentsOf: #","id":"#.utf8); response.append(id) }
        response.append(contentsOf: "}\n".utf8)
        outputLock.withLock { FileHandle.standardOutput.write(response) }
    }

    private func send(_ id: Data, _ result: Data, modern: Bool = false, cacheable: Bool = false) throws {
        var response = Data(#"{"jsonrpc":"2.0","id":"#.utf8)
        response.reserveCapacity(result.count + id.count + 256)
        response.append(id)
        response.append(contentsOf: #","result":"#.utf8)
        if modern {
            // Both objects are nonempty. Join their members without decoding images or UI trees.
            response.append(try Self.complete.get().dropLast())
            if cacheable { response.append(contentsOf: #","ttlMs":300000,"cacheScope":"public""#.utf8) }
            response.append(0x2C)
            response.append(result.dropFirst())
        } else {
            response.append(result)
        }
        response.append(contentsOf: "}\n".utf8)
        outputLock.withLock { FileHandle.standardOutput.write(response) }
    }
}
