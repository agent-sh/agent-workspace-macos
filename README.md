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

The user's frontmost app and pointer did not change in any test.

## Limits

- Needs Accessibility and Screen Recording for the app that runs the server (Claude, or the terminal).
- Apps start as new instances; an app that allows a single instance and is already open is refused (it would reuse the user's window).
- With AeroSpace, a new agent window can sit in the user's layout for about 0.1-0.4 s before it moves to the agent display. Without a tiling manager, new windows are moved by Accessibility.
- If the daemon dies, macOS moves the agent's windows back to the user's screen; `workspace_stop` quits the apps first.
- Clicks are done through Accessibility where possible; raw mouse events reach an app only when it accepts first clicks while inactive.
- Not a sandbox: apps act as the user.

## Build and use

`./build.sh` (swiftc, no packages) builds `build/agent-workspace-macos`. MCP config:

```json
{ "mcpServers": { "agent-workspace": { "command": "/path/to/agent-workspace-macos", "args": ["mcp"] } } }
```

`agent-workspace-macos doctor` checks permissions. Options: `--permissions FILE` (`{"apps": ["TextEdit"]}`), `AGENT_WORKSPACE_RECIPES`.
