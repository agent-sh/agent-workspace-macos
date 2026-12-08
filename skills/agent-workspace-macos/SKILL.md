---
name: agent-workspace-macos
description: Use when a task needs a Mac app driven in the background without touching the user's screen, focus, pointer or keyboard - a virtual display the agent owns (agent-workspace-macos MCP tools), for app QA, documents, forms, exports or any GUI job. Covers starting a workspace, launching apps, working in batches, Accessibility-first input, and keeping a recipe book of jobs that worked. Not for the user's own windows.
---

# agent-workspace-macos

Your own display on the user's Mac. Apps you launch there stay off their screens and your input never moves their pointer or takes their focus. Not a sandbox: apps act as the user.

## Start of a task

1. `workspace_doctor` once (needs accessibility and screen_recording true); `recipe_list` every task.
2. `workspace_start` with `acknowledge_hidden_workspace=true` and a purpose; `open_viewer=true` when the user wants to watch.
3. `workspace_launch_app` with an app name or path (and `file` to open). It starts a new instance; if the app only allows one and the user has it open, tell them.

## Work in rounds

`workspace_observe` once, plan 3-15 steps, run them in one `workspace_batch`, look at the screenshot it returns. Coordinates are workspace pixels (0,0 top-left of the workspace).

- Prefer Accessibility: `workspace_ui_tree` to see controls, then `ui_invoke` (press), `ui_set_value`, `ui_read`. All are milliseconds.
- `click` presses buttons and places the caret through Accessibility; `double_click` selects a word in text. Canvases get raw events (`raw: true` forces them).
- `key` with `modifiers` (cmd, shift, alt, ctrl) and `type` go only to the target app.
- Coordinates are always workspace pixels, the same as in screenshots, `ui_find` and `list_windows`; a window filter only picks the app.
- App menus: `{"action":"menu","path":"File > New"}` presses the item without opening the menu.
- Document commands (Save, Print, Export) are disabled in an app that is not active, and the workspace never activates apps. Use `{"action":"script","source":"tell {{APP}} to save document 1 in POSIX file \"/path\""}` for scriptable apps (refused while the user has the same app open), or write files directly.
- Apps start clean (no restored windows); pass `restore_state: true` to launch when the previous windows are wanted.
- Never batch deleting, overwriting files or anything the user must approve.

## Recipe book (write it while you work)

After a job of two or more rounds that worked and may be asked for again, `recipe_save` with `from_events_since` (from the batch result), `use_when` in the user's words, `before`, `check` and `{{params}}`. Next time `recipe_run`. When a recipe fails, finish step by step and save it again with `replace=true`.

## Control and teardown

If `mcp_control_state` is paused, stop and tell the user. `workspace_stop` when done; it quits the workspace's apps and removes its display.
