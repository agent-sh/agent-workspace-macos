import Foundation
import AppKit

/// Saved workspace profiles: display size, cwd, env, setup commands and startup apps, stored as
/// JSON ({"profiles": [...]}) like agent-workspace-linux. Startup apps are Mac apps (app or
/// bundle_id), commands, or a workspace browser (browser: true).
enum Profiles {
    static var path: URL { stateRoot.appendingPathComponent("profiles.json") }

    static func load() throws -> [J] {
        guard FileManager.default.fileExists(atPath: path.path) else { return [] }
        guard let d = try? Data(contentsOf: path), let j = try? JSONSerialization.jsonObject(with: d) as? J else { throw AWError("\(path.path) is not readable JSON") }
        return (j["profiles"] as? [J]) ?? []
    }

    static func save(_ ps: [J]) throws {
        let d = try JSONSerialization.data(withJSONObject: ["profiles": ps.sorted { (str($0, "id") ?? "") < (str($1, "id") ?? "") }], options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try d.write(to: path, options: .atomic)
    }

    static func get(_ id: String) throws -> J {
        guard let p = try load().first(where: { str($0, "id") == id }) else { throw AWError("profile \(id) was not found") }
        return p
    }

    static func checkID(_ id: String?) throws -> String {
        guard let i = id, !i.isEmpty, i.count <= 64, i.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else {
            throw AWError("profile id must be 1-64 ASCII letters, digits, '-' or '_'")
        }
        return i
    }

    static func strings(_ v: Any?, _ what: String) throws -> [String]? {
        guard let v = v else { return nil }
        guard let a = v as? [Any], a.allSatisfy({ $0 is String }) else { throw AWError("\(what) must be an array of strings") }
        return a as? [String]
    }

    static func envArray(_ v: Any?) -> [J] { Workspace.envPairs(v).map { ["name": $0.0, "value": $0.1] } }

    static func only(_ o: J, _ keys: Set<String>, _ what: String) throws {
        let extra = Set(o.keys).subtracting(keys)
        if !extra.isEmpty { throw AWError("\(what): unknown field(s) \(extra.sorted().joined(separator: ", ")); allowed: \(keys.sorted().joined(separator: ", "))") }
    }

    /// Checks a profile and returns it normalised; with an app allowlist, every startup app and
    /// command must pass it.
    static func validate(_ p: J, allow: Allow) throws -> J {
        try only(p, ["id", "description", "width", "height", "cwd", "env", "setup_commands", "startup_apps"], "profile")
        var out: J = ["id": try checkID(str(p, "id"))]
        if let d = str(p, "description") { out["description"] = d }
        if let w = int(p, "width") { guard (640...7680).contains(w) else { throw AWError("width must be 640-7680") }; out["width"] = w }
        if let h = int(p, "height") { guard (400...4320).contains(h) else { throw AWError("height must be 400-4320") }; out["height"] = h }
        if let c = str(p, "cwd") { out["cwd"] = c }
        let env = envArray(p["env"]); if !env.isEmpty { out["env"] = env }
        let path = ProcessInfo.processInfo.environment["PATH"]
        var setup: [J] = []
        for (i, c) in ((p["setup_commands"] as? [J]) ?? []).enumerated() {
            try only(c, ["name", "command", "cwd", "env"], "setup_commands[\(i)]")
            guard let cmd = try strings(c["command"], "setup_commands[\(i)].command"), !cmd.isEmpty else { throw AWError("setup_commands[\(i)] needs command (array)") }
            if allow.configured, let exe = Workspace.which(cmd[0], path: path, cwd: str(c, "cwd") ?? str(p, "cwd")) { try allow.checkCommand(exe) } else if allow.configured && !allow.entries.isEmpty { throw AWError("setup command \(cmd[0]) not found") }
            var x: J = ["command": cmd]
            if let n = str(c, "name") { x["name"] = n }
            if let d = str(c, "cwd") { x["cwd"] = d }
            let e = envArray(c["env"]); if !e.isEmpty { x["env"] = e }
            setup.append(x)
        }
        if !setup.isEmpty { out["setup_commands"] = setup }
        var startup: [J] = []
        for (i, a) in ((p["startup_apps"] as? [J]) ?? []).enumerated() {
            let w = "startup_apps[\(i)]"
            try only(a, ["name", "app", "bundle_id", "file", "args", "restore_state", "command", "cwd", "env", "browser", "url", "browser_path", "user_data_dir"], w)
            let kinds = [a["app"] != nil || a["bundle_id"] != nil, a["command"] != nil, bool(a, "browser") == true].filter { $0 }.count
            if kinds != 1 { throw AWError("\(w) needs exactly one of app (or bundle_id), command, or browser: true") }
            var x = a
            if bool(a, "browser") == true {
                if let u = str(a, "url") { try Workspace.validateURL(u) }
                if let d = str(a, "user_data_dir"), Workspace.isUserBrowserProfile((d as NSString).expandingTildeInPath) { throw AWError("\(w): \(d) is one of the user's own browser profiles") }
                if allow.configured {
                    guard let u = str(a, "browser_path").flatMap({ appURL(target: $0, bundleID: nil) }) ?? Workspace.defaultBrowser(), let b = Bundle(url: u) else { throw AWError("\(w): no browser found") }
                    try allow.check(bundle: b, url: u)
                }
            } else if a["command"] != nil {
                guard let cmd = try strings(a["command"], "\(w).command"), !cmd.isEmpty else { throw AWError("\(w).command must be a non-empty array") }
                if allow.configured, let exe = Workspace.which(cmd[0], path: path, cwd: str(a, "cwd") ?? str(p, "cwd")) { try allow.checkCommand(exe) } else if allow.configured && !allow.entries.isEmpty { throw AWError("\(w): command \(cmd[0]) not found") }
                let e = envArray(a["env"]); x["env"] = e.isEmpty ? nil : e
            } else {
                _ = try strings(a["args"], "\(w).args")
                if allow.configured {
                    guard let u = appURL(target: str(a, "app") ?? "", bundleID: str(a, "bundle_id")), let b = Bundle(url: u) else { throw AWError("\(w): app \(str(a, "app") ?? str(a, "bundle_id") ?? "") not found") }
                    try allow.check(bundle: b, url: u)
                }
            }
            startup.append(x)
        }
        if !startup.isEmpty { out["startup_apps"] = startup }
        return out
    }

    static func template(kind: String, id: String?, hostPath: String?, browserPath: String?, userDataDir: String?) throws -> J {
        var browser: J = ["name": "browser", "browser": true, "url": "about:blank"]
        if let b = browserPath { browser["browser_path"] = b }
        switch kind.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "_", with: "-") {
        case "project-dev":
            let dir = hostPath ?? FileManager.default.currentDirectoryPath
            return ["id": id ?? "project-dev", "description": "Project QA profile: commands start in \(dir).", "cwd": dir]
        case "chrome", "browser":
            return ["id": id ?? "chrome", "width": 1280, "height": 800,
                    "description": "A workspace-owned Chromium/Chrome with a fresh profile under the workspace folder (removed at workspace_stop); DevTools on a loopback port for workspace_browser_* tools.",
                    "startup_apps": [browser]]
        case "browser-session", "authenticated-chrome":
            guard let d = userDataDir ?? hostPath else { throw AWError("browser-session needs user_data_dir: a copy of a browser profile (never the live one)") }
            if Workspace.isUserBrowserProfile((d as NSString).expandingTildeInPath) { throw AWError("\(d) is the user's own browser profile; copy it elsewhere first and pass the copy") }
            browser["user_data_dir"] = d
            browser["name"] = "browser-session"
            return ["id": id ?? "browser-session", "width": 1280, "height": 800,
                    "description": "Browser on the profile folder \(d), with its logins. Must be a copy, not a profile a running browser uses.",
                    "startup_apps": [browser]]
        case "app":
            guard let a = hostPath else { throw AWError("the app template needs host_path: an app name or path") }
            return ["id": id ?? "app", "description": "Starts \(a) in the workspace.", "startup_apps": [["name": "app", "app": a]]]
        default:
            throw AWError("unknown profile template \(kind); expected project-dev, chrome, browser-session or app")
        }
    }
}

