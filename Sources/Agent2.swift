import Foundation
import AppKit

/// The rest of the agent-workspace-linux surface that lives in the MCP server: profile
/// preflight and files, guardrails, session brief, task plans, saved workspace state (manifest,
/// artifacts, env, IPC), viewers and app logs.
extension MCP {
    // ------------------------------------------------------------ profiles

    /// Preflight a profile against this Mac: what each entry resolves to, the allowlist, the
    /// permissions, and warnings.
    static func profileCheck(_ raw: J) -> J {
        var errors: [String] = [], warnings: [String] = []
        var p = raw
        do { p = try Profiles.validate(raw, allow: Allow()) } catch { errors.append("\(error)") }
        let path = ProcessInfo.processInfo.environment["PATH"]
        var caps: [J] = []
        func allowState(_ f: () throws -> Void) -> String? { do { try f(); return nil } catch { return "\(error)" } }
        for (i, c) in ((p["setup_commands"] as? [J]) ?? []).enumerated() {
            let cmd = (c["command"] as? [String]) ?? []
            let exe = cmd.first.flatMap { Workspace.which($0, path: path, cwd: str(c, "cwd") ?? str(p, "cwd")) }
            var e: J = ["entry": "setup_commands[\(i)]", "kind": "command", "backend": "workspace_run_app (own process group)", "resolved": nn(exe), "state": exe == nil ? "missing" : "ready"]
            if let x = exe, let blocked = allowState({ try allow.checkCommand(x) }) { e["state"] = "blocked"; e["reason"] = blocked; errors.append(blocked) }
            if exe == nil { errors.append("setup_commands[\(i)]: \(cmd.first ?? "") not found") }
            caps.append(e)
        }
        for (i, a) in ((p["startup_apps"] as? [J]) ?? []).enumerated() {
            let w = "startup_apps[\(i)]"
            var e: J = ["entry": w, "name": nn(str(a, "name"))]
            if bool(a, "browser") == true {
                let u = str(a, "browser_path").flatMap { appURL(target: $0, bundleID: nil) } ?? Workspace.defaultBrowser()
                e["kind"] = "browser"; e["backend"] = "workspace-owned Chromium/Chrome, own profile, DevTools on 127.0.0.1"; e["resolved"] = nn(u?.path)
                e["state"] = u == nil ? "missing" : "ready"
                if u == nil { errors.append("\(w): no Chromium, Chrome for Testing or Google Chrome found") }
                if let u = u, let b = Bundle(url: u), let blocked = allowState({ try allow.check(bundle: b, url: u) }) { e["state"] = "blocked"; e["reason"] = blocked; errors.append(blocked) }
                if let d = str(a, "user_data_dir") {
                    let x = (d as NSString).expandingTildeInPath
                    if Workspace.isUserBrowserProfile(x) { errors.append("\(w): \(d) is one of the user's own browser profiles") }
                    if let pid = Workspace.profileInUse(x) { warnings.append("\(w): the profile \(d) is open in process \(pid)") }
                }
            } else if a["command"] != nil {
                let cmd = (a["command"] as? [String]) ?? []
                let exe = cmd.first.flatMap { Workspace.which($0, path: path, cwd: str(a, "cwd") ?? str(p, "cwd")) }
                e["kind"] = "command"; e["backend"] = "workspace_run_app, left running"; e["resolved"] = nn(exe); e["state"] = exe == nil ? "missing" : "ready"
                if exe == nil { errors.append("\(w): \(cmd.first ?? "") not found") }
                if let x = exe, let blocked = allowState({ try allow.checkCommand(x) }) { e["state"] = "blocked"; e["reason"] = blocked; errors.append(blocked) }
            } else {
                let u = appURL(target: str(a, "app") ?? "", bundleID: str(a, "bundle_id"))
                e["kind"] = "app"; e["backend"] = "new background instance (NSWorkspace, never activated)"; e["resolved"] = nn(u?.path)
                e["state"] = u == nil ? "missing" : "ready"
                if u == nil { errors.append("\(w): app \(str(a, "app") ?? str(a, "bundle_id") ?? "") not found") }
                if let u = u, let b = Bundle(url: u) {
                    e["bundle_id"] = nn(b.bundleIdentifier)
                    if let blocked = allowState({ try allow.check(bundle: b, url: u) }) { e["state"] = "blocked"; e["reason"] = blocked; errors.append(blocked) }
                    if let bid = b.bundleIdentifier, !NSRunningApplication.runningApplications(withBundleIdentifier: bid).isEmpty {
                        warnings.append("\(w): the user has \(u.deletingPathExtension().lastPathComponent) open; a separate instance starts, and script steps are refused while both run")
                    }
                }
            }
            caps.append(e)
        }
        let d = doctor()
        let ready = (d["ready"] as? Bool) ?? false
        if !ready { errors.append("grant Accessibility and Screen Recording to the app that runs this server (workspace_doctor)") }
        if AeroSpace.available { warnings.append("AeroSpace runs: a new window can show in the user's layout for about 0.1-0.4 s before it moves to the workspace") }
        return ["ok": errors.isEmpty, "policy": ["allowlist": allow.json, "control": control()["mode"] ?? "active"], "capabilities": caps,
                "errors": errors, "warnings": warnings, "acknowledgements": ["acknowledge_hidden_workspace=true (workspace_start, workspace_open_profile)"],
                "readiness": ["accessibility": d["accessibility"] ?? false, "screen_recording": d["screen_recording"] ?? false, "window_manager": d["window_manager"] ?? ""]]
    }

