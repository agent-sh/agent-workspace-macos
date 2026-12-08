import Foundation
import AppKit
import ApplicationServices
import CoreGraphics

struct AgentApp {
    let appId: String
    let name: String?
    let pid: pid_t
    let command: String
    let started: Int
}

struct Reply {
    var json: J
    var images: [Data] = []
    var ok = true
}

/// One workspace, living in its daemon: a virtual display, the apps launched into it, and a
/// watcher that keeps every window of those apps on the display.
final class Workspace {
    let id: String
    let display: AgentDisplay
    let width: Int, height: Int
    var apps: [AgentApp] = []
    var nextApp = 1
    var eventSeq = 0
    var lastWindow: Int?
    let lock = NSLock()
    var purpose: String?
    let created = now()
    var watcher: DispatchSourceTimer?

    init(id: String, width: Int, height: Int, purpose: String?) throws {
        self.id = id
        self.width = width
        self.height = height
        self.purpose = purpose
        display = try AgentDisplay(name: "Agent Workspace \(id)", width: width, height: height, serial: UInt32(abs(id.hashValue) % 100000))
        saveManifest()
        event("workspace_start", ["purpose": nn(purpose), "display": Int(display.id)])
        let t = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "watcher"))
        t.schedule(deadline: .now() + 0.2, repeating: 0.1)
        t.setEventHandler { [weak self] in self?.keepWindowsOnDisplay() }
        t.resume()
        watcher = t
    }

    var origin: CGPoint { display.bounds.origin }
    var pids: Set<pid_t> { lock.lock(); defer { lock.unlock() }; return Set(apps.map { $0.pid }.filter { NSRunningApplication(processIdentifier: $0) != nil }) }

    // ------------------------------------------------------------ state files

    func saveManifest() {
        let m: J = ["id": id, "display": Int(display.id), "width": width, "height": height, "purpose": nn(purpose), "created": created,
                    "daemon_pid": Int(getpid()), "event_seq": eventSeq,
                    "apps": apps.map { ["app_id": $0.appId, "name": nn($0.name), "pid": Int($0.pid), "command": $0.command, "started": $0.started] }]
        try? JSONSerialization.data(withJSONObject: m, options: [.prettyPrinted, .sortedKeys]).write(to: wsDir(id).appendingPathComponent("manifest.json"), options: .atomic)
    }

    func event(_ kind: String, _ detail: J) {
        lock.lock(); eventSeq += 1; let seq = eventSeq; lock.unlock()
        let line = toJSON(["sequence": seq, "time": now(), "kind": kind, "detail": detail]) + "\n"
        let url = wsDir(id).appendingPathComponent("events.jsonl")
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close() }
        else { try? line.data(using: .utf8)!.write(to: url) }
    }

    func events(since: Int, limit: Int = 100000) -> [J] {
        let s = (try? String(contentsOf: wsDir(id).appendingPathComponent("events.jsonl"), encoding: .utf8)) ?? ""
        let all = s.split(separator: "\n").compactMap { fromJSON(String($0)) as? J }.filter { (int($0, "sequence") ?? 0) > since }
        return Array(all.suffix(limit))
    }

    // ------------------------------------------------------------ windows

    /// Any window of an agent app that is not on the agent display is brought there.
    func keepWindowsOnDisplay() {
        let ps = pids
        if ps.isEmpty { return }
        let b = display.bounds
        for w in windows(pids: ps) where !b.intersects(w.frame) || !b.contains(CGPoint(x: w.frame.midX, y: w.frame.minY + 5)) {
            if AeroSpace.available, let mon = AeroSpace.monitorID(named: display.name) {
                if AeroSpace.moveToMonitor(window: w.id, monitor: mon) { continue }
            }
            if let ax = axWindow(pid: w.pid, id: w.id) {
                let size = CGSize(width: min(w.frame.width, b.width - 40), height: min(w.frame.height, b.height - 40))
                axSetFrame(ax, origin: CGPoint(x: b.minX + 20, y: b.minY + 20), size: size)
            }
        }
    }

    /// Windows of the agent's apps that are on the agent display (menu bar strips excluded).
    func windowsOnDisplay() -> [Win] {
        let b = display.bounds
        let ps = pids
        if ps.isEmpty { return [] }
        return windows(pids: ps).filter { b.intersects($0.frame) && $0.frame.height >= 50 }
    }

    func resolve(_ step: J) throws -> Win {
        var m = (step["window"] as? J) ?? [:]
        for k in ["window_id", "title_contains", "app", "pid"] where m[k] == nil && step[k] != nil { m[k] = step[k] }
        var list = windowsOnDisplay()
        if m.isEmpty, let last = lastWindow, let w = list.first(where: { $0.id == last }) { return w }
        if let wid = int(m, "window_id") { list = list.filter { $0.id == wid } }
        if let t = str(m, "title_contains")?.lowercased() { list = list.filter { $0.title.lowercased().contains(t) || $0.app.lowercased().contains(t) } }
        if let p = int(m, "pid") { list = list.filter { Int($0.pid) == p } }
        if let a = str(m, "app") {
            lock.lock(); let pid = apps.first(where: { $0.appId == a || $0.name == a })?.pid; lock.unlock()
            list = list.filter { pid != nil ? $0.pid == pid! : $0.app.lowercased() == a.lowercased() }
        }
        guard let w = list.first else { throw AWError(m.isEmpty ? "the workspace has no window" : "no workspace window matches \(toJSON(m))") }
        return w
    }

    // ------------------------------------------------------------ apps

    func launch(_ step: J, allow: [String]) throws -> J {
        let target = str(step, "app") ?? str(step, "command") ?? str(step, "bundle_id") ?? ""
        if target.isEmpty { throw AWError("launch needs app (name or path) or bundle_id") }
        if !allow.isEmpty && !allow.contains(where: { target.lowercased().contains($0.lowercased()) }) {
            throw AWError("\(target) is not in the app allowlist \(allow)")
        }
        var args = ["-g", "-n"]
        if let b = str(step, "bundle_id") { args += ["-b", b] } else { args += ["-a", target] }
        if let f = str(step, "file") { args.append(f) }
        if let extra = step["args"] as? [String], !extra.isEmpty { args.append("--args"); args += extra }
        guard let exe = appExecutable(target: target, bundleID: str(step, "bundle_id")) else { throw AWError("app \(target) not found") }
        let before = Set(Proc.pids(executable: exe))
        let t0 = Date()
        let (code, out) = run(["open"] + args, timeout: 30)
        if code != 0 { throw AWError("open failed: \(out)") }
        var pid: pid_t = 0
        while Date().timeIntervalSince(t0) < 20 && pid == 0 {
            if let p = Proc.pids(executable: exe).first(where: { !before.contains($0) }) { pid = p } else { Thread.sleep(forTimeInterval: 0.03) }
        }
        if pid == 0 { throw AWError("the app started but no new process was found (it may have been running already: the workspace starts a new instance with open -n)") }
        lock.lock()
        let app = AgentApp(appId: "app-\(nextApp)", name: str(step, "name"), pid: pid, command: (["open"] + args).joined(separator: " "), started: now())
        nextApp += 1
        apps.append(app)
        lock.unlock()
        saveManifest()
        keepWindowsOnDisplay()
        var win: Any = NSNull()
        let wait = Double(int(step, "wait_window_ms") ?? 15000) / 1000
        let t1 = Date()
        while Date().timeIntervalSince(t1) < wait {
            keepWindowsOnDisplay()
            if let w = windowsOnDisplay().first(where: { $0.pid == pid }) { win = w.json(origin: origin); lastWindow = w.id; break }
            Thread.sleep(forTimeInterval: 0.05)
        }
        event("launch", ["app_id": app.appId, "pid": Int(pid), "command": app.command])
        return ["app": ["app_id": app.appId, "name": nn(app.name), "pid": Int(pid)], "window": win, "ms": Int(Date().timeIntervalSince(t0) * 1000)]
    }

    func stopApps() -> [J] {
        lock.lock(); let list = apps; lock.unlock()
        var out: [J] = []
        for a in list {
            if let r = NSRunningApplication(processIdentifier: a.pid) {
                r.forceTerminate()
                out.append(["app_id": a.appId, "pid": Int(a.pid)])
            }
        }
        return out
    }

    // ------------------------------------------------------------ steps

    func point(_ step: J) throws -> (CGPoint, pid_t) {
        guard let x = dbl(step, "x"), let y = dbl(step, "y") else { throw AWError("needs x and y") }
        var hasWindow = step["window"] != nil
        for k in ["window_id", "title_contains", "app"] where step[k] != nil { hasWindow = true }
        if hasWindow {
            let w = try resolve(step)
            lastWindow = w.id
            return (CGPoint(x: w.frame.minX + x, y: w.frame.minY + y), w.pid)
        }
        let p = CGPoint(x: origin.x + x, y: origin.y + y)
        guard let w = windowsOnDisplay().first(where: { $0.frame.contains(p) }) else { throw AWError("no window at \(Int(x)),\(Int(y)) in the workspace") }
        lastWindow = w.id
        return (p, w.pid)
    }

    /// Background apps ignore real clicks (the first click would only activate them, taking
    /// focus from the user). So a click is done through Accessibility where possible: press what
    /// can be pressed, place the caret in text, and fall back to an event for canvases.
    func clickAt(_ p: CGPoint, pid: pid_t, right: Bool, count: Int, raw: Bool) -> String {
        if !raw && !right {
            var el: AXUIElement?
            if AXUIElementCopyElementAtPosition(AXUIElementCreateApplication(pid), Float(p.x), Float(p.y), &el) == .success, let e = el {
                let role = AX.s(e, kAXRoleAttribute)
                let acts = AX.actions(e)
                if count == 1, ["AXButton", "AXCheckBox", "AXRadioButton", "AXMenuItem", "AXMenuBarItem", "AXLink", "AXPopUpButton", "AXMenuButton", "AXTab", "AXDisclosureTriangle", "AXCell"].contains(role), acts.contains(kAXPressAction) {
                    if AXUIElementPerformAction(e, kAXPressAction as CFString) == .success { return "ax_press \(role)" }
                }
                if ["AXTextArea", "AXTextField", "AXSearchField", "AXComboBox"].contains(role) {
                    AXUIElementSetAttributeValue(e, kAXFocusedAttribute as CFString, kCFBooleanTrue)
                    var pt = p
                    var rangeVal: CFTypeRef?
                    if AXUIElementCopyParameterizedAttributeValue(e, kAXRangeForPositionParameterizedAttribute as CFString, AXValueCreate(.cgPoint, &pt)!, &rangeVal) == .success, let rv = rangeVal {
                        var range = CFRange()
                        AXValueGetValue(rv as! AXValue, .cfRange, &range)
                        if count == 2 {
                            // double click: select the word around the point
                            let text = (AX.attr(e, kAXValueAttribute) as? String) ?? ""
                            let u = Array(text.utf16)
                            var a = range.location, b = range.location
                            func isWord(_ c: UInt16) -> Bool { let s = Character(UnicodeScalar(c) ?? " "); return s.isLetter || s.isNumber }
                            while a > 0 && a - 1 < u.count && isWord(u[a - 1]) { a -= 1 }
                            while b < u.count && isWord(u[b]) { b += 1 }
                            range = CFRange(location: a, length: b - a)
                        } else { range.length = 0 }
                        AXUIElementSetAttributeValue(e, kAXSelectedTextRangeAttribute as CFString, AXValueCreate(.cfRange, &range)!)
                        return "ax_caret \(role)"
                    }
                    return "ax_focus \(role)"
                }
            }
        }
        Input.click(pid: pid, at: p, button: right ? "right" : "left", count: count)
        return "event"
    }

    func axRoot(_ step: J) throws -> (AXUIElement, Win) {
        let w = try resolve(step)
        lastWindow = w.id
        guard let ax = axWindow(pid: w.pid, id: w.id) else { throw AWError("window \(w.id) is not reachable by Accessibility") }
        return (ax, w)
    }

    func step(_ s: J, allow: [String]) throws -> J {
        guard let action = str(s, "action")?.lowercased() else { throw AWError("step needs an action") }
        switch action {
        case "click", "double_click", "right_click":
            let (p, pid) = try point(s)
            let right = action == "right_click" || str(s, "button") == "right"
            let count = action == "double_click" || bool(s, "double") == true ? 2 : 1
            let how = clickAt(p, pid: pid, right: right, count: count, raw: bool(s, "raw") == true)
            return ["clicked": [Int(p.x - origin.x), Int(p.y - origin.y)], "via": how]
        case "move":
            let (p, pid) = try point(s)
            CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)?.postToPid(pid)
            return ["moved": true]
        case "drag":
            let (a, pid) = try point(s)
            guard let tx = dbl(s, "to_x"), let ty = dbl(s, "to_y") else { throw AWError("drag needs to_x, to_y") }
            Input.drag(pid: pid, from: a, to: CGPoint(x: a.x - (dbl(s, "x") ?? 0) + tx, y: a.y - (dbl(s, "y") ?? 0) + ty))
            return ["dragged": true]
        case "scroll":
            let (p, pid) = try point(s)
            Input.scroll(pid: pid, at: p, lines: int(s, "clicks") ?? -3)
            return ["scrolled": true]
        case "key":
            let w = try resolve(s); lastWindow = w.id
            try Input.key(pid: w.pid, name: str(s, "key") ?? "", mods: str(s, "modifiers"), repeatCount: int(s, "repeat") ?? 1)
            return ["key": str(s, "key") ?? "", "app": w.app]
        case "keys":
            let w = try resolve(s); lastWindow = w.id
            for c in (str(s, "keys") ?? "") { try Input.key(pid: w.pid, name: String(c), mods: nil) }
            return ["keys": str(s, "keys") ?? "", "app": w.app]
        case "type", "type_text":
            let w = try resolve(s); lastWindow = w.id
            Input.type(pid: w.pid, text: str(s, "text") ?? "")
            return ["typed_chars": (str(s, "text") ?? "").count, "app": w.app]
        case "set_text":
            let w = try resolve(s); lastWindow = w.id
            guard let f = AX.attr(AXUIElementCreateApplication(w.pid), kAXFocusedUIElementAttribute) else { throw AWError("nothing has focus in \(w.app)") }
            try AX.setValue(f as! AXUIElement, str(s, "text") ?? "")
            return ["set_text": true]
        case "wait":
            let ms = min(max(int(s, "ms") ?? 500, 0), 60000)
            Thread.sleep(forTimeInterval: Double(ms) / 1000)
            return ["waited_ms": ms]
        case "wait_window":
            let t0 = Date(), limit = Double(int(s, "timeout_ms") ?? 10000) / 1000
            while true {
                keepWindowsOnDisplay()
                if let w = try? resolve(s) { lastWindow = w.id; return ["window": w.json(origin: origin)] }
                if Date().timeIntervalSince(t0) > limit { throw AWError("no matching window after \(Int(limit * 1000)) ms") }
                Thread.sleep(forTimeInterval: 0.1)
            }
        case "wait_window_gone":
            let t0 = Date(), limit = Double(int(s, "timeout_ms") ?? 10000) / 1000
            while (try? resolve(s)) != nil {
                if Date().timeIntervalSince(t0) > limit { throw AWError("window still there") }
                Thread.sleep(forTimeInterval: 0.1)
            }
            return ["gone": true]
        case "focus_window":
            let (ax, w) = try axRoot(s)
            AXUIElementSetAttributeValue(ax, kAXMainAttribute as CFString, kCFBooleanTrue)
            AXUIElementPerformAction(ax, kAXRaiseAction as CFString)
            return ["focused": w.title]
        case "move_window", "resize_window", "maximize_window":
            let (ax, w) = try axRoot(s)
            if AeroSpace.available { return ["note": "AeroSpace lays out windows on the agent display; size follows the display", "window": w.title] }
            let b = display.bounds
            if action == "maximize_window" { axSetFrame(ax, origin: b.origin, size: b.size) }
            else { axSetFrame(ax, origin: CGPoint(x: b.minX + (dbl(s, "x") ?? Double(w.frame.minX - b.minX)), y: b.minY + (dbl(s, "y") ?? Double(w.frame.minY - b.minY))),
                               size: CGSize(width: dbl(s, "width") ?? Double(w.frame.width), height: dbl(s, "height") ?? Double(w.frame.height))) }
            return ["moved": true]
        case "close_window":
            let (ax, w) = try axRoot(s)
            if let btn = AX.attr(ax, kAXCloseButtonAttribute) { AXUIElementPerformAction(btn as! AXUIElement, kAXPressAction as CFString) }
            return ["close_requested": w.title]
        case "launch":
            return try launch(s, allow: allow)
        case "ui_find":
            let (ax, _) = try axRoot(s)
            let sel = AX.Selector(s)
            return ["matches": AX.find(ax, sel).prefix(25).map { AX.node($0, depth: 0, origin: origin) }]
        case "ui_invoke", "ui_press":
            let (ax, _) = try axRoot(s)
            let e = try AX.pick(ax, AX.Selector(s))
            return ["done": try AX.press(e), "element": AX.node(e, depth: 0, origin: origin)]
        case "ui_set_value":
            let (ax, _) = try axRoot(s)
            let e = try AX.pick(ax, AX.Selector(s))
            try AX.setValue(e, str(s, "value") ?? "")
            return ["done": "value", "value_now": (AX.attr(e, kAXValueAttribute) as? String) ?? ""]
        case "ui_read":
            let (ax, _) = try axRoot(s)
            let e = try AX.pick(ax, AX.Selector(s))
            var n = AX.node(e, depth: 0, origin: origin)
            n["value"] = AX.attr(e, kAXValueAttribute).map { "\($0)" } ?? NSNull()
            return ["element": n]
        case "ui_focus":
            let (ax, _) = try axRoot(s)
            let e = try AX.pick(ax, AX.Selector(s))
            AXUIElementSetAttributeValue(e, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            return ["focused": AX.name(e)]
        case "ui_wait":
            let t0 = Date(), limit = Double(int(s, "timeout_ms") ?? 10000) / 1000
            while true {
                if let (ax, _) = try? axRoot(s), !AX.find(ax, AX.Selector(s)).isEmpty { return ["appeared": true] }
                if Date().timeIntervalSince(t0) > limit { throw AWError("element did not appear") }
                Thread.sleep(forTimeInterval: 0.2)
            }
        case "screenshot":
            return ["note": "screenshots are returned by the batch"]
        default:
            throw AWError("unknown action \(action)")
        }
    }

    /// A step, logged (typed text included; the log is a local file) for recipe_save.
    func loggedStep(_ s: J, allow: [String]) throws -> J {
        do {
            let r = try step(s, allow: allow)
            if str(s, "action") != "screenshot" { event("step", ["ok": true, "step": s]) }
            return r
        } catch {
            if str(s, "action") != "screenshot" { event("step", ["ok": false, "step": s, "error": "\(error)"]) }
            throw error
        }
    }

    func screenshot(window: J?, maxWidth: Int?) throws -> (J, Data) {
        let t0 = Date()
        if let wm = window, !wm.isEmpty {
            let w = try resolve(["window": wm])
            let img = try Capture.window(w.id, maxWidth: maxWidth)
            return (["window": w.json(origin: origin), "width": img.width, "height": img.height, "scale": Double(img.width) / Double(w.frame.width), "ms": Int(Date().timeIntervalSince(t0) * 1000)], Capture.png(img))
        }
        let img = try Capture.display(display.id, maxWidth: maxWidth)
        return (["width": img.width, "height": img.height, "scale": Double(img.width) / Double(width), "ms": Int(Date().timeIntervalSince(t0) * 1000)], Capture.png(img))
    }

    func batch(_ steps: [J], stopOnError: Bool, shot: Bool, maxWidth: Int?, allow: [String]) -> Reply {
        let seqBefore = eventSeq
        var results: [J] = []
        var images: [Data] = []
        var ok = true
        let t0 = Date()
        for (i, s) in steps.enumerated() {
            let ts = Date()
            do {
                if str(s, "action") == "screenshot" {
                    let (m, png) = try screenshot(window: s["window"] as? J, maxWidth: int(s, "max_width") ?? maxWidth)
                    images.append(png)
                    results.append(["index": i, "ok": true, "ms": Int(Date().timeIntervalSince(ts) * 1000), "detail": m])
                } else {
                    let d = try loggedStep(s, allow: allow)
                    results.append(["index": i, "ok": true, "ms": Int(Date().timeIntervalSince(ts) * 1000), "detail": d])
                }
            } catch {
                ok = false
                results.append(["index": i, "ok": false, "ms": Int(Date().timeIntervalSince(ts) * 1000), "error": "\(error)", "step": s])
                if stopOnError { break }
            }
        }
        var j: J = ["ok": ok, "steps_total": steps.count, "steps_run": results.count, "ms": Int(Date().timeIntervalSince(t0) * 1000), "results": results, "events_since": seqBefore]
        if shot {
            Thread.sleep(forTimeInterval: 0.2)
            if let (m, png) = try? screenshot(window: nil, maxWidth: maxWidth) { images.append(png); j["screenshot"] = m }
        }
        if ok { j["save_hint"] = "If the user may ask for this again, save it: recipe_save with from_events_since=\(seqBefore) and {{params}} for values that change." }
        return Reply(json: j, images: images, ok: ok)
    }
}
