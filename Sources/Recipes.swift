import Foundation

/// The recipe book: jobs that worked, saved with {{params}} so the next time is one call.
/// Same file format as agent-workspace-windows.
enum Recipes {
    static func dir(_ explicit: String?) -> URL {
        if let e = explicit { return URL(fileURLWithPath: e) }
        if let e = ProcessInfo.processInfo.environment["AGENT_WORKSPACE_RECIPES"] { return URL(fileURLWithPath: e) }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents/agent-recipes")
    }

    static func slug(_ name: String) throws -> String {
        let s = String(name.lowercased().map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "-" }).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        if s.isEmpty || s.count > 80 { throw AWError("recipe name must have 1-80 letters, digits, '-' or '_'") }
        return s
    }

    static func path(_ dir: URL, _ name: String) throws -> URL { dir.appendingPathComponent(try slug(name) + ".json") }

    static func get(_ dir: URL, _ name: String) throws -> J {
        let p = try path(dir, name)
        guard let d = try? Data(contentsOf: p), let j = try? JSONSerialization.jsonObject(with: d) as? J else { throw AWError("no recipe \(name) in \(dir.path)") }
        return j
    }

    static func put(_ dir: URL, _ r: J) throws -> URL {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let p = try path(dir, r["name"] as? String ?? "")
        try JSONSerialization.data(withJSONObject: r, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]).write(to: p, options: .atomic)
        return p
    }

    static func list(_ dir: URL) -> [J] {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.compactMap { f in
            guard let d = try? Data(contentsOf: f), let r = try? JSONSerialization.jsonObject(with: d) as? J else { return nil }
            return ["name": r["name"] ?? "", "use_when": r["use_when"] ?? "", "params": r["params"] ?? [:], "steps": (r["steps"] as? [Any])?.count ?? 0,
                    "runs": r["runs"] ?? 0, "fails": r["fails"] ?? 0, "broken": ((r["fails_in_a_row"] as? Int) ?? 0) >= 2, "last_ok": r["last_ok"] ?? NSNull()]
        }.sorted { ($0["name"] as? String ?? "") < ($1["name"] as? String ?? "") }
    }

    static func fill(_ v: Any, _ params: J) -> Any {
        if let s = v as? String {
            if s.hasPrefix("{{"), s.hasSuffix("}}"), let p = params[String(s.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespaces)] { return p }
            var out = s
            for (k, p) in params { out = out.replacingOccurrences(of: "{{\(k)}}", with: p as? String ?? "\(p)") }
            return out
        }
        if let a = v as? [Any] { return a.map { fill($0, params) } }
        if let o = v as? J { return o.mapValues { fill($0, params) } }
        return v
    }

    static func save(_ dir: URL, args: J, eventSteps: (Int) throws -> [J]) throws -> J {
        guard let name = str(args, "name") else { throw AWError("name is required") }
        var steps = (args["steps"] as? [J]) ?? []
        if steps.isEmpty {
            guard let since = int(args, "from_events_since") else { throw AWError("give steps, or from_events_since") }
            steps = try eventSteps(since)
            if steps.isEmpty { throw AWError("no successful steps after event \(since)") }
        }
        let old = try? get(dir, name)
        if old != nil && !(bool(args, "replace") ?? false) { throw AWError("recipe \(name) exists; pass replace=true to update it (run counts are kept)") }
        var r: J = ["name": name, "use_when": str(args, "use_when") ?? "", "before": str(args, "before") ?? "", "check": str(args, "check") ?? "",
                    "params": args["params"] ?? [:], "steps": steps, "notes": str(args, "notes") ?? "", "updated": now()]
        if let ws = args["window_size"] { r["window_size"] = ws }
        r["runs"] = old?["runs"] ?? 0; r["fails"] = old?["fails"] ?? 0; r["fails_in_a_row"] = 0
        r["last_ok"] = old?["last_ok"] ?? NSNull(); r["created"] = old?["created"] ?? now()
        let p = try put(dir, r)
        return ["saved": p.path, "replaced": old != nil, "steps": steps.count]
    }
}
