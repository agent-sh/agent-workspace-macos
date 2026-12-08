import Foundation

/// Spawn-time app allowlist. Entries are bundle ids (com.apple.TextEdit) or app names
/// (TextEdit), matched exactly against the resolved app. A configured file that cannot be read
/// allows nothing.
struct Allow {
    var configured = false
    var path: String?
    var entries: [String] = []
    var broken = false

    static func load() -> Allow {
        guard let p = ProcessInfo.processInfo.environment["AGENT_WORKSPACE_PERMISSIONS"], !p.isEmpty else { return Allow() }
        var a = Allow(configured: true, path: p)
        if let d = try? Data(contentsOf: URL(fileURLWithPath: p)), let j = try? JSONSerialization.jsonObject(with: d) as? J, let apps = j["apps"] as? [String] {
            a.entries = apps.map { $0.lowercased() }
        } else {
            a.broken = true
        }
        return a
    }

    func check(bundle: Bundle, url: URL) throws {
        if !configured { return }
        if broken { throw AWError("the permissions file \(path ?? "") could not be read, so no app may be launched") }
        if entries.isEmpty { return }
        let names = [bundle.bundleIdentifier, bundle.object(forInfoDictionaryKey: "CFBundleName") as? String, url.deletingPathExtension().lastPathComponent]
            .compactMap { $0?.lowercased() }
        if !names.contains(where: { entries.contains($0) }) {
            throw AWError("\(url.lastPathComponent) is not in the app allowlist \(entries)")
        }
    }

    /// Commands for workspace_run_app: with a populated allowlist, only listed command names
    /// (or full paths) run.
    func checkCommand(_ path: String) throws {
        if !configured { return }
        if broken { throw AWError("the permissions file \(self.path ?? "") could not be read, so no command may run") }
        if entries.isEmpty { return }
        let base = URL(fileURLWithPath: path).lastPathComponent
        if !entries.contains(path.lowercased()) && !entries.contains(base.lowercased()) {
            throw AWError("command \(base) is not in the app allowlist \(entries)")
        }
    }

    var json: J { ["configured": configured, "path": nn(path), "apps": entries, "unreadable": broken] }
}
