import Foundation
@testable import MirrorKit
import Testing

struct ProtocolTests {
    @Test func testTouchPacketEncodesCoordinatesAndPressure() {
        let packet = ControlMessage.touch(.down, pointer: PointerID.genericFinger,
                                          at: DevicePoint(x: 100, y: 200), screen: (1080, 2340))
        #expect(packet.count == 32)
        #expect(Array(packet[10..<18]) == [0, 0, 0, 100, 0, 0, 0, 200])
        #expect(Array(packet[18..<22]) == [0x04, 0x38, 0x09, 0x24])
        #expect(Array(packet[22..<24]) == [0xFF, 0xFF])
    }

    @Test func testTextTruncationPreservesUTF8() {
        for value in ["é", "📱", "a📱"] {
            let packet = ControlMessage.text(String(repeating: value, count: 300))
            let length = packet[1..<5].reduce(0) { $0 * 256 + Int($1) }
            #expect(length <= 300)
            #expect(length == packet.count - 5)
            #expect(String(bytes: packet[5...], encoding: .utf8) != nil)
        }
    }

    @Test func testTypingPreservesChunkAndEnterBoundaries() {
        let full = String(repeating: "x", count: 250)
        let enter = [ControlMessage.keycode(.down, AKey.enter), ControlMessage.keycode(.up, AKey.enter)]
        var sent: [[UInt8]] = []
        let injected = ControlMessage.injectASCII(full + "\n\n" + full + "\ty") { sent.append($0) }
        #expect(injected)
        #expect(sent == [ControlMessage.text(full)] + enter + enter + [ControlMessage.text(full), ControlMessage.text("\ty")])
        sent.removeAll()
        let fallback = ControlMessage.injectASCII(full + "\n📱") { sent.append($0) }
        #expect(!fallback && sent.isEmpty)
    }

    @Test func testTimedControlPreservesLargeClipboardAndNextPacket() throws {
        let clipboard = ControlMessage.setClipboard(sequence: 42, text: String(repeating: "☕", count: 90_000), paste: true)
        let next = ControlMessage.rotateDevice()
        let stream = ControlMessage.timed(clipboard, microseconds: 258) + ControlMessage.timed(next, microseconds: 259)
        // Each scalar takes three bytes. The last two bytes of the clipboard limit go unused.
        #expect(clipboard.count == 14 + 87_376 * 3)
        var offset = 0, received: [UInt8] = []
        while offset < stream.count {
            try #require(offset + 10 <= stream.count)
            let size = Int(stream[offset]) * 256 + Int(stream[offset + 1])
            try #require(size > 0 && offset + 10 + size <= stream.count)
            let timestamp = stream[(offset + 2)..<(offset + 10)].reduce(UInt64(0)) { $0 * 256 + UInt64($1) }
            #expect(timestamp == (received.count < clipboard.count ? 258 : 259))
            received += stream[(offset + 10)..<(offset + 10 + size)]
            offset += 10 + size
        }
        #expect(received == clipboard + next)
    }

    @Test func testMixedAnnexBStartCodes() {
        let bytes: [UInt8] = [0, 0, 0, 1, 0x67, 1, 2, 0, 0, 1, 0x68, 3, 0, 0, 0, 1, 0x65, 9, 9]
        let ranges = bytes.withUnsafeBufferPointer { VideoDecoder.splitNALs($0.baseAddress!, $0.count) }
        #expect(ranges == [4..<7, 10..<12, 16..<19])
        let escaped: [UInt8] = [0, 0, 1, 0x65, 0, 0, 3, 1, 0, 1, 0, 0, 1]
        let payload = escaped.withUnsafeBufferPointer { VideoDecoder.splitNALs($0.baseAddress!, $0.count) }
        #expect(payload == [3..<10])
        let short: [UInt8] = [0, 1]
        #expect(short.withUnsafeBufferPointer { VideoDecoder.splitNALs($0.baseAddress!, $0.count) } == [0..<2])
    }

    @Test func testStandbyAddressesKeepWifiFirstAndIgnoreUnrelatedInterfaces() {
        let addresses = """
        1: lo    inet 127.0.0.1/8 scope host lo
        2: tun0  inet 100.64.0.9/32 scope global tun0
        3: eth0  inet 192.0.2.2/24 scope global eth0
        4: wlan0 inet 192.0.2.3/24 scope global wlan0
        5: wlan0 inet 192.0.2.4/24 scope global secondary wlan0
        """
        #expect(DeviceQueries.parseStandbyEndpoints("5555\n" + addresses) == ["192.0.2.3:5555", "100.64.0.9:5555"])
        let shared = "5555\n1: wlan0@if2 inet 100.64.0.5/24\n2: tun0 inet 100.64.0.9/32"
        #expect(DeviceQueries.parseStandbyEndpoints(shared) == ["100.64.0.5:5555", "100.64.0.9:5555"])
        #expect(DeviceQueries.parseStandbyEndpoints("-1\n" + addresses).isEmpty)
        #expect(DeviceQueries.parseStandbyEndpoints("").isEmpty)
    }

    @Test func testDeviceParsingPreservesOfflineEntries() {
        let devices = ADBClient.parseDevices("192.0.2.10:5555 device model:ExamplePhone transport_id:14\nemulator-5554 offline\n")
        #expect(devices.count == 2)
        #expect(devices[0].model == "ExamplePhone")
        #expect(devices[0].isOnline)
        #expect(!devices[1].isOnline)
    }

    @Test func testTransportClassification() {
        #expect(TransportKind.infer(serial: "100.64.0.10:5555", usb: nil) == .tailscale)
        #expect(TransportKind.infer(serial: "192.0.2.10:5555", usb: nil) == .lan)
        #expect(TransportKind.infer(serial: "adb-example._adb-tls-connect._tcp", usb: nil) == .wirelessDebugging)
        #expect(TransportKind.infer(serial: "EXAMPLE", usb: "1-1") == .usb)
    }
}