    static func readJSONFile(_ path: String) throws -> J {
        let p = (path as NSString).expandingTildeInPath
        guard let d = FileManager.default.contents(atPath: p) else { throw AWError("cannot read \(p)") }
        guard let j = try? JSONSerialization.jsonObject(with: d) as? J else { throw AWError("\(p) is not a JSON object") }
        return j
    }

    static func profileExtra(_ name: String, _ args: J) throws -> Reply {
        switch name {
        case "profile_path":
            return Reply(json: ["path": Profiles.path.path, "exists": FileManager.default.fileExists(atPath: Profiles.path.path)])
        case "profile_check":
            let p = try Profiles.get(try Profiles.checkID(str(args, "id")))
            return Reply(json: ["id": str(p, "id") ?? "", "check": profileCheck(p)])
        case "profile_validate":
            guard let path = str(args, "json_path") else { throw AWError("json_path is required") }
            let raw = try readJSONFile(path)
            var j: J = ["json_path": (path as NSString).expandingTildeInPath, "check": profileCheck(raw)]
            do { j["profile"] = try Profiles.validate(raw, allow: allow); j["ok"] = (j["check"] as? J)?["ok"] ?? false } catch { j["ok"] = false; j["error"] = "\(error)" }
            return Reply(json: j, ok: (j["ok"] as? Bool) ?? false)
        case "profile_import":
            guard let path = str(args, "json_path") else { throw AWError("json_path is required") }
            var r = try profileCall("profile_put", ["profile": try readJSONFile(path), "replace": bool(args, "replace") ?? false, "dry_run": bool(args, "dry_run") ?? false])
            r.json["json_path"] = (path as NSString).expandingTildeInPath
            return r
        case "profile_export":
            let p = try Profiles.get(try Profiles.checkID(str(args, "id")))
            var j: J = ["id": str(p, "id") ?? "", "profile": p, "wrote": false]
            if let out = str(args, "output_path") {
                var target = (out as NSString).expandingTildeInPath
                if !target.hasPrefix("/") { throw AWError("output_path must be absolute (or start with ~)") }
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: target, isDirectory: &isDir), isDir.boolValue { target = (target as NSString).appendingPathComponent("\(str(p, "id") ?? "profile").json") }
                if FileManager.default.fileExists(atPath: target) && bool(args, "replace") != true { throw AWError("\(target) exists; pass replace=true to overwrite it") }
                try FileManager.default.createDirectory(atPath: (target as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                try JSONSerialization.data(withJSONObject: p, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]).write(to: URL(fileURLWithPath: target), options: .atomic)
                j["wrote"] = true; j["output_path"] = target
            }
            return Reply(json: j)
        case "workspace_run_profile_setup":
            let id = str(args, "id") ?? "default"
            if !daemonAlive(id) { throw AWError("workspace \(id) is not running; this tool never starts one (workspace_start or workspace_open_profile)") }
            let p = try Profiles.get(try Profiles.checkID(str(args, "profile")))
            let wait = (bool(args, "wait") ?? false) || args["timeout_ms"] != nil
            let (out, ok) = try profileSetup(id, p, wait: wait, timeoutMs: int(args, "timeout_ms") ?? 120000, kill: bool(args, "kill_on_timeout") ?? false, dryRun: bool(args, "dry_run") ?? false)
            return Reply(json: ["ok": ok, "profile": str(p, "id") ?? "", "dry_run": bool(args, "dry_run") ?? false, "waited": wait, "setup": out], ok: ok)
        case "workspace_launch_profile_apps":
            let id = str(args, "id") ?? "default"
            if !daemonAlive(id) { throw AWError("workspace \(id) is not running; this tool never starts one (workspace_start or workspace_open_profile)") }
            let p = try Profiles.get(try Profiles.checkID(str(args, "profile")))
            let (out, images, ok) = try profileStartup(id, p, waitWindow: bool(args, "wait_window") ?? false, windowTimeoutMs: int(args, "window_timeout_ms"),
                                                      screenshot: bool(args, "screenshot_window") ?? false, dryRun: bool(args, "dry_run") ?? false)
            return Reply(json: ["ok": ok, "profile": str(p, "id") ?? "", "dry_run": bool(args, "dry_run") ?? false, "startup": out], images: images, ok: ok)
        default:
            throw AWError("unknown tool \(name)")
        }
    }

