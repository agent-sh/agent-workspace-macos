import Foundation
import AppKit

/// MCP over stdio (JSON-RPC 2.0, one message per line). Workspace tools are forwarded to the
/// workspace's daemon; a few are answered here.
enum MCP {
    static var allow = Allow()

    struct Tool { let name: String; let description: String; let props: J; let required: [String]; let readOnly: Bool }

    static let idProp: J = ["id": ["type": "string", "description": "Workspace id (default \"default\")."]]
    static let winProps: J = [
        "window_id": ["type": "integer", "description": "Window id from workspace_list_windows."],
        "title_contains": ["type": "string", "description": "Part of the window title or app name."],
        "app": ["type": "string", "description": "app_id or name given at launch, or the app's name."],
    ]
    static let selProps: J = [
        "name": ["type": "string", "description": "Exact accessible name (title, description or label)."],
        "name_contains": ["type": "string"], "role": ["type": "string", "description": "AX role, e.g. AXButton, AXTextField, AXMenuItem (AX prefix optional)."],
        "identifier": ["type": "string", "description": "AXIdentifier."], "index": ["type": "integer", "description": "Which match (0 = first)."],
    ]
    static func p(_ parts: J...) -> J { parts.reduce(into: J()) { a, b in a.merge(b) { x, _ in x } } }

