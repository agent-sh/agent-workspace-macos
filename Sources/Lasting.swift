import Foundation
import AppKit

/// Recipes outlive the session: a step that named its window only by session ids (window_id,
/// pid, a generated app id) is logged with a lasting target as well, as agent-workspace-linux
/// does: the app (class_contains) and, when it picks this window alone, the stable part of its
/// title (title_contains).
extension Workspace {
    static func isSessionAppID(_ v: Any?) -> Bool {
        guard let s = v as? String, s.hasPrefix("app-") else { return false }
        return !s.dropFirst(4).isEmpty && s.dropFirst(4).allSatisfy { $0.isNumber }
    }

    /// Steps whose window filters pick a window. Browser, terminal, command and app steps use
    /// app_id for other things, so they never get a window target.
    static let windowActions: Set<String> = [
        "click", "double_click", "right_click", "move", "drag", "scroll", "key", "keys", "type", "type_text", "set_text",
        "wait_window", "wait_window_gone", "focus_window", "raise_window", "minimize_window", "show_window", "move_window",
        "maximize_window", "close_window", "menu", "script", "ui_find", "ui_invoke", "ui_press", "ui_set_value", "ui_read",
        "ui_focus", "ui_wait", "paste_text", "paste", "click_window", "drag_window", "scroll_window", "key_window",
        "type_window", "paste_window", "move_pointer_window", "resize_window", "close_matching_window", "focus_matching_window"]

    static func sessionOnlyTarget(_ s: J) -> Bool {
        guard windowActions.contains((str(s, "action") ?? "").lowercased()) else { return false }
        var m = (s["window"] as? J) ?? [:]
        for k in ["window_id", "pid", "app", "app_id", "title_contains", "class_contains"] where s[k] != nil && m[k] == nil { m[k] = s[k] }
        if m["title_contains"] != nil || m["class_contains"] != nil { return false }
        if let a = m["app"], !isSessionAppID(a) { return false }
        if let a = m["app_id"], !isSessionAppID(a) { return false }
        return m["window_id"] != nil || m["pid"] != nil || isSessionAppID(m["app"]) || isSessionAppID(m["app_id"])
    }

    /// The part of a title that survives a new session: no "Edited" marker, no numbers (document
    /// counters, times, sizes), nothing after a " — " separator.
    static func stableTitle(_ t: String) -> String {
        var s = t
        for sep in [" — ", " – ", " - "] { if let r = s.range(of: sep) { s = String(s[..<r.lowerBound]) } }
        s = s.replacingOccurrences(of: "Edited", with: "")
        s = String(s.map { $0.isNumber ? " " : $0 })
        let words = s.split(separator: " ").filter { w in w.contains { $0.isLetter } }
        return words.joined(separator: " ").trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
    }

    func addLastingTarget(_ step: inout J, _ w: Win) {
        var lasting: J = ["class_contains": w.app]
        let core = Workspace.stableTitle(w.title)
        if core.count >= 3 {
            let c = core.lowercased()
            let same = windowsOnDisplay().filter { $0.app == w.app && $0.title.lowercased().contains(c) }
            if same.count == 1 && same[0].id == w.id { lasting["title_contains"] = core }
        }
        if var o = step["window"] as? J { for (k, v) in lasting { o[k] = v }; step["window"] = o }
        else { for (k, v) in lasting { step[k] = v } }
    }
}
