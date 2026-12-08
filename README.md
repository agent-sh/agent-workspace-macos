# agent-workspace-macos

A hidden workspace on a Mac that an AI agent controls over MCP: a virtual display of its own. Apps launched there never take the user's screen, focus, pointer or keyboard. The macOS sibling of [agent-workspace-linux](https://github.com/agent-sh/agent-workspace-linux) and agent-workspace-windows, with the same tool names, batches and recipe format.

## How it works

- **Workspace display**: a virtual display (CoreGraphics `CGVirtualDisplay`, as DeskPad and BetterDisplay use) owned by a per-workspace daemon, placed so it touches the user's screens only at a corner; the pointer does not wander into it.
- **Daemon + socket**: `agent-workspace-macos daemon <id>` owns the display, the apps launched into it and a watcher that keeps their windows on it (every 100 ms). The MCP server forwards tool calls over a Unix socket in `~/Library/Application Support/agent-workspace-macos/`.
- **Apps**: started as new instances in the background (`open -g -n`); their windows are handed to the agent display (through AeroSpace when it runs, else by Accessibility).
- **Input without focus**: Accessibility first (press, set value, caret placement from a click point, word selection on double click); keys and Unicode text are posted to the app's process only; raw mouse events only for canvases.
- **Screenshots**: ScreenCaptureKit, of the agent display or one window.
- **Viewer**: a small floating window on the user's screen that mirrors the workspace; P pause, R resume, S stop.
- **Batches and recipes**: `workspace_batch` runs many steps with one screenshot at the end; steps are logged; `recipe_save` (from `from_events_since`) and `recipe_run` keep a recipe book of jobs that worked.

## Measured (M5 Pro mini, macOS 27.2, AeroSpace 0.21)

| Operation | Time |
|---|---|
| Workspace start (display up, daemon ready) | ~1.9 s |
| App launch to window on the agent display | 0.5 s |
| Accessibility set value / read / press | 5-12 ms |
| Typing a line (posted to the app) | ~16 ms |
| Display screenshot 1440x900 | ~55 ms |
| 5-step batch | 71 ms |
| Time a new agent window sits in the user's AeroSpace layout | ~75 ms |

The user's frontmost app and pointer did not change in any test.

## Review and hardening (v0.2)

An independent code review found crash, race and safety defects; all were fixed and retested: SIGPIPE ignored and SO_NOSIGPIPE on sockets; clamped numbers (index, repeat, scroll, sizes, NaN); allowlist checked on the resolved bundle, failing closed, passed to the daemon by environment, and re-checked when a running daemon is reused; launches through NSWorkspace with a new instance and no activation (no adoption of the user's processes); apps tracked by NSRunningApplication and start time (no pid reuse); one daemon per id (flock); serial request handling; event log append under a lock, numbering continued across sessions; short socket paths; pause honoured between batch steps; SIGTERM quits the apps before the display goes; orphans of a crashed daemon closed on the next start; recipes stripped of session window ids, one-pass placeholder filling; JSON-RPC parse errors and unknown tools answered; viewer frames served by the daemon.


## Compared with agent-workspace-linux

| Area | Linux | macOS (this repo) |
|---|---|---|
| Isolation | Own display server per workspace (6 backends: X11, i3, KWin, GNOME, Hyprland, COSMIC); private input, focus, clipboard | Own virtual display in the user's session; apps never activated, so the user keeps focus and pointer; same window server and clipboard |
| Daemon + IPC | Per-workspace daemon, Unix socket | Per-workspace daemon owning the virtual display, Unix socket |
| Apps | launch, run_app (stdout), terminal/TUI tools, app logs, wait_app, profiles with setup and startup apps | launch (new background instance, clean state), list, kill; AppleScript `script` step and `menu` step for commands that need an active app |
| Browser | Workspace-owned Chrome over CDP: open, targets, snapshot, navigate, search results, click | none yet |
| Windows | list, active, wait, focus/raise/minimize/show/move/resize/close, per-window screenshot | list, wait, focus, move/resize, close, per-window screenshot |
| Input | click, move, drag, scroll, key, type, paste, clipboard get/set, pointer; *_window variants | click, drag, scroll, key, type (window filter instead of *_window tools) |
| Accessibility | not exposed as tools | ui_tree, ui_find, ui_invoke, ui_set_value, ui_read (macOS Accessibility, 5-12 ms per call); clicks go through Accessibility |
| Speed features | none | workspace_batch (many steps, one screenshot), recipe book (recipe_save from the event log, recipe_run) |
| Agent UX | agent_context, session_brief, task_plan, action_catalog, guardrails, manifest, artifacts, env, ipc_info, cleanup_stale | doctor, status, events; AeroSpace-aware window placement |
| Viewer | GPUI monitor, list/close viewers | Floating mirror window with pause/resume/stop (frames from the daemon) |
| Setup | install.sh, npm, Codex page | build.sh (swiftc), one binary |
| Control and permissions | live control, app allowlist ceiling | same model |

## Limits

- Needs Accessibility and Screen Recording for the app that runs the server (Claude, or the terminal).
- Apps start as new instances; an app that allows a single instance and is already open is refused (it would reuse the user's window).
- With AeroSpace, a new agent window can sit in the user's layout for about 0.1-0.4 s before it moves to the agent display. Without a tiling manager, new windows are moved by Accessibility.
- If the daemon dies, macOS moves the agent's windows back to the user's screen; `workspace_stop` quits the apps first.
- Clicks are done through Accessibility where possible; raw mouse events reach an app only when it accepts first clicks while inactive.
- Document commands (Save, Print, Export) are disabled in inactive apps, and the workspace never activates apps. The `script` step runs AppleScript against the workspace's app instead (refused while the user has the same app open); app menus are pressed with the `menu` step.
- One capturer per display: ScreenCaptureKit requests from two processes for the same display hang, so the viewer takes its frames from the daemon.
- Not a sandbox: apps act as the user.

## Build and use

`./build.sh` (swiftc, no packages) builds `build/agent-workspace-macos`. MCP config:

```json
{ "mcpServers": { "agent-workspace": { "command": "/path/to/agent-workspace-macos", "args": ["mcp"] } } }
```

`agent-workspace-macos doctor` checks permissions. Options: `--permissions FILE` (`{"apps": ["TextEdit"]}`), `AGENT_WORKSPACE_RECIPES`.
