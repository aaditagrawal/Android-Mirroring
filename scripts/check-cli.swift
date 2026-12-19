import Foundation

func check(_ value: Bool, _ message: String) throws {
    if !value { throw NSError(domain: "CLI smoke check", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
}

func run(_ executable: String, _ arguments: [String], input: String = "") throws -> (Int32, String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    // Never launch the installed app, even if a malformed request slips past validation.
    process.environment = ["ANDROID_MIRRORING_SOCKET": String(repeating: "x", count: 104)]
    let stdin = Pipe(), stdout = Pipe()
    process.standardInput = stdin
    process.standardOutput = stdout
    process.standardError = FileHandle.standardError
    try process.run()
    stdin.fileHandleForWriting.write(Data(input.utf8))
    try stdin.fileHandleForWriting.close()
    let output = stdout.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (process.terminationStatus, String(decoding: output, as: UTF8.self))
}

let executable = CommandLine.arguments[1]
let (helpStatus, help) = try run(executable, ["--help"])
try check(helpStatus == 0 && help.contains("screenshot"), "CLI help failed")
let (toolsStatus, toolsJSON) = try run(executable, ["tools"])
let tools = try JSONSerialization.jsonObject(with: Data(toolsJSON.utf8)) as! [[String: Any]]
try check(toolsStatus == 0 && !tools.isEmpty, "CLI tool catalog is empty")
let requests = """
{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}
{"jsonrpc":"2.0","method":"notifications/initialized"}
{"jsonrpc":"2.0","id":2,"method":"tools/list"}
{"jsonrpc":"2.0","id":3,"method":"ping"}
{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"missing_tool","arguments":{}}}
{"jsonrpc":"2.0","id":5,"method":"missing_method"}
{"jsonrpc":"2.0","id":"again\\n\\\"📱","method":"tools/list"}
"""
let (mcpStatus, output) = try run(executable, ["mcp"], input: requests)
let replies = try output.split(separator: "\n").map {
    try JSONSerialization.jsonObject(with: Data($0.utf8)) as! [String: Any]
}
try check(mcpStatus == 0 && replies.count == 6, "MCP framing or notification handling failed")
try check(replies.prefix(5).map { $0["id"] as? Int } == [1, 2, 3, 4, 5], "MCP response IDs changed")
try check(replies[5]["id"] as? String == "again\n\"📱", "Cached catalog lost its escaped request ID")
let initialization = replies[0]["result"] as? [String: Any]
try check(initialization?["protocolVersion"] as? String == "2025-06-18", "MCP initialization failed")
for index in [1, 5] {
    let listed = (replies[index]["result"] as? [String: Any])?["tools"] as? NSArray
    try check(listed?.isEqual(to: tools) == true, "CLI and MCP tool schemas diverged")
}
try check((replies[3]["result"] as? [String: Any])?["isError"] as? Bool == true, "Unknown tool did not fail")
try check((replies[4]["error"] as? [String: Any])?["code"] as? Int == -32601, "Unknown method did not fail")

let meta = #"{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}"#
let modern = """
{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{"_meta":\(meta)}}
{"jsonrpc":"2.0","id":2,"method":"server/discover","params":{"_meta":\(meta)}}
{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"status","_meta":{"io.modelcontextprotocol/protocolVersion":"2099-01-01","io.modelcontextprotocol/clientCapabilities":{}}}}
{"jsonrpc":"2.0","id":4,"method":"tools/list"}
{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"_meta":\(meta),"name":"missing_tool"}}
{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"_meta":\(meta),"name":"tap","arguments":{"x":true,"y":1}}}
{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"_meta":\(meta),"name":"status","arguments":[]}}
{"jsonrpc":"2.0","id":8,"method":"ping","params":{"_meta":\(meta)}}
{"jsonrpc":"2.0","id":9,"method":"initialize","params":{"protocolVersion":"2099-01-01"}}
{"jsonrpc":"2.0","method":"notifications/initialized"}
{"jsonrpc":"2.0","id":10,"method":"tools/list","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28"}}}
{"jsonrpc":"2.0","id":11,"method":"tools/list","params":{"_meta":\(meta)}}
{"jsonrpc":"2.0","id":12,"method":"tools/list"}
{"jsonrpc":"2.0","id":13,"method":"server/discover"}
{"jsonrpc":"2.0","id":14,"method":"tools/list","params":{"_meta":{"io.modelcontextprotocol/clientCapabilities":{}}}}
{"jsonrpc":"2.0","id":true,"method":"tools/list"}
broken JSON
{"jsonrpc":"2.0","id":17,"method":"tools/call","params":{"_meta":\(meta),"name":"status"}}
"""
let (status, transcript) = try run(executable, ["mcp"], input: modern)
let messages = try transcript.split(separator: "\n").map {
    try JSONSerialization.jsonObject(with: Data($0.utf8)) as! [String: Any]
}
try check(status == 0 && messages.count == 17, "Stateless framing or malformed request recovery failed")
func result(_ id: Int) -> [String: Any] { messages[id - 1]["result"] as? [String: Any] ?? [:] }
func error(_ id: Int) -> [String: Any] { messages[id - 1]["error"] as? [String: Any] ?? [:] }
for id in 1...messages.count where id != 15 && id != 16 {
    try check(messages[id - 1]["id"] as? Int == id, "Wrong response ID for request \(id)")
}
let versions = result(2)["supportedVersions"] as? [String] ?? []
let capabilities = result(2)["capabilities"] as? [String: Any]
try check(versions.first == "2026-07-28" && versions.contains("2025-11-25") && capabilities?["tools"] != nil, "Discovery failed")
for id in [1, 2, 6, 11, 17] {
    let response = result(id)
    let metadata = response["_meta"] as? [String: Any]
    let info = metadata?["io.modelcontextprotocol/serverInfo"] as? [String: String]
    try check(response["resultType"] as? String == "complete" && info?["name"] == "android-mirroring" && info?["version"] != nil,
              "Incomplete result for request \(id)")
    if id == 6 || id == 17 {
        let text = (response["content"] as? [[String: String]])?.first?["text"]
        try check(response["isError"] as? Bool == true && text?.contains(id == 6 ? "'x'" : "socket path") == true,
                  "Tool validation or execution error missing for request \(id)")
        try check(response["ttlMs"] == nil && response["cacheScope"] == nil, "Tool calls must not be cached")
    } else {
        try check((response["ttlMs"] as? Int ?? -1) >= 0 && response["cacheScope"] as? String == "public", "Invalid cache hints")
    }
}
for id in [1, 11, 12] {
    try check((result(id)["tools"] as? NSArray)?.isEqual(to: tools) == true, "Inconsistent catalog for request \(id)")
}
try check(result(9)["protocolVersion"] as? String == "2025-11-25" && result(12)["resultType"] == nil, "Legacy fallback failed")
let mismatch = error(3)["data"] as? [String: Any]
try check(mismatch?["requested"] as? String == "2099-01-01" && mismatch?["supported"] as? [String] == versions, "Version hints differ")
for (id, code) in [3: -32022, 4: -32602, 5: -32602, 7: -32602, 8: -32601, 10: -32602, 13: -32602, 14: -32602, 15: -32600, 16: -32700] {
    try check(error(id)["code"] as? Int == code, "Wrong protocol error for request \(id)")
}

// Hold a real socket request open so cancellation cannot race a fast tool completion.
func checkToolCalls() throws {
    let path = "/tmp/am-mcp-\(UUID().uuidString).sock"
    let listener = socket(AF_UNIX, SOCK_STREAM, 0)
    defer { close(listener); unlink(path) }
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
    let bound = withUnsafePointer(to: &address) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
    try check(bound == 0 && listen(listener, 1) == 0, "Could not create test socket")
    func connection() throws -> FileHandle {
        var event = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
        try check(poll(&event, 1, 5000) == 1, "Timed out waiting for the MCP bridge")
        return FileHandle(fileDescriptor: accept(listener, nil, nil), closeOnDealloc: true)
    }

    let process = Process(), input = Pipe(), output = Pipe()
    process.executableURL = URL(fileURLWithPath: executable)
    process.environment = ["ANDROID_MIRRORING_SOCKET": path]
    process.arguments = ["mcp"]
    process.standardInput = input
    process.standardOutput = output
    try process.run()
    defer { if process.isRunning { process.terminate() } }
    func send(_ line: String) throws { try input.fileHandleForWriting.write(contentsOf: Data((line + "\n").utf8)) }
    func request(_ socket: FileHandle, _ name: String) throws -> [String: Any] {
        var line = Data()
        while line.last != 10 {
            var event = pollfd(fd: socket.fileDescriptor, events: Int16(POLLIN), revents: 0)
            try check(poll(&event, 1, 5000) == 1, "Timed out waiting for \(name)")
            let chunk = socket.availableData
            try check(!chunk.isEmpty, "Connection closed before \(name)")
            line.append(chunk)
        }
        let message = try JSONSerialization.jsonObject(with: line) as! [String: Any]
        try check(message["method"] as? String == name && message["mcp"] as? Bool == true, "Expected \(name) on the app socket")
        return message["params"] as! [String: Any]
    }

    try send(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"_meta":\#(meta),"name":"wait"}}"#)
    let first = try connection()
    _ = try request(first, "wait")
    try send(#"{"jsonrpc":"2.0","id":"1","method":"tools/call","params":{"_meta":\#(meta),"name":"rotate"}}"#)
    try send(#"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":"1"}}"#)
    try send(#"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":1}}"#)
    try send(#"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"_meta":\#(meta),"name":"tap","arguments":{"x":100,"y":200}}}"#)
    let second = try connection()
    let args = try request(second, "tap")
    try check(args["screenshot"] as? Bool == true && args["_stateless"] as? Bool == true, "Wrong action defaults")
    try second.write(contentsOf: Data(#"{"id":1,"mcp":{"content":[{"type":"image","data":"YQ==","mimeType":"image/png"}]}}"#.utf8) + [10])
    try send(#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"_meta":\#(meta),"name":"rotate"}}"#)
    _ = try request(second, "rotate")
    try second.close() // The action ran but its response was lost. Never replay it.
    try send(#"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"_meta":\#(meta),"name":"status"}}"#)
    let third = try connection()
    _ = try request(third, "status")
    try third.write(contentsOf: Data(#"{"id":1,"result":{"output":"older app"}}"#.utf8) + [10])
    try input.fileHandleForWriting.close()
    let replies = try output.fileHandleForReading.readDataToEndOfFile().split(separator: 10).map {
        try JSONSerialization.jsonObject(with: $0) as! [String: Any]
    }
    process.waitUntilExit()
    try check(process.terminationStatus == 0 && replies.map { $0["id"] as? Int } == [2, 3, 4], "Cancelled or missing reply")
    let results = replies.map { $0["result"] as! [String: Any] }
    try check(results.allSatisfy { $0["resultType"] as? String == "complete" }, "Missing tool result type")
    try check((results[0]["content"] as? [[String: String]])?.first?["data"] == "YQ==", "Lost screenshot")
    try check(results[1]["isError"] as? Bool == true, "Lost reply reported as success")
    try check((results[2]["content"] as? [[String: String]])?.first?["text"] == "older app", "Lost older app result")
}
try checkToolCalls()
print("CLI and MCP checks passed (\(tools.count) tools; no phone used)")
