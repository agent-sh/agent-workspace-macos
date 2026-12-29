# agent-workspace-macos

A hidden workspace on a Mac that an AI agent controls over MCP: a virtual display of its own. Apps launched there never take the user's screen, focus, pointer or keyboard. The macOS sibling of [agent-workspace-linux](https://github.com/agent-sh/agent-workspace-linux) and agent-workspace-windows, with the same tool names, batches and recipe format.

## How it works

- **Workspace display**: a virtual display (CoreGraphics `CGVirtualDisplay`, as DeskPad and BetterDisplay use) owned by a per-workspace daemon, placed so it touches the user's screens only at a corner; the pointer does not wander into it.
- **Daemon + socket**: `agent-workspace-macos daemon <id>` owns the display, the apps launched into it and a watcher that keeps their windows on it (every 100 ms). The MCP server forwards tool calls over a Unix socket in `~/Library/Application Support/agent-workspace-macos/`.
- **Apps**: started as new instances in the background (`open -g -n`); their windows are handed to the agent display (through AeroSpace when it runs, else by Accessibility).
- **Input without focus**: Accessibility first (press, set value, caret placement from a click point, word selection on double click); keys and Unicode text are posted to the app's process only; raw mouse events only for canvases.
- **Screenshots**: ScreenCaptureKit, of the agent display or one window. Several workspaces can take them at the same time: each is a short process of its own, one after the other.
- **Viewer**: a small floating window on the user's screen that mirrors the workspace; P pause, R resume, S stop.
- **Browser**: `workspace_open_browser` starts a workspace-owned Chromium, Chrome for Testing or (last choice) Google Chrome as a new instance with its own `--user-data-dir` in the workspace folder and DevTools on 127.0.0.1 with an ephemeral port. The `workspace_browser_*` tools speak the Chrome DevTools Protocol over a WebSocket (Foundation's `URLSessionWebSocketTask`, no packages): snapshot, navigate, search results, click (trusted DevTools mouse events, so the window is never activated) and `browser_type` in batches. The user's Chrome, its processes and profile folders are never touched; their profile folders are refused.
- **Commands**: `workspace_run_app` runs a command in its own process group with `AGENT_WORKSPACE_ID` set, returns exit code, stdout and stderr, and keeps any window it opens on the agent display.
- **Clipboard without the user's clipboard**: the Mac pasteboard is shared with the user, so the workspace never reads or writes it. `workspace_set_clipboard`/`workspace_get_clipboard` use a buffer private to the workspace daemon (gone when it stops), and `workspace_paste_text` inserts text directly: DevTools `insertText` in a workspace browser, Accessibility (`AXSelectedText`, replacing the selection of the focused text control) in other apps, posted Unicode keystrokes as the fallback.
- **Terminals**: `workspace_run_in_terminal` runs a program on a pseudo-terminal the daemon owns (no window, no focus; a controlling terminal, so Ctrl-C and job control work). A built-in VT100/xterm screen model turns its output into the exact text grid `workspace_terminal_read` returns, and `workspace_terminal_input` writes text and tmux-style keys straight to it.
- **Profiles**: saved setups (display size, cwd, env, setup commands, startup apps, commands and browsers) in `profiles.json` in the state folder; `workspace_open_profile` starts one in a call.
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
| Browser start to DevTools ready (Chrome for Testing) | 0.45-0.6 s |
| Browser snapshot (title, text, links, inputs) | 3-7 ms |
| Browser click (find, scroll, press; without the 500 ms settle wait) | 60-120 ms |
| Browser navigate (data: page / Wikipedia over the network) | 15-35 ms / 1.6 s |
| `workspace_run_app` short command, exit code and output back | ~50 ms |
| Paste through Accessibility (TextEdit) | 6-23 ms |
| Hide / show a window | 50-150 ms |
| Terminal start (bash on a pty) / read screen / input with 100 ms settle | ~230 ms / 1 ms / ~110-250 ms |
| Per-window click, key, type, scroll, paste (window-relative) | 10-35 ms |
| App log: command output file / Mac app unified log | 1 ms / ~0.8 s |

The user's frontmost app and pointer did not change in any test.

## v0.5

- Cmd+C, Cmd+X and Cmd+V in `key` steps, `workspace_key`, `workspace_key_window` and batches never reach the app and never touch the user's clipboard: copy and cut read the selection (DevTools in the workspace browser, `AXSelectedText` elsewhere) into the workspace clipboard, cut deletes it, paste inserts the workspace clipboard. When no selection can be read the step fails and nothing is sent; the result names the route.
- `workspace_terminal_read` with `attributes=true` adds runs of coloured or styled cells (16, 256 and 24-bit colours, bold, dim, italic, underline, inverse, strike).
- Recipes keep a lasting window target, as agent-workspace-linux does: a step that named its window only by session ids (window_id, pid, app-N) is logged with `class_contains` (the app) and, when it picks that window alone, `title_contains` (the title without numbers or "Edited"); session ids and the workspace id are stripped when the recipe is saved.
- App names resolve without the deprecated `fullPath(forApplication:)`: standard folders one level deep, CoreServices, bundle ids, then Spotlight.
- CI on macOS (build, `scripts/selftest.sh`, universal build) and a release workflow for `v*` tags: a universal binary (arm64 + x86_64, macOS 14 and later), its `.sha256`, and the skill as a zip.

## v0.4: no gaps with agent-workspace-linux

Every agent-workspace-linux tool now exists here under the same name (93 tools): terminals (`workspace_run_in_terminal`, `workspace_terminal_read`, `workspace_terminal_input`), `workspace_read_app_log`, `workspace_wait_app`, `mcp_session_brief`, `mcp_task_plan`, `workspace_guardrails`, `profile_check`, `profile_validate`, `profile_import`, `profile_export`, `profile_path`, `workspace_run_profile_setup`, `workspace_launch_profile_apps`, `workspace_manifest`, `workspace_artifacts`, `workspace_env`, `workspace_ipc_info`, the per-window tools (`workspace_click_window`, `_drag_window`, `_scroll_window`, `_key_window`, `_type_window`, `_paste_window`, `_move_pointer_window`, `_screenshot_window`, `_resize_window`), `workspace_move_pointer`, `workspace_pointer`, `workspace_list_viewers` and `workspace_close_viewer`. Where macOS works differently the tool says so in its result (no DISPLAY in `workspace_env`, the agent's own pointer in `workspace_pointer`, the unified log for Mac apps in `workspace_read_app_log`). Also fixed: a command whose output filled the pipe could crash the server when it timed out.

## v0.3: parity with agent-workspace-linux

Browser tools, `workspace_run_app`, paste and a workspace clipboard, the missing window tools, profiles, `mcp_agent_context`, `mcp_action_catalog` and `workspace_cleanup_stale`; tool annotations now carry destructive, idempotent and open-world hints. Also fixed: numbers 0 and 1 in tool arguments were read as missing (`index: 1` acted like 0), and spawned daemons and commands no longer inherit open file descriptors.

## Review and hardening (v0.2)

An independent code review found crash, race and safety defects; all were fixed and retested: SIGPIPE ignored and SO_NOSIGPIPE on sockets; clamped numbers (index, repeat, scroll, sizes, NaN); allowlist checked on the resolved bundle, failing closed, passed to the daemon by environment, and re-checked when a running daemon is reused; launches through NSWorkspace with a new instance and no activation (no adoption of the user's processes); apps tracked by NSRunningApplication and start time (no pid reuse); one daemon per id (flock); serial request handling; event log append under a lock, numbering continued across sessions; short socket paths; pause honoured between batch steps; SIGTERM quits the apps before the display goes; orphans of a crashed daemon closed on the next start; recipes stripped of session window ids, one-pass placeholder filling; JSON-RPC parse errors and unknown tools answered; viewer frames served by the daemon.


## Compared with agent-workspace-linux

| Area | Linux | macOS (this repo) |
|---|---|---|
| Isolation | Own display server per workspace (6 backends: X11, i3, KWin, GNOME, Hyprland, COSMIC); private input, focus, clipboard | Own virtual display in the user's session; apps never activated, so the user keeps focus and pointer; same window server and clipboard |
| Daemon + IPC | Per-workspace daemon, Unix socket | Per-workspace daemon owning the virtual display, Unix socket |
| Apps | launch, run_app (stdout), terminal/TUI tools, app logs, wait_app, profiles with setup and startup apps | launch (new background instance, clean state), list, kill, run_app, wait_app, read_app_log (command and terminal output files; the unified log for Mac apps, which have no stdout); AppleScript `script` and `menu` steps for commands that need an active app |
| Terminals | xterm window backed by tmux: run_in_terminal, terminal_read (capture-pane), terminal_input (send-keys) | Same tools and key names; a daemon-owned pseudo-terminal with a built-in VT100/xterm screen instead of xterm + tmux, so no window and no extra programs. terminal_program does not apply |
| Profiles | list, get, put, delete, template, check, validate, import, export, path, open_profile, run_profile_setup, launch_profile_apps | Same tools; startup apps are Mac apps, commands or a workspace browser; check reports what each entry resolves to on this Mac |
| Browser | Workspace-owned Chrome over CDP: open, targets, snapshot, navigate, search results, click | Same tools and names (Chromium, Chrome for Testing or a separate Google Chrome instance on its own profile); snapshot also lists form inputs and buttons; batch steps including `browser_type` |
| Windows | list, active, wait, focus/raise/minimize/show/move/resize/close, per-window screenshot | Same tools; minimize hides the app instance (see Limits); move/resize defer to AeroSpace when it tiles the display |
| Input | click, move, drag, scroll, key, type, paste, clipboard get/set, pointer; *_window variants | Same tools including the *_window variants (window-relative coordinates; class_contains matches the app name or bundle id). The pointer is the agent's own (the user's never moves); paste never uses the user's clipboard; the middle button is not supported |
| Accessibility | ui_tree, ui_find, ui_invoke, ui_set_value, ui_read | Same tools on macOS Accessibility (5-12 ms per call); clicks go through Accessibility |
| Speed features | workspace_batch, recipe book | Same, with batch steps for terminals, browsers, per-window tools and wait_app |
| Agent UX | agent_context, session_brief, task_plan, action_catalog, guardrails, manifest, artifacts, env, ipc_info, cleanup_stale | Same tools. env has no DISPLAY/XAUTHORITY (one window server); it gives the socket, session id, display id and DevTools endpoints |
| Viewer | GPUI monitor, list/close viewers | Floating mirror window with pause/resume/stop (frames from the daemon); list_viewers and close_viewer through a registry of viewer processes |
| Setup | install.sh, npm, Codex page | build.sh (swiftc), one binary |
| Control and permissions | live control, app allowlist ceiling | same model; the allowlist also covers browsers, run_app commands (by name) and profile entries; dry_run previews work while read_only or paused |

## Limits

- Needs Accessibility and Screen Recording for the app that runs the server (Claude, or the terminal).
- Apps start as new instances; an app that allows a single instance and is already open is refused (it would reuse the user's window).
- With AeroSpace, a new agent window can sit in the user's layout for about 0.1-0.4 s before it moves to the agent display. Without a tiling manager, new windows are moved by Accessibility.
- If the daemon dies, macOS moves the agent's windows back to the user's screen; `workspace_stop` quits the apps first.
- Clicks are done through Accessibility where possible; raw mouse events reach an app only when it accepts first clicks while inactive.
- Document commands (Save, Print, Export) are disabled in inactive apps, and the workspace never activates apps. The `script` step runs AppleScript against the workspace's app instead (refused while the user has the same app open); app menus are pressed with the `menu` step.
- One capturer per display: ScreenCaptureKit requests from two processes for the same display hang, so the viewer takes its frames from the daemon.
- `workspace_minimize_window` hides the app instance instead of using the macOS minimize: a minimize animates the window across the user's screen into their Dock, and on restore AeroSpace puts it on the user's monitor for a second or more (measured). Each workspace app is its own instance, but an instance with several windows hides all of them.
- The clipboard tools never touch the Mac pasteboard. Cmd+C/X/V through the key tools and Edit > Copy/Cut/Paste through the `menu` step (found by their Cmd+C/X/V key equivalent, so in any language) work on the workspace clipboard; other menu items that write the pasteboard (Copy Style, Copy Link, Copy as ...) are refused unless the step has `allow_system_clipboard=true`.
- A workspace browser window, like any new window, can sit in the user's AeroSpace layout for about 0.1-0.3 s at launch.
- Browser tools act on the page named by `target_id`, `title_contains` or `url_contains`, else the page they last used (or opened); with several pages and no choice they return an error listing them. A click into a page whose window is covered by another workspace window lands, but takes about 5 s.
- `workspace_browser_search_results` reads product-style cards (title, link or price); other result lists come back empty, use `workspace_browser_snapshot` for them.
- Terminals have no window: colours and attributes come only with `attributes=true`, every character takes one cell (wide CJK and emoji are not doubled), and there is no window to screenshot. Programs that wait after Escape (vim) need a moment or `delay_ms` before the next key.
- Mac apps launched through LaunchServices have no stdout or stderr; `workspace_read_app_log` reads their unified log instead (what they send to os_log/NSLog).
- Key chords reach the app as posted events: menu shortcuts such as Cmd+A only work in apps that handle them while inactive; use the `menu` step otherwise.
- Not a sandbox: apps act as the user.

## Build and use

`./build.sh` (swiftc, no packages) builds `build/agent-workspace-macos`; `./build.sh --universal` builds arm64 + x86_64 for macOS 14 and later. `scripts/selftest.sh` checks the version, `doctor --no-tcc` and the tool list without any permission. Releases (tags `v*`) attach the universal binary, its `.sha256` and the skill zip. MCP config:

```json
{ "mcpServers": { "agent-workspace": { "command": "/path/to/agent-workspace-macos", "args": ["mcp"] } } }
```

`agent-workspace-macos doctor` checks permissions. Options: `--permissions FILE` (`{"apps": ["TextEdit"]}`; entries are app names or bundle ids, and command names for `workspace_run_app`), `AGENT_WORKSPACE_RECIPES`. Profiles live in `~/Library/Application Support/agent-workspace-macos/profiles.json`.