extension MCP {
    // ------------------------------------------------------------ profiles

    static func profileCall(_ name: String, _ args: J) throws -> Reply {
        switch name {
        case "profile_list":
            return Reply(json: ["path": Profiles.path.path, "profiles": try Profiles.load()])
        case "profile_get":
            return Reply(json: ["profile": try Profiles.get(try Profiles.checkID(str(args, "id")))])
        case "profile_template":
            let t = try Profiles.template(kind: str(args, "kind") ?? "", id: str(args, "id"), hostPath: str(args, "host_path"), browserPath: str(args, "browser_path"), userDataDir: str(args, "user_data_dir"))
            return Reply(json: ["profile": try Profiles.validate(t, allow: allow), "saved": false, "next": "profile_put with this profile (dry_run=true first), then workspace_open_profile"])
        case "profile_put":
            guard let raw = args["profile"] as? J else { throw AWError("profile (object) is required") }
            let p = try Profiles.validate(raw, allow: allow)
            let pid = str(p, "id")!
            var all = try Profiles.load()
            let existing = all.first { str($0, "id") == pid }
            let replace = bool(args, "replace") ?? false, dry = bool(args, "dry_run") ?? false
            if existing != nil && !replace {
                return Reply(json: ["ok": false, "action": "reject", "id": pid, "saved": false, "existing_profile": existing!, "dry_run": dry,
                                    "message": "profile \(pid) exists; pass replace=true to overwrite it"], ok: false)
            }
            if dry { return Reply(json: ["ok": true, "dry_run": true, "action": existing == nil ? "create" : "replace", "id": pid, "saved": false,
                                         "would_create": existing == nil, "would_replace": existing != nil, "profile": p, "existing_profile": nn(existing), "path": Profiles.path.path]) }
            all.removeAll { str($0, "id") == pid }
            all.append(p)
            try Profiles.save(all)
            return Reply(json: ["ok": true, "action": existing == nil ? "create" : "replace", "id": pid, "saved": true, "created": existing == nil, "replaced": existing != nil, "profile": p, "path": Profiles.path.path])
        case "profile_delete":
            let pid = try Profiles.checkID(str(args, "id"))
            var all = try Profiles.load()
            guard let p = all.first(where: { str($0, "id") == pid }) else { throw AWError("profile \(pid) was not found") }
            if bool(args, "dry_run") == true { return Reply(json: ["id": pid, "dry_run": true, "would_delete": true, "deleted": false, "profile": p]) }
            all.removeAll { str($0, "id") == pid }
            try Profiles.save(all)
            return Reply(json: ["id": pid, "dry_run": false, "deleted": true, "profile": p])
        default:
            throw AWError("unknown profile tool \(name)")
        }
    }

