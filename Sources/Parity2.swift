import Foundation
import AppKit
import ApplicationServices

/// The Linux per-window tools (coordinates relative to the window), the agent's pointer, and
/// workspace_wait_app.
extension Workspace {
    /// Resolve a window, waiting up to timeout_ms for it to appear.
    func waitResolve(_ s: J) throws -> Win {
        let t0 = Date(), limit = Double(min(max(int(s, "timeout_ms") ?? 0, 0), 60000)) / 1000
        while true {
            keepWindowsOnDisplay()
            do { return try resolve(s) } catch {
                if Date().timeIntervalSince(t0) >= limit { throw error }
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
    }

    /// Linux mouse buttons: 1 left, 3 right (2, middle, has no Accessibility or background path here).
    func buttonName(_ s: J) throws -> String {
        if let b = str(s, "button")?.lowercased() { if ["left", "right"].contains(b) { return b }; throw AWError("button must be left or right (1 or 3)") }
        switch int(s, "button") ?? 1 {
        case 1: return "left"
        case 3: return "right"
        default: throw AWError("button must be 1 (left) or 3 (right); the middle button is not supported")
        }
    }

    func windowVariant(_ action: String, _ s: J) throws -> J {
        func active() -> Any { ((try? windowStep("active_window", [:]))?["window"]) ?? NSNull() }
        func rel(_ w: Win, _ kx: String, _ ky: String) throws -> (Double, Double) {
            guard let x = dbl(s, kx), let y = dbl(s, ky) else { throw AWError("needs \(kx) and \(ky) (pixels from the window's top-left)") }
            return (Double(w.frame.minX - origin.x) + x, Double(w.frame.minY - origin.y) + y)
        }
        switch action {
        case "click_window":
            let w = try waitResolve(s)
            let (x, y) = try rel(w, "x", "y")
            let count = min(max(int(s, "count") ?? 1, 1), 3)
            var st: J = ["action": count >= 2 ? "double_click" : "click", "x": x, "y": y, "window_id": w.id]
            if try buttonName(s) == "right" { st["button"] = "right" }
            if let raw = s["raw"] { st["raw"] = raw }
            let r = try step(st, allow: Allow())
            return ["click": r, "window": w.json(origin: origin), "pointer": [Int(x), Int(y)], "active_window": active()]
        case "drag_window":
            let w = try waitResolve(s)
            if try buttonName(s) != "left" { throw AWError("drags use the left button") }
            let (fx, fy) = try rel(w, "from_x", "from_y"), (tx, ty) = try rel(w, "to_x", "to_y")
            _ = try step(["action": "drag", "x": fx, "y": fy, "to_x": tx, "to_y": ty, "window_id": w.id], allow: Allow())
            pointer = CGPoint(x: tx, y: ty)
            return ["dragged": [[Int(fx), Int(fy)], [Int(tx), Int(ty)]], "window": w.json(origin: origin), "pointer": [Int(tx), Int(ty)], "active_window": active()]
        case "scroll_window":
            let w = try waitResolve(s)
            let (x, y) = try rel(w, "x", "y")
            _ = try step(["action": "scroll", "x": x, "y": y, "window_id": w.id, "direction": str(s, "direction") ?? "down", "amount": int(s, "amount") ?? 3], allow: Allow())
            return ["scrolled": str(s, "direction") ?? "down", "amount": int(s, "amount") ?? 3, "window": w.json(origin: origin), "pointer": [Int(x), Int(y)], "active_window": active()]
        case "key_window":
            let w = try waitResolve(s)
            guard let chord = str(s, "key"), !chord.isEmpty else { throw AWError("key_window needs key, e.g. ctrl+s or Return") }
            // xdotool-style chords: modifiers joined by '+', the key last
            var parts = chord.split(separator: "+").map(String.init)
            if chord.hasSuffix("+") { parts.append("+") }
            var key = parts.removeLast()
            var mods = parts.map { m -> String in let l = m.lowercased(); return ["super", "meta", "win", "command"].contains(l) ? "cmd" : l }
            if let extra = str(s, "modifiers") { mods.append(extra) }
            let aliases = ["backspace": "backspace", "page_up": "pageup", "page_down": "pagedown", "prior": "pageup", "next": "pagedown", "kp_enter": "enter"]
            key = aliases[key.lowercased()] ?? key.lowercased().replacingOccurrences(of: "_", with: "")
            _ = try step(["action": "key", "key": key, "modifiers": mods.joined(separator: "+"), "window_id": w.id, "repeat": int(s, "repeat") ?? 1], allow: Allow())
            return ["key": chord, "window": w.json(origin: origin), "active_window": active()]
        case "type_window":
            let w = try waitResolve(s)
            guard let text = str(s, "text") else { throw AWError("type_window needs text") }
            _ = try step(["action": "type", "text": text, "window_id": w.id], allow: Allow())
            return ["typed_chars": text.count, "window": w.json(origin: origin), "active_window": active()]
        case "paste_window":
            let w = try waitResolve(s)
            var st = s
            for k in ["title_contains", "app", "app_id", "pid", "class_contains", "window"] { st.removeValue(forKey: k) }
            st["window_id"] = w.id
            var r = try clipboardStep("paste_text", st)
            if s["key"] != nil { r["note"] = "key is not used: text is inserted without a paste shortcut, so the user's clipboard is never involved" }
            r["window"] = w.json(origin: origin); r["active_window"] = active()
            return r
        case "move_pointer":
            _ = try step(["action": "move", "x": dbl(s, "x") as Any, "y": dbl(s, "y") as Any], allow: Allow())
            return ["pointer": [int(s, "x") ?? 0, int(s, "y") ?? 0], "active_window": active(),
                    "note": "a mouse-moved event went to the app under that point (hover); the user's pointer did not move"]
        case "move_pointer_window":
            let w = try waitResolve(s)
            let (x, y) = try rel(w, "x", "y")
            _ = try step(["action": "move", "x": x, "y": y, "window_id": w.id], allow: Allow())
            return ["pointer": [Int(x), Int(y)], "window": w.json(origin: origin), "active_window": active()]
        case "pointer":
            return ["pointer": pointer.map { [Int($0.x), Int($0.y)] as Any } ?? NSNull(), "coordinates": "workspace pixels",
                    "note": "the agent's pointer: where it last clicked, dragged, scrolled or moved. The user's real pointer is theirs and never enters the workspace."]
        case "resize_window":
            guard let wd = dbl(s, "width"), let ht = dbl(s, "height") else { throw AWError("resize_window needs width and height") }
            let w = try waitResolve(s)
            let r = try step(["action": "move_window", "window_id": w.id, "width": wd, "height": ht], allow: Allow())
            Thread.sleep(forTimeInterval: 0.1)
            var j: J = ["window": refreshed(w.id)]
            if let n = r["note"] { j["note"] = n }
            return j
        default:
            throw AWError("unknown window action \(action)")
        }
    }

    func waitApp(_ s: J) throws -> J {
        guard let a = str(s, "app_id") ?? str(s, "app"), let app = appList().first(where: { $0.appId == a || $0.name == a }) else { throw AWError("no app \(str(s, "app_id") ?? "") in this workspace") }
        let t0 = Date(), limit = Double(min(max(int(s, "timeout_ms") ?? 30000, 0), 600000)) / 1000
        while app.alive && Date().timeIntervalSince(t0) < limit { reap(); if !app.alive { break }; Thread.sleep(forTimeInterval: 0.05) }
        reap()
        var timedOut = false, killed = false
        if app.alive {
            timedOut = true
            if bool(s, "kill_on_timeout") == true {
                app.terminate()
                let tk = Date()
                while app.alive && Date().timeIntervalSince(tk) < 2 { reap(); Thread.sleep(forTimeInterval: 0.03) }
                killed = true
                event("kill_app", ["app_id": app.appId, "reason": "wait_app timeout"])
            }
        }
        var j: J = ["app_id": app.appId, "kind": app.kind, "exited": !app.alive, "timed_out": timedOut, "killed": killed, "exit_code": NSNull(), "signal": NSNull(),
                    "ms": Int(Date().timeIntervalSince(t0) * 1000)]
        if let st = exitStatus(app.pid) { if st & 0x7f == 0 { j["exit_code"] = Int((st >> 8) & 0xff) } else { j["signal"] = Int(st & 0x7f) } }
        if app.ref != nil && !app.alive { j["note"] = "a Mac app has no exit code to report" }
        return j
    }
}
