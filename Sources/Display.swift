import Foundation
import CoreGraphics

/// A virtual display owned by this process. It exists as long as the object lives.
final class AgentDisplay {
    let display: CGVirtualDisplay
    let id: CGDirectDisplayID
    let name: String

    init(name: String, width: Int, height: Int, serial: UInt32) throws {
        guard (640...7680).contains(width), (400...4320).contains(height) else { throw AWError("workspace size must be 640-7680 x 400-4320") }
        let d = CGVirtualDisplayDescriptor()
        d.queue = DispatchQueue.global()
        d.name = name
        d.maxPixelsWide = UInt32(width)
        d.maxPixelsHigh = UInt32(height)
        d.sizeInMillimeters = CGSize(width: Double(width) * 0.27, height: Double(height) * 0.27)
        d.productID = 0xA6E1
        d.vendorID = 0xA6E1
        d.serialNum = serial
        d.terminationHandler = { _, _ in log("virtual display terminated") }
        guard let vd = CGVirtualDisplay(descriptor: d) else { throw AWError("could not create a virtual display") }
        let s = CGVirtualDisplaySettings()
        s.hiDPI = 0
        s.modes = [CGVirtualDisplayMode(width: UInt(width), height: UInt(height), refreshRate: 30)]
        guard vd.apply(s) else { throw AWError("the virtual display refused its mode") }
        display = vd
        id = vd.displayID
        self.name = name
        Thread.sleep(forTimeInterval: 0.8)
        tuckAway()
    }

    /// Place the display so it touches the user's screens only at one corner: the pointer does
    /// not wander into it by accident.
    func tuckAway() {
        var maxX: CGFloat = 0, maxY: CGFloat = 0
        var n: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &n)
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(n))
        CGGetActiveDisplayList(n, &ids, &n)
        for d in ids where d != id {
            let b = CGDisplayBounds(d)
            maxX = max(maxX, b.maxX)
            maxY = max(maxY, b.maxY)
        }
        var cfg: CGDisplayConfigRef?
        CGBeginDisplayConfiguration(&cfg)
        CGConfigureDisplayOrigin(cfg, id, Int32(maxX), Int32(maxY))
        CGCompleteDisplayConfiguration(cfg, .forSession)
        Thread.sleep(forTimeInterval: 0.5)
    }

    var bounds: CGRect { CGDisplayBounds(id) }
}
