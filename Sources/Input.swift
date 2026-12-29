import Foundation
import CoreGraphics
import Carbon.HIToolbox

/// Events go to one process only (postToPid): the user's frontmost app, mouse and keyboard
/// are not touched.
enum Input {
    static let keycodes: [String: Int] = [
        "a": kVK_ANSI_A, "b": kVK_ANSI_B, "c": kVK_ANSI_C, "d": kVK_ANSI_D, "e": kVK_ANSI_E, "f": kVK_ANSI_F, "g": kVK_ANSI_G,
        "h": kVK_ANSI_H, "i": kVK_ANSI_I, "j": kVK_ANSI_J, "k": kVK_ANSI_K, "l": kVK_ANSI_L, "m": kVK_ANSI_M, "n": kVK_ANSI_N,
        "o": kVK_ANSI_O, "p": kVK_ANSI_P, "q": kVK_ANSI_Q, "r": kVK_ANSI_R, "s": kVK_ANSI_S, "t": kVK_ANSI_T, "u": kVK_ANSI_U,
        "v": kVK_ANSI_V, "w": kVK_ANSI_W, "x": kVK_ANSI_X, "y": kVK_ANSI_Y, "z": kVK_ANSI_Z,
        "0": kVK_ANSI_0, "1": kVK_ANSI_1, "2": kVK_ANSI_2, "3": kVK_ANSI_3, "4": kVK_ANSI_4, "5": kVK_ANSI_5, "6": kVK_ANSI_6,
        "7": kVK_ANSI_7, "8": kVK_ANSI_8, "9": kVK_ANSI_9,
        "enter": kVK_Return, "return": kVK_Return, "tab": kVK_Tab, "space": kVK_Space, "esc": kVK_Escape, "escape": kVK_Escape,
        "backspace": kVK_Delete, "delete": kVK_ForwardDelete, "left": kVK_LeftArrow, "right": kVK_RightArrow, "up": kVK_UpArrow,
        "down": kVK_DownArrow, "home": kVK_Home, "end": kVK_End, "pageup": kVK_PageUp, "pagedown": kVK_PageDown,
        "-": kVK_ANSI_Minus, "=": kVK_ANSI_Equal, ",": kVK_ANSI_Comma, ".": kVK_ANSI_Period, "/": kVK_ANSI_Slash,
        "f1": kVK_F1, "f2": kVK_F2, "f3": kVK_F3, "f4": kVK_F4, "f5": kVK_F5, "f6": kVK_F6, "f7": kVK_F7, "f8": kVK_F8,
        "f9": kVK_F9, "f10": kVK_F10, "f11": kVK_F11, "f12": kVK_F12,
    ]

    static func flags(_ mods: String?) throws -> CGEventFlags {
        var f: CGEventFlags = []
        for m in (mods ?? "").lowercased().split(whereSeparator: { $0 == "+" || $0 == "," || $0 == " " }) {
            switch m {
            case "cmd", "command", "meta", "win": f.insert(.maskCommand)
            case "ctrl", "control": f.insert(.maskControl)
            case "alt", "option", "opt": f.insert(.maskAlternate)
            case "shift": f.insert(.maskShift)
            case "fn": f.insert(.maskSecondaryFn)
            default: throw AWError("unknown modifier \(m)")
            }
        }
        return f
    }

    static func key(pid: pid_t, name: String, mods: String?, repeatCount: Int = 1) throws {
        guard let code = keycodes[name.lowercased()] else { throw AWError("unknown key \(name)") }
        let f = try flags(mods)
        for _ in 0..<min(max(1, repeatCount), 100) {
            let dn = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: true)!
            dn.flags = f
            dn.postToPid(pid)
            let up = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: false)!
            up.flags = f
            up.postToPid(pid)
            usleep(4000)
        }
    }

    /// What each key press carries. Short plain text goes one character per press: an app that reads
    /// keys (Calculator) takes only the first of several. Long text, and text with line breaks or
    /// tabs, goes up to 16 units per press: that is fast, and a break inside a press is text, while
    /// a break alone would be the Return key and could send a form.
    static func presses(_ text: String) -> [[UInt16]] {
        let control = { (c: Character) in c.unicodeScalars.contains { $0.value < 32 || $0.value == 127 } }
        if text.count <= 200 && !text.contains(where: control) { return text.map { Array(String($0).utf16) } }
        var out: [[Character]] = [], units = 0
        for ch in text {
            let n = String(ch).utf16.count
            if out.isEmpty || units + n > 16 { out.append([]); units = 0 }
            out[out.count - 1].append(ch); units += n
        }
        // a press of nothing but breaks takes a character from the one before
        for i in out.indices.dropFirst() where out[i].allSatisfy(control) && out[i - 1].count > 1 { out[i].insert(out[i - 1].removeLast(), at: 0) }
        return out.map { Array(String($0).utf16) }
    }

    static func type(pid: pid_t, text: String) {
        for var c in presses(text) {
            let dn = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true)!
            dn.keyboardSetUnicodeString(stringLength: c.count, unicodeString: &c)
            dn.postToPid(pid)
            let up = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false)!
            up.keyboardSetUnicodeString(stringLength: c.count, unicodeString: &c)
            up.postToPid(pid)
            usleep(3000)
        }
    }

    static func click(pid: pid_t, at p: CGPoint, button: String = "left", count: Int = 1) {
        let (down, up, b): (CGEventType, CGEventType, CGMouseButton) = button == "right" ? (.rightMouseDown, .rightMouseUp, .right) : (.leftMouseDown, .leftMouseUp, .left)
        CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: b)?.postToPid(pid)
        for i in 1...min(max(1, count), 3) {
            let d = CGEvent(mouseEventSource: nil, mouseType: down, mouseCursorPosition: p, mouseButton: b)!
            d.setIntegerValueField(.mouseEventClickState, value: Int64(i))
            d.postToPid(pid)
            usleep(15000)
            let u = CGEvent(mouseEventSource: nil, mouseType: up, mouseCursorPosition: p, mouseButton: b)!
            u.setIntegerValueField(.mouseEventClickState, value: Int64(i))
            u.postToPid(pid)
            usleep(15000)
        }
    }

    static func drag(pid: pid_t, from a: CGPoint, to b: CGPoint, steps: Int = 12) {
        CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: a, mouseButton: .left)?.postToPid(pid)
        let steps = min(max(1, steps), 200)
        for i in 1...steps {
            let t = CGFloat(i) / CGFloat(steps)
            let p = CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
            CGEvent(mouseEventSource: nil, mouseType: .leftMouseDragged, mouseCursorPosition: p, mouseButton: .left)?.postToPid(pid)
            usleep(8000)
        }
        CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: b, mouseButton: .left)?.postToPid(pid)
    }

    static func scroll(pid: pid_t, at p: CGPoint, lines: Int, horizontal: Int = 0) {
        CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)?.postToPid(pid)
        CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: Int32(min(max(lines, -200), 200)), wheel2: Int32(min(max(horizontal, -200), 200)), wheel3: 0)?.postToPid(pid)
    }
}