    static let tools: [Tool] = [
        Tool(name: "workspace_doctor", description: "Check that this Mac can run workspaces: permissions (Accessibility, Screen Recording), displays, window manager, folders.", props: [:], required: [], readOnly: true),
        Tool(name: "mcp_permissions", description: "The spawn-time app allowlist, if any.", props: [:], required: [], readOnly: true),
        Tool(name: "mcp_control_state", description: "Live control mode set by the user from the viewer: active, read_only or paused.", props: [:], required: [], readOnly: true),
        Tool(name: "mcp_control_update", description: "Set live control to active, read_only or paused. Back to active needs confirmed_user_request=true, only after the user asked.", props: ["mode": ["type": "string", "enum": ["active", "read_only", "paused"]], "reason": ["type": "string"], "confirmed_user_request": ["type": "boolean"]], required: ["mode"], readOnly: false),
        Tool(name: "workspace_start", description: "Create a hidden workspace: a virtual display only the agent uses, tucked at a corner of the user's screens. Apps launched there never take the user's screen, focus, mouse or keyboard. Requires acknowledge_hidden_workspace=true. Not a sandbox: apps run as the user.", props: p(idProp, ["acknowledge_hidden_workspace": ["type": "boolean"], "purpose": ["type": "string"], "width": ["type": "integer", "description": "Default 1440."], "height": ["type": "integer", "description": "Default 900."], "open_viewer": ["type": "boolean", "description": "Open a small window on the user's screen that mirrors the workspace, with Pause/Resume/Stop."]]), required: ["acknowledge_hidden_workspace"], readOnly: false),
        Tool(name: "workspace_stop", description: "Close every app launched in the workspace and remove its display. dry_run=true lists them.", props: p(idProp, ["dry_run": ["type": "boolean"]]), required: [], readOnly: false),
        Tool(name: "workspace_list", description: "Known workspaces and whether each is live.", props: [:], required: [], readOnly: true),
        Tool(name: "workspace_status", description: "Apps, windows, the user's frontmost app, and the event sequence number (for recipe_save from_events_since).", props: idProp, required: [], readOnly: true),
        Tool(name: "workspace_launch_app", description: "Start a new instance of an app in the background and put its windows on the workspace display (the user's frontmost app keeps focus).", props: p(idProp, ["app": ["type": "string", "description": "App name (TextEdit) or path (/Applications/X.app)."], "bundle_id": ["type": "string"], "file": ["type": "string", "description": "File to open with it."], "args": ["type": "array", "items": ["type": "string"]], "name": ["type": "string"], "wait_window_ms": ["type": "integer"], "restore_state": ["type": "boolean", "description": "Let the app reopen its previous windows (default false: start clean)."]]), required: [], readOnly: false),
        Tool(name: "workspace_list_apps", description: "Apps launched in the workspace.", props: idProp, required: [], readOnly: true),
        Tool(name: "workspace_kill_app", description: "Quit one app of the workspace (app_id, name or pid).", props: p(idProp, ["app": ["type": "string"], "dry_run": ["type": "boolean"]]), required: ["app"], readOnly: false),
        Tool(name: "workspace_list_windows", description: "Windows on the workspace display, front first. Coordinates are workspace pixels (0,0 = top-left of the workspace).", props: idProp, required: [], readOnly: true),
        Tool(name: "workspace_wait_window", description: "Wait for a window matching the filters.", props: p(idProp, winProps, ["timeout_ms": ["type": "integer"]]), required: [], readOnly: true),
        Tool(name: "workspace_screenshot", description: "Picture of the workspace, or of one window. Coordinates in the image are workspace pixels unless max_width shrank it (divide by scale).", props: p(idProp, winProps, ["max_width": ["type": "integer"]]), required: [], readOnly: true),
        Tool(name: "workspace_observe", description: "Windows plus a screenshot, in one call.", props: p(idProp, ["max_width": ["type": "integer"]]), required: [], readOnly: true),
        Tool(name: "workspace_click", description: "Click at workspace coordinates (as in screenshots and ui_find). A window filter only picks which app gets it. Buttons are pressed and the caret placed through Accessibility; the user's pointer does not move.", props: p(idProp, winProps, ["x": ["type": "number"], "y": ["type": "number"], "button": ["type": "string", "enum": ["left", "right"]], "double": ["type": "boolean"]]), required: ["x", "y"], readOnly: false),
        Tool(name: "workspace_drag", description: "Drag from x,y to to_x,to_y (workspace pixels).", props: p(idProp, ["x": ["type": "number"], "y": ["type": "number"], "to_x": ["type": "number"], "to_y": ["type": "number"]]), required: ["x", "y", "to_x", "to_y"], readOnly: false),
        Tool(name: "workspace_scroll", description: "Scroll at a point (negative = down).", props: p(idProp, ["x": ["type": "number"], "y": ["type": "number"], "clicks": ["type": "integer"]]), required: ["x", "y"], readOnly: false),
        Tool(name: "workspace_key", description: "Press a key with optional modifiers (cmd, ctrl, alt/option, shift) in a workspace app. Only that app gets it.", props: p(idProp, winProps, ["key": ["type": "string"], "modifiers": ["type": "string", "description": "e.g. cmd, cmd+shift."], "repeat": ["type": "integer"]]), required: ["key"], readOnly: false),
        Tool(name: "workspace_type_text", description: "Type Unicode text (any language) into a workspace app.", props: p(idProp, winProps, ["text": ["type": "string"]]), required: ["text"], readOnly: false),
        Tool(name: "workspace_focus_window", description: "Make a workspace window the app's main window (does not activate the app for the user).", props: p(idProp, winProps), required: [], readOnly: false),
        Tool(name: "workspace_move_window", description: "Move or resize a workspace window (ignored under AeroSpace, which lays out the agent display).", props: p(idProp, winProps, ["x": ["type": "number"], "y": ["type": "number"], "width": ["type": "number"], "height": ["type": "number"]]), required: [], readOnly: false),
        Tool(name: "workspace_close_window", description: "Press a workspace window's close button.", props: p(idProp, winProps), required: [], readOnly: false),
        Tool(name: "workspace_ui_tree", description: "Controls of a workspace window as Accessibility sees them (role, name, identifier, position).", props: p(idProp, winProps, ["max_depth": ["type": "integer"], "max_nodes": ["type": "integer"], "interactive_only": ["type": "boolean"]]), required: [], readOnly: true),
        Tool(name: "workspace_ui_find", description: "Find controls by name, name_contains, role or identifier.", props: p(idProp, winProps, selProps), required: [], readOnly: true),
        Tool(name: "workspace_ui_invoke", description: "Press a control found by selector (AXPress). Fast; no pointer involved.", props: p(idProp, winProps, selProps), required: [], readOnly: false),
        Tool(name: "workspace_ui_set_value", description: "Set a field's text or value found by selector.", props: p(idProp, winProps, selProps, ["value": ["type": "string"]]), required: ["value"], readOnly: false),
        Tool(name: "workspace_ui_read", description: "Read a control's name and value.", props: p(idProp, winProps, selProps), required: [], readOnly: true),
        Tool(name: "workspace_batch", description: "Run several steps in one call and get one screenshot at the end: look once, plan 3-15 steps, run them here. Steps: {action: click|double_click|right_click|move|drag|scroll|key|keys|type|set_text|wait|wait_window|wait_window_gone|focus_window|move_window|maximize_window|close_window|launch|menu|script|ui_find|ui_invoke|ui_set_value|ui_read|ui_focus|ui_wait|screenshot, ...fields of the matching tool}. menu: {path: 'File > New'} presses an app menu item without opening it. script: {source: 'tell {{APP}} to save document 1 in POSIX file \\\"/tmp/x.txt\\\"'} runs AppleScript ({{APP}} = the workspace app) for commands that need an active app (Save, Print, Export); refused while the user has the same app open. Window steps take window_id, title_contains or app; without them they use the previous step's window. Stops at the first failing step. Steps are logged for recipe_save.", props: p(idProp, ["steps": ["type": "array", "items": ["type": "object"]], "stop_on_error": ["type": "boolean"], "screenshot": ["type": "boolean"], "max_width": ["type": "integer"]]), required: ["steps"], readOnly: false),
        Tool(name: "workspace_events", description: "The workspace event log (launches and every step with its result; typed text included, kept on this Mac).", props: p(idProp, ["since_sequence": ["type": "integer"], "limit": ["type": "integer"]]), required: [], readOnly: true),
        Tool(name: "recipe_list", description: "The recipe book: jobs that worked before, with when to use them. Read it at the start of every task; a matching recipe is one call.", props: ["dir": ["type": "string"]], required: [], readOnly: true),
        Tool(name: "recipe_get", description: "One recipe in full.", props: ["name": ["type": "string"], "dir": ["type": "string"]], required: ["name"], readOnly: true),
        Tool(name: "recipe_run", description: "Run a recipe with its params as one batch, then check the screenshot against its check. If it fails, finish step by step and repair it with recipe_save replace=true.", props: p(idProp, ["name": ["type": "string"], "params": ["type": "object"], "dir": ["type": "string"], "max_width": ["type": "integer"]]), required: ["name"], readOnly: false),
        Tool(name: "recipe_save", description: "Save or repair a recipe: steps, or from_events_since (from a batch result) to take the steps that worked. Use {{name}} for values that change and list them in params. Save after any job of two or more rounds the user may ask for again.", props: p(idProp, ["name": ["type": "string"], "use_when": ["type": "string"], "before": ["type": "string"], "check": ["type": "string"], "params": ["type": "object"], "steps": ["type": "array", "items": ["type": "object"]], "from_events_since": ["type": "integer"], "notes": ["type": "string"], "replace": ["type": "boolean"], "dir": ["type": "string"]]), required: ["name", "use_when"], readOnly: false),
        Tool(name: "recipe_delete", description: "Delete a recipe (confirm=true).", props: ["name": ["type": "string"], "dir": ["type": "string"], "confirm": ["type": "boolean"]], required: ["name", "confirm"], readOnly: false),
        Tool(name: "workspace_open_viewer", description: "Open a small window on the user's screen that mirrors the workspace live; P pauses the agent, R resumes, S stops the workspace.", props: idProp, required: [], readOnly: false),
    ]

