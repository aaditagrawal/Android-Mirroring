import Foundation

// MARK: - Minimal client used by droidctl

public final class AgentClient {
    private var fd: Int32 = -1
    private var reader = SocketLineReader(capacity: 256 * 1024)
    private var nextId = 1

    public init() {}

    public func connect(path: String = AgentAPI.socketPath) throws {
        if fd >= 0 { close(fd); fd = -1 }
        reader.reset()
        var addr = sockaddr_un()
        let bytes = Array(path.utf8)
        guard !bytes.contains(0), bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else {
            throw AgentError.message("socket path is invalid or too long")
        }
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw AgentError.message("socket() failed") }
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        let len = socklen_t(MemoryLayout<sockaddr_un>.size)
        let rc = withUnsafePointer(to: &addr) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, len) }
        }
        if rc != 0 {
            close(fd); fd = -1
            throw AgentError.notRunning
        }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    }

    deinit { if fd >= 0 { close(fd) } }

    /// Wake a blocked call. The caller keeps this connection alive and never reconnects it.
    package func interrupt() { shutdown(fd, SHUT_RDWR) }

    /// Send a request and wait for its response.
    public func call(_ method: String, _ params: [String: Any] = [:]) throws -> [String: Any] {
        // Long-lived clients may run without a run loop to drain Foundation's JSON temporaries.
        try autoreleasepool {
            let id = try send(method, params)
            while true {
                if let result = try decode(readReply(), id: id) { return result }
            }
        }
    }

    package func callMCP(_ method: String, _ params: [String: Any]) throws -> Data {
        let id = try send(method, params, mcp: true)
        let prefix = MCPToolResult.prefix(id: id)
        while true {
            let line = try readReply()
            if line.starts(with: prefix), line.last == 0x7D {
                return line.dropFirst(prefix.count).dropLast()
            }
            // Older apps ignore the extra field. Convert their response without resending the action.
            if let result = try decode(line, id: id) { return try MCPToolResult.encode(result) }
        }
    }

    private func send(_ method: String, _ params: [String: Any], mcp: Bool = false) throws -> Int {
        let id = nextId; nextId += 1
        var req: [String: Any] = ["id": id, "method": method, "params": params]
        if mcp { req["mcp"] = true }
        var data = try JSONSerialization.data(withJSONObject: req, options: .withoutEscapingSlashes)
        data.append(0x0A)
        try data.withUnsafeBytes { raw in
            var off = 0
            while off < raw.count {
                let n = write(fd, raw.baseAddress! + off, raw.count - off)
                if n < 0 && errno == EINTR { continue }
                if n <= 0 { throw AgentError.writeFailed }
                off += n
            }
        }
        return id
    }

    private func readReply() throws -> Data {
        guard let line = reader.nextLine(from: fd) else { throw AgentError.message("connection closed by Android Mirroring") }
        return line
    }

    private func decode(_ line: Data, id: Int) throws -> [String: Any]? {
        guard let obj = try JSONSerialization.jsonObject(with: line) as? [String: Any], obj["id"] as? Int == id else { return nil }
        if let err = obj["error"] as? String { throw AgentError.message(err) }
        return obj["result"] as? [String: Any] ?? [:]
    }
}

public enum AgentError: Error, CustomStringConvertible {
    case notRunning
    case writeFailed
    case message(String)
    public var description: String {
        switch self {
        case .notRunning: return "Android Mirroring is not running"
        case .writeFailed: return "write failed"
        case .message(let m): return m
        }
    }
}