    /// Start a workspace from a profile in one call: start, setup commands (run_setup=true), startup apps.
    static func openProfile(_ args: J) throws -> Reply {
        let p = try Profiles.get(try Profiles.checkID(str(args, "profile")))
        let id = str(args, "id") ?? "default"
        let width = int(args, "width") ?? int(p, "width") ?? 1440, height = int(args, "height") ?? int(p, "height") ?? 900
        let setup = (p["setup_commands"] as? [J]) ?? [], startup = (p["startup_apps"] as? [J]) ?? []
        let runSetup = bool(args, "run_setup") ?? false
        if bool(args, "dry_run") == true {
            return Reply(json: ["dry_run": true, "workspace": ["id": id, "width": width, "height": height, "purpose": nn(str(args, "purpose")), "reused": daemonAlive(id)],
                                "profile": p, "setup_commands_run": runSetup && !setup.isEmpty, "startup_apps": startup, "check": profileCheck(p),
                                "needs": ["acknowledge_hidden_workspace=true"], "note": "apps and commands run as the user, with the user's files and network"])
        }
        if bool(args, "acknowledge_hidden_workspace") != true { throw AWError("set acknowledge_hidden_workspace=true") }
        let t0 = Date()
        let start = call("workspace_start", ["id": id, "acknowledge_hidden_workspace": true, "purpose": str(args, "purpose") ?? "profile \(str(p, "id") ?? "")",
                                             "width": width, "height": height, "open_viewer": bool(args, "open_viewer") ?? false])
        if !start.ok { return start }
        var setupOut: [J] = []
        if runSetup {
            let (out, ok) = try profileSetup(id, p, wait: true, timeoutMs: int(args, "setup_timeout_ms") ?? 120000, kill: bool(args, "setup_kill_on_timeout") ?? false)
            setupOut = out
            if !ok { return Reply(json: ["ok": false, "workspace": start.json, "setup": setupOut, "error": "a setup command failed; startup apps were not launched"], ok: false) }
        }
        let (startOut, images, allOK) = try profileStartup(id, p, waitWindow: bool(args, "startup_wait_window") ?? true,
                                                           windowTimeoutMs: int(args, "startup_window_timeout_ms"), screenshot: bool(args, "startup_screenshot_window") ?? false)
        return Reply(json: ["ok": allOK, "profile": str(p, "id") ?? "", "workspace": start.json, "setup": runSetup ? setupOut : (setup.isEmpty ? [] : ["skipped: run_setup=false"]),
                            "startup": startOut, "ms": Int(Date().timeIntervalSince(t0) * 1000)], images: images, ok: allOK)
    }

