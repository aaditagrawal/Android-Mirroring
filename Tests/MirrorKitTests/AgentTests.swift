import AgentProtocol
import Darwin
import Foundation
@testable import MirrorKit
import Testing

@Suite(.serialized)
@MainActor
struct AgentTests {
    private func server(path: String) -> AgentServer {
        AgentServer(controller: MirrorController(devices: DeviceManager()), path: path)
    }

    @Test func testToolCatalogHasUniqueNamesAndValidSchemas() throws {
        let names = AgentTools.all.map(\.name)
        #expect(names.count == Set(names).count)
        for tool in AgentTools.all {
            #expect(JSONSerialization.isValidJSONObject(tool.schema))
            let properties = try #require(tool.schema["properties"] as? [String: Any])
            for required in tool.schema["required"] as? [String] ?? [] {
                #expect(properties[required] != nil)
            }
            if tool.isAction {
                #expect(properties["screenshot"] != nil)
                #expect(properties["settle"] != nil)
            }
        }
        #expect(AgentTools.actionNames.isSubset(of: Set(names)))
        #expect(AgentServer.actions == AgentTools.actionNames)
    }

    @Test func testToolValidationChecksTheWholeBatchBeforeExecution() throws {
        let batch = try #require(AgentTools.named("batch"))
        let tap: [String: Any] = ["tool": "tap", "x": 0.25, "y": 1, "space": "normalized", "screenshot": false]
        let key: [String: Any] = ["tool": "press_key", "key": "enter", "meta": ["ctrl"]]
        #expect(batch.inputError(["actions": [tap, key], "max_dimension": 720]) == nil)
        let invalid: [[String: Any]] = [
            ["tool": "debug_window"], ["tool": "batch", "actions": [tap]], ["tool": "tap", "x": 1],
            ["tool": "press_key", "key": "enter", "meta": ["invalid"]], ["tool": "wait", "ms": 1.5],
            ["tool": "status", "_stateless": false], ["tool": "show_window", "visible": 1],
        ]
        for step in invalid {
            #expect(batch.inputError(["actions": [tap, step]])?.contains("actions[1]") == true)
        }
    }

    @Test func testStatelessCoordinatesIgnoreTheLastClientsScreenshot() {
        let server = server(path: "/tmp/unused.sock")
        let frame = CGSize(width: 1080, height: 2340)
        server.shotSize = CGSize(width: 360, height: 780)
        #expect(server.currentShotSize(frame, ["_stateless": true]) == CGSize(width: 591, height: 1280))
        #expect(server.currentShotSize(frame, ["_stateless": true, "max_dimension": 640]) == CGSize(width: 296, height: 640))
        #expect(server.currentShotSize(frame, ["_stateless": true, "max_dimension": 0]) == frame)
        #expect(server.currentShotSize(frame, [:]) == CGSize(width: 360, height: 780))
        let box = CGRect(x: 0.25, y: 0.5, width: 0.25, height: 0.125)
        let fields = server.coordinateFields(box, ["space": "normalized"])
        #expect(fields["center"] as? [CGFloat] == [0.375, 0.5625])
        #expect(fields["bounds"] as? [CGFloat] == [0.25, 0.5, 0.5, 0.625])
    }

    @Test func testSocketRoundTripPermissionsAndReconnect() throws {
        let path = "/tmp/am-test-\(UUID().uuidString).sock"
        let server = server(path: path)
        let image = String(repeating: "ABC/", count: 100_000) + "\nend"
        server.syntheticTest = { ["image": $0["text"] ?? ""] }
        try server.start()
        defer { server.stop() }
        let permissions = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? NSNumber
        #expect(permissions?.intValue == 0o600)
        let client = AgentClient()
        try client.connect(path: path)
        // Force multiple reads in both directions, then reuse the connection for small replies.
        let reply = try client.call("debug_synthetic", ["text": image])
        #expect(reply["image"] as? String == image)
        for _ in 0..<3 {
            #expect(try client.call("wait", ["ms": 0])["ok"] as? Bool == true)
        }
        try client.connect(path: path)
        #expect(try client.call("wait", ["ms": 0])["ok"] as? Bool == true)
        #expect(throws: (any Error).self) { try server.start() }
    }