    static let instructions = "Hidden workspace for the agent on this Mac: a virtual display of its own. Apps launched there never take the user's screen, focus, pointer or keyboard. Start with workspace_doctor and recipe_list; workspace_start (acknowledge_hidden_workspace=true); workspace_launch_app; then work in rounds: workspace_observe once, plan several steps, run them in workspace_batch, look at the one screenshot it returns. Accessibility actions (workspace_ui_invoke, ui_set_value) are fast here; keys and clicks go to the target app only. After a job that worked and may be asked for again, save it with recipe_save (from_events_since from the batch result) using {{params}}; next time use recipe_run; repair recipes that fail. Respect mcp_control_state: when paused, stop. Not a sandbox: apps act as the user."

    // -------------------------------------------------------------- control

    static var controlPath: URL { stateRoot.appendingPathComponent("control.json") }
    static func control() -> J { (try? Data(contentsOf: controlPath)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? J } ?? ["mode": "active"] }
    static func setControl(_ mode: String, _ reason: String?) {
        let j: J = ["mode": mode, "reason": nn(reason), "updated": now()]
        try? JSONSerialization.data(withJSONObject: j).write(to: controlPath, options: .atomic)
    }

    // -------------------------------------------------------------- daemons

    static func daemonAlive(_ id: String) -> Bool { (try? Sock.call(path: socketPath(id), ["tool": "ping"], timeout: 3)) != nil }