    // ------------------------------------------------------------ guardrails, brief, plan

    static func guardrails() -> J {
        let dry = tools.filter { $0.props["dry_run"] != nil }.map { $0.name }
        return [
            "agent_rules": [
                "allowed": ["read tools at any time (workspace_status, workspace_observe, workspace_screenshot, workspace_ui_*read/find/tree, workspace_browser_snapshot, workspace_terminal_read, workspace_events, mcp_*)",
                            "acting in workspaces this server started, on apps it launched",
                            "dry_run=true previews, even while the user has paused or set read_only"],
                "blocked": ["the user's own windows, apps, focus, pointer, keyboard and clipboard: no tool reaches them",
                            "the user's own browser and browser profiles (refused by path)",
                            "mutating tools while mcp_control_state is read_only or paused (except workspace_stop, workspace_cleanup_stale)",
                            "apps and commands outside the app allowlist when one is configured",
                            "Apple script steps while the user has the same app open"],
                "requires_ack": ["workspace_start and workspace_open_profile: acknowledge_hidden_workspace=true",
                                 "mcp_control_update back to active: confirmed_user_request=true, only after the user asked",
                                 "recipe_delete: confirm=true"],
                "exact_parameter": ["acknowledge_hidden_workspace", "confirmed_user_request", "confirm", "dry_run", "replace", "kill_on_timeout"],
            ],
            "acknowledgement": "A workspace is hidden from the user except through the viewer; starting one needs acknowledge_hidden_workspace=true. Apps act as the user (files, network, keychain): it is not a sandbox.",
            "dry_run_tools": dry,
            "live_control": ["state": control(), "modes": ["active": "everything allowed", "read_only": "reads and dry runs only", "paused": "reads and dry runs only; stop and tell the user"],
                             "always_allowed": Array(safetyTools).sorted(), "checked": "before every call and between batch steps"],
            "allowlist": allow.json,
            "overrides": ["replace=true overwrites a recipe or profile", "kill_on_timeout=true ends a command or app (and its process group) at its timeout"],
            "recordable_text": ["events.jsonl (local, per workspace) records every step with its arguments, including typed and pasted text, for recipe_save",
                                "workspace_set_clipboard text stays in the daemon's memory only",
                                "browser snapshots and terminal screens are returned, not stored; command and terminal output is stored in runs/ until workspace_cleanup_stale"],
            "timeouts": ["run_app/wait_app": "default 30000 ms, max 600000", "browser": "default 10000 ms per DevTools call", "batch wait step": "max 60000 ms",
                         "daemon call": "900 s", "screenshot": "15 s"],
            "policy": ["no network calls of its own; DevTools only on 127.0.0.1", "never activates apps; never posts events to the user's apps"],
        ]
    }

    static func viewerRows() -> [J] {
        let dir = stateRoot.appendingPathComponent("viewers")
        let files = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return files.filter { $0.hasSuffix(".json") }.compactMap { f -> J? in
            guard let d = FileManager.default.contents(atPath: dir.appendingPathComponent(f).path), var j = try? JSONSerialization.jsonObject(with: d) as? J, let pid = int(j, "pid") else { return nil }
            let st = (j["start_time"] as? NSNumber)?.uint64Value ?? 0
            j["alive"] = st != 0 && Proc.startTime(pid_t(pid)) == st
            j["registry_file"] = dir.appendingPathComponent(f).path
            return j
        }.sorted { (int($0, "pid") ?? 0) < (int($1, "pid") ?? 0) }
    }