    @Test func testMCPAndRawResultsShareConnection() throws {
        let path = "/tmp/am-test-\(UUID().uuidString).sock"
        let server = server(path: path)
        server.syntheticTest = { $0 }
        try server.start()
        defer { server.stop() }
        let client = AgentClient()
        try client.connect(path: path)
        func content(_ fields: [String: Any]) throws -> [[String: String]] {
            let data = try client.callMCP("debug_synthetic", fields)
            let result = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            return try #require(result["content"] as? [[String: String]])
        }

        let image = String(repeating: "ABC/", count: 100_000)
        let shot = try content(["image": image, "mime": "image/png", "width": 700, "height": 1200,
                                "device_width": 1400, "device_height": 2400, "ok": true, "settle_ms": 21,
                                "screen_changed": false, "still_changing": true, "completed": 2])
        #expect(shot.first == ["type": "image", "mimeType": "image/png", "data": image])
        #expect(shot.last?["text"] == "{\"completed\":2}\nScreenshot 700x1200 px (coordinates use this grid). The screen did not change. The screen was still changing (animation or loading).")
        let output = "escaped \"words\"\n📱 /path\\file"
        #expect(try content(["output": output]) == [["type": "text", "text": output]])
        #expect(try content(["ok": true]) == [["type": "text", "text": "ok"]])
        let nested = try #require(content(["items": [output]]).first?["text"])
        #expect(try JSONDecoder().decode([String: [String]].self, from: Data(nested.utf8)) == ["items": [output]])
        #expect(throws: AgentError.self) { try client.callMCP("debug_present", ["pacing": "invalid"]) }
        #expect(try client.call("debug_synthetic", ["output": output])["output"] as? String == output)
    }

    @Test func testLineBoundariesAcrossReads() throws {
        let pipe = Pipe()
        try pipe.fileHandleForWriting.write(contentsOf: Data("a\n\n📱\nb\npartial".utf8))
        try pipe.fileHandleForWriting.close()
        let fd = pipe.fileHandleForReading.fileDescriptor
        var reader = SocketLineReader(capacity: 4)
        for line in ["a", "", "📱", "b"] {
            #expect(reader.nextLine(from: fd) == Data(line.utf8))
        }
        #expect(reader.nextLine(from: fd) == nil)
    }

    @Test func testSocketPathsRejectTruncationAndEmbeddedNUL() {
        for path in [String(repeating: "x", count: 104), "/tmp/invalid\0suffix"] {
            #expect(throws: (any Error).self) { try server(path: path).start() }
            #expect(throws: (any Error).self) { try AgentClient().connect(path: path) }
        }
    }

    @Test func testUnavailablePhoneCanBeCancelled() async {
        let controller = MirrorController(devices: DeviceManager())
        controller.connect(deviceId: UUID().uuidString)
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        guard case .reconnecting = controller.state else {
            Issue.record("Expected an unavailable phone to enter recovery")
            return
        }
        #expect(!controller.hasVideo)

        controller.disconnect()
        controller.restart()
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        #expect(controller.state == .idle)
        #expect(!controller.hasVideo)
        #expect(controller.serial == nil)
    }

    @Test func testTreeFilterAndTapRankingUseTheSameFields() throws {
        let xml = #"<hierarchy><node text="Manage account" content-desc="Edit details" resource-id="example:id/EditProfile"/></hierarchy>"#
        let node = try #require(UIHierarchyParser.parse(Data(xml.utf8)).first)
        for (query, score) in [("account", 2), ("edit details", 0), ("editprofile", 0), ("editp", 1), ("example:id/editprofile", 0)] {
            #expect(node.contains(query))
            #expect(node.matchScore(query) == score)
        }
        #expect(node.contains(""))
        #expect(!node.contains("missing"))
        #expect(node.matchScore("missing") == nil)
    }

    @Test func testUnavailableTreeDoesNotConfirmDisappearance() async {
        let server = server(path: "/tmp/unused.sock")
        do {
            try await Task.detached {
                _ = try server.handleObservation("wait_for", ["query": "Settings", "source": "ui", "gone": true, "timeout_ms": 20])
            }.value
            Issue.record("An unavailable tree cannot confirm that a label disappeared")
        } catch {
            #expect(String(describing: error).contains("timed out"))
        }
    }

    @Test func testNegativeTextMatchIndexFailsBeforeAccessingPhone() {
        do {
            _ = try server(path: "/tmp/unused.sock").handleObservation(
                "tap_element", ["query": "Settings", "index": -1]
            )
            Issue.record("Expected a negative index error")
        } catch {
            #expect(String(describing: error).contains("index must be nonnegative"))
        }
    }
}
