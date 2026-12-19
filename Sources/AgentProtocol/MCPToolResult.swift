import Foundation

/// Build MCP content where the original result is available, before it crosses the socket.
package enum MCPToolResult {
    // The fixed envelope lets droidctl match a reply without decoding the image or UI tree.
    static func prefix(id: Int) -> Data { Data(#"{"id":\#(id),"mcp":"#.utf8) }

    package static func reply(id: Int, result: [String: Any]) throws -> Data {
        var reply = prefix(id: id)
        reply.append(try encode(result))
        reply.append(0x7D)
        return reply
    }

    static func encode(_ result: [String: Any]) throws -> Data {
        if let image = result["image"] as? String {
            let w = result["width"] as? Int ?? 0, h = result["height"] as? Int ?? 0
            let mime = result["mime"] as? String ?? "image/jpeg"
            var note = "Screenshot \(w)x\(h) px (coordinates use this grid)."
            if result["screen_changed"] as? Bool == false { note += " The screen did not change." }
            if result["still_changing"] as? Bool == true { note += " The screen was still changing (animation or loading)." }
            var extras = result
            for key in ["image", "mime", "width", "height", "device_width", "device_height", "screen_changed", "still_changing", "settle_ms"] {
                extras.removeValue(forKey: key)
            }
            if extras["ok"] as? Bool == true { extras.removeValue(forKey: "ok") }
            if !extras.isEmpty { note = try compactJSON(extras) + "\n" + note }
            // JSONEncoder can copy long unescaped strings such as base64 in bulk.
            let encoder = JSONEncoder()
            encoder.outputFormatting = .withoutEscapingSlashes
            return try encoder.encode(["content": [["type": "image", "data": image, "mimeType": mime],
                                                    ["type": "text", "text": note]]])
        }
        let text: String
        if result.count == 1, let output = result["output"] as? String {
            text = output
        } else if result.count == 1, result["ok"] as? Bool == true {
            text = "ok"
        } else {
            text = try compactJSON(result)
        }
        return try JSONSerialization.data(withJSONObject: ["content": [["type": "text", "text": text]]], options: .withoutEscapingSlashes)
    }

    private static func compactJSON(_ result: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: result, options: .withoutEscapingSlashes)
        return String(decoding: data, as: UTF8.self)
    }
}
