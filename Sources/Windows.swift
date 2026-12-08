import Foundation
import CoreGraphics
import ApplicationServices
import AppKit

@_silgen_name("_AXUIElementGetWindow")
func _AXUIElementGetWindow(_ element: AXUIElement, _ id: UnsafeMutablePointer<CGWindowID>) -> AXError

struct Win {
    let id: Int
    let pid: pid_t
    let app: String
    let title: String
    let frame: CGRect
    let onScreen: Bool
    let layer: Int

    func json(origin: CGPoint) -> J {
        ["window_id": id, "pid": Int(pid), "app": app, "title": title,
         "x": Int(frame.minX - origin.x), "y": Int(frame.minY - origin.y), "width": Int(frame.width), "height": Int(frame.height), "visible": onScreen]
    }
}

/// All normal windows (layer 0) of the given processes, front to back.
func windows(pids: Set<pid_t>? = nil, includeOffscreen: Bool = true) -> [Win] {
    let opts: CGWindowListOption = includeOffscreen ? [.optionAll] : [.optionOnScreenOnly]
    let info = (CGWindowListCopyWindowInfo(opts, kCGNullWindowID) as? [[String: Any]]) ?? []
    var out: [Win] = []
    for w in info {
        guard let pid = w[kCGWindowOwnerPID as String] as? Int32 else { continue }
        if let ps = pids, !ps.contains(pid) { continue }
        let layer = w[kCGWindowLayer as String] as? Int ?? 0
        guard layer == 0, let b = w[kCGWindowBounds as String] as? [String: Any] else { continue }
        let r = CGRect(x: b["X"] as? Double ?? 0, y: b["Y"] as? Double ?? 0, width: b["Width"] as? Double ?? 0, height: b["Height"] as? Double ?? 0)
        if r.width < 40 || r.height < 30 { continue }
        out.append(Win(id: w[kCGWindowNumber as String] as? Int ?? 0, pid: pid, app: w[kCGWindowOwnerName as String] as? String ?? "",
                       title: w[kCGWindowName as String] as? String ?? "", frame: r,
                       onScreen: (w[kCGWindowIsOnscreen as String] as? Bool) ?? false, layer: layer))
    }
    return out
}

func axWindows(pid: pid_t) -> [AXUIElement] {
    var v: CFTypeRef?
    AXUIElementCopyAttributeValue(AXUIElementCreateApplication(pid), kAXWindowsAttribute as CFString, &v)
    return (v as? [AXUIElement]) ?? []
}

func axWindow(pid: pid_t, id: Int) -> AXUIElement? {
    for w in axWindows(pid: pid) {
        var wid: CGWindowID = 0
        if _AXUIElementGetWindow(w, &wid) == .success, Int(wid) == id { return w }
    }
    return nil
}

func axSetFrame(_ w: AXUIElement, origin: CGPoint?, size: CGSize?) {
    if var s = size { AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &s)!) }
    if var p = origin { AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &p)!) }
}

/// AeroSpace (a tiling window manager) owns window positions when it runs; windows are handed
/// to it by monitor instead of being moved directly.
enum AeroSpace {
    static var available: Bool = { run(["aerospace", "list-monitors"], timeout: 3).0 == 0 }()

    static func monitorID(named name: String) -> String? {
        let (_, out) = run(["aerospace", "list-monitors"], timeout: 3)
        for line in out.split(separator: "\n") {
            let parts = line.split(separator: "|", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2, parts[1] == name { return parts[0] }
        }
        return nil
    }

    static func moveToMonitor(window: Int, monitor: String) -> Bool {
        run(["aerospace", "move-node-to-monitor", "--window-id", "\(window)", monitor], timeout: 3).0 == 0
    }
}
