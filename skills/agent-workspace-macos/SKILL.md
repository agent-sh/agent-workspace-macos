---
name: agent-workspace-macos
description: Use when a task needs a Mac app or a website driven in the background without touching the user's screen, focus, pointer, keyboard, clipboard or browser - a virtual display the agent owns (agent-workspace-macos MCP tools), for app QA, documents, forms, web pages, exports or any GUI job. Covers starting a workspace or a saved profile, launching apps and commands, a workspace-owned browser, working in batches, Accessibility-first input, pasting without the user's clipboard, and keeping a recipe book of jobs that worked. Not for the user's own windows or browser.
---

# agent-workspace-macos

Your own display on the user's Mac. Apps you launch there stay off their screens and your input never moves their pointer or takes their focus. Not a sandbox: apps act as the user.

## Start of a task

0. Unsure where to start: `mcp_session_brief`, or `mcp_task_plan` with the user's intent (it plans, runs nothing). `workspace_guardrails` lists what needs approval.
1. `workspace_doctor` once (needs accessibility and screen_recording true); `recipe_list` every task. `mcp_agent_context` gives mode, workspaces, apps, windows, browser pages and recent events in one call.
2. `workspace_start` with `acknowledge_hidden_workspace=true` and a purpose; `open_viewer=true` when the user wants to watch.
3. `workspace_launch_app` with an app name or path (and `file` to open). It starts a new instance; if the app only allows one and the user has it open, tell them.
4. A saved setup: `profile_list`, `profile_check`, then `workspace_open_profile` (dry_run=true first); `profile_import`/`profile_export` move them as JSON files. New ones: `profile_template`, `profile_put` (dry_run=true first).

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

## Websites

Never the user's Chrome. `workspace_open_browser` (optional `url`) starts the workspace's own browser on a fresh profile; then:

- `workspace_browser_snapshot`: title, url, visible text, links, inputs (each with a CSS selector), buttons. Read pages here, not from screenshots.
- `workspace_browser_navigate` (http(s), data:, about:blank), `workspace_browser_click` by `selector`, `text` or `viewport_x`/`viewport_y` (page pixels, not screenshot pixels). Both return a snapshot.
- Forms in a batch: `{"action":"browser_type","selector":"#q","text":"...","key":"Enter"}`, then `browser_click`.
- `workspace_browser_search_results` for shop or search result cards.

## Terminal programs (shells, TUIs, CLIs)

`workspace_run_in_terminal` (command array; default the login shell) gives a `terminal_id`. Read with `workspace_terminal_read`: exact text, no screenshot. Type with `workspace_terminal_input`: `text` and `keys` in tmux names (Enter, Escape, Tab, Up, C-c, F1...); add `delay_ms` after Escape for vim-like programs. `workspace_wait_app` waits for it to exit; `workspace_read_app_log` reads everything it printed, also after the workspace stopped.

## Commands, paste and clipboard

- `workspace_run_app` with `command` as an array: exit code, stdout, stderr; `timeout_ms` and `kill_on_timeout`. `timeout_ms: 0` starts something long-running.
- The Mac clipboard belongs to the user. Cmd+C/X/V sent with `key` work on the workspace clipboard (copy and cut read the selection; the step fails if nothing is selected); Edit > Copy/Cut/Paste through `menu` do the same; other clipboard menu items are refused. `workspace_paste_text` inserts text into the focused field (or one named by a selector); `workspace_set_clipboard`/`workspace_get_clipboard` hold text for the workspace only.
- Window-relative tools (`workspace_click_window`, `_type_window`, `_key_window` with chords like `ctrl+s`, `_scroll_window`, `_drag_window`, `_paste_window`) take x,y from the window's top-left and app_id, title_contains or class_contains.
- Windows: `workspace_active_window`, `workspace_raise_window`, `workspace_minimize_window` (hides the app instance), `workspace_show_window`, `workspace_focus_matching_window`, `workspace_close_matching_window` (dry_run first).

## Recipe book (write it while you work)

After a job of two or more rounds that worked and may be asked for again, `recipe_save` with `from_events_since` (from the batch result), `use_when` in the user's words, `before`, `check` and `{{params}}`. Next time `recipe_run`. When a recipe fails, finish step by step and save it again with `replace=true`.

## Control and teardown

If `mcp_control_state` is paused or read_only, stop and tell the user (dry_run previews still work). `workspace_stop` when done; it quits the workspace's apps, commands and browser (and deletes the browser's throwaway profile) and removes its display. `workspace_cleanup_stale` (dry_run=true first) clears what a crashed workspace left behind.
