import Foundation
import AppKit

/// MCP over stdio (JSON-RPC 2.0, one message per line). Workspace tools are forwarded to the
/// workspace's daemon; a few are answered here.
enum MCP {
    static var allow = Allow()

    struct Tool {
        let name: String; let description: String; let props: J; let required: [String]; let readOnly: Bool
        var openWorld = false
        var destructive: Bool { MCP.destructiveTools.contains(name) }
        var idempotent: Bool { readOnly || MCP.idempotentTools.contains(name) }
    }

    static let destructiveTools: Set<String> = ["workspace_stop", "workspace_kill_app", "workspace_close_window", "workspace_close_matching_window", "recipe_delete",
                                                "profile_delete", "profile_put", "workspace_cleanup_stale", "workspace_run_app", "workspace_batch", "recipe_run",
                                                "profile_import", "profile_export", "workspace_close_viewer", "workspace_wait_app", "workspace_run_profile_setup", "workspace_run_in_terminal"]
    static let idempotentTools: Set<String> = ["mcp_control_update", "workspace_set_clipboard", "workspace_raise_window", "workspace_minimize_window", "workspace_show_window",
                                               "workspace_focus_window", "workspace_focus_matching_window", "workspace_move_window", "workspace_stop", "workspace_cleanup_stale",
                                               "workspace_resize_window", "workspace_move_pointer", "workspace_move_pointer_window", "workspace_close_viewer"]
    /// Window filters as agent-workspace-linux names them; window_id may be a number or a string.
    static let linuxWinProps: J = [
        "window_id": ["description": "Window id from workspace_list_windows."], "title_contains": ["type": "string"],
        "class_contains": ["type": "string", "description": "Part of the app name or bundle id (macOS has no X11 class)."],
        "pid": ["type": "integer"], "app_id": ["type": "string", "description": "app_id or name from workspace_launch_app."],
        "timeout_ms": ["type": "integer", "description": "Wait this long for the window (default 0)."],
    ]
    static let browserProps: J = [
        "app_id": ["type": "string", "description": "Browser app_id from workspace_open_browser (needed when several run)."],
        "user_data_dir": ["type": "string"], "target_id": ["type": "string", "description": "Page target id from workspace_browser_targets."],
        "title_contains": ["type": "string"], "url_contains": ["type": "string"], "timeout_ms": ["type": "integer"],
    ]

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
        Tool(name: "workspace_key", description: "Press a key with optional modifiers (cmd, ctrl, alt/option, shift) in a workspace app. Only that app gets it. Cmd+C, Cmd+X and Cmd+V are not sent: they copy, cut and paste through the workspace clipboard (never the user's); without a readable selection they fail and send nothing.", props: p(idProp, winProps, ["key": ["type": "string"], "modifiers": ["type": "string", "description": "e.g. cmd, cmd+shift."], "repeat": ["type": "integer"]]), required: ["key"], readOnly: false),
        Tool(name: "workspace_type_text", description: "Type Unicode text (any language) into a workspace app.", props: p(idProp, winProps, ["text": ["type": "string"]]), required: ["text"], readOnly: false),
        Tool(name: "workspace_focus_window", description: "Make a workspace window the app's main window (does not activate the app for the user).", props: p(idProp, winProps), required: [], readOnly: false),
        Tool(name: "workspace_move_window", description: "Move or resize a workspace window (ignored under AeroSpace, which lays out the agent display).", props: p(idProp, winProps, ["x": ["type": "number"], "y": ["type": "number"], "width": ["type": "number"], "height": ["type": "number"]]), required: [], readOnly: false),
        Tool(name: "workspace_close_window", description: "Press a workspace window's close button.", props: p(idProp, winProps), required: [], readOnly: false),
        Tool(name: "workspace_ui_tree", description: "Controls of a workspace window as Accessibility sees them (role, name, identifier, position).", props: p(idProp, winProps, ["max_depth": ["type": "integer"], "max_nodes": ["type": "integer"], "interactive_only": ["type": "boolean"]]), required: [], readOnly: true),
        Tool(name: "workspace_ui_find", description: "Find controls by name, name_contains, role or identifier.", props: p(idProp, winProps, selProps), required: [], readOnly: true),
        Tool(name: "workspace_ui_invoke", description: "Press a control found by selector (AXPress). Fast; no pointer involved.", props: p(idProp, winProps, selProps), required: [], readOnly: false),
        Tool(name: "workspace_ui_set_value", description: "Set a field's text or value found by selector.", props: p(idProp, winProps, selProps, ["value": ["type": "string"]]), required: ["value"], readOnly: false),
        Tool(name: "workspace_ui_read", description: "Read a control's name and value.", props: p(idProp, winProps, selProps), required: [], readOnly: true),
        Tool(name: "workspace_batch", description: "Run several steps in one call and get one screenshot at the end: look once, plan 3-15 steps, run them here. Steps: {action: click|double_click|right_click|move|drag|scroll|key|keys|type|set_text|paste_text|set_clipboard|get_clipboard|wait|wait_window|wait_window_gone|focus_window|raise_window|minimize_window|show_window|move_window|maximize_window|close_window|launch|run_app|menu|script|ui_find|ui_invoke|ui_set_value|ui_read|ui_focus|ui_wait|open_browser|browser_navigate|browser_click|browser_type|browser_snapshot|browser_search_results|browser_targets|run_in_terminal|terminal_input|terminal_read|wait_app|click_window|drag_window|scroll_window|key_window|type_window|paste_window|move_pointer|move_pointer_window|resize_window|screenshot, ...fields of the matching tool}. browser_type: {text, selector?, key?: Enter|Tab|Escape|Backspace} inserts text into the page through DevTools. menu: {path: 'File > New'} presses an app menu item without opening it; Edit > Copy/Cut/Paste (any language, found by Cmd+C/X/V) run through the workspace clipboard instead, other clipboard items (Copy Link, Copy Style) are refused unless allow_system_clipboard=true. script: {source: 'tell {{APP}} to save document 1 in POSIX file \\\"/tmp/x.txt\\\"'} runs AppleScript ({{APP}} = the workspace app) for commands that need an active app (Save, Print, Export); refused while the user has the same app open. Window steps take window_id, title_contains or app; without them they use the previous step's window. Stops at the first failing step. Steps are logged for recipe_save.", props: p(idProp, ["steps": ["type": "array", "items": ["type": "object"]], "stop_on_error": ["type": "boolean"], "screenshot": ["type": "boolean"], "max_width": ["type": "integer"]]), required: ["steps"], readOnly: false),
        Tool(name: "workspace_events", description: "The workspace event log (launches and every step with its result; typed text included, kept on this Mac).", props: p(idProp, ["since_sequence": ["type": "integer"], "limit": ["type": "integer"]]), required: [], readOnly: true),
        Tool(name: "recipe_list", description: "The recipe book: jobs that worked before, with when to use them. Read it at the start of every task; a matching recipe is one call.", props: ["dir": ["type": "string"]], required: [], readOnly: true),
        Tool(name: "recipe_get", description: "One recipe in full.", props: ["name": ["type": "string"], "dir": ["type": "string"]], required: ["name"], readOnly: true),
        Tool(name: "recipe_run", description: "Run a recipe with its params as one batch, then check the screenshot against its check. If it fails, finish step by step and repair it with recipe_save replace=true.", props: p(idProp, ["name": ["type": "string"], "params": ["type": "object"], "dir": ["type": "string"], "max_width": ["type": "integer"]]), required: ["name"], readOnly: false),
        Tool(name: "recipe_save", description: "Save or repair a recipe: steps, or from_events_since (from a batch result) to take the steps that worked. Use {{name}} for values that change and list them in params. Save after any job of two or more rounds the user may ask for again.", props: p(idProp, ["name": ["type": "string"], "use_when": ["type": "string"], "before": ["type": "string"], "check": ["type": "string"], "params": ["type": "object"], "steps": ["type": "array", "items": ["type": "object"]], "from_events_since": ["type": "integer"], "notes": ["type": "string"], "replace": ["type": "boolean"], "dir": ["type": "string"]]), required: ["name", "use_when"], readOnly: false),
        Tool(name: "recipe_delete", description: "Delete a recipe (confirm=true).", props: ["name": ["type": "string"], "dir": ["type": "string"], "confirm": ["type": "boolean"]], required: ["name", "confirm"], readOnly: false),
        Tool(name: "workspace_active_window", description: "The workspace window that steps without a window filter act on, the front workspace window, and the focused control. macOS has one active app (the user's); workspace apps stay inactive.", props: idProp, required: [], readOnly: true),
        Tool(name: "workspace_raise_window", description: "Raise a workspace window above the other workspace windows and make it its app's main window (the app is not activated).", props: p(idProp, winProps), required: [], readOnly: false),
        Tool(name: "workspace_minimize_window", description: "Take a workspace window out of view by hiding its app instance (each workspace app is its own instance): instant and nothing shows on the user's screens; the instance's other windows hide too. workspace_show_window brings it back. The macOS minimize is not used: it animates across the user's screen into their Dock.", props: p(idProp, winProps), required: [], readOnly: false),
        Tool(name: "workspace_show_window", description: "Show a hidden or minimized workspace window again. Filters match hidden and minimized windows first.", props: p(idProp, winProps), required: [], readOnly: false),
        Tool(name: "workspace_focus_matching_window", description: "Wait (timeout_ms, default 5000) for a workspace window matching window_id, title_contains, app or pid, then make it the target of later steps and its app's main window. Returns the window and active_window.", props: p(idProp, winProps, ["pid": ["type": "integer"], "timeout_ms": ["type": "integer"]]), required: [], readOnly: false),
        Tool(name: "workspace_close_matching_window", description: "Wait (timeout_ms, default 5000) for a workspace window matching window_id, title_contains, app or pid, then press its close button. dry_run=true returns the match without closing it.", props: p(idProp, winProps, ["pid": ["type": "integer"], "timeout_ms": ["type": "integer"], "dry_run": ["type": "boolean"]]), required: [], readOnly: false),
        Tool(name: "workspace_run_app", description: "Run a command inside the workspace (command as an array, e.g. [\"python3\", \"tool.py\"]; a string runs through /bin/sh -c), wait for it to exit or time out, and return exit_code, stdout and stderr (last tail_bytes, default 64 KiB). It gets AGENT_WORKSPACE_ID, its own process group, stdin from /dev/null; windows it opens are kept on the workspace display. timeout_ms default 30000 (0 = start and return); kill_on_timeout=true ends it (and its group) on timeout, else it keeps running as a workspace app. dry_run=true previews. With an app allowlist, only listed command names run. Runs as the user.", props: p(idProp, ["command": ["type": "array", "items": ["type": "string"]], "name": ["type": "string"], "cwd": ["type": "string"], "env": ["description": "[{name, value}] or {NAME: value}."], "timeout_ms": ["type": "integer"], "tail_bytes": ["type": "integer"], "kill_on_timeout": ["type": "boolean"], "dry_run": ["type": "boolean"]]), required: ["command"], readOnly: false),
        Tool(name: "workspace_set_clipboard", description: "Set the workspace clipboard: a buffer private to this workspace (64 KiB cap). The Mac's pasteboard is shared with the user, so it is never read or written.", props: p(idProp, ["text": ["type": "string"]]), required: ["text"], readOnly: false),
        Tool(name: "workspace_get_clipboard", description: "Read the workspace clipboard (set by workspace_set_clipboard or workspace_paste_text). Never the user's clipboard.", props: idProp, required: [], readOnly: true),
        Tool(name: "workspace_paste_text", description: "Paste text (or, without text, the workspace clipboard) into a workspace app without the user's clipboard: a workspace browser gets it through DevTools (insertText), other apps through Accessibility (AXSelectedText replaces the selection of the focused text control, or of the control a selector names), else as posted Unicode keystrokes. via: auto (default), ax or type. 64 KiB cap.", props: p(idProp, winProps, selProps, ["text": ["type": "string"], "via": ["type": "string", "enum": ["auto", "ax", "type"]]]), required: [], readOnly: false),
        Tool(name: "workspace_open_browser", description: "Start a workspace-owned Chromium/Chrome in the workspace: a new instance (never the user's browser or profiles) with its own --user-data-dir under the workspace folder (fresh, removed at workspace_stop) and DevTools on 127.0.0.1 with an ephemeral port. Prefers Chromium or Chrome for Testing, else Google Chrome as a separate instance. Returns app_id and browser_target_id for workspace_browser_* tools. user_data_dir may name a copied profile; the user's own profile folders are refused.", props: p(idProp, ["url": ["type": "string", "description": "http(s), data: or about:blank (default)."], "browser_path": ["type": "string"], "user_data_dir": ["type": "string"], "name": ["type": "string"], "wait_window": ["type": "boolean"], "window_timeout_ms": ["type": "integer"], "timeout_ms": ["type": "integer"]]), required: [], readOnly: false, openWorld: true),
        Tool(name: "workspace_browser_targets", description: "Page targets (id, title, url) of a workspace browser, from its own loopback DevTools endpoint.", props: p(idProp, browserProps), required: [], readOnly: true),
        Tool(name: "workspace_browser_snapshot", description: "Read a workspace browser page: title, url, visible text (max_text_chars, default 6000), headings, visible links, form inputs (with a selector for each, password values hidden) and buttons.", props: p(idProp, browserProps, ["max_text_chars": ["type": "integer"]]), required: [], readOnly: true),
        Tool(name: "workspace_browser_search_results", description: "Structured result cards (title, price, rating, reviews, availability, delivery, link) from a search or shop page in a workspace browser; min_vram_gb filters GPU listings.", props: p(idProp, browserProps, ["max_results": ["type": "integer"], "min_vram_gb": ["type": "integer"]]), required: [], readOnly: true),
        Tool(name: "workspace_browser_navigate", description: "Navigate a workspace browser page to an http(s), data: or about:blank URL and wait for it to load (wait_ms, default 15000); returns a snapshot unless snapshot=false.", props: p(idProp, browserProps, ["url": ["type": "string"], "wait_ms": ["type": "integer"], "snapshot": ["type": "boolean"], "max_text_chars": ["type": "integer"]]), required: ["url"], readOnly: false, openWorld: true),
        Tool(name: "workspace_browser_click", description: "Click in a workspace browser page by CSS selector, visible text, or viewport_x/viewport_y (page viewport pixels, not screenshot pixels). The element is scrolled into view and pressed with trusted DevTools mouse events; the window is never activated. Returns what was clicked and a snapshot after wait_ms (default 500) unless snapshot=false.", props: p(idProp, browserProps, ["selector": ["type": "string"], "text": ["type": "string"], "viewport_x": ["type": "integer"], "viewport_y": ["type": "integer"], "wait_ms": ["type": "integer"], "snapshot": ["type": "boolean"], "max_text_chars": ["type": "integer"]]), required: [], readOnly: false, openWorld: true),
        Tool(name: "profile_list", description: "Saved workspace profiles (display size, cwd, env, setup commands, startup apps) and the JSON file that holds them.", props: [:], required: [], readOnly: true),
        Tool(name: "profile_get", description: "One saved workspace profile by id.", props: ["id": ["type": "string", "description": "Profile id."]], required: ["id"], readOnly: true),
        Tool(name: "profile_template", description: "A starter profile, not saved: project-dev (commands start in host_path), chrome (a workspace browser on a fresh profile), browser-session (a browser on user_data_dir, which must be a copy, never a live profile), app (host_path = app name or path). Apps run as the user.", props: ["kind": ["type": "string", "enum": ["project-dev", "chrome", "browser-session", "app"]], "id": ["type": "string"], "host_path": ["type": "string"], "browser_path": ["type": "string"], "user_data_dir": ["type": "string"]], required: ["kind"], readOnly: true),
        Tool(name: "profile_put", description: "Create a profile, or replace one with replace=true. dry_run=true says whether it would be created, replaced or rejected without writing. Fields: id, description, width, height, cwd, env, setup_commands [{name, command, cwd, env}], startup_apps [{name, app | bundle_id (+file, args) | command (+cwd, env) | browser: true (+url, browser_path, user_data_dir)}]. With an app allowlist, every app and command must pass it.", props: ["profile": ["type": "object"], "replace": ["type": "boolean"], "dry_run": ["type": "boolean"]], required: ["profile"], readOnly: false),
        Tool(name: "profile_delete", description: "Delete a saved profile. dry_run=true returns what would be deleted.", props: ["id": ["type": "string", "description": "Profile id."], "dry_run": ["type": "boolean"]], required: ["id"], readOnly: false),
        Tool(name: "workspace_open_profile", description: "Start a workspace from a profile in one call: workspace_start with its size, then its setup commands when run_setup=true (each must exit 0, setup_timeout_ms default 120000), then its startup apps (apps, commands, browser). startup_screenshot_window=true adds a picture of each first window. dry_run=true previews without starting anything. Requires acknowledge_hidden_workspace=true.", props: p(idProp, ["profile": ["type": "string"], "purpose": ["type": "string"], "acknowledge_hidden_workspace": ["type": "boolean"], "dry_run": ["type": "boolean"], "width": ["type": "integer"], "height": ["type": "integer"], "run_setup": ["type": "boolean"], "setup_timeout_ms": ["type": "integer"], "setup_kill_on_timeout": ["type": "boolean"], "startup_wait_window": ["type": "boolean"], "startup_window_timeout_ms": ["type": "integer"], "startup_screenshot_window": ["type": "boolean"], "open_viewer": ["type": "boolean"]]), required: ["profile"], readOnly: false, openWorld: true),
        Tool(name: "mcp_agent_context", description: "One compact snapshot before acting: control mode, permissions, workspaces, and for the live one (workspace_id, or the only live one) its apps, windows, active window, browser targets, workspace clipboard size and recent events, with the next tools to use.", props: ["workspace_id": ["type": "string"], "browser_timeout_ms": ["type": "integer"]], required: [], readOnly: true),
        Tool(name: "mcp_action_catalog", description: "Every tool with its annotations (read_only, destructive, idempotent, open_world, dry_run) and how the live control modes treat it, for deciding what the user should approve.", props: [:], required: [], readOnly: true),
        Tool(name: "workspace_cleanup_stale", description: "Clean up after workspaces whose daemon is gone: apps or commands still running from their manifest (pid and start time verified), socket files, throwaway browser profiles and command logs. Running workspaces are skipped; event logs stay. dry_run=true lists what would go.", props: p(idProp, ["dry_run": ["type": "boolean"]]), required: [], readOnly: false),
        Tool(name: "workspace_guardrails", description: "Machine-readable rules: agent_rules (allowed, blocked, requires_ack, exact_parameter), acknowledgement, dry_run tools, live control, allowlist, what text is recorded, timeouts.", props: [:], required: [], readOnly: true),
        Tool(name: "mcp_session_brief", description: "Orientation for this session: permission ceiling, live control mode, readiness (permissions, window manager, browser), workspace, profile, recipe and viewer counts, and suggested next tools with approval hints.", props: [:], required: [], readOnly: true),
        Tool(name: "mcp_task_plan", description: "A plan for a task, without running anything: intent is normalised to browser_task, app_qa, terminal_task, observe or cleanup, and the plan lists tools with arguments, approval points (shopping: cart_mutation_approved, final_cart_reviewed, real_world_action_approved), task_context and evidence to return.", props: ["intent": ["type": "string"], "workspace_id": ["type": "string"], "profile_id": ["type": "string"], "project_path": ["type": "string"], "browser_path": ["type": "string"], "user_data_dir": ["type": "string"], "target_url": ["type": "string"], "shopping_list": ["type": "string"], "budget": ["type": "string"], "fulfillment": ["type": "string"], "substitution_policy": ["type": "string"], "cart_mutation_approved": ["type": "boolean"], "final_cart_reviewed": ["type": "boolean"], "real_world_action_approved": ["type": "boolean"], "open_viewer": ["type": "boolean"]], required: ["intent"], readOnly: true),
        Tool(name: "profile_path", description: "The JSON file that holds saved profiles.", props: [:], required: [], readOnly: true),
        Tool(name: "profile_check", description: "Preflight a saved profile on this Mac: what each setup command and startup app resolves to, its backend, allowlist state, permissions, warnings (e.g. the user has the same app open) and acknowledgements needed.", props: ["id": ["type": "string", "description": "Profile id."]], required: ["id"], readOnly: true),
        Tool(name: "profile_validate", description: "Validate a profile JSON file without saving it: the parsed profile plus the same preflight as profile_check.", props: ["json_path": ["type": "string"]], required: ["json_path"], readOnly: true),
        Tool(name: "profile_import", description: "Import a profile from a JSON file. Existing ids are rejected unless replace=true; dry_run=true previews create, replace or reject.", props: ["json_path": ["type": "string"], "replace": ["type": "boolean"], "dry_run": ["type": "boolean"]], required: ["json_path"], readOnly: false),
        Tool(name: "profile_export", description: "Return a saved profile and, with output_path, write it as pretty JSON (a folder gets <id>.json; parents are created; an existing file needs replace=true).", props: ["id": ["type": "string", "description": "Profile id."], "output_path": ["type": "string"], "replace": ["type": "boolean"]], required: ["id"], readOnly: false),
        Tool(name: "workspace_run_profile_setup", description: "Run a profile's setup commands in a running workspace (never starts one). wait=true (or timeout_ms) runs them in order and stops at the first failure; kill_on_timeout ends timed-out ones; dry_run=true previews each command.", props: p(idProp, ["profile": ["type": "string"], "dry_run": ["type": "boolean"], "wait": ["type": "boolean"], "timeout_ms": ["type": "integer"], "kill_on_timeout": ["type": "boolean"]]), required: ["profile"], readOnly: false),
        Tool(name: "workspace_launch_profile_apps", description: "Start a profile's startup apps, commands and browsers in a running workspace (never starts one). wait_window=true waits for each first window; screenshot_window=true adds its picture; dry_run=true previews.", props: p(idProp, ["profile": ["type": "string"], "dry_run": ["type": "boolean"], "wait_window": ["type": "boolean"], "window_timeout_ms": ["type": "integer"], "screenshot_window": ["type": "boolean"]]), required: ["profile"], readOnly: false, openWorld: true),
        Tool(name: "workspace_manifest", description: "The saved manifest of a live or stopped workspace, read from disk without the daemon: session_id, display, apps with pids and kinds, browsers, terminals.", props: idProp, required: [], readOnly: true),
        Tool(name: "workspace_artifacts", description: "Files a workspace keeps: manifest, event log, daemon log, command and terminal output (runs/), browser profiles, socket. existing_only=true lists only what exists.", props: p(idProp, ["existing_only": ["type": "boolean"]]), required: [], readOnly: true),
        Tool(name: "workspace_env", description: "What external tools need to attach to a workspace: AGENT_WORKSPACE_ID, _SESSION_ID, _DISPLAY_ID, _STATE_DIR, _SOCKET, DevTools endpoints, display bounds. macOS has no DISPLAY or XAUTHORITY.", props: idProp, required: [], readOnly: true),
        Tool(name: "workspace_ipc_info", description: "The daemon's IPC protocol: version, session_id, transport, framing, encoding, socket path, request and response shapes.", props: idProp, required: [], readOnly: true),
        Tool(name: "workspace_list_viewers", description: "Viewer windows this server opened (from its registry), with whether each still runs.", props: [:], required: [], readOnly: true),
        Tool(name: "workspace_close_viewer", description: "Close viewers of a workspace (id) or all=true; only registered viewers whose process is still the same are signalled. dry_run=true previews.", props: p(idProp, ["all": ["type": "boolean"], "dry_run": ["type": "boolean"]]), required: [], readOnly: false),
        Tool(name: "workspace_run_in_terminal", description: "Run a command (default: the login shell) on a pseudo-terminal owned by the workspace daemon: no window, no focus, a controlling terminal so Ctrl-C and job control work. Returns terminal_id and app_id. Read the screen with workspace_terminal_read (exact text through a built-in VT100/xterm screen) and type with workspace_terminal_input. rows/columns default 40x120. terminal_program and window options do not apply on macOS.", props: p(idProp, ["terminal_id": ["type": "string"], "title": ["type": "string"], "command": ["type": "array", "items": ["type": "string"]], "cwd": ["type": "string"], "env": ["description": "[{name, value}] or {NAME: value}."], "rows": ["type": "integer"], "columns": ["type": "integer"], "timeout_ms": ["type": "integer", "description": "How long to wait for the first output (default 400)."], "dry_run": ["type": "boolean"]]), required: [], readOnly: false),
        Tool(name: "workspace_terminal_read", description: "The current text grid of a workspace terminal, exact (no screenshot): text, cursor, title, alternate_screen, running, exit_code. preserve_trailing_spaces=true keeps fixed-width layouts; history_lines adds lines scrolled off the top; attributes=true adds runs of coloured or styled cells (fg, bg, bold, dim, italic, underline, inverse, strike).", props: p(idProp, ["terminal_id": ["type": "string"], "preserve_trailing_spaces": ["type": "boolean"], "history_lines": ["type": "integer"], "attributes": ["type": "boolean"]]), required: [], readOnly: true),
        Tool(name: "workspace_terminal_input", description: "Send literal text and/or keys to a workspace terminal, focus-independent. Keys use tmux send-keys names: Enter, Escape, Tab, Space, BSpace, Delete, Up/Down/Left/Right, Home, End, PageUp, PageDown, F1-F12, C-c or ctrl+c, M-x; anything else is sent as text. delay_ms pauses between keys; wait_ms (default 100) lets the screen update before returning.", props: p(idProp, ["terminal_id": ["type": "string"], "text": ["type": "string"], "keys": ["type": "array", "items": ["type": "string"]], "delay_ms": ["type": "integer"], "wait_ms": ["type": "integer"]]), required: [], readOnly: false),
        Tool(name: "workspace_read_app_log", description: "Output of a workspace app, also after the workspace stopped: stdout/stderr (stream: stdout, stderr, both) of workspace_run_app commands and terminals from their log files; for Mac apps, their unified log (os_log/NSLog) since launch, since LaunchServices apps have no stdout.", props: p(idProp, ["app_id": ["type": "string"], "stream": ["type": "string", "enum": ["stdout", "stderr", "both"]], "tail_bytes": ["type": "integer"]]), required: ["app_id"], readOnly: true),
        Tool(name: "workspace_wait_app", description: "Wait until a workspace app, command or terminal exits, or timeout_ms (default 30000) passes; kill_on_timeout=true then ends it (with its process group). Returns exited, timed_out, killed, exit_code or signal.", props: p(idProp, ["app_id": ["type": "string"], "timeout_ms": ["type": "integer"], "kill_on_timeout": ["type": "boolean"]]), required: ["app_id"], readOnly: false),
        Tool(name: "workspace_pointer", description: "The agent's pointer in workspace pixels: where it last clicked, dragged, scrolled or moved. The user's real pointer never enters the workspace.", props: idProp, required: [], readOnly: true),
        Tool(name: "workspace_move_pointer", description: "Point at workspace coordinates without clicking: a mouse-moved event goes to the app under the point (hover). The user's pointer does not move.", props: p(idProp, ["x": ["type": "number"], "y": ["type": "number"]]), required: ["x", "y"], readOnly: false),
        Tool(name: "workspace_screenshot_window", description: "Picture of one workspace window (window_id, title_contains, class_contains = app name or bundle id, pid, app_id); output_path also writes it to a file (absolute path; an existing file needs replace=true; blocked while the user has paused or set read_only); timeout_ms waits for the window.", props: p(idProp, linuxWinProps, ["output_path": ["type": "string"], "replace": ["type": "boolean"], "max_width": ["type": "integer"]]), required: [], readOnly: true),
        Tool(name: "workspace_resize_window", description: "Resize a workspace window to width x height pixels (under AeroSpace the tiling decides; the result says so).", props: p(idProp, linuxWinProps, ["width": ["type": "integer"], "height": ["type": "integer"]]), required: ["width", "height"], readOnly: false),
        Tool(name: "workspace_click_window", description: "Click at x,y relative to a window's top-left (window_id, title_contains, class_contains, pid or app_id). button 1 left or 3 right; count 2 double-clicks. Same Accessibility-first click as workspace_click. Returns pointer (workspace pixels), window and active_window.", props: p(idProp, linuxWinProps, ["x": ["type": "number"], "y": ["type": "number"], "button": ["type": "integer"], "count": ["type": "integer"]]), required: ["x", "y"], readOnly: false),
        Tool(name: "workspace_move_pointer_window", description: "Point at x,y relative to a window without clicking (hover event to that app only).", props: p(idProp, linuxWinProps, ["x": ["type": "number"], "y": ["type": "number"]]), required: ["x", "y"], readOnly: false),
        Tool(name: "workspace_drag_window", description: "Drag from from_x,from_y to to_x,to_y relative to a window (left button).", props: p(idProp, linuxWinProps, ["from_x": ["type": "number"], "from_y": ["type": "number"], "to_x": ["type": "number"], "to_y": ["type": "number"], "button": ["type": "integer"]]), required: ["from_x", "from_y", "to_x", "to_y"], readOnly: false),
        Tool(name: "workspace_scroll_window", description: "Scroll at x,y relative to a window; direction up, down, left or right; amount in wheel ticks (default 3).", props: p(idProp, linuxWinProps, ["x": ["type": "number"], "y": ["type": "number"], "direction": ["type": "string", "enum": ["up", "down", "left", "right"]], "amount": ["type": "integer"]]), required: ["x", "y"], readOnly: false),
        Tool(name: "workspace_key_window", description: "Send a key chord to one window's app (xdotool style: Return, ctrl+s, cmd+shift+z, Page_Up); only that app gets it.", props: p(idProp, linuxWinProps, ["key": ["type": "string"]]), required: ["key"], readOnly: false),
        Tool(name: "workspace_type_window", description: "Type literal text into one window's app (posted Unicode, any language).", props: p(idProp, linuxWinProps, ["text": ["type": "string"]]), required: ["text"], readOnly: false),
        Tool(name: "workspace_paste_window", description: "Paste text into one window (as workspace_paste_text: Accessibility or DevTools, never the user's clipboard; the workspace clipboard is set to the text). key is accepted and ignored: no paste shortcut is sent.", props: p(idProp, linuxWinProps, ["text": ["type": "string"], "key": ["type": "string"]]), required: ["text"], readOnly: false),
        Tool(name: "workspace_open_viewer", description: "Open a small window on the user's screen that mirrors the workspace live; P pauses the agent, R resumes, S stops the workspace.", props: idProp, required: [], readOnly: false),
    ]

    static let instructions = "Hidden workspace for the agent on this Mac: a virtual display of its own. Apps launched there never take the user's screen, focus, pointer or keyboard. Start with workspace_doctor and recipe_list; workspace_start (acknowledge_hidden_workspace=true); workspace_launch_app; then work in rounds: workspace_observe once, plan several steps, run them in workspace_batch, look at the one screenshot it returns. Accessibility actions (workspace_ui_invoke, ui_set_value) are fast here; keys and clicks go to the target app only. After a job that worked and may be asked for again, save it with recipe_save (from_events_since from the batch result) using {{params}}; next time use recipe_run; repair recipes that fail. Websites: workspace_open_browser starts a workspace-owned Chromium/Chrome (own profile, loopback DevTools), then workspace_browser_snapshot / navigate / click. Text goes in with workspace_paste_text (the user's clipboard is never used). Terminal programs: workspace_run_in_terminal, then workspace_terminal_read (exact text) and workspace_terminal_input. Saved setups: profile_list, profile_check, workspace_open_profile. mcp_agent_context is a one-call orientation. Respect mcp_control_state: when paused, stop. Not a sandbox: apps act as the user."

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
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT))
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

    /// skipTCC: leave out the Accessibility and Screen Recording checks (CI, where there is no
    /// user session to ask).
    static func doctor(skipTCC: Bool = false) -> J {
        var n: UInt32 = 0; CGGetActiveDisplayList(0, nil, &n)
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(n)); CGGetActiveDisplayList(n, &ids, &n)
        let ax = skipTCC ? false : AXIsProcessTrusted(), sc = skipTCC ? false : CGPreflightScreenCaptureAccess()
        return ["version": version, "accessibility": skipTCC ? "not checked" : ax, "screen_recording": skipTCC ? "not checked" : sc, "ready": skipTCC ? "not checked" : ax && sc,
                "displays": ids.map { let b = CGDisplayBounds($0); return ["id": Int($0), "x": Int(b.minX), "y": Int(b.minY), "width": Int(b.width), "height": Int(b.height)] },
                "window_manager": AeroSpace.available ? "aerospace" : "macOS", "state_dir": stateRoot.path, "recipe_dir": Recipes.dir(nil).path, "control": control()["mode"] ?? "active",
                "notes": ["Grant Accessibility and Screen Recording to the app that starts this server (Claude, or your terminal).",
                          "Apps start as new instances (open -n); an app that allows only one instance and is already open is refused.",
                          "With AeroSpace, a new agent window can show in your layout for a fraction of a second before it moves to the agent display."]]
    }

    // -------------------------------------------------------------- calls

    static let local: Set<String> = ["workspace_doctor", "mcp_permissions", "mcp_control_state", "mcp_control_update", "workspace_start", "workspace_list", "recipe_list", "recipe_get", "recipe_delete", "workspace_open_viewer",
                                     "profile_list", "profile_get", "profile_template", "profile_put", "profile_delete", "workspace_open_profile", "mcp_agent_context", "mcp_action_catalog", "workspace_cleanup_stale"]
    static let readOnly: Set<String> = Set(tools.filter { $0.readOnly }.map { $0.name })

    static let toolNames: Set<String> = Set(tools.map { $0.name })

    static func call(_ name: String, _ args: J) -> Reply {
        let id = str(args, "id") ?? "default"
        if !toolNames.contains(name) { return Reply(json: ["error": "unknown tool \(name)"], ok: false) }
        do {
            try validID(id)
            let preview = bool(args, "dry_run") == true && (tools.first { $0.name == name }?.props["dry_run"] != nil)
            // a read tool that writes a file (screenshot_window output_path) is a mutation
            let writesFile = name == "workspace_screenshot_window" && args["output_path"] != nil
            if !readOnly.contains(name) || writesFile, !safetyTools.contains(name), !preview, (control()["mode"] as? String ?? "active") != "active" {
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
            case "profile_list", "profile_get", "profile_template", "profile_put", "profile_delete": return try profileCall(name, args)
            case "workspace_open_profile": return try openProfile(args)
            case "mcp_agent_context": return Reply(json: agentContext(args))
            case "mcp_action_catalog": return Reply(json: actionCatalog())
            case "workspace_cleanup_stale": return Reply(json: cleanupStale(str(args, "id"), dryRun: bool(args, "dry_run") ?? false))
            case "profile_path", "profile_check", "profile_validate", "profile_import", "profile_export", "workspace_run_profile_setup", "workspace_launch_profile_apps":
                return try profileExtra(name, args)
            case "workspace_guardrails": return Reply(json: guardrails())
            case "mcp_session_brief": return Reply(json: sessionBrief())
            case "mcp_task_plan": return Reply(json: taskPlan(args))
            case "workspace_manifest": var m = try manifest(id); m["live"] = daemonAlive(id); return Reply(json: m)
            case "workspace_artifacts": return Reply(json: try artifacts(id, existingOnly: bool(args, "existing_only") ?? false))
            case "workspace_env": return Reply(json: try env(id))
            case "workspace_ipc_info": return Reply(json: try ipcInfo(id))
            case "workspace_list_viewers": return Reply(json: ["viewers": viewerRows()])
            case "workspace_close_viewer": return Reply(json: try closeViewers(args))
            case "workspace_read_app_log": return Reply(json: try readAppLog(args))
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
                     "annotations": ["readOnlyHint": t.readOnly, "destructiveHint": t.destructive, "idempotentHint": t.idempotent, "openWorldHint": t.openWorld]]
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
