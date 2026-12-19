import AgentProtocol
import Foundation

// MARK: - MCP server

final class MCPServer {
    private var client: AgentClient?

    static var tools: [[String: Any]] {
        AgentTools.all.map { ["name": $0.name, "description": $0.description, "inputSchema": $0.schema] }
    }

    // The catalog is immutable for the lifetime of this process. Only the request ID changes.
    private static let toolList = Result {
        try JSONSerialization.data(withJSONObject: ["tools": tools], options: .withoutEscapingSlashes)
    }

    func run() {
        var reader = SocketLineReader()
        while let line = reader.nextLine(from: STDIN_FILENO, acceptFinalLine: true) {
            autoreleasepool { try? respond(to: line) }
        }
    }

    private func respond(to line: Data) throws {
        guard !line.isEmpty, let msg = try JSONSerialization.jsonObject(with: line) as? [String: Any],
              let id = msg["id"] else { return } // Ignore notifications.
        let method = msg["method"] as? String ?? ""
        let params = msg["params"] as? [String: Any] ?? [:]
        let result: Data
        var isError = false
        switch method {
        case "initialize":
            let requested = params["protocolVersion"] as? String ?? "2025-06-18"
            result = try JSONSerialization.data(withJSONObject: [
                "protocolVersion": requested,
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": "android-mirroring", "version": "1.0.0"],
                "instructions": """
                Controls the user's Android phone through Android Mirroring (live, low-latency).
                Every action (tap, swipe, type_text, press_key, tap_element, launch_app, ...) waits for the screen \
                to settle and returns a screenshot, so the loop is: act → look at the returned image → act. Call \
                screenshot only at the start. Pass screenshot:false on steps whose result you don't need to see.
                Prefer tap_element (taps visible text via OCR) and launch_app (by app name) over coordinates. \
                Use batch for known multi-step sequences, screen_text to read text cheaply, and wait_for to wait for \
                something to load. Coordinates are pixels of the most recent screenshot. The phone does not need to \
                be locked or idle; the user may be watching the mirror window.
                """,
            ], options: .withoutEscapingSlashes)
        case "ping":
            result = Data("{}".utf8)
        case "tools/list":
            result = try Self.toolList.get()
        case "tools/call":
            result = try callTool(params["name"] as? String ?? "", params["arguments"] as? [String: Any] ?? [:])
        default:
            result = try JSONSerialization.data(withJSONObject: ["code": -32601, "message": "method not found: \(method)"])
            isError = true
        }
        // Only the envelope is literal. Both the client-supplied ID and the result are encoded JSON.
        let identifier = try JSONSerialization.data(withJSONObject: id, options: [.fragmentsAllowed, .withoutEscapingSlashes])
        var response = Data(#"{"jsonrpc":"2.0","id":"#.utf8)
        response.reserveCapacity(result.count + identifier.count + 40)
        response.append(identifier)
        response.append(contentsOf: (isError ? ",\"error\":" : ",\"result\":").utf8)
        response.append(result)
        response.append(contentsOf: "}\n".utf8)
        FileHandle.standardOutput.write(response)
    }

    private func callTool(_ name: String, _ args: [String: Any]) throws -> Data {
        guard let tool = AgentTools.named(name) else {
            return try toolError("Unknown tool \(name)")
        }
        var args = args
        if tool.isAction, args["screenshot"] == nil { args["screenshot"] = true }
        do {
            return try call(name, args)
        } catch {
            return try toolError("Error: \(error)")
        }
    }

    private func toolError(_ message: String) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["content": [["type": "text", "text": message]], "isError": true])
    }

    /// Calls the app, reconnecting once if the app restarted.
    private func call(_ method: String, _ params: [String: Any]) throws -> Data {
        if client == nil { client = try connectClient() }
        do {
            return try client!.callMCP(method, params)
        } catch AgentError.message(let m) where m.contains("connection closed") || m.contains("write failed") {
            client = try connectClient()
            return try client!.callMCP(method, params)
        }
    }
}
