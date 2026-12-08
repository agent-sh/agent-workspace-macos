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

/// posix_spawn_file_actions_addchdir_np, present since macOS 10.15. The SDK marks it deprecated
/// in favour of posix_spawn_file_actions_addchdir, which exists only from macOS 26; declaring the
/// symbol here keeps one binary working on macOS 14 and later without a warning.
@_silgen_name("posix_spawn_file_actions_addchdir_np")
func spawnChdir(_ fa: UnsafeMutablePointer<posix_spawn_file_actions_t?>, _ path: UnsafePointer<CChar>) -> Int32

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
    // one level down (/Applications/Setapp, /Applications/Microsoft Office, ...) and CoreServices
    let fm = FileManager.default
    for root in ["/Applications", NSHomeDirectory() + "/Applications"] {
        for sub in ((try? fm.contentsOfDirectory(atPath: root)) ?? []).sorted() where !sub.hasSuffix(".app") && !sub.hasPrefix(".") {
            let u = URL(fileURLWithPath: root).appendingPathComponent(sub).appendingPathComponent(name)
            if fm.fileExists(atPath: u.path) { return u }
        }
    }
    let core = URL(fileURLWithPath: "/System/Library/CoreServices/Applications").appendingPathComponent(name)
    if fm.fileExists(atPath: core.path) { return core }
    // a bundle id given as the app ("com.apple.TextEdit")
    if target.contains("."), !target.contains(" "), let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: target) { return u.standardizedFileURL }
    // anywhere else Spotlight knows an app by that file name
    if !name.contains("\"") && !name.contains("\\") && !name.contains("'") {
        let (code, out) = run(["/usr/bin/mdfind", "kMDItemContentType == 'com.apple.application-bundle' && kMDItemFSName == '\(name)'c"], timeout: 5)
        if code == 0, let first = out.split(separator: "\n").map(String.init).filter({ $0.hasPrefix("/") && $0.hasSuffix(".app") }).sorted(by: { $0.count < $1.count }).first {
            return URL(fileURLWithPath: first).standardizedFileURL
        }
    }
    return nil
}
