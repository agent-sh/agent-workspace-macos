import Foundation
import AppKit
import Darwin

/// Process lookup from the kernel's list (works in a daemon without AppKit's app list).
enum Proc {
    static func pids(executable: String) -> [pid_t] {
        let n = proc_listallpids(nil, 0)
        var buf = [pid_t](repeating: 0, count: Int(n) + 64)
        let got = buf.withUnsafeMutableBufferPointer { proc_listallpids($0.baseAddress, Int32($0.count * MemoryLayout<pid_t>.size)) }
        var out: [pid_t] = []
        var path = [CChar](repeating: 0, count: 4096)
        for p in buf.prefix(Int(got)) where p > 0 {
            if proc_pidpath(p, &path, UInt32(path.count)) > 0, String(cString: path) == executable { out.append(p) }
        }
        return out
    }
}

/// The executable inside an app bundle, from a name ("TextEdit"), a path, or a bundle id.
func appExecutable(target: String, bundleID: String?) -> String? {
    var url: URL?
    if let b = bundleID { url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: b) }
    else if target.hasPrefix("/") { url = URL(fileURLWithPath: target) }
    else {
        let name = target.hasSuffix(".app") ? target : target + ".app"
        for dir in ["/Applications", "/System/Applications", "/System/Applications/Utilities", "/Applications/Utilities", NSHomeDirectory() + "/Applications"] {
            let u = URL(fileURLWithPath: dir).appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: u.path) { url = u; break }
        }
        if url == nil, let p = NSWorkspace.shared.fullPath(forApplication: target) { url = URL(fileURLWithPath: p) }
    }
    guard let u = url, let b = Bundle(url: u) else { return nil }
    return b.executableURL?.resolvingSymlinksInPath().path
}
