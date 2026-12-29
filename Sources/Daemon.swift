import Foundation
import AppKit

/// The per-workspace daemon process: owns the virtual display and serves tool calls.
enum Daemon {
    static var signals: [DispatchSourceSignal] = []
    static func main(id: String, width: Int, height: Int, purpose: String?, allow: Allow) -> Never {
        // One daemon per workspace id: a second one exits instead of taking over the socket.
        let lockFD = open(wsDir(id).appendingPathComponent("daemon.lock").path, O_RDWR | O_CREAT, 0o600)
        if lockFD < 0 || flock(lockFD, LOCK_EX | LOCK_NB) != 0 { log("daemon \(id) already running"); exit(4) }
        signal(SIGPIPE, SIG_IGN)
        // The MCP server ignores SIGCHLD and the daemon inherits that; workspace_run_app needs
        // exit statuses, so children are reaped explicitly here.
        signal(SIGCHLD, SIG_DFL)
        cleanOrphans(id)
        let ws: Workspace
        do { ws = try Workspace(id: id, width: width, height: height, purpose: purpose) }
        catch { log("daemon: \(error)"); exit(2) }
        do {
            let serial = NSLock()
            try Sock.serve(path: socketPath(id)) { line in
                guard let req = fromJSON(line) as? J, let tool = req["tool"] as? String else { return toJSON(["ok": false, "json": ["error": "bad request"]]) }
                // ping answers at once; everything else runs one at a time
                if tool == "ping" { return toJSON(["ok": true, "json": ["pid": Int(getpid()), "allow": allow.json], "images": []]) }
                // The viewer gets its frames from here (one capturer per display), outside the step queue.
                if tool == "viewer_frame" {
                    guard let img = try? Capture.display(ws.display.id, maxWidth: 1100, wait: 0) else { return toJSON(["ok": false, "json": [:], "images": []]) }
                    return toJSON(["ok": true, "json": [:], "images": [Capture.encode(img).base64EncodedString()]])
                }
                serial.lock(); defer { serial.unlock() }
                let r = handle(ws, tool: tool, args: (req["args"] as? J) ?? [:], allow: allow)
                return toJSON(["ok": r.ok, "json": r.json, "images": r.images.map { $0.base64EncodedString() }])
            }
        } catch { log("daemon: \(error)"); exit(3) }
        log("daemon \(id) ready on \(socketPath(id)), display \(ws.display.id)")
        // On SIGTERM/SIGINT quit the workspace's apps first: if the display vanished with them
        // still open, macOS would move their windows onto the user's screens.
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            src.setEventHandler {
                _ = ws.stopApps()
                // like workspace_stop: give the browsers a moment to go, then drop their throwaway profiles
                Thread.sleep(forTimeInterval: 0.8)
                ws.removeDisposableProfiles()
                unlink(socketPath(ws.id))
                exit(0)
            }
            src.resume()
            signals.append(src)
        }
        RunLoop.main.run()
        exit(0)
    }

    /// Apps of an earlier daemon of this workspace that died without closing them.
    static func cleanOrphans(_ id: String) {
        guard let d = try? Data(contentsOf: wsDir(id).appendingPathComponent("manifest.json")),
              let m = try? JSONSerialization.jsonObject(with: d) as? J, let apps = m["apps"] as? [J] else { return }
        for a in apps {
            guard let pid = int(a, "pid"), let st = (a["start_time"] as? NSNumber)?.uint64Value, st != 0 else { continue }
            if Proc.startTime(pid_t(pid)) == st {
                if let ra = NSRunningApplication(processIdentifier: pid_t(pid)) { ra.forceTerminate() } else { kill(-pid_t(pid), SIGKILL); kill(pid_t(pid), SIGKILL) }
                log("closed orphaned app pid \(pid)")
            }
        }
    }

    static func ok(_ j: J) -> Reply { Reply(json: j) }
    static func fail(_ e: Any) -> Reply { Reply(json: ["error": "\(e)"], ok: false) }

    static func handle(_ ws: Workspace, tool: String, args: J, allow: Allow) -> Reply {
        do {
            switch tool {
            case "ping":
                return ok(["pid": Int(getpid()), "display": Int(ws.display.id)])
            case "workspace_status":
                return ok(["id": ws.id, "live": true, "purpose": nn(ws.purpose), "display": Int(ws.display.id),
                           "size": [ws.width, ws.height], "window_manager": AeroSpace.available ? "aerospace" : "macOS",
                           "apps": ws.appList().map { ["app_id": $0.appId, "name": nn($0.name), "pid": Int($0.pid), "running": $0.alive] },
                           "windows": ws.windowsOnDisplay().map { $0.json(origin: ws.origin) }, "event_sequence": ws.eventSeq,
                           "frontmost_user_app": NSWorkspace.shared.frontmostApplication?.localizedName ?? ""])
            case "workspace_stop":
                if bool(args, "dry_run") == true { return ok(["dry_run": true, "would_close": ws.appList().filter { $0.alive }.map { ["app_id": $0.appId, "pid": Int($0.pid)] }]) }
                let closed = ws.stopApps()
                ws.event("workspace_stop", ["closed": closed])
                DispatchQueue.global().asyncAfter(deadline: .now() + 1.0) {
                    // the workspace's own throwaway browser profiles go with it
                    ws.removeDisposableProfiles()
                    unlink(socketPath(ws.id))
                    exit(0)
                }
                return ok(["stopped": true, "closed": closed])
            case "workspace_launch_app":
                return ok(try ws.loggedStep(args.merging(["action": "launch"]) { a, _ in a }, allow: allow))
            case "workspace_list_apps":
                return ok(["apps": ws.appList().map { ["app_id": $0.appId, "name": nn($0.name), "pid": Int($0.pid), "command": $0.command, "running": $0.alive] }])
            case "workspace_kill_app":
                let t = str(args, "app") ?? ""
                guard let a = ws.appList().first(where: { $0.appId == t || $0.name == t || "\($0.pid)" == t }) else { throw AWError("no app \(t)") }
                if bool(args, "dry_run") == true { return ok(["dry_run": true, "would_kill": a.appId]) }
                let killed = a.alive ? a.terminate() : false
                ws.event("kill_app", ["app_id": a.appId])
                return ok(["killed": killed, "app_id": a.appId])
            case "workspace_list_windows":
                return ok(["windows": ws.windowsOnDisplay().map { $0.json(origin: ws.origin) }])
            case "workspace_wait_window":
                return ok(try ws.step(args.merging(["action": "wait_window"]) { a, _ in a }, allow: allow))
            case "workspace_screenshot", "workspace_observe":
                var wm: J? = nil
                for k in ["window_id", "title_contains", "app"] where args[k] != nil { wm = (wm ?? [:]).merging([k: args[k]!]) { a, _ in a } }
                let (m, png) = try ws.screenshot(window: tool == "workspace_observe" ? nil : wm, maxWidth: int(args, "max_width"))
                var j: J = ["screenshot": m]
                if tool == "workspace_observe" { j["windows"] = ws.windowsOnDisplay().map { $0.json(origin: ws.origin) }; j["event_sequence"] = ws.eventSeq }
                return Reply(json: j, images: [png])
            case "workspace_click", "workspace_drag", "workspace_scroll", "workspace_key", "workspace_type_text", "workspace_focus_window",
                 "workspace_move_window", "workspace_close_window", "workspace_ui_find", "workspace_ui_invoke", "workspace_ui_set_value", "workspace_ui_read":
                let action = ["workspace_click": "click", "workspace_drag": "drag", "workspace_scroll": "scroll", "workspace_key": "key",
                              "workspace_type_text": "type", "workspace_focus_window": "focus_window", "workspace_move_window": "move_window",
                              "workspace_close_window": "close_window", "workspace_ui_find": "ui_find", "workspace_ui_invoke": "ui_invoke",
                              "workspace_ui_set_value": "ui_set_value", "workspace_ui_read": "ui_read"][tool]!
                var s = args; s["action"] = action
                if tool == "workspace_click", bool(args, "double") == true { s["action"] = "double_click" }
                return ok(try ws.loggedStep(s, allow: allow))
            case "workspace_ui_tree":
                let (ax, w) = try ws.axRoot(args)
                var nodes: [J] = []
                let onlyInteractive = bool(args, "interactive_only") ?? true
                AX.walk(ax, maxDepth: int(args, "max_depth") ?? 12, maxNodes: int(args, "max_nodes") ?? 600) { e, d in
                    let role = AX.s(e, kAXRoleAttribute)
                    if !onlyInteractive || d == 0 || AX.interesting.contains(role) { nodes.append(AX.node(e, depth: d, origin: ws.origin)) }
                    return true
                }
                return ok(["window": w.json(origin: ws.origin), "nodes": nodes])
            case "workspace_open_browser", "workspace_browser_targets", "workspace_browser_snapshot", "workspace_browser_navigate",
                 "workspace_browser_search_results", "workspace_browser_click", "workspace_run_app", "workspace_set_clipboard",
                 "workspace_get_clipboard", "workspace_paste_text", "workspace_raise_window", "workspace_minimize_window",
                 "workspace_show_window", "workspace_close_matching_window", "workspace_focus_matching_window":
                var s = args; s["action"] = String(tool.dropFirst("workspace_".count))
                return ok(try ws.loggedStep(s, allow: allow))
            case "workspace_run_in_terminal", "workspace_terminal_input", "workspace_wait_app", "workspace_click_window", "workspace_drag_window",
                 "workspace_scroll_window", "workspace_key_window", "workspace_type_window", "workspace_paste_window", "workspace_move_pointer",
                 "workspace_move_pointer_window", "workspace_resize_window":
                var s = args; s["action"] = String(tool.dropFirst("workspace_".count))
                return ok(try ws.loggedStep(s, allow: allow))
            case "workspace_terminal_read", "workspace_pointer":
                return ok(try ws.step(args.merging(["action": String(tool.dropFirst("workspace_".count))]) { a, _ in a }, allow: allow))
            case "workspace_screenshot_window":
                let w = try ws.waitResolve(args)
                var (m, img) = try ws.screenshot(window: ["window_id": w.id], maxWidth: int(args, "max_width"))
                if let out = str(args, "output_path") {
                    let p = (out as NSString).expandingTildeInPath
                    if !p.hasPrefix("/") { throw AWError("output_path must be absolute") }
                    var isDir: ObjCBool = false
                    if FileManager.default.fileExists(atPath: p, isDirectory: &isDir) {
                        if isDir.boolValue { throw AWError("output_path \(p) is a folder") }
                        if bool(args, "replace") != true { throw AWError("\(p) exists; pass replace=true to overwrite it") }
                    }
                    try FileManager.default.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                    try img.write(to: URL(fileURLWithPath: p))
                    m["output_path"] = p
                    m["format"] = Capture.mime
                }
                return Reply(json: ["screenshot": m], images: [img])
            case "workspace_active_window":
                return ok(try ws.windowStep("active_window", args))
            case "agent_context":
                return ok(ws.agentContext(browserTimeout: Double(min(max(int(args, "browser_timeout_ms") ?? 1500, 100), 10000)) / 1000))
            case "workspace_batch":
                return ws.batch((args["steps"] as? [J]) ?? [], stopOnError: bool(args, "stop_on_error") ?? true, shot: bool(args, "screenshot") ?? true, maxWidth: int(args, "max_width"), allow: allow)
            case "workspace_events":
                return ok(["events": ws.events(since: int(args, "since_sequence") ?? 0, limit: int(args, "limit") ?? 100)])
            case "recipe_run":
                let dir = Recipes.dir(str(args, "dir"))
                var r = try Recipes.get(dir, str(args, "name") ?? "")
                var params = (r["params"] as? J) ?? [:]
                for (k, v) in (args["params"] as? J) ?? [:] { params[k] = v }
                let missing = params.filter { $0.value is NSNull }.map { $0.key }
                if !missing.isEmpty { throw AWError("recipe needs values for \(missing)") }
                guard let rawSteps = r["steps"] as? [J], !rawSteps.isEmpty else { throw AWError("recipe has no valid steps") }
                let steps = rawSteps.map { Recipes.fill($0, params) as? J ?? [:] }
                let left = Recipes.unfilled(steps)
                var out = ws.batch(steps, stopOnError: true, shot: true, maxWidth: int(args, "max_width"), allow: allow)
                if out.ok { r["runs"] = ((r["runs"] as? Int) ?? 0) + 1; r["fails_in_a_row"] = 0; r["last_ok"] = now() }
                else { r["fails"] = ((r["fails"] as? Int) ?? 0) + 1; r["fails_in_a_row"] = ((r["fails_in_a_row"] as? Int) ?? 0) + 1 }
                _ = try Recipes.put(dir, r)
                out.json["recipe"] = ["name": r["name"] ?? "", "check": r["check"] ?? "", "runs": r["runs"] ?? 0, "fails": r["fails"] ?? 0]
                if !left.isEmpty { out.json["unfilled_placeholders"] = left }
                if !out.ok { out.json["next"] = "Finish the job step by step, then repair this recipe: recipe_save with the same name, replace=true, from_events_since." }
                return out
            case "recipe_save":
                return ok(try Recipes.save(Recipes.dir(str(args, "dir")), args: args) { since in
                    ws.events(since: since).filter { $0["kind"] as? String == "step" && (($0["detail"] as? J)?["ok"] as? Bool) == true }.compactMap { ($0["detail"] as? J)?["step"] as? J }
                })
            default:
                throw AWError("unknown tool \(tool)")
            }
        } catch { return fail(error) }
    }
}