    static func profileEnv(_ p: J, _ x: J) -> J {
        var e: J = [:]
        for (k, v) in Workspace.envPairs(p["env"]) { e[k] = v }
        for (k, v) in Workspace.envPairs(x["env"]) { e[k] = v }
        return e
    }

    /// Setup commands of a profile in a running workspace. wait=true runs them one after the
    /// other and stops at the first failure; otherwise they are started and left running.
    static func profileSetup(_ id: String, _ p: J, wait: Bool, timeoutMs: Int, kill: Bool, dryRun: Bool = false) throws -> ([J], Bool) {
        var out: [J] = []
        for c in (p["setup_commands"] as? [J]) ?? [] {
            var a: J = ["id": id, "command": c["command"] ?? [], "name": str(c, "name") ?? "setup", "cwd": nn(str(c, "cwd") ?? str(p, "cwd")),
                        "env": profileEnv(p, c), "timeout_ms": wait ? timeoutMs : 0, "kill_on_timeout": kill]
            if dryRun { a["dry_run"] = true }
            let r = try forward(id, "workspace_run_app", a)
            out.append(["name": nn(str(c, "name")), "ok": r.ok, "result": r.json])
            if !r.ok { return (out, false) }
            if wait && !dryRun && (r.json["exit_code"] as? Int) != 0 { return (out, false) }
        }
        return (out, true)
    }

