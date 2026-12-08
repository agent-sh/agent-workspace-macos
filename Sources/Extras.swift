import Foundation
import AppKit
import ApplicationServices

/// Commands (workspace_run_app), the workspace clipboard and paste, and the window tools that
/// agent-workspace-linux has: active, raise, minimize, show, close/focus matching.
extension Workspace {
    // ------------------------------------------------------------ run_app

    /// Collect exit statuses of finished commands (the watcher and run_app both call this).
    func reap() {
        reapLock.lock(); defer { reapLock.unlock() }
        for a in appList() where a.ref == nil && exits[a.pid] == nil {
            var st: Int32 = 0
            if waitpid(a.pid, &st, WNOHANG) == a.pid { exits[a.pid] = st }
        }
    }

    func exitStatus(_ pid: pid_t) -> Int32? { reapLock.lock(); defer { reapLock.unlock() }; return exits[pid] }

    /// A command as the program to run: a path (relative ones against cwd) or a name on PATH.
    static func which(_ cmd: String, path: String?, cwd: String? = nil) -> String? {
        let fm = FileManager.default
        if cmd.contains("/") {
            let e = (cmd as NSString).expandingTildeInPath
            if !e.hasPrefix("/") && cwd == nil { return nil }
            let p = (e.hasPrefix("/") ? URL(fileURLWithPath: e) : URL(fileURLWithPath: e, relativeTo: URL(fileURLWithPath: cwd!, isDirectory: true))).standardizedFileURL.path
            return fm.isExecutableFile(atPath: p) ? p : nil
        }
        for dir in (path ?? "/usr/bin:/bin:/usr/sbin:/sbin").split(separator: ":") {
            let p = "\(dir)/\(cmd)"
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: p, isDirectory: &isDir), !isDir.boolValue, fm.isExecutableFile(atPath: p) { return p }
        }
        return nil
    }

    /// env as [{"name": .., "value": ..}] (as in agent-workspace-linux) or {"NAME": "value"}.
    static func envPairs(_ v: Any?) -> [(String, String)] {
        if let o = v as? J { return o.compactMap { k, x in (x as? String).map { (k, $0) } ?? (x as? NSNumber).map { (k, "\($0)") } }.sorted { $0.0 < $1.0 } }
        if let a = v as? [J] { return a.compactMap { e in str(e, "name").map { ($0, str(e, "value") ?? "") } } }
        return []
    }

    static func tail(_ path: String, _ limit: Int) -> (String, Int, Bool) {
        guard let h = FileHandle(forReadingAtPath: path) else { return ("", 0, false) }
        defer { try? h.close() }
        let size = Int((try? h.seekToEnd()) ?? 0)
        let start = max(0, size - limit)
        try? h.seek(toOffset: UInt64(start))
        var d = (try? h.readToEnd()) ?? Data()
        // a cut in the middle of a UTF-8 character: drop its continuation bytes
        if start > 0 { while let b = d.first, b & 0xC0 == 0x80 { d.removeFirst() } }
        return (String(decoding: d, as: UTF8.self), size, start > 0)
    }

    /// Run a command as a workspace process: own process group, stdin from /dev/null, output to
    /// files in the workspace folder. Windows it opens are kept on the workspace display like
    /// those of launched apps.
    func runApp(_ s: J, allow: Allow) throws -> J {
        let t0 = Date()
        var cmd = ((s["command"] as? [Any]) ?? []).compactMap { $0 as? String }
        if cmd.isEmpty, let c = str(s, "command"), !c.isEmpty { cmd = ["/bin/sh", "-c", c] }
        guard let exe0 = cmd.first, !exe0.isEmpty else { throw AWError("run_app needs command, e.g. [\"ls\", \"-la\"]") }
        if exe0.hasSuffix(".app") || exe0.hasSuffix(".app/") { throw AWError("\(exe0) is an app bundle; use workspace_launch_app") }
        // Caller env first, then the workspace's own variables: AGENT_WORKSPACE_* always names
        // this workspace and the daemon's settings never reach the command.
        var env = ProcessInfo.processInfo.environment
        let extra = Workspace.envPairs(s["env"])
        for (k, v) in extra { env[k] = v }
        let ignored = extra.map { $0.0 }.filter { $0.hasPrefix("AGENT_WORKSPACE_") }
        for k in env.keys where k.hasPrefix("AGENT_WORKSPACE_") { env.removeValue(forKey: k) }
        env["AGENT_WORKSPACE_ID"] = id
        env["AGENT_WORKSPACE_DISPLAY_ID"] = "\(display.id)"
        var cwd: String?
        if let c = str(s, "cwd") {
            let expanded = (c as NSString).expandingTildeInPath
            // the daemon's own working directory means nothing to the caller
            if !expanded.hasPrefix("/") { throw AWError("cwd must be an absolute path (or start with ~): \(c)") }
            let p = URL(fileURLWithPath: expanded).standardizedFileURL.path
            var isDir: ObjCBool = false
            if !FileManager.default.fileExists(atPath: p, isDirectory: &isDir) || !isDir.boolValue { throw AWError("cwd \(p) is not a folder") }
            cwd = p
        }
        if exe0.contains("/") && !(exe0 as NSString).expandingTildeInPath.hasPrefix("/") && cwd == nil {
            throw AWError("\(exe0) is relative to a folder: give cwd, or an absolute path")
        }
        guard let exe = Workspace.which(exe0, path: env["PATH"], cwd: cwd) else { throw AWError("command \(exe0) not found (\(exe0.contains("/") ? "in \(cwd ?? "/")" : "PATH \(env["PATH"] ?? "")"))") }
        try allow.checkCommand(exe)
        let timeoutMs = min(max(int(s, "timeout_ms") ?? 30000, 0), 600000)
        let tailBytes = min(max(int(s, "tail_bytes") ?? 65536, 0), 1 << 20)
        let killOnTimeout = bool(s, "kill_on_timeout") ?? false
        if bool(s, "dry_run") == true {
            return ["dry_run": true, "would_run": [exe] + cmd.dropFirst(), "cwd": nn(cwd), "env_added": extra.map { $0.0 }.filter { !ignored.contains($0) }, "env_ignored": ignored, "timeout_ms": timeoutMs,
                    "kill_on_timeout": killOnTimeout, "note": "runs as the user, with the user's files and network"]
        }
        lock.lock(); let appId = "app-\(nextApp)"; nextApp += 1; lock.unlock()
        let runs = wsDir(id).appendingPathComponent("runs")
        try FileManager.default.createDirectory(at: runs, withIntermediateDirectories: true)
        let outPath = runs.appendingPathComponent("\(appId).out").path, errPath = runs.appendingPathComponent("\(appId).err").path

        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        posix_spawnattr_setpgroup(&attr, 0)
        var defs = sigset_t()
        sigemptyset(&defs); sigaddset(&defs, SIGPIPE); sigaddset(&defs, SIGCHLD); sigaddset(&defs, SIGINT); sigaddset(&defs, SIGTERM); sigaddset(&defs, SIGHUP)
        posix_spawnattr_setsigdefault(&attr, &defs)
        // CLOEXEC_DEFAULT: the command inherits only stdin/stdout/stderr, not the daemon's socket or lock.
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_CLOEXEC_DEFAULT))
        var fa: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&fa)
        defer { posix_spawn_file_actions_destroy(&fa) }
        posix_spawn_file_actions_addopen(&fa, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&fa, 1, outPath, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        posix_spawn_file_actions_addopen(&fa, 2, errPath, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        if let c = cwd { _ = spawnChdir(&fa, c) }
        let argv = ([exe] + cmd.dropFirst()).map { strdup($0) } + [nil]
        let envp = env.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { argv.forEach { free($0) }; envp.forEach { free($0) } }
        var pid: pid_t = 0
        let rc = posix_spawn(&pid, exe, &fa, &attr, argv, envp)
        if rc != 0 { throw AWError("could not run \(exe): \(String(cString: strerror(rc)))") }
        let app = AgentApp(appId: appId, name: str(s, "name"), pid: pid, command: cmd.joined(separator: " "), started: now(), ref: nil, startTime: Proc.startTime(pid))
        lock.lock(); apps.append(app); lock.unlock()
        saveManifest()
        event("run_app", ["app_id": appId, "pid": Int(pid), "command": app.command])

        while exitStatus(pid) == nil && Date().timeIntervalSince(t0) * 1000 < Double(timeoutMs) {
            reap()
            if exitStatus(pid) != nil { break }
            Thread.sleep(forTimeInterval: 0.01)
        }
        // one last reap: a command that ended during the final sleep has not been collected yet
        reap()
        var timedOut = false, killed = false
        if exitStatus(pid) == nil {
            timedOut = true
            if killOnTimeout {
                Darwin.kill(-pid, SIGTERM)
                let tk = Date()
                while exitStatus(pid) == nil && Date().timeIntervalSince(tk) < 1.5 { reap(); Thread.sleep(forTimeInterval: 0.02) }
                if exitStatus(pid) == nil { Darwin.kill(-pid, SIGKILL); Darwin.kill(pid, SIGKILL) }
                let tk2 = Date()
                while exitStatus(pid) == nil && Date().timeIntervalSince(tk2) < 1.5 { reap(); Thread.sleep(forTimeInterval: 0.02) }
                killed = true
            }
        }
        let st = exitStatus(pid)
        let (out, outSize, outCut) = Workspace.tail(outPath, tailBytes)
        let (err, errSize, errCut) = Workspace.tail(errPath, tailBytes)
        var j: J = ["app_id": appId, "pid": Int(pid), "command": [exe] + cmd.dropFirst(), "timed_out": timedOut, "killed": killed, "running": st == nil,
                    "exit_code": NSNull(), "signal": NSNull(), "stdout": out, "stderr": err, "stdout_bytes": outSize, "stderr_bytes": errSize,
                    "stdout_truncated": outCut, "stderr_truncated": errCut, "stdout_path": outPath, "stderr_path": errPath, "env_ignored": ignored,
                    "ms": Int(Date().timeIntervalSince(t0) * 1000)]
        if let v = st {
            if v & 0x7f == 0 { j["exit_code"] = Int((v >> 8) & 0xff) } else { j["signal"] = Int(v & 0x7f) }
        } else {
            j["note"] = "still running as \(appId); workspace_kill_app stops it, workspace_stop closes it with the workspace"
        }
        return j
    }

    // ------------------------------------------------------------ clipboard and paste

    func clipboardStep(_ action: String, _ s: J) throws -> J {
        switch action {
        case "set_clipboard":
            guard let t = str(s, "text") else { throw AWError("set_clipboard needs text") }
            if t.utf8.count > 65536 { throw AWError("text is capped at 64 KiB") }
            clipboard = t
            return ["chars": t.count, "bytes": t.utf8.count, "scope": "workspace (the user's clipboard is not touched)"]
        case "get_clipboard":
            return ["text": clipboard ?? "", "chars": (clipboard ?? "").count, "set": clipboard != nil, "scope": "workspace"]
        default:
            guard let text = str(s, "text") ?? clipboard else { throw AWError("paste_text needs text (or workspace_set_clipboard first)") }
            if text.utf8.count > 65536 { throw AWError("text is capped at 64 KiB") }
            if str(s, "text") != nil { clipboard = text }
            let w = try resolve(s)
            lastWindow = w.id
            let via = str(s, "via") ?? "auto"
            if !["auto", "ax", "type"].contains(via) { throw AWError("via must be auto, ax or type") }
            if via == "auto", try browserInsert(pid: w.pid, text: text) {
                return ["pasted_chars": text.count, "via": "devtools_insert_text", "app": w.app]
            }
            if via != "type" {
                var target: AXUIElement?
                let sel = AX.Selector(s)
                if !sel.empty, let ax = axWindow(pid: w.pid, id: w.id) {
                    let e = try AX.pick(ax, sel)
                    AXUIElementSetAttributeValue(e, kAXFocusedAttribute as CFString, kCFBooleanTrue)
                    target = e
                }
                if target == nil, let f = AX.attr(AXUIElementCreateApplication(w.pid), kAXFocusedUIElementAttribute) { target = (f as! AXUIElement) }
                if target == nil || !Workspace.textSettable(target!), let ax = axWindow(pid: w.pid, id: w.id) {
                    for role in ["AXTextArea", "AXTextField", "AXSearchField", "AXComboBox"] {
                        if let e = AX.find(ax, AX.Selector(["role": role])).first(where: Workspace.textSettable) { target = e; break }
                    }
                }
                if let e = target, Workspace.insertAX(e, text) {
                    return ["pasted_chars": text.count, "via": "ax_selected_text", "element": AX.node(e, depth: 0, origin: origin), "app": w.app]
                }
                if via == "ax" { throw AWError("no text element of \(w.app) took the text through Accessibility; try via=type") }
            }
            Input.type(pid: w.pid, text: text)
            return ["pasted_chars": text.count, "via": "posted_text", "app": w.app]
        }
    }

    static func textSettable(_ e: AXUIElement) -> Bool {
        var ok: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(e, kAXSelectedTextAttribute as CFString, &ok) == .success && ok.boolValue
    }

    /// Replace the selection (or insert at the caret) through AXSelectedText; true if it took.
    static func insertAX(_ e: AXUIElement, _ text: String) -> Bool {
        guard textSettable(e) else { return false }
        let before = AX.attr(e, kAXValueAttribute) as? String
        let selected = AX.attr(e, kAXSelectedTextAttribute) as? String
        guard AXUIElementSetAttributeValue(e, kAXSelectedTextAttribute as CFString, text as CFString) == .success else { return false }
        let after = AX.attr(e, kAXValueAttribute) as? String
        // An unchanged value is a real paste when the selection already held the same text;
        // otherwise the app accepted the call but ignored it, and the caller falls back to typing.
        return text.isEmpty || before == nil || after != before || selected == text
    }

    // ------------------------------------------------------------ windows

    static let filterKeys = ["window_id", "title_contains", "class_contains", "app", "app_id", "pid", "window"]

    func refreshed(_ id: Int) -> J {
        (windows(pids: pids).first { $0.id == id }?.json(origin: origin)) ?? ["window_id": id, "gone": true]
    }

    func windowStep(_ action: String, _ s: J) throws -> J {
        switch action {
        case "active_window":
            let visible = windowsOnDisplay().filter { $0.onScreen }
            let target = lastWindow.flatMap { id in visible.first { $0.id == id } } ?? visible.first
            var j: J = ["window": target?.json(origin: origin) ?? NSNull(), "front_window": visible.first?.json(origin: origin) ?? NSNull(),
                        "frontmost_user_app": NSWorkspace.shared.frontmostApplication?.localizedName ?? "",
                        "note": "macOS has one active app, the user's; workspace apps stay inactive. window is the one steps without a window filter act on."]
            if let t = target, let f = AX.attr(AXUIElementCreateApplication(t.pid), kAXFocusedUIElementAttribute) {
                j["focused_element"] = AX.node(f as! AXUIElement, depth: 0, origin: origin)
            }
            return j
        case "raise_window":
            let (ax, w) = try axRoot(s)
            AXUIElementSetAttributeValue(ax, kAXMainAttribute as CFString, kCFBooleanTrue)
            let r = AXUIElementPerformAction(ax, kAXRaiseAction as CFString)
            return ["raised": r == .success, "window": refreshed(w.id)]
        case "minimize_window":
            // A macOS minimize animates the window across the user's screen into their Dock, and on
            // restore AeroSpace places it on the user's monitor for a moment. Hiding the app
            // instance (every workspace app is its own instance) is instant and stays off their
            // screens; its other windows hide with it.
            let (_, w) = try axRoot(s)
            if let m = str(s, "method"), m != "hide" { throw AWError("only method=hide is supported: a macOS minimize would animate across the user's screen") }
            guard let ra = NSRunningApplication(processIdentifier: w.pid) else { throw AWError("\(w.app) is not an app instance that can be hidden") }
            let others = windowsOnDisplay().filter { $0.pid == w.pid && $0.id != w.id && $0.onScreen }.count
            ra.hide()
            let t0 = Date()
            while Date().timeIntervalSince(t0) < 1.5, windows(pids: [w.pid]).first(where: { $0.id == w.id })?.onScreen == true { Thread.sleep(forTimeInterval: 0.03) }
            return ["method": "hide", "note": others > 0 ? "hid the app instance: its other \(others) window(s) are hidden too" : "hid the app instance", "window": refreshed(w.id)]
        case "show_window":
            let w = try resolveAny(s)
            lastWindow = w.id
            NSRunningApplication(processIdentifier: w.pid)?.unhide()
            if let ax = axWindow(pid: w.pid, id: w.id), (AX.attr(ax, kAXMinimizedAttribute) as? Bool) == true {
                AXUIElementSetAttributeValue(ax, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            }
            let t0 = Date()
            while Date().timeIntervalSince(t0) < 2 {
                keepWindowsOnDisplay()
                if let x = windowsOnDisplay().first(where: { $0.id == w.id }), x.onScreen { break }
                Thread.sleep(forTimeInterval: 0.03)
            }
            return ["shown": windowsOnDisplay().first(where: { $0.id == w.id })?.onScreen ?? false, "window": refreshed(w.id)]
        case "close_matching_window", "focus_matching_window":
            if !Workspace.filterKeys.contains(where: { s[$0] != nil }) { throw AWError("give window_id, title_contains, app or pid") }
            let t0 = Date(), limit = Double(min(max(int(s, "timeout_ms") ?? 5000, 0), 120000)) / 1000
            var found: Win?
            while true {
                keepWindowsOnDisplay()
                if let w = try? resolve(s) { found = w; break }
                if Date().timeIntervalSince(t0) >= limit { break }
                Thread.sleep(forTimeInterval: 0.1)
            }
            guard let w = found else { throw AWError("no matching window after \(Int(limit * 1000)) ms") }
            lastWindow = w.id
            if action == "close_matching_window" {
                if bool(s, "dry_run") == true { return ["dry_run": true, "would_close": w.json(origin: origin)] }
                guard let ax = axWindow(pid: w.pid, id: w.id), let btn = AX.attr(ax, kAXCloseButtonAttribute) else { throw AWError("window \(w.id) has no close button") }
                AXUIElementPerformAction(btn as! AXUIElement, kAXPressAction as CFString)
                return ["close_requested": w.json(origin: origin)]
            }
            if let ax = axWindow(pid: w.pid, id: w.id) {
                AXUIElementSetAttributeValue(ax, kAXMainAttribute as CFString, kCFBooleanTrue)
                AXUIElementPerformAction(ax, kAXRaiseAction as CFString)
            }
            return ["focused": w.json(origin: origin), "active_window": try windowStep("active_window", [:])["window"] ?? NSNull()]
        default:
            throw AWError("unknown window action \(action)")
        }
    }

    /// Like resolve, but hidden and minimized windows come first (for workspace_show_window).
    func resolveAny(_ s: J) throws -> Win {
        var m = (s["window"] as? J) ?? [:]
        for k in ["window_id", "title_contains", "app", "pid", "class_contains"] where m[k] == nil && s[k] != nil { m[k] = s[k] }
        if m["app"] == nil, let a = s["app_id"] ?? m["app_id"] { m["app"] = a }
        m.removeValue(forKey: "app_id")
        var list = windows(pids: pids)
        if let wid = int(m, "window_id") { list = list.filter { $0.id == wid } }
        if let t = str(m, "title_contains")?.lowercased() { list = list.filter { $0.title.lowercased().contains(t) || $0.app.lowercased().contains(t) } }
        if let p = int(m, "pid") { list = list.filter { Int($0.pid) == p } }
        if let a = str(m, "app") {
            lock.lock(); let pid = apps.first(where: { $0.appId == a || $0.name == a })?.pid; lock.unlock()
            list = list.filter { pid != nil ? $0.pid == pid! : $0.app.lowercased() == a.lowercased() }
        }
        if let c = str(m, "class_contains")?.lowercased() {
            list = list.filter { $0.app.lowercased().contains(c) || (NSRunningApplication(processIdentifier: $0.pid)?.bundleIdentifier?.lowercased().contains(c) ?? false) }
        }
        guard let w = list.first(where: { !$0.onScreen }) ?? list.first else { throw AWError("no workspace window matches \(toJSON(m))") }
        return w
    }

    // ------------------------------------------------------------ agent context

    /// One compact snapshot for mcp_agent_context.
    func agentContext(browserTimeout: Double) -> J {
        let wins = windowsOnDisplay()
        let active = (try? windowStep("active_window", [:])) ?? [:]
        var browserJ: [J] = []
        let running = Set(appList().filter { $0.alive }.map { $0.appId })
        lock.lock(); let bs = browsers.values.filter { running.contains($0.appId) }.sorted { $0.appId < $1.appId }; lock.unlock()
        for b in bs {
            var x: J = ["app_id": b.appId]
            if let p = devtoolsPort(b) {
                if let t = try? pageTargets(port: p, timeout: browserTimeout) { x["targets"] = t.prefix(8).map(compactTarget) } else { x["targets_error"] = "DevTools did not answer in time" }
            }
            browserJ.append(x)
        }
        let recent: [J] = events(since: max(0, eventSeq - 8)).map { e in
            let d = (e["detail"] as? J) ?? [:]
            var c: J = ["sequence": e["sequence"] ?? 0, "kind": e["kind"] ?? ""]
            if let st = d["step"] as? J { c["action"] = st["action"] ?? ""; c["ok"] = d["ok"] ?? true }
            if let err = d["error"] as? String { c["error"] = String(err.prefix(160)) }
            if let a = d["app_id"] { c["app_id"] = a }
            return c
        }
        return ["id": id, "purpose": nn(purpose), "size": [width, height],
                "apps": appList().map { ["app_id": $0.appId, "name": nn($0.name), "kind": $0.kind, "pid": Int($0.pid), "running": $0.alive] },
                "windows": wins.prefix(12).map { ["window_id": $0.id, "app": $0.app, "title": $0.title, "visible": $0.onScreen] },
                "active_window": active["window"] ?? NSNull(), "browsers": browserJ, "clipboard_chars": (clipboard ?? "").count,
                "event_sequence": eventSeq, "recent_events": recent]
    }
}
