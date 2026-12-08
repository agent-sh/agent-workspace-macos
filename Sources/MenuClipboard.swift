import Foundation
import ApplicationServices

/// The menu step must not reach the user's pasteboard. Copy, Cut and Paste items (found by their
/// key equivalent, Cmd+C/X/V, which holds in every language, or by title) are routed through the
/// workspace clipboard; other items that write the pasteboard ("Copy Link", "Copy Style",
/// "Copy as ...") are refused unless the step says allow_system_clipboard=true.
extension Workspace {
    enum MenuClip { case none, route(ClipKey), refuse(String) }

    static func menuClipboardKind(_ item: AXUIElement) -> MenuClip {
        let title = AX.s(item, kAXTitleAttribute)
        let t = title.lowercased().replacingOccurrences(of: "…", with: "").replacingOccurrences(of: "...", with: "").trimmingCharacters(in: .whitespaces)
        let ch = ((AX.attr(item, "AXMenuItemCmdChar") as? String) ?? "").lowercased()
        // AXMenuItemCmdModifiers: 0 = Command alone; bit 1 shift, 2 option, 4 control, 8 no Command
        let mods = (AX.attr(item, "AXMenuItemCmdModifiers") as? NSNumber)?.intValue ?? -1
        let withCommand = mods >= 0 && mods & 8 == 0
        if withCommand && mods == 0 {
            if ch == "c" { return .route(.copy) }
            if ch == "x" { return .route(.cut) }
            if ch == "v" { return .route(.paste) }
        }
        // Paste and Match Style (shift-option-cmd-V) and other Cmd+V variants still insert text
        if withCommand && ch == "v" && mods & 4 == 0 { return .route(.paste) }
        switch t {
        case "copy": return .route(.copy)
        case "cut": return .route(.cut)
        case "paste", "paste and match style", "paste special", "paste and preserve formatting": return .route(.paste)
        default: break
        }
        if t.hasPrefix("copy") || t.hasPrefix("cut ") || t.contains(" copy") || t.hasPrefix("paste") || t.contains("to clipboard") || t.contains("to pasteboard")
            || (withCommand && ["c", "x", "v"].contains(ch)) {
            return .refuse(title)
        }
        return .none
    }
}