    /// Startup apps of a profile in a running workspace: apps, commands and browsers.
    static func profileStartup(_ id: String, _ p: J, waitWindow: Bool, windowTimeoutMs: Int?, screenshot: Bool, dryRun: Bool = false) throws -> ([J], [Data], Bool) {
        var out: [J] = [], images: [Data] = [], allOK = true
        for a in (p["startup_apps"] as? [J]) ?? [] {
            let name = str(a, "name")
            if dryRun {
                var entry: J = ["name": nn(name)]
                // the same refusals the real launch makes: allowlist, the user's browser profiles
                func refuse(_ why: String) { allOK = false; entry["error"] = why; entry["would_launch"] = false }
                if bool(a, "browser") == true {
                    entry["kind"] = "browser"
                    let u = str(a, "browser_path").flatMap { appURL(target: $0, bundleID: nil) } ?? (str(a, "browser_path") == nil ? Workspace.defaultBrowser() : nil)
                    entry["browser_path"] = nn(u?.path)
                    entry["url"] = str(a, "url") ?? "about:blank"
                    if let x = str(a, "url"), (try? Workspace.validateURL(x)) == nil { refuse("the URL must start with http://, https:// or data:, or be about:blank") }
                    if let u = u, let b = Bundle(url: u) { do { try allow.check(bundle: b, url: u) } catch { refuse("\(error)") } } else { refuse("browser not found") }
                    if let d = str(a, "user_data_dir") {
                        let x = (d as NSString).expandingTildeInPath
                        if Workspace.isUserBrowserProfile(x) { refuse("\(d) is one of the user's own browser profiles") }
                        else if let pid = Workspace.profileInUse(x) { refuse("the profile \(d) is already open in process \(pid)") }
                    }
                } else if a["command"] != nil {
                    let r = try forward(id, "workspace_run_app", ["id": id, "command": a["command"]!, "cwd": nn(str(a, "cwd") ?? str(p, "cwd")), "env": profileEnv(p, a), "dry_run": true])
                    entry["kind"] = "command"; entry["preview"] = r.json; if !r.ok { refuse((r.json["error"] as? String) ?? "refused") }
                } else {
                    entry["kind"] = "app"
                    let u = appURL(target: str(a, "app") ?? "", bundleID: str(a, "bundle_id"))
                    entry["path"] = nn(u?.path)
                    if let u = u, let b = Bundle(url: u) { do { try allow.check(bundle: b, url: u) } catch { refuse("\(error)") } } else { refuse("app not found") }
                }
                out.append(entry)
                continue
            }
            var r: Reply
            if bool(a, "browser") == true {
                var b: J = ["id": id, "url": str(a, "url") ?? "about:blank", "wait_window": waitWindow]
                for k in ["browser_path", "user_data_dir", "name"] where a[k] != nil { b[k] = a[k] }
                if let t = windowTimeoutMs { b["window_timeout_ms"] = t }
                r = try forward(id, "workspace_open_browser", b)
            } else if a["command"] != nil {
                r = try forward(id, "workspace_run_app", ["id": id, "command": a["command"]!, "name": nn(name), "cwd": nn(str(a, "cwd") ?? str(p, "cwd")), "env": profileEnv(p, a), "timeout_ms": 0])
            } else {
                var l: J = ["id": id, "wait_window_ms": waitWindow ? (windowTimeoutMs ?? 15000) : 0]
                for k in ["app", "bundle_id", "file", "args", "restore_state", "name"] where a[k] != nil { l[k] = a[k] }
                r = try forward(id, "workspace_launch_app", l)
            }
            if !r.ok { allOK = false }
            var entry: J = ["name": nn(name), "ok": r.ok, "result": r.json]
            if screenshot, r.ok, let w = (r.json["window"] as? J), let wid = w["window_id"] {
                let shot = try forward(id, "workspace_screenshot", ["id": id, "window_id": wid])
                images += shot.images
                entry["screenshot"] = shot.json["screenshot"] ?? NSNull()
            }
            out.append(entry)
        }
        return (out, images, allOK)
    }

    // ------------------------------------------------------------ agent UX

    static let safetyTools: Set<String> = ["workspace_stop", "workspace_cleanup_stale", "mcp_control_update"]

    static func actionCatalog() -> J {
        ["mode": control()["mode"] ?? "active", "permissions": allow.json,
         "rules": "read tools always run; in read_only and paused modes mutating tools are blocked, except dry_run=true previews and the safety tools (workspace_stop, workspace_cleanup_stale, mcp_control_update)",
         "tools": tools.map { t -> J in
            let dry = t.props["dry_run"] != nil
            let safety = safetyTools.contains(t.name)
            let gate = t.readOnly || safety ? "allowed" : dry ? "dry_run_only" : "blocked"
            return ["name": t.name, "action_type": t.readOnly ? "read" : t.name == "mcp_control_update" ? "control" : safety ? "stop" : "mutate",
                    "read_only": t.readOnly, "destructive": t.destructive, "idempotent": t.idempotent, "open_world": t.openWorld, "dry_run": dry,
                    "when_read_only": gate, "when_paused": gate]
         }]
    }

