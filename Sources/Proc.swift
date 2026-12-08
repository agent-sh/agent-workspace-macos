import Foundation
import AppKit
import Darwin

enum Proc {
    /// Process start time (seconds since epoch * 1e6 + usec); 0 if the process is gone.
    static func startTime(_ pid: pid_t) -> UInt64 {
        var info = proc_bsdinfo()
        let n = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size))
        if n != Int32(MemoryLayout<proc_bsdinfo>.size) { return 0 }
        return UInt64(info.pbi_start_tvsec) * 1_000_000 + UInt64(info.pbi_start_tvusec)
    }

    /// Running (not a zombie) and still the process that started at startTime.
    static func running(_ pid: pid_t, startTime: UInt64) -> Bool {
        var info = proc_bsdinfo()
        let n = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size))
        if n != Int32(MemoryLayout<proc_bsdinfo>.size) { return false }
        if info.pbi_status == 5 { return false } // SZOMB
        return UInt64(info.pbi_start_tvsec) * 1_000_000 + UInt64(info.pbi_start_tvusec) == startTime
    }
}

/// An app bundle from a name ("TextEdit"), a path, or a bundle id. Paths are normalised, so
/// ".." cannot smuggle another app past the allowlist.
func appURL(target: String, bundleID: String?) -> URL? {
    if let b = bundleID { return NSWorkspace.shared.urlForApplication(withBundleIdentifier: b)?.standardizedFileURL }
    if target.hasPrefix("/") {
        let u = URL(fileURLWithPath: target).standardizedFileURL.resolvingSymlinksInPath()
        return FileManager.default.fileExists(atPath: u.path) ? u : nil
    }
    let name = target.hasSuffix(".app") ? target : target + ".app"
    if name.contains("/") { return nil }
    for dir in ["/Applications", "/System/Applications", "/System/Applications/Utilities", "/Applications/Utilities", NSHomeDirectory() + "/Applications"] {
        let u = URL(fileURLWithPath: dir).appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: u.path) { return u }
    }
    if let p = NSWorkspace.shared.fullPath(forApplication: target) { return URL(fileURLWithPath: p) }
    return nil
}
