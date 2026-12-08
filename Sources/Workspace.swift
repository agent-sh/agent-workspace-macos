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
    /// Set for apps started through NSWorkspace; nil for commands (workspace_run_app).
    let ref: NSRunningApplication?
    let startTime: UInt64
    /// terminal_id for commands on a workspace pseudo-terminal (workspace_run_in_terminal).
    var terminal: String? = nil
    var kind: String { terminal != nil ? "terminal" : ref == nil ? "process" : "app" }
    /// Alive and still the same process (a reused pid fails the start-time check).
    var alive: Bool {
        if let r = ref { return !r.isTerminated && Proc.startTime(pid) == startTime }
        return Proc.running(pid, startTime: startTime)
    }
    /// Quit at once: apps by NSRunningApplication, commands with their process group.
    @discardableResult
    func terminate() -> Bool {
        if let r = ref { return r.forceTerminate() }
        guard alive else { return false }
        Darwin.kill(-pid, SIGKILL)
        Darwin.kill(pid, SIGKILL)
        return true
    }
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
        // Continue the event numbering of earlier sessions so from_events_since never reaches back into them.
        if let s = try? String(contentsOf: wsDir(id).appendingPathComponent("events.jsonl"), encoding: .utf8),
           let last = s.split(separator: "\n").last, let j = fromJSON(String(last)) as? J { eventSeq = int(j, "sequence") ?? 0 }
        saveManifest()
        event("workspace_start", ["purpose": nn(purpose), "display": Int(display.id)])
        let t = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "watcher"))
        t.schedule(deadline: .now() + 0.2, repeating: 0.1)
        t.setEventHandler { [weak self] in self?.keepWindowsOnDisplay() }
        t.resume()
        watcher = t
    }

    var origin: CGPoint { display.bounds.origin }
    var pids: Set<pid_t> { lock.lock(); defer { lock.unlock() }; return Set(apps.filter { $0.alive }.map { $0.pid }) }
    func appList() -> [AgentApp] { lock.lock(); defer { lock.unlock() }; return apps }
    var tries: [Int: (Int, Date)] = [:]
    var monitorCache: String?
    /// Browsers started by workspace_open_browser, by app id.
    var browsers: [String: BrowserInfo] = [:]
    /// Pseudo-terminals by terminal_id (workspace_run_in_terminal).
    var terminals: [String: TermSession] = [:]
    /// Where the agent last pointed (workspace pixels). The user's real pointer never moves.
    var pointer: CGPoint?
    /// Identifies this daemon run (manifest, workspace_env, workspace_ipc_info).
    let sessionID = UUID().uuidString.lowercased()
    /// The page each browser's tools last used (or opened with); the default target.
    var lastTarget: [String: String] = [:]
    /// The workspace's own clipboard (workspace_set_clipboard); the user's pasteboard is never used.
    var clipboard: String?
    /// Exit statuses of finished workspace_run_app commands, by pid (reaped under reapLock).
    var exits: [pid_t: Int32] = [:]
    let reapLock = NSLock()

    // ------------------------------------------------------------ state files

    func saveManifest() {
        let m: J = ["id": id, "session_id": sessionID, "display": Int(display.id), "width": width, "height": height, "purpose": nn(purpose), "created": created,
                    "display_bounds": ["x": Int(display.bounds.minX), "y": Int(display.bounds.minY), "width": Int(display.bounds.width), "height": Int(display.bounds.height)],
                    "terminals": { lock.lock(); defer { lock.unlock() }; return terminals.mapValues { $0.appId } }(),
                    "daemon_pid": Int(getpid()), "event_seq": eventSeq,
                    "apps": appList().map { ["app_id": $0.appId, "name": nn($0.name), "pid": Int($0.pid), "kind": $0.kind, "command": $0.command, "started": $0.started, "start_time": $0.startTime] },
                    "browsers": { lock.lock(); defer { lock.unlock() }; return browsers.values.sorted { $0.appId < $1.appId }.map { $0.json } }()]
        try? JSONSerialization.data(withJSONObject: m, options: [.prettyPrinted, .sortedKeys]).write(to: wsDir(id).appendingPathComponent("manifest.json"), options: .atomic)
    }

    let eventLock = NSLock()
    func event(_ kind: String, _ detail: J) {
        eventLock.lock(); defer { eventLock.unlock() }
        eventSeq += 1
        let line = toJSON(["sequence": eventSeq, "time": now(), "kind": kind, "detail": detail]) + "\n"
        let fd = open(wsDir(id).appendingPathComponent("events.jsonl").path, O_WRONLY | O_CREAT | O_APPEND, 0o600)
        if fd >= 0 { _ = line.withCString { write(fd, $0, strlen($0)) }; close(fd) }
    }

    func events(since: Int, limit: Int = 100000) -> [J] {
        let s = (try? String(contentsOf: wsDir(id).appendingPathComponent("events.jsonl"), encoding: .utf8)) ?? ""
        let all = s.split(separator: "\n").compactMap { fromJSON(String($0)) as? J }.filter { (int($0, "sequence") ?? 0) > since }
        return Array(all.suffix(limit))
    }

    // ------------------------------------------------------------ windows

    /// Any window of an agent app that is not on the agent display is brought there.
    func keepWindowsOnDisplay() {
        reap()
        let ps = pids
        if ps.isEmpty { return }
        let b = display.bounds
        for w in windows(pids: ps, includeOffscreen: false) where !b.intersects(w.frame) || !b.contains(CGPoint(x: w.frame.midX, y: w.frame.minY + 5)) {
            // back off on windows that keep refusing to move (5 quick tries, then every 2 s)
            if let (n, last) = tries[w.id], n >= 5, Date().timeIntervalSince(last) < 2 { continue }
            tries[w.id] = ((tries[w.id]?.0 ?? 0) + 1, Date())
            if AeroSpace.available {
                if monitorCache == nil { monitorCache = AeroSpace.monitorID(named: display.name) }
                if let mon = monitorCache {
                    if AeroSpace.moveToMonitor(window: w.id, monitor: mon) { continue }
                    monitorCache = nil
                }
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
        for k in ["window_id", "title_contains", "app", "pid", "class_contains"] where m[k] == nil && step[k] != nil { m[k] = step[k] }
        if m["app"] == nil, let a = step["app_id"] ?? m["app_id"] { m["app"] = a }
        m.removeValue(forKey: "app_id")
        var list = windowsOnDisplay()
        if m.isEmpty, let last = lastWindow, let w = list.first(where: { $0.id == last }) { return w }
        if let wid = int(m, "window_id") { list = list.filter { $0.id == wid } }
        if let t = str(m, "title_contains")?.lowercased() { list = list.filter { $0.title.lowercased().contains(t) || $0.app.lowercased().contains(t) } }
        if let p = int(m, "pid") { list = list.filter { Int($0.pid) == p } }
        if let a = str(m, "app") {
            lock.lock(); let pid = apps.first(where: { $0.appId == a || $0.name == a })?.pid; lock.unlock()
            list = list.filter { pid != nil ? $0.pid == pid! : $0.app.lowercased() == a.lowercased() }
        }
        if let c = str(m, "class_contains")?.lowercased() {
            // the X11 class has no macOS twin: match the app name or bundle id
            list = list.filter { $0.app.lowercased().contains(c) || (NSRunningApplication(processIdentifier: $0.pid)?.bundleIdentifier?.lowercased().contains(c) ?? false) }
        }
        // visible windows first; hidden and minimized ones only when nothing visible matches
        guard let w = list.first(where: { $0.onScreen }) ?? list.first else { throw AWError(m.isEmpty ? "the workspace has no window" : "no workspace window matches \(toJSON(m))") }
        return w
    }

    // ------------------------------------------------------------ apps

    func launch(_ step: J, allow: Allow) throws -> J {
        let target = str(step, "app") ?? str(step, "command") ?? ""
        let bundleID = str(step, "bundle_id")
        if target.isEmpty && bundleID == nil { throw AWError("launch needs app (name or path) or bundle_id") }
        guard let appURL = appURL(target: target, bundleID: bundleID), let bundle = Bundle(url: appURL) else { throw AWError("app \(bundleID ?? target) not found") }
        try allow.check(bundle: bundle, url: appURL)
        let conf = NSWorkspace.OpenConfiguration()
        conf.activates = false
        conf.createsNewApplicationInstance = true
        conf.addsToRecentItems = false
        conf.promptsUserIfNeeded = false
        // Start clean: without this, apps reopen windows and unsaved documents from earlier runs.
        var launchArgs = (step["args"] as? [String]) ?? []
        if bool(step, "restore_state") != true { launchArgs += ["-ApplePersistenceIgnoreState", "YES"] }
        conf.arguments = launchArgs
        let t0 = Date()
        let sem = DispatchSemaphore(value: 0)
        var opened: NSRunningApplication?
        var failure: Error?
        let done: (NSRunningApplication?, Error?) -> Void = { a, e in opened = a; failure = e; sem.signal() }
        if let f = str(step, "file") {
            NSWorkspace.shared.open([URL(fileURLWithPath: f)], withApplicationAt: appURL, configuration: conf, completionHandler: done)
        } else {
            NSWorkspace.shared.openApplication(at: appURL, configuration: conf, completionHandler: done)
        }
        if sem.wait(timeout: .now() + 30) == .timedOut { throw AWError("the app did not start within 30 s") }
        if let e = failure { throw AWError("could not start \(appURL.lastPathComponent): \(e.localizedDescription)") }
        guard let ra = opened else { throw AWError("the app did not start") }
        let pid = ra.processIdentifier
        lock.lock()
        let app = AgentApp(appId: "app-\(nextApp)", name: str(step, "name"), pid: pid, command: appURL.path + (str(step, "file").map { " " + $0 } ?? ""), started: now(), ref: ra, startTime: Proc.startTime(pid))
        nextApp += 1
        apps.append(app)
        lock.unlock()
        saveManifest()
        keepWindowsOnDisplay()
        var win: Any = NSNull()
        let wait = Double(int(step, "wait_window_ms") ?? 15000) / 1000
        let t1 = Date()
        var firstOff: Date?
        var offMs = 0
        let b = display.bounds
        while Date().timeIntervalSince(t1) < wait {
            if firstOff == nil, windows(pids: [pid]).contains(where: { !b.intersects($0.frame) }) { firstOff = Date() }
            keepWindowsOnDisplay()
            if let w = windowsOnDisplay().first(where: { $0.pid == pid }) {
                win = w.json(origin: origin); lastWindow = w.id
                if let f = firstOff { offMs = Int(Date().timeIntervalSince(f) * 1000) }
                break
            }
            Thread.sleep(forTimeInterval: 0.02)
        }
        event("launch", ["app_id": app.appId, "pid": Int(pid), "command": app.command])
        return ["app": ["app_id": app.appId, "name": nn(app.name), "pid": Int(pid)], "window": win, "ms": Int(Date().timeIntervalSince(t0) * 1000), "ms_on_user_screen": offMs]
    }

    func stopApps() -> [J] {
        var out: [J] = []
        for a in appList() where a.alive {
            a.terminate()
            out.append(["app_id": a.appId, "pid": Int(a.pid)])
        }
        return out
    }

    // ------------------------------------------------------------ steps

    func point(_ step: J) throws -> (CGPoint, pid_t) {
        guard let x = dbl(step, "x"), let y = dbl(step, "y") else { throw AWError("needs x and y") }
        var hasWindow = step["window"] != nil
        for k in ["window_id", "title_contains", "app", "app_id", "class_contains", "pid"] where step[k] != nil { hasWindow = true }
        // Coordinates are always workspace pixels (as in screenshots, ui_find and list_windows);
        // a window filter only chooses which app receives the click.
        let p = CGPoint(x: origin.x + x, y: origin.y + y)
        if hasWindow {
            let w = try resolve(step)
            lastWindow = w.id
            pointer = CGPoint(x: x, y: y)
            return (p, w.pid)
        }
        guard let w = windowsOnDisplay().first(where: { $0.frame.contains(p) }) else { throw AWError("no window at \(Int(x)),\(Int(y)) in the workspace") }
        lastWindow = w.id
        pointer = CGPoint(x: x, y: y)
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
                            var a = min(max(range.location, 0), u.count), b = a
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

    func step(_ s: J, allow: Allow) throws -> J {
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
            Input.drag(pid: pid, from: a, to: CGPoint(x: origin.x + tx, y: origin.y + ty))
            return ["dragged": true]
        case "scroll":
            let (p, pid) = try point(s)
            // clicks (negative = down), or direction (up, down, left, right) and amount as on Linux
            var dy = int(s, "clicks") ?? -3, dx = 0
            if let d = str(s, "direction")?.lowercased() {
                let a = min(max(int(s, "amount") ?? 3, 1), 200)
                switch d {
                case "up": dy = a
                case "down": dy = -a
                case "left": dy = 0; dx = a
                case "right": dy = 0; dx = -a
                default: throw AWError("direction must be up, down, left or right")
                }
            }
            Input.scroll(pid: pid, at: p, lines: dy, horizontal: dx)
            return ["scrolled": true]
        case "key":
            let w = try resolve(s); lastWindow = w.id
            if let kind = Workspace.clipKey(str(s, "key") ?? "", str(s, "modifiers")) { return try clipboardKey(kind, w, s) }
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
        case "move_window", "maximize_window":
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
        case "script":
            // AppleScript / JavaScript for Automation, for what needs a scriptable app's own
            // commands (save, export, print) without activating it.
            let w = try resolve(s)
            guard let bundle = NSRunningApplication(processIdentifier: w.pid)?.bundleIdentifier else { throw AWError("no bundle id for \(w.app)") }
            let instances = NSRunningApplication.runningApplications(withBundleIdentifier: bundle)
            if instances.count > 1 {
                throw AWError("the user also has \(w.app) open; a script could act on their copy instead of the workspace's, so scripts are refused while both run")
            }
            let lang = str(s, "language") ?? "applescript"
            let src = (str(s, "source") ?? "").replacingOccurrences(of: "{{APP}}", with: "application id \"\(bundle)\"")
            if src.isEmpty { throw AWError("script needs source; write {{APP}} where the app goes, e.g. tell {{APP}} to save document 1 in POSIX file \"/tmp/a.txt\"") }
            let (code, out) = run(["osascript", "-l", lang == "javascript" ? "JavaScript" : "AppleScript", "-e", src], timeout: Double(int(s, "timeout_ms") ?? 30000) / 1000)
            if code != 0 { throw AWError("script failed: \(out)") }
            return ["result": out, "app": w.app]
        case "menu":
            // Press an item of the app's own menu bar through Accessibility, e.g. "File > Save…".
            // The menu is not opened on any screen and the app is not activated.
            let w = try resolve(s); lastWindow = w.id
            if let ax = axWindow(pid: w.pid, id: w.id) { AXUIElementSetAttributeValue(ax, kAXMainAttribute as CFString, kCFBooleanTrue) }
            let raw = (s["path"] as? [String]) ?? (str(s, "path") ?? str(s, "menu") ?? "").components(separatedBy: ">").map { $0.trimmingCharacters(in: .whitespaces) }
            let path = raw.filter { !$0.isEmpty }
            if path.isEmpty { throw AWError("menu needs path, e.g. \"File > Save\"") }
            guard let bar = AX.attr(AXUIElementCreateApplication(w.pid), kAXMenuBarAttribute) else { throw AWError("\(w.app) has no menu bar") }
            var cur = bar as! AXUIElement
            func norm(_ x: String) -> String { x.lowercased().replacingOccurrences(of: "…", with: "").replacingOccurrences(of: "...", with: "").trimmingCharacters(in: .whitespaces) }
            for (i, part) in path.enumerated() {
                var items = AX.children(cur)
                // a menu bar item or menu item holds its items inside an AXMenu child
                if items.count == 1, AX.s(items[0], kAXRoleAttribute) == "AXMenu" { items = AX.children(items[0]) }
                let exact = items.filter { norm(AX.s($0, kAXTitleAttribute)) == norm(part) }
                let prefix = items.filter { norm(AX.s($0, kAXTitleAttribute)).hasPrefix(norm(part)) }
                if exact.isEmpty && prefix.count > 1 {
                    throw AWError("\"\(part)\" matches several items: \(prefix.map { AX.s($0, kAXTitleAttribute) }.joined(separator: ", ")); give the full title")
                }
                guard let next = exact.first ?? prefix.first else {
                    let names = items.map { AX.s($0, kAXTitleAttribute) }.filter { !$0.isEmpty }
                    throw AWError("no menu item \"\(part)\"; there is: \(names.prefix(40).joined(separator: ", "))")
                }
                if i == path.count - 1 {
                    // Clipboard items never run: they would write or read the user's pasteboard.
                    switch Workspace.menuClipboardKind(next) {
                    case .route(let kind):
                        var r = try clipboardKey(kind, w, s)
                        r["menu"] = path.joined(separator: " > ")
                        r["note"] = "the menu item was not pressed; it ran through the workspace clipboard"
                        return r
                    case .refuse(let title) where bool(s, "allow_system_clipboard") != true:
                        throw AWError("menu item \"\(title)\" writes to the user's clipboard; it was not pressed. Pass allow_system_clipboard=true only if the user asked for that")
                    default: break
                    }
                    if let en = AX.attr(next, kAXEnabledAttribute) as? Bool, !en {
                        throw AWError("menu item \"\(part)\" is disabled. Document commands (Save, Print, Export) work only in the active app, and the workspace never activates apps; use a script step (AppleScript) for scriptable apps, or write the file directly.")
                    }
                    let r = AXUIElementPerformAction(next, kAXPressAction as CFString)
                    if r != .success { throw AWError("pressing \"\(part)\" failed (\(r.rawValue))") }
                    return ["menu": path.joined(separator: " > "), "app": w.app]
                }
                cur = next
            }
            return [:]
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
        case "open_browser":
            return try openBrowser(s, allow: allow)
        case "browser_targets", "browser_snapshot", "browser_navigate", "browser_search_results", "browser_click", "browser_type":
            return try browserStep(action, s)
        case "run_app", "run":
            return try runApp(s, allow: allow)
        case "set_clipboard", "get_clipboard", "paste_text", "paste":
            return try clipboardStep(action == "paste" ? "paste_text" : action, s)
        case "active_window", "raise_window", "minimize_window", "show_window", "close_matching_window", "focus_matching_window":
            return try windowStep(action, s)
        case "run_in_terminal":
            return try runInTerminal(s, allow: allow)
        case "terminal_read", "terminal_input":
            return try terminalStep(action, s)
        case "wait_app":
            return try waitApp(s)
        case "click_window", "drag_window", "scroll_window", "key_window", "type_window", "paste_window", "move_pointer", "move_pointer_window", "pointer", "resize_window":
            return try windowVariant(action, s)
        case "screenshot":
            return ["note": "screenshots are returned by the batch"]
        default:
            throw AWError("unknown action \(action)")
        }
    }

    /// A step, logged (typed text included; the log is a local file) for recipe_save.
    func loggedStep(_ s: J, allow: Allow) throws -> J {
        do {
            // A window named only by session ids is found before the step (close_window removes it)
            let sessionOnly = Workspace.sessionOnlyTarget(s)
            let before = sessionOnly ? (try? resolve(s)) : nil
            let r = try step(s, allow: allow)
            var logged = s
            if sessionOnly, let w = before ?? (lastWindow.flatMap { id in windows(pids: pids).first { $0.id == id } }) { addLastingTarget(&logged, w) }
            if str(s, "action") != "screenshot" { event("step", ["ok": true, "step": logged]) }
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
            return (["window": w.json(origin: origin), "width": img.width, "height": img.height, "scale": Double(img.width) / Double(w.frame.width), "ms": Int(Date().timeIntervalSince(t0) * 1000)], Capture.encode(img))
        }
        let img = try Capture.display(display.id, maxWidth: maxWidth)
        return (["width": img.width, "height": img.height, "scale": Double(img.width) / Double(width), "ms": Int(Date().timeIntervalSince(t0) * 1000)], Capture.encode(img))
    }

    func batch(_ steps: [J], stopOnError: Bool, shot: Bool, maxWidth: Int?, allow: Allow) -> Reply {
        let seqBefore = eventSeq
        var results: [J] = []
        var images: [Data] = []
        var ok = true
        let t0 = Date()
        for (i, s) in steps.enumerated() {
            let ts = Date()
            if let mode = MCP.control()["mode"] as? String, mode != "active" {
                ok = false
                results.append(["index": i, "ok": false, "error": "stopped: the user set the workspace to \(mode)"])
                break
            }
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