    static func spawnDaemon(_ id: String, width: Int, height: Int, purpose: String?) throws {
        let exe = Bundle.main.executablePath ?? CommandLine.arguments[0]
        let logPath = wsDir(id).appendingPathComponent("daemon.log").path
        // Settings travel in the environment, never as arguments a value could spoof.
        var env = ProcessInfo.processInfo.environment
        env["AGENT_WORKSPACE_WIDTH"] = "\(width)"
        env["AGENT_WORKSPACE_HEIGHT"] = "\(height)"
        env["AGENT_WORKSPACE_PURPOSE"] = purpose ?? ""
        let pid = try spawnDetached([exe, "daemon", id], env: env, out: logPath)
        for _ in 0..<100 { if daemonAlive(id) { return }; Thread.sleep(forTimeInterval: 0.1) }
        throw AWError("the workspace daemon (pid \(pid)) did not come up; see \(logPath)")
    }

    /// Start a process in its own session (it outlives this server), stdin from /dev/null.
    static func spawnDetached(_ args: [String], env: [String: String], out: String?) throws -> pid_t {
        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID))
        var fa: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&fa)
        defer { posix_spawn_file_actions_destroy(&fa) }
        posix_spawn_file_actions_addopen(&fa, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&fa, 1, out ?? "/dev/null", O_WRONLY | O_CREAT | O_APPEND, 0o600)
        posix_spawn_file_actions_addopen(&fa, 2, out ?? "/dev/null", O_WRONLY | O_CREAT | O_APPEND, 0o600)
        let cargs = args.map { strdup($0) } + [nil]
        let cenv = env.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { cargs.forEach { free($0) }; cenv.forEach { free($0) } }
        var pid: pid_t = 0
        let r = posix_spawn(&pid, args[0], &fa, &attr, cargs, cenv)
        if r != 0 { throw AWError("could not start \(args[1]): \(r)") }
        return pid
    }

    static func doctor() -> J {
        var n: UInt32 = 0; CGGetActiveDisplayList(0, nil, &n)
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(n)); CGGetActiveDisplayList(n, &ids, &n)
        let ax = AXIsProcessTrusted(), sc = CGPreflightScreenCaptureAccess()
        return ["version": version, "accessibility": ax, "screen_recording": sc, "ready": ax && sc,
                "displays": ids.map { let b = CGDisplayBounds($0); return ["id": Int($0), "x": Int(b.minX), "y": Int(b.minY), "width": Int(b.width), "height": Int(b.height)] },
                "window_manager": AeroSpace.available ? "aerospace" : "macOS", "state_dir": stateRoot.path, "recipe_dir": Recipes.dir(nil).path, "control": control()["mode"] ?? "active",
                "notes": ["Grant Accessibility and Screen Recording to the app that starts this server (Claude, or your terminal).",
                          "Apps start as new instances (open -n); an app that allows only one instance and is already open is refused.",
                          "With AeroSpace, a new agent window can show in your layout for a fraction of a second before it moves to the agent display."]]
    }

    // -------------------------------------------------------------- calls

    static let local: Set<String> = ["workspace_doctor", "mcp_permissions", "mcp_control_state", "mcp_control_update", "workspace_start", "workspace_list", "recipe_list", "recipe_get", "recipe_delete", "workspace_open_viewer"]
    static let readOnly: Set<String> = Set(tools.filter { $0.readOnly }.map { $0.name })

    static let toolNames: Set<String> = Set(tools.map { $0.name })

    static func call(_ name: String, _ args: J) -> Reply {
        let id = str(args, "id") ?? "default"
        if !toolNames.contains(name) { return Reply(json: ["error": "unknown tool \(name)"], ok: false) }
        do {
            try validID(id)
            if !readOnly.contains(name), !["mcp_control_update", "workspace_stop"].contains(name), (control()["mode"] as? String ?? "active") != "active" {
                return Reply(json: ["error": "the user set the workspace to \(control()["mode"] ?? "") (\(control()["reason"] ?? "")); actions are blocked until they resume it"], ok: false)
            }
            switch name {
            case "workspace_doctor": return Reply(json: doctor())
            case "mcp_permissions": return Reply(json: allow.json)
            case "mcp_control_state": return Reply(json: control())
            case "mcp_control_update":
                let mode = str(args, "mode") ?? ""
                if !["active", "read_only", "paused"].contains(mode) { throw AWError("mode must be active, read_only or paused") }
                if mode == "active", (control()["mode"] as? String) != "active", bool(args, "confirmed_user_request") != true { throw AWError("resuming needs confirmed_user_request=true after the user asked") }
                setControl(mode, str(args, "reason")); return Reply(json: control())
            case "workspace_start":
                try validID(id)
                if bool(args, "acknowledge_hidden_workspace") != true { throw AWError("set acknowledge_hidden_workspace=true") }
                if !(AXIsProcessTrusted() && CGPreflightScreenCaptureAccess()) { throw AWError("grant Accessibility and Screen Recording first (see workspace_doctor)") }
                let reused = daemonAlive(id)
                if reused, let ping = try? Sock.call(path: socketPath(id), ["tool": "ping"], timeout: 3),
                   let theirs = (ping["json"] as? J)?["allow"] as? J, toJSON(theirs) != toJSON(allow.json) {
                    throw AWError("workspace \(id) is running with a different app allowlist (\(toJSON(theirs))); stop it with workspace_stop and start again")
                }
                if !reused { try spawnDaemon(id, width: int(args, "width") ?? 1440, height: int(args, "height") ?? 900, purpose: str(args, "purpose")) }
                var j = try forward(id, "workspace_status", [:]).json
                j["reused"] = reused
                if bool(args, "open_viewer") == true { j["viewer"] = (try? openViewer(id)) ?? "could not open" }
                return Reply(json: j)
            case "workspace_list":
                let items = ((try? FileManager.default.contentsOfDirectory(atPath: stateRoot.path)) ?? []).filter { FileManager.default.fileExists(atPath: stateRoot.appendingPathComponent($0).appendingPathComponent("manifest.json").path) }
                return Reply(json: ["workspaces": items.map { ["id": $0, "live": daemonAlive($0)] }])
            case "recipe_list": let d = Recipes.dir(str(args, "dir")); return Reply(json: ["dir": d.path, "recipes": Recipes.list(d)])
            case "recipe_get": return Reply(json: try Recipes.get(Recipes.dir(str(args, "dir")), str(args, "name") ?? ""))
            case "recipe_delete":
                if bool(args, "confirm") != true { throw AWError("confirm=true to delete") }
                try FileManager.default.removeItem(at: try Recipes.path(Recipes.dir(str(args, "dir")), str(args, "name") ?? ""))
                return Reply(json: ["deleted": true])
            case "recipe_save" where !daemonAlive(id):
                return Reply(json: try Recipes.save(Recipes.dir(str(args, "dir")), args: args) { _ in throw AWError("from_events_since needs the workspace running") })
            case "workspace_open_viewer": return Reply(json: ["viewer": try openViewer(id)])
            default:
                return try forward(id, name, args)
            }
        } catch { return Reply(json: ["error": "\(error)"], ok: false) }
    }

    static func forward(_ id: String, _ name: String, _ args: J) throws -> Reply {
        if !daemonAlive(id) { throw AWError("workspace \(id) is not running; call workspace_start") }
        let r = try Sock.call(path: socketPath(id), ["tool": name, "args": args])
        let imgs = ((r["images"] as? [String]) ?? []).compactMap { Data(base64Encoded: $0) }
        return Reply(json: (r["json"] as? J) ?? [:], images: imgs, ok: (r["ok"] as? Bool) ?? false)
    }

    static func openViewer(_ id: String) throws -> Int {
        let exe = Bundle.main.executablePath ?? CommandLine.arguments[0]
        return Int(try spawnDetached([exe, "viewer", id], env: ProcessInfo.processInfo.environment, out: nil))
    }

    // -------------------------------------------------------------- stdio loop

    static func send(_ j: J) {
        let s = toJSON(j) + "\n"
        FileHandle.standardOutput.write(s.data(using: .utf8)!)
    }

    static func serve() {
        while let line = readLine(strippingNewline: true) {
            if line.trimmingCharacters(in: .whitespaces).isEmpty { continue }
            guard let msg = fromJSON(line) as? J else {
                send(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "parse error"]]); continue
            }
            guard let method = msg["method"] as? String else { continue }
            let mid = msg["id"]
            let params = (msg["params"] as? J) ?? [:]
            switch method {
            case "initialize":
                send(["jsonrpc": "2.0", "id": mid ?? NSNull(), "result": [
                    "protocolVersion": ["2024-11-05", "2025-03-26", "2025-06-18", "2025-11-25"].contains(params["protocolVersion"] as? String ?? "") ? params["protocolVersion"] as! String : "2025-06-18",
                    "capabilities": ["tools": ["listChanged": false]],
                    "serverInfo": ["name": "agent-workspace-macos", "version": version],
                    "instructions": instructions]])
            case "ping":
                send(["jsonrpc": "2.0", "id": mid ?? NSNull(), "result": [:]])
            case "tools/list":
                let list: [J] = tools.map { t in
                    ["name": t.name, "description": t.description,
                     "inputSchema": ["type": "object", "properties": t.props, "required": t.required],
                     "annotations": ["readOnlyHint": t.readOnly, "openWorldHint": false]]
                }
                send(["jsonrpc": "2.0", "id": mid ?? NSNull(), "result": ["tools": list]])
            case "tools/call":
                let name = (params["name"] as? String) ?? ""
                let args = (params["arguments"] as? J) ?? [:]
                let r = call(name, args)
                var content: [J] = [["type": "text", "text": toJSON(r.json, pretty: true)]]
                for img in r.images { content.append(["type": "image", "data": img.base64EncodedString(), "mimeType": img.starts(with: [0x89, 0x50]) ? "image/png" : "image/jpeg"]) }
                send(["jsonrpc": "2.0", "id": mid ?? NSNull(), "result": ["content": content, "isError": !r.ok]])
            default:
                if mid != nil { send(["jsonrpc": "2.0", "id": mid!, "error": ["code": -32601, "message": "method not found: \(method)"]]) }
            }
        }
    }
}