    static func sessionBrief() -> J {
        let ids = workspaceIDs(), live = ids.filter { daemonAlive($0) }
        let d = doctor()
        let mode = control()["mode"] as? String ?? "active"
        var next: [J] = []
        if mode != "active" { next.append(["tool": "mcp_control_state", "why": "the user set \(mode); stop and tell them", "needs_approval": false]) }
        if (d["ready"] as? Bool) != true { next.append(["tool": "workspace_doctor", "why": "permissions missing", "needs_approval": true]) }
        next.append(["tool": "recipe_list", "why": "a job that worked before is one call", "needs_approval": false])
        if live.isEmpty {
            next.append(["tool": "workspace_start", "why": "a hidden display for the job", "needs_approval": true, "parameter": "acknowledge_hidden_workspace=true"])
            next.append(["tool": "workspace_open_profile", "why": "or start a saved setup (dry_run=true first)", "needs_approval": true, "open_world": true])
        } else {
            next.append(["tool": "mcp_agent_context", "why": "apps, windows, pages and recent events of \(live.joined(separator: ", "))", "needs_approval": false])
        }
        if ids.count > live.count { next.append(["tool": "workspace_cleanup_stale", "why": "\(ids.count - live.count) stopped workspace(s) may have leftovers (dry_run=true first)", "needs_approval": false]) }
        return ["permissions": allow.json, "control": control(), "headless": false,
                "readiness": ["ready": d["ready"] ?? false, "accessibility": d["accessibility"] ?? false, "screen_recording": d["screen_recording"] ?? false,
                              "window_manager": d["window_manager"] ?? "", "browser": nn(Workspace.defaultBrowser()?.path)],
                "workspaces": ["total": ids.count, "live": live.count, "ids": live], "profiles": ((try? Profiles.load()) ?? []).count,
                "recipes": Recipes.list(Recipes.dir(nil)).count, "viewers": viewerRows().filter { ($0["alive"] as? Bool) == true }.count,
                "suggested_next": next]
    }

    static func normalizeIntent(_ s: String) -> String {
        let i = s.lowercased()
        func has(_ w: [String]) -> Bool { w.contains { i.contains($0) } }
        if has(["grocery", "groceries", "shopping", "shop", "buy", "purchase", "cart", "checkout", "order", "delivery", "browser", "web", "site", "page"]) { return "browser_task" }
        if has(["qa", "project", "app", "desktop", "frontend", "ui", "test", "verify", "debug", "smoke", "local dev", "render", "document", "form", "export"]) { return "app_qa" }
        if has(["terminal", "tui", "shell", "cli"]) { return "terminal_task" }
        if has(["observe", "monitor", "watch", "status"]) { return "observe" }
        if has(["clean", "cleanup", "delete stopped", "stale"]) { return "cleanup" }
        return "unknown"
    }

