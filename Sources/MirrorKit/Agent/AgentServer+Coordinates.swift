import AgentProtocol
import CoreGraphics
import Foundation

extension AgentServer {
    // MARK: Coordinate spaces

    func deviceSize() throws -> CGSize {
        let (w, h) = controller.screenSize
        guard w > 0 else { throw ADBError("not mirroring: no phone connected (call status / open Android Mirroring)") }
        return CGSize(width: Int(w), height: Int(h))
    }

    func currentShotSize(_ dev: CGSize, _ params: [String: Any]) -> CGSize {
        if params["_stateless"] as? Bool != true, params["max_dimension"] == nil,
           let s = shotLock.withLock({ shotSize }), abs(s.width / s.height - dev.width / dev.height) < 0.02 { return s }
        let limit = CGFloat(params["max_dimension"] as? Int ?? AgentAPI.defaultMaxDimension)
        let edge = max(dev.width, dev.height)
        guard limit > 0, limit < edge else { return dev }
        // Match Core Image's integral extent without rounding the long edge up by a pixel.
        return CGSize(width: ceil(dev.width * limit / edge), height: ceil(dev.height * limit / edge))
    }

    /// Convert from the requested space to device pixels.
    func toDevice(_ x: Double, _ y: Double, _ params: [String: Any]) throws -> (Double, Double) {
        let dev = try deviceSize()
        switch params["space"] as? String ?? "screenshot" {
        case "device": return (x, y)
        case "normalized": return (x * dev.width, y * dev.height)
        default:
            let s = currentShotSize(dev, params)
            return (x * dev.width / s.width, y * dev.height / s.height)
        }
    }

    func fromDevice(_ r: CGRect, _ params: [String: Any]) throws -> CGRect {
        let dev = try deviceSize()
        switch params["space"] as? String ?? "screenshot" {
        case "device": return r
        case "normalized": return CGRect(x: r.minX / dev.width, y: r.minY / dev.height, width: r.width / dev.width, height: r.height / dev.height)
        default:
            let s = currentShotSize(dev, params)
            let fx = s.width / dev.width, fy = s.height / dev.height
            return CGRect(x: (r.minX * fx).rounded(), y: (r.minY * fy).rounded(), width: (r.width * fx).rounded(), height: (r.height * fy).rounded())
        }
    }

    /// The uiautomator tree uses the *physical* display resolution, which can differ from the
    /// video size (max_size scaling). Map it to video pixels.
    func uiScale() throws -> (Double, Double) {
        let dev = try deviceSize()
        let serial = try requireSerial()
        if let phys = physicalSize(serial) {
            // Account for rotation: compare orientation.
            let landscapeVideo = dev.width > dev.height
            let (pw, ph) = landscapeVideo == (phys.0 > phys.1) ? phys : (phys.1, phys.0)
            return (dev.width / pw, dev.height / ph)
        }
        return (1, 1)
    }

    func physicalSize(_ serial: String) -> (Double, Double)? {
        try? physicalSizeCache.value(for: serial, isFresh: { _, age in age < .seconds(30) }) {
            let out = try controller.adb.shell(serial: serial, "wm size", timeout: 5)
            // "Physical size: 1080x2340\nOverride size: ..." – the override (if any) is what apps see.
            let lines = out.split(separator: "\n")
            let line = lines.first(where: { $0.contains("Override size") }) ?? lines.first(where: { $0.contains("Physical size") })
            guard let l = line, let dims = l.split(separator: ":").last?.trimmingCharacters(in: .whitespaces).split(separator: "x"),
                  dims.count == 2, let w = Double(dims[0]), let h = Double(dims[1]) else { throw ADBError("invalid wm size") }
            return (w, h)
        }
    }

}
