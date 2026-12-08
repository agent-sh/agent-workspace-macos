import Foundation
import ApplicationServices
import CoreGraphics

/// Accessibility (AX) reads and actions. On macOS these are fast for background apps too.
enum AX {
    static func attr(_ e: AXUIElement, _ a: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, a as CFString, &v) == .success ? v : nil
    }
    static func s(_ e: AXUIElement, _ a: String) -> String { (attr(e, a) as? String) ?? "" }
    static func children(_ e: AXUIElement) -> [AXUIElement] { (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] }
    static func frame(_ e: AXUIElement) -> CGRect {
        var p = CGPoint.zero, z = CGSize.zero
        if let v = attr(e, kAXPositionAttribute) { AXValueGetValue(v as! AXValue, .cgPoint, &p) }
        if let v = attr(e, kAXSizeAttribute) { AXValueGetValue(v as! AXValue, .cgSize, &z) }
        return CGRect(origin: p, size: z)
    }
    static func name(_ e: AXUIElement) -> String {
        let t = s(e, kAXTitleAttribute)
        if !t.isEmpty { return t }
        let d = s(e, kAXDescriptionAttribute)
        if !d.isEmpty { return d }
        if s(e, kAXRoleAttribute) == "AXStaticText" { return s(e, kAXValueAttribute) }
        return s(e, "AXLabel")
    }
    static func actions(_ e: AXUIElement) -> [String] {
        var a: CFArray?
        AXUIElementCopyActionNames(e, &a)
        return (a as? [String]) ?? []
    }

    static func node(_ e: AXUIElement, depth: Int, origin: CGPoint) -> J {
        let f = frame(e)
        var j: J = ["role": s(e, kAXRoleAttribute), "name": name(e), "depth": depth,
                    "x": Int(f.minX - origin.x), "y": Int(f.minY - origin.y), "width": Int(f.width), "height": Int(f.height)]
        let sub = s(e, kAXSubroleAttribute); if !sub.isEmpty { j["subrole"] = sub }
        let ident = s(e, kAXIdentifierAttribute); if !ident.isEmpty { j["identifier"] = ident }
        if let v = attr(e, kAXValueAttribute) as? String, !v.isEmpty, j["name"] as? String != v { j["value"] = String(v.prefix(200)) }
        if let en = attr(e, kAXEnabledAttribute) as? Bool, !en { j["enabled"] = false }
        return j
    }

    static let interesting: Set<String> = ["AXButton", "AXTextField", "AXTextArea", "AXCheckBox", "AXRadioButton", "AXPopUpButton",
        "AXMenuButton", "AXComboBox", "AXMenuItem", "AXMenuBarItem", "AXTab", "AXTabGroup", "AXLink", "AXCell", "AXRow",
        "AXSlider", "AXIncrementor", "AXSearchField", "AXDisclosureTriangle", "AXStaticText", "AXImage", "AXWindow", "AXSheet", "AXToolbar"]

    /// Breadth-first walk, bounded.
    static func walk(_ root: AXUIElement, maxDepth: Int, maxNodes: Int, visit: (AXUIElement, Int) -> Bool) {
        var q: [(AXUIElement, Int)] = [(root, 0)]
        var seen = 0
        var i = 0
        while i < q.count {
            let (e, d) = q[i]; i += 1
            seen += 1
            if !visit(e, d) || seen >= maxNodes { return }
            if d < maxDepth { for c in children(e) { q.append((c, d + 1)) } }
        }
    }

    struct Selector {
        var name: String?, nameContains: String?, role: String?, identifier: String?, value: String?, index: Int
        init(_ j: J) {
            name = str(j, "name"); nameContains = str(j, "name_contains"); identifier = str(j, "identifier") ?? str(j, "automation_id")
            value = str(j, "value_equals")
            var r = str(j, "role") ?? str(j, "control_type")
            if let rr = r, !rr.hasPrefix("AX") { r = "AX" + rr.prefix(1).uppercased() + rr.dropFirst() }
            role = r
            index = min(max(int(j, "index") ?? 0, 0), 5000)
        }
        var empty: Bool { name == nil && nameContains == nil && role == nil && identifier == nil && value == nil }
        func matches(_ e: AXUIElement) -> Bool {
            let n = AX.name(e).lowercased()
            if let x = name, n != x.lowercased() { return false }
            if let x = nameContains, !n.contains(x.lowercased()) { return false }
            if let x = role, AX.s(e, kAXRoleAttribute).lowercased() != x.lowercased() { return false }
            if let x = identifier, AX.s(e, kAXIdentifierAttribute) != x { return false }
            if let x = value, (AX.attr(e, kAXValueAttribute) as? String) != x { return false }
            return true
        }
    }

    static func find(_ root: AXUIElement, _ sel: Selector, maxDepth: Int = 40, maxNodes: Int = 8000) -> [AXUIElement] {
        var out: [AXUIElement] = []
        walk(root, maxDepth: maxDepth, maxNodes: maxNodes) { e, _ in
            if sel.matches(e) { out.append(e) }
            return out.count <= sel.index + 25
        }
        return out
    }

    static func pick(_ root: AXUIElement, _ sel: Selector) throws -> AXUIElement {
        if sel.empty { throw AWError("give name, name_contains, role, identifier or value_equals") }
        let f = find(root, sel)
        guard sel.index < f.count else { throw AWError("no element matches (found \(f.count))") }
        return f[sel.index]
    }

    static func press(_ e: AXUIElement) throws -> String {
        let acts = actions(e)
        for a in [kAXPressAction, kAXConfirmAction, kAXPickAction, kAXShowMenuAction, kAXIncrementAction] where acts.contains(a) {
            let r = AXUIElementPerformAction(e, a as CFString)
            if r == .success { return a }
            throw AWError("\(a) failed: \(r.rawValue)")
        }
        throw AWError("element has no press action (actions: \(acts)); click its centre instead")
    }

    static func setValue(_ e: AXUIElement, _ v: String) throws {
        let r = AXUIElementSetAttributeValue(e, kAXValueAttribute as CFString, v as CFString)
        if r != .success { throw AWError("could not set the value (\(r.rawValue)); focus it and type") }
    }
}