    static func taskPlan(_ a: J) -> J {
        let intent = str(a, "intent") ?? ""
        let kind = normalizeIntent(intent)
        let ws = str(a, "workspace_id") ?? "default"
        let mode = control()["mode"] as? String ?? "active"
        let shopping = ["grocery", "shopping", "shop", "buy", "purchase", "cart", "checkout", "order", "delivery"].contains { intent.lowercased().contains($0) }
        var steps: [J] = [["tool": "recipe_list", "why": "reuse a job that worked", "approval": false]]
        func add(_ tool: String, _ args: J, _ why: String, approval: Bool = false, openWorld: Bool = false) {
            steps.append(["tool": tool, "args": args, "why": why, "approval": approval, "open_world": openWorld])
        }
        var approvals: [String] = []
        switch kind {
        case "browser_task":
            if let p = str(a, "profile_id") { add("workspace_open_profile", ["profile": p, "id": ws, "dry_run": true], "preview the profile first") }
            add("workspace_start", ["id": ws, "acknowledge_hidden_workspace": true, "purpose": intent, "open_viewer": bool(a, "open_viewer") ?? true], "hidden display; the viewer lets the user watch", approval: true)
            var ob: J = ["id": ws, "url": str(a, "target_url") ?? "about:blank"]
            if let b = str(a, "browser_path") { ob["browser_path"] = b }
            if let u = str(a, "user_data_dir") { ob["user_data_dir"] = u }
            add("workspace_open_browser", ob, "a workspace-owned browser (never the user's)", openWorld: true)
            add("workspace_browser_snapshot", ["id": ws], "read the page as text")
            add("workspace_browser_search_results", ["id": ws], "result cards when the page lists products")
            add("workspace_browser_click", ["id": ws, "text": "<visible text>"], "act on the page", openWorld: true)
            if shopping {
                approvals.append(bool(a, "cart_mutation_approved") == true ? "cart changes: approved" : "ask before adding to or changing the cart (cart_mutation_approved=false)")
                approvals.append(bool(a, "final_cart_reviewed") == true ? "final cart: reviewed" : "show the final cart to the user before checkout (final_cart_reviewed=false)")
                approvals.append(bool(a, "real_world_action_approved") == true ? "checkout: approved" : "never place an order or pay without explicit approval (real_world_action_approved=false)")
            }
        case "app_qa":
            if let p = str(a, "profile_id") { add("profile_check", ["id": p], "preflight the saved setup"); add("workspace_open_profile", ["profile": p, "id": ws, "dry_run": true], "preview") }
            else { add("profile_template", ["kind": "project-dev", "host_path": str(a, "project_path") ?? "<project folder>"], "a starting profile for the project") }
            add("workspace_start", ["id": ws, "acknowledge_hidden_workspace": true, "purpose": intent], "hidden display", approval: true)
            add("workspace_launch_app", ["id": ws, "app": "<App>"], "new background instance")
            add("workspace_observe", ["id": ws], "one look")
            add("workspace_batch", ["id": ws, "steps": ["<3-15 steps>"]], "act in rounds, one screenshot each")
            add("recipe_save", ["id": ws, "name": "<job>", "use_when": "<the user's words>", "from_events_since": "<from the batch>"], "keep what worked")
        case "terminal_task":
            add("workspace_start", ["id": ws, "acknowledge_hidden_workspace": true, "purpose": intent], "hidden display", approval: true)
            add("workspace_run_in_terminal", ["id": ws, "command": ["<program>"]], "a pseudo-terminal the daemon owns")
            add("workspace_terminal_read", ["id": ws], "the screen as exact text")
            add("workspace_terminal_input", ["id": ws, "text": "<text>", "keys": ["Enter"]], "keys without focus")
        case "observe":
            add("mcp_agent_context", ["workspace_id": ws], "apps, windows, pages, events")
            add("workspace_observe", ["id": ws], "screenshot and windows")
            add("workspace_open_viewer", ["id": ws], "let the user watch")
        case "cleanup":
            add("workspace_list", [:], "what exists")
            add("workspace_cleanup_stale", ["dry_run": true], "preview leftovers")
            add("workspace_stop", ["id": ws, "dry_run": true], "preview what stopping closes")
        default:
            add("mcp_session_brief", [:], "orientation")
        }
        if kind != "cleanup" && kind != "observe" && kind != "unknown" { add("workspace_stop", ["id": ws], "close everything when done") }
        return ["intent": intent, "normalized_intent": kind, "mode": mode,
                "constraints": mode == "active" ? ["live control is active"] : ["the user set \(mode): only reads and dry runs; tell the user"],
                "task_context": ["workspace_id": ws, "profile_id": nn(str(a, "profile_id")), "project_path": nn(str(a, "project_path")), "target_url": nn(str(a, "target_url")),
                                 "shopping_list": nn(str(a, "shopping_list")), "budget": nn(str(a, "budget")), "fulfillment": nn(str(a, "fulfillment")),
                                 "substitution_policy": nn(str(a, "substitution_policy"))],
                "approval_points": approvals, "steps": steps,
                "evidence": ["return the final screenshot or snapshot text", "report timings from tool results", "workspace_stop and confirm nothing is left running"],
                "executed": false]
    }

    // ------------------------------------------------------------ saved workspace state

    static func manifest(_ id: String) throws -> J {
        let p = stateRoot.appendingPathComponent(id).appendingPathComponent("manifest.json")
        guard let d = FileManager.default.contents(atPath: p.path), let j = try? JSONSerialization.jsonObject(with: d) as? J else { throw AWError("no saved manifest for workspace \(id)") }
        return j
    }

