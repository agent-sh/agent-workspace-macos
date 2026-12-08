import Foundation
import AppKit
import ApplicationServices

/// Cmd+C, Cmd+X and Cmd+V never reach the app as keys: the Mac pasteboard belongs to the user.
/// They work on the workspace clipboard instead: copy and cut read the selection, cut deletes
/// it, paste inserts the workspace clipboard. When the selection cannot be read nothing is sent.
extension Workspace {
    enum ClipKey { case copy, cut, paste }

    static func clipKey(_ key: String, _ mods: String?) -> ClipKey? {
        let set = Set((mods ?? "").lowercased().split(whereSeparator: { $0 == "+" || $0 == "," || $0 == " " }).map { m -> String in
            switch m { case "command", "meta", "win", "super": return "cmd"; case "option", "opt": return "alt"; case "control": return "ctrl"; default: return String(m) }
        })
        guard set.contains("cmd"), !set.contains("ctrl") else { return nil }
        switch key.lowercased() {
        case "c" where set == ["cmd"]: return .copy
        case "x" where set == ["cmd"]: return .cut
        case "v" where set.isSubset(of: ["cmd", "shift", "alt"]): return .paste   // also Paste and Match Style
        default: return nil
        }
    }

    func clipboardKey(_ kind: ClipKey, _ w: Win, _ s: J) throws -> J {
        let label = kind == .copy ? "cmd+c" : kind == .cut ? "cmd+x" : "cmd+v"
        var base: J = ["key": label, "app": w.app, "route": "workspace_clipboard", "user_clipboard": "untouched"]
        if kind == .paste {
            guard let text = clipboard else { throw AWError("\(label): the workspace clipboard is empty (copy something first, or workspace_set_clipboard); nothing was sent") }
            var p: J = ["window_id": w.id]
            for k in ["name", "name_contains", "role", "identifier", "index", "value_equals"] where s[k] != nil { p[k] = s[k] }
            let r = try clipboardStep("paste_text", p)
            base["via"] = r["via"] ?? ""; base["chars"] = text.count
            return base
        }
        let cut = kind == .cut
        // the workspace browser: the page's own selection, through DevTools
        lock.lock(); let isBrowser = browsers.values.contains { $0.pid == w.pid }; lock.unlock()
        if isBrowser {
            lock.lock(); let appId = browsers.values.first { $0.pid == w.pid }!.appId; lock.unlock()
            let (c, _, _) = try cdp(["app_id": appId], timeout: 10)
            let js = """
            (() => {
              const cut = \(cut ? "true" : "false");
              const el = document.activeElement;
              // the size cap is checked before anything is deleted
              const big = (t) => new TextEncoder().encode(t).length > 65536;
              if (el && (el.tagName === "INPUT" || el.tagName === "TEXTAREA") && typeof el.selectionStart === "number" && el.selectionStart !== el.selectionEnd) {
                if (el.type === "password") throw new Error("the selection is in a password field");
                const a = el.selectionStart, b = el.selectionEnd, t = el.value.slice(a, b);
                if (big(t)) throw new Error("the selection is over 64 KiB; nothing was copied or cut");
                if (cut) {
                  if (el.readOnly || el.disabled) throw new Error("the field is read-only, so nothing can be cut");
                  el.setRangeText("", a, b, "end");
                  el.dispatchEvent(new InputEvent("input", { bubbles: true, inputType: "deleteByCut" }));
                }
                return { text: t, where: "input" };
              }
              const sel = window.getSelection();
              const t = sel ? sel.toString() : "";
              if (!t) return { text: "", where: "none" };
              if (big(t)) throw new Error("the selection is over 64 KiB; nothing was copied or cut");
              if (cut) {
                if (!(el && el.isContentEditable)) throw new Error("the selection is not in an editable field, so nothing can be cut");
                document.execCommand("delete");
              }
              return { text: t, where: el && el.isContentEditable ? "editable" : "page" };
            })()
            """
            guard let r = try c.eval(js, timeout: 10) as? J, let t = r["text"] as? String, !t.isEmpty else {
                throw AWError("\(label): nothing is selected in the page; nothing was sent")
            }
            if t.utf8.count > 65536 { throw AWError("\(label): the selection is over 64 KiB") }
            clipboard = t
            base["via"] = "devtools_selection"; base["where"] = r["where"] ?? ""; base["chars"] = t.count
            return base
        }
        // other apps: the focused text control's selection, through Accessibility
        var el: AXUIElement?
        let sel = AX.Selector(s)
        if !sel.empty, let ax = axWindow(pid: w.pid, id: w.id) { el = try AX.pick(ax, sel) }
        if el == nil, let f = AX.attr(AXUIElementCreateApplication(w.pid), kAXFocusedUIElementAttribute) { el = (f as! AXUIElement) }
        if el == nil, let ax = axWindow(pid: w.pid, id: w.id) {
            for role in ["AXTextArea", "AXTextField", "AXSearchField", "AXComboBox"] {
                if let e = AX.find(ax, AX.Selector(["role": role])).first(where: { !((AX.attr($0, kAXSelectedTextAttribute) as? String) ?? "").isEmpty }) { el = e; break }
            }
        }
        guard let e = el, let t = AX.attr(e, kAXSelectedTextAttribute) as? String, !t.isEmpty else {
            throw AWError("\(label): no selected text could be read from \(w.app) through Accessibility; nothing was sent")
        }
        if t.utf8.count > 65536 { throw AWError("\(label): the selection is over 64 KiB") }
        if cut {
            guard Workspace.textSettable(e) else { throw AWError("cmd+x: the selection in \(w.app) cannot be changed through Accessibility; nothing was cut or copied") }
            let before = AX.attr(e, kAXValueAttribute) as? String
            guard AXUIElementSetAttributeValue(e, kAXSelectedTextAttribute as CFString, "" as CFString) == .success,
                  before == nil || (AX.attr(e, kAXValueAttribute) as? String) != before else {
                throw AWError("cmd+x: \(w.app) did not delete the selection; nothing was cut or copied")
            }
        }
        clipboard = t
        base["via"] = "ax_selected_text"; base["chars"] = t.count; base["element"] = AX.node(e, depth: 0, origin: origin)
        return base
    }
}