    static func workspaceIDs() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: stateRoot.path)) ?? []).filter { FileManager.default.fileExists(atPath: stateRoot.appendingPathComponent($0).appendingPathComponent("manifest.json").path) }.sorted()
    }

    static func agentContext(_ args: J) -> J {
        let ids = workspaceIDs()
        let live = ids.filter { daemonAlive($0) }
        let mode = control()["mode"] as? String ?? "active"
        var j: J = ["control": control(), "permissions": allow.json, "workspaces": ids.map { ["id": $0, "live": live.contains($0)] },
                    "window_manager": AeroSpace.available ? "aerospace" : "macOS", "frontmost_user_app": NSWorkspace.shared.frontmostApplication?.localizedName ?? "",
                    "profiles": ((try? Profiles.load()) ?? []).compactMap { str($0, "id") }, "recipes": Recipes.list(Recipes.dir(nil)).count]
        let target = str(args, "workspace_id") ?? (live.count == 1 ? live[0] : live.contains("default") ? "default" : nil)
        var next: [String] = []
        if mode != "active" { next.append("the user set \(mode): stop acting and tell them; only reads, dry runs and workspace_stop work") }
        if let t = target, live.contains(t) {
            let r = try? Sock.call(path: socketPath(t), ["tool": "agent_context", "args": ["browser_timeout_ms": int(args, "browser_timeout_ms") ?? 1500]], timeout: 15)
            let w = (r?["json"] as? J) ?? ["id": t, "error": "the daemon did not answer"]
            j["workspace"] = w
            if mode == "active" {
                if ((w["apps"] as? [J]) ?? []).isEmpty { next.append("workspace_launch_app or workspace_open_browser (id \(t))") }
                if !((w["browsers"] as? [J]) ?? []).isEmpty { next.append("workspace_browser_snapshot to read the page; workspace_browser_navigate / workspace_browser_click to act") }
                next.append("workspace_observe once, then workspace_batch; workspace_stop when done")
            }
        } else if mode == "active" {
            next.append(live.isEmpty ? "recipe_list, then workspace_start (acknowledge_hidden_workspace=true) or workspace_open_profile" : "pass workspace_id (live: \(live.joined(separator: ", ")))")
        }
        if !ids.filter({ !live.contains($0) }).isEmpty { next.append("workspace_cleanup_stale dry_run=true to see leftovers of stopped workspaces") }
        j["next"] = next
        return j
    }

    /// Leftovers of workspaces whose daemon is gone: apps still running from the manifest (pid and
    /// start time must match), the socket file, throwaway browser profiles and command logs.
    /// Event logs and manifests stay (recipe history).
    static func cleanupStale(_ only: String?, dryRun: Bool) -> J {
        var out: [J] = [], running: [String] = [], hung: [String] = []
        for id in workspaceIDs() where only == nil || id == only {
            let dir = stateRoot.appendingPathComponent(id)
            // The daemon holds daemon.lock for its whole life. Holding it here for the whole
            // cleanup means no daemon of this id can start (and lose its apps) meanwhile.
            let fd = open(dir.appendingPathComponent("daemon.lock").path, O_RDWR | O_CREAT, 0o600)
            if fd < 0 { hung.append(id); continue }
            if flock(fd, LOCK_EX | LOCK_NB) != 0 {
                close(fd)
                if daemonAlive(id) { running.append(id) } else { hung.append(id) }
                continue
            }
            defer { flock(fd, LOCK_UN); close(fd) }
            var actions: [J] = []
            if let d = try? Data(contentsOf: dir.appendingPathComponent("manifest.json")), let m = try? JSONSerialization.jsonObject(with: d) as? J {
                for a in (m["apps"] as? [J]) ?? [] {
                    guard let pid = int(a, "pid"), let st = (a["start_time"] as? NSNumber)?.uint64Value, st != 0, Proc.startTime(pid_t(pid)) == st else { continue }
                    actions.append(["action": "terminate", "app_id": a["app_id"] ?? "", "pid": pid, "command": a["command"] ?? ""])
                    if !dryRun {
                        if let ra = NSRunningApplication(processIdentifier: pid_t(pid)) { ra.forceTerminate() } else { kill(-pid_t(pid), SIGKILL); kill(pid_t(pid), SIGKILL) }
                    }
                }
            }
            if FileManager.default.fileExists(atPath: socketPath(id)) {
                actions.append(["action": "remove", "path": socketPath(id)])
                if !dryRun { unlink(socketPath(id)) }
            }
            for f in ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted() where f.hasPrefix("browser-") || f == "runs" {
                let p = dir.appendingPathComponent(f).path
                if f.hasPrefix("browser-"), Workspace.profileInUse(p) != nil { continue }
                actions.append(["action": "remove", "path": p])
                if !dryRun { try? FileManager.default.removeItem(atPath: p) }
            }
            if !actions.isEmpty { out.append(["id": id, "actions": actions]) }
        }
        return ["dry_run": dryRun, "stale": out, "skipped_running": running, "skipped_unresponsive": hung,
                "note": hung.isEmpty ? "event logs and manifests are kept" : "an unresponsive daemon still holds its lock; workspace_stop or end its process first"]
    }
}