    static func artifacts(_ id: String, existingOnly: Bool) throws -> J {
        let dir = stateRoot.appendingPathComponent(id)
        guard FileManager.default.fileExists(atPath: dir.path) else { throw AWError("no state for workspace \(id)") }
        var items: [J] = []
        let fm = FileManager.default
        func add(_ kind: String, _ path: String) {
            var isDir: ObjCBool = false
            let exists = fm.fileExists(atPath: path, isDirectory: &isDir)
            if existingOnly && !exists { return }
            var e: J = ["kind": kind, "path": path, "exists": exists]
            if exists && !isDir.boolValue { e["bytes"] = (try? fm.attributesOfItem(atPath: path)[.size] as? Int) ?? 0 }
            if isDir.boolValue { e["directory"] = true }
            items.append(e)
        }
        add("manifest", dir.appendingPathComponent("manifest.json").path)
        add("event_log", dir.appendingPathComponent("events.jsonl").path)
        add("daemon_log", dir.appendingPathComponent("daemon.log").path)
        add("lock", dir.appendingPathComponent("daemon.lock").path)
        for f in ((try? fm.contentsOfDirectory(atPath: dir.appendingPathComponent("runs").path)) ?? []).sorted() {
            add(f.hasSuffix(".err") ? "app_stderr" : "app_stdout", dir.appendingPathComponent("runs").appendingPathComponent(f).path)
        }
        for f in ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).sorted() where f.hasPrefix("browser-") { add("browser_profile", dir.appendingPathComponent(f).path) }
        add("socket", socketPath(id))
        return ["id": id, "live": daemonAlive(id), "dir": dir.path, "artifacts": items,
                "note": "screenshots are returned inline, not stored; workspace_screenshot_window output_path writes one where you choose"]
    }

    static func env(_ id: String) throws -> J {
        let m = try manifest(id)
        var vars: J = ["AGENT_WORKSPACE_ID": id, "AGENT_WORKSPACE_SESSION_ID": m["session_id"] ?? "", "AGENT_WORKSPACE_DISPLAY_ID": "\(m["display"] ?? "")",
                       "AGENT_WORKSPACE_STATE_DIR": stateRoot.appendingPathComponent(id).path, "AGENT_WORKSPACE_SOCKET": socketPath(id)]
        var browsers: [J] = []
        for b in (m["browsers"] as? [J]) ?? [] {
            var x: J = ["app_id": b["app_id"] ?? "", "user_data_dir": b["user_data_dir"] ?? ""]
            if let dir = str(b, "user_data_dir"), let s = try? String(contentsOfFile: dir + "/DevToolsActivePort", encoding: .utf8), let port = s.split(separator: "\n").first { x["devtools"] = "http://127.0.0.1:\(port)" }
            browsers.append(x)
        }
        if let first = browsers.first?["devtools"] { vars["AGENT_WORKSPACE_DEVTOOLS"] = first }
        return ["id": id, "live": daemonAlive(id), "env": vars, "display_bounds": m["display_bounds"] ?? NSNull(), "browsers": browsers,
                "note": "macOS has no DISPLAY or XAUTHORITY: every app shares the user's window server. Tools attach through the socket, DevTools, or the display id (CGDirectDisplayID); workspace_run_app and workspace_run_in_terminal set AGENT_WORKSPACE_ID and AGENT_WORKSPACE_DISPLAY_ID."]
    }

    static func ipcInfo(_ id: String) throws -> J {
        let m = (try? manifest(id)) ?? [:]
        var pid: Any = NSNull()
        if let ping = try? Sock.call(path: socketPath(id), ["tool": "ping"], timeout: 3) { pid = (ping["json"] as? J)?["pid"] ?? NSNull() }
        return ["id": id, "live": !(pid is NSNull), "protocol_version": 1, "server_version": version, "session_id": m["session_id"] ?? NSNull(),
                "transport": "unix stream socket", "socket_path": socketPath(id), "socket_mode": "0600, in a 0700 per-user folder",
                "framing": "one JSON object per line, one request per connection", "encoding": "UTF-8 JSON; images base64",
                "request": ["tool": "<daemon tool name>", "args": "<object>"], "response": ["ok": "bool", "json": "<object>", "images": "[base64]"],
                "daemon_pid": pid, "serialization": "one request at a time (ping and viewer frames are answered at once)"]
    }

    // ------------------------------------------------------------ viewers

    static func closeViewers(_ args: J) throws -> J {
        let all = bool(args, "all") ?? false, dry = bool(args, "dry_run") ?? false
        let id: String? = all ? nil : (str(args, "id") ?? "default")
        var closed: [J] = [], removed: [String] = []
        for r in viewerRows() where all || str(r, "id") == id {
            let pid = int(r, "pid") ?? 0
            if (r["alive"] as? Bool) == true {
                closed.append(["pid": pid, "id": r["id"] ?? ""])
                if !dry { kill(pid_t(pid), SIGTERM) }
            }
            if let f = str(r, "registry_file") { removed.append(f); if !dry { try? FileManager.default.removeItem(atPath: f) } }
        }
        return ["dry_run": dry, dry ? "would_close" : "closed": closed, dry ? "would_remove_rows" : "removed_rows": removed.count]
    }

    // ------------------------------------------------------------ app logs

    static func readAppLog(_ args: J) throws -> J {
        let id = str(args, "id") ?? "default"
        guard let appId = str(args, "app_id") else { throw AWError("app_id is required") }
        let m = try manifest(id)
        guard let app = ((m["apps"] as? [J]) ?? []).first(where: { str($0, "app_id") == appId || str($0, "name") == appId }) else { throw AWError("no app \(appId) in workspace \(id)") }
        let tail = min(max(int(args, "tail_bytes") ?? 65536, 0), 1 << 20)
        let stream = (str(args, "stream") ?? "stdout").lowercased()
        let kind = str(app, "kind") ?? "app"
        let realId = str(app, "app_id") ?? appId
        let runs = stateRoot.appendingPathComponent(id).appendingPathComponent("runs")
        var j: J = ["id": id, "app_id": realId, "kind": kind, "live": daemonAlive(id)]
        if kind == "process" || kind == "terminal" {
            var parts: [(String, String)] = []
            if stream == "stdout" || stream == "both" || kind == "terminal" { parts.append(("stdout", runs.appendingPathComponent("\(realId).out").path)) }
            if (stream == "stderr" || stream == "both") && kind != "terminal" { parts.append(("stderr", runs.appendingPathComponent("\(realId).err").path)) }
            if parts.isEmpty { throw AWError("stream must be stdout, stderr or both") }
            for (name, path) in parts {
                guard FileManager.default.fileExists(atPath: path) else { j[name] = NSNull(); j["\(name)_note"] = "no log file (removed by workspace_cleanup_stale?)"; continue }
                let (t, size, cut) = Workspace.tail(path, tail)
                j[name] = t; j["\(name)_bytes"] = size; j["\(name)_truncated"] = cut; j["\(name)_path"] = path
            }
            if kind == "terminal" { j["note"] = "a terminal has one stream: everything the program wrote, escape sequences included" }
            return j
        }
        // Mac apps write to the unified log, not to stdout: read it for that process.
        guard let pid = int(app, "pid") else { throw AWError("no pid recorded for \(realId)") }
        // epoch seconds are read directly: int() clamps numbers to a billion
        let started = (app["started"] as? NSNumber)?.doubleValue ?? Double(now())
        let start = Date(timeIntervalSince1970: started - 1)
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let (code, out) = run(["/usr/bin/log", "show", "--style", "compact", "--predicate", "processIdentifier == \(pid)", "--start", f.string(from: start)], timeout: 60)
        if code != 0 && code != -2 { throw AWError("log show failed: \(String(out.prefix(300)))") }
        if code == -2 { j["timed_out"] = true }
        // log show prints a column header ("Timestamp  Ty Process[PID:TID]") first; only that is dropped
        var rows = out.split(separator: "\n", omittingEmptySubsequences: false)
        if let first = rows.first, first.hasPrefix("Timestamp") { rows.removeFirst() }
        let lines = rows.joined(separator: "\n")
        let data = Array(lines.utf8)
        var cutAt = max(0, data.count - tail)
        while cutAt < data.count && data[cutAt] & 0xC0 == 0x80 { cutAt += 1 }
        j["log"] = String(decoding: data[cutAt...], as: UTF8.self); j["log_bytes"] = data.count; j["log_truncated"] = cutAt > 0
        j["source"] = "unified log (log show) for pid \(pid) since \(f.string(from: start))"
        j["note"] = "Mac apps send their output to the unified log; stdout and stderr of an app launched through LaunchServices go nowhere. stream is ignored for apps."
        return j
    }
}
