import Foundation
import AppKit

/// A Chrome or Chromium instance the workspace started: its own --user-data-dir and a loopback
/// DevTools port. The user's own browser and profiles are never used.
struct BrowserInfo {
    let appId: String
    let pid: pid_t
    let userDataDir: String
    let disposable: Bool
    let browser: String
    var json: J { ["app_id": appId, "pid": Int(pid), "user_data_dir": userDataDir, "disposable": disposable, "browser": browser] }
}

/// Chrome DevTools Protocol over a WebSocket (Foundation's URLSessionWebSocketTask; no
/// packages). Calls are synchronous: the daemon handles one request at a time.
enum CDP {
    static func http(_ url: String, timeout: Double) throws -> Any {
        guard let u = URL(string: url) else { throw AWError("bad DevTools URL \(url)") }
        let req = URLRequest(url: u, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        let sem = DispatchSemaphore(value: 0)
        var out: Data?, err: Error?
        URLSession.shared.dataTask(with: req) { d, _, e in out = d; err = e; sem.signal() }.resume()
        if sem.wait(timeout: .now() + timeout + 0.5) == .timedOut { throw AWError("DevTools did not answer within \(Int(timeout * 1000)) ms") }
        if let e = err { throw AWError("DevTools: \(e.localizedDescription)") }
        guard let d = out, let j = try? JSONSerialization.jsonObject(with: d) else { throw AWError("DevTools answered with something that is not JSON") }
        return j
    }
}

final class CDPSession {
    let task: URLSessionWebSocketTask
    var nextId = 0

    init(_ wsURL: String) throws {
        // Only a loopback endpoint: the browser was started with --remote-debugging-address=127.0.0.1.
        guard let u = URL(string: wsURL), ["127.0.0.1", "localhost"].contains(u.host ?? "") else { throw AWError("DevTools endpoint is not loopback: \(wsURL)") }
        task = URLSession.shared.webSocketTask(with: u)
        task.maximumMessageSize = 64 << 20
        task.resume()
    }
    deinit { task.cancel(with: .normalClosure, reason: nil) }

    func call(_ method: String, _ params: J = [:], timeout: Double) throws -> J {
        nextId += 1
        let id = nextId
        let sem = DispatchSemaphore(value: 0)
        var sendErr: Error?
        task.send(.string(toJSON(["id": id, "method": method, "params": params]))) { e in sendErr = e; sem.signal() }
        if sem.wait(timeout: .now() + timeout) == .timedOut { task.cancel(); throw AWError("DevTools \(method): send timed out") }
        if let e = sendErr { throw AWError("DevTools \(method): \(e.localizedDescription)") }
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            let left = deadline.timeIntervalSinceNow
            if left <= 0 { task.cancel(); throw AWError("DevTools \(method) timed out after \(Int(timeout * 1000)) ms") }
            let s2 = DispatchSemaphore(value: 0)
            var got: Result<URLSessionWebSocketTask.Message, Error>?
            task.receive { r in got = r; s2.signal() }
            if s2.wait(timeout: .now() + left) == .timedOut { task.cancel(); throw AWError("DevTools \(method) timed out after \(Int(timeout * 1000)) ms") }
            guard let r = got else { continue }
            let msg: URLSessionWebSocketTask.Message
            switch r {
            case .failure(let e): throw AWError("DevTools \(method): \(e.localizedDescription)")
            case .success(let m): msg = m
            }
            var text = ""
            switch msg {
            case .string(let s): text = s
            case .data(let d): text = String(data: d, encoding: .utf8) ?? ""
            @unknown default: continue
            }
            // events (no id) and answers to other calls are skipped
            guard let j = fromJSON(text) as? J, int(j, "id") == id else { continue }
            if let e = j["error"] as? J { throw AWError("DevTools \(method): \(e["message"] ?? toJSON(e))") }
            return (j["result"] as? J) ?? [:]
        }
    }

    /// Runtime.evaluate with the value returned as JSON; a thrown page error becomes an error.
    func eval(_ expr: String, timeout: Double) throws -> Any {
        let r = try call("Runtime.evaluate", ["expression": expr, "returnByValue": true, "awaitPromise": true, "userGesture": true], timeout: timeout)
        if let ex = r["exceptionDetails"] as? J {
            let d = ((ex["exception"] as? J)?["description"] as? String) ?? (ex["text"] as? String) ?? "exception"
            throw AWError("page script failed: \(d.split(separator: "\n").first.map(String.init) ?? d)")
        }
        return ((r["result"] as? J)?["value"]) ?? NSNull()
    }
}

enum BrowserJS {
    static func lit(_ s: String?) -> String { s.map { toJSON([$0]).dropFirst().dropLast().description } ?? "null" }

    static func snapshot(_ maxText: Int) -> String {
        """
        (() => {
          const maxText = \(maxText);
          const clean = (v) => String(v || "").replace(/\\s+/g, " ").trim();
          const visible = (el) => { const r = el.getBoundingClientRect(); const st = getComputedStyle(el); return r.width > 0 && r.height > 0 && st.visibility !== "hidden" && st.display !== "none"; };
          const raw = document.body ? String(document.body.innerText || "") : "";
          const cut = (s, n) => { let r = String(s).slice(0, n); const c = r.charCodeAt(r.length - 1); if (c >= 0xD800 && c <= 0xDBFF) r = r.slice(0, -1); return r; };
          const unique = (sel) => { try { const m = document.querySelectorAll(sel); return m.length === 1 ? m[0] : null; } catch (_) { return null; } };
          // a selector that matches this element and nothing else: id or attribute when unique,
          // else a child path from the nearest uniquely-id'd ancestor (or :root)
          const selectorOf = (el) => {
            const tag = el.tagName.toLowerCase();
            const cands = [];
            if (el.id) cands.push("#" + CSS.escape(el.id));
            for (const a of ["name", "placeholder", "aria-label"]) { const v = el.getAttribute(a); if (v) cands.push(tag + "[" + a + "=" + JSON.stringify(v) + "]"); }
            for (const c of cands) if (unique(c) === el) return c;
            const parts = [];
            let cur = el;
            while (cur && cur.nodeType === 1 && cur !== document.documentElement) {
              if (cur !== el && cur.id && unique("#" + CSS.escape(cur.id)) === cur) { parts.unshift("#" + CSS.escape(cur.id)); break; }
              const p = cur.parentElement;
              const same = p ? Array.from(p.children).filter((x) => x.tagName === cur.tagName) : [cur];
              parts.unshift(same.length > 1 ? cur.tagName.toLowerCase() + ":nth-of-type(" + (same.indexOf(cur) + 1) + ")" : cur.tagName.toLowerCase());
              cur = p;
            }
            if (!parts.length || !parts[0].startsWith("#")) parts.unshift(":root");
            const path = parts.join(" > ");
            return unique(path) === el ? path : null;
          };
          return {
            title: String(document.title || ""),
            url: String(location.href || ""),
            text: cut(raw, maxText),
            text_chars: raw.length,
            text_truncated: raw.length > maxText,
            headings: Array.from(document.querySelectorAll("h1,h2,h3")).map((e) => clean(e.innerText || e.textContent)).filter(Boolean).slice(0, 40),
            links: Array.from(document.querySelectorAll("a[href]")).filter(visible)
              .map((a) => ({ text: clean(a.innerText || a.getAttribute("aria-label") || a.title || ""), href: String(a.href || "") }))
              .filter((l) => l.text || l.href).slice(0, 80),
            inputs: Array.from(document.querySelectorAll("input:not([type=hidden]),textarea,select,[contenteditable=''],[contenteditable='true']")).filter(visible).slice(0, 60)
              .map((el) => ({
                tag: el.tagName.toLowerCase(),
                type: el.getAttribute("type") || null,
                name: el.getAttribute("name") || null,
                label: clean((el.labels && el.labels[0] && el.labels[0].innerText) || el.getAttribute("aria-label") || el.getAttribute("placeholder") || el.title || "") || null,
                value: el.type === "password" ? (el.value ? "(hidden)" : "") : cut(el.value === undefined ? (el.innerText || "") : el.value, 200),
                selector: selectorOf(el),
                focused: document.activeElement === el
              })),
            buttons: Array.from(document.querySelectorAll("button,[role=button],input[type=submit],input[type=button]")).filter(visible)
              .map((b) => clean(b.innerText || b.value || b.getAttribute("aria-label") || b.title || "")).filter(Boolean).slice(0, 40)
          };
        })()
        """
    }

    /// Product/search result cards, ported from agent-workspace-linux.
    static func searchResults(_ maxResults: Int, minVram: Int?) -> String {
        """
        (() => {
          const maxResults = \(maxResults);
          const minVramGb = \(minVram.map(String.init) ?? "null");
          const clean = (v) => String(v || "").replace(/\\s+/g, " ").trim();
          const linesOf = (el) => Array.from(new Set(String(el.innerText || "").split(/\\n+/).map(clean).filter(Boolean)));
          const visible = (el) => { const r = el.getBoundingClientRect(); return r.width > 0 && r.height > 0 && clean(el.innerText).length > 12; };
          const firstText = (root, sels) => { for (const s of sels) { const e = root.querySelector(s); const t = clean(e && (e.innerText || e.textContent || e.getAttribute("aria-label"))); if (t) return t; } return ""; };
          const firstAttr = (root, sels, a) => { for (const s of sels) { const e = root.querySelector(s); const v = e && e.getAttribute(a); if (v) return v; } return ""; };
          const abs = (h) => { if (!h) return null; try { return new URL(h, location.href).href; } catch (_) { return h; } };
          const findLine = (lines, pats) => { for (const l of lines) { const low = l.toLowerCase(); if (pats.some((p) => low.includes(p))) return l; } return null; };
          const priceFrom = (root, lines) => {
            const d = firstText(root, [".a-price .a-offscreen", "[data-testid*=price i]", "[class*=price i] .a-offscreen", "[class*=price i]"]);
            if (d && /[$€£₪]\\s*\\d|\\d\\s*[$€£₪]/.test(d)) return d;
            const m = lines.join(" ").match(/[$€£₪]\\s*\\d[\\d,]*(?:\\.\\d{2})?/);
            return m ? m[0].replace(/\\s+/g, "") : null;
          };
          const ratingFrom = (root, lines) => {
            const a = firstAttr(root, ["[aria-label*='out of 5 stars']", ".a-icon-alt"], "aria-label") || firstText(root, [".a-icon-alt"]);
            if (a) return clean(a);
            return lines.find((l) => /out of 5 stars/i.test(l)) || null;
          };
          const reviewsFrom = (root, lines) => {
            const r = firstText(root, ["a[href*='#customerReviews']", "a[href*='customerReviews']", "[aria-label*='ratings']"]);
            if (r && !/^\\d{1,2}$/.test(r)) return r;
            return lines.find((l) => /^\\([\\d,]+\\)$/.test(l) || /\\([\\d,]+\\s*(?:ratings?|reviews?)?\\)/i.test(l)) || lines.find((l) => /[\\d,]+\\s+(?:ratings?|reviews?)/i.test(l)) || null;
          };
          const vramFrom = (lines) => { const m = Array.from(lines.join(" | ").matchAll(/\\b(\\d{2,3})\\s*(?:gb|g)\\b/ig)).map((x) => Number(x[1])).filter((v) => v > 0 && v <= 256); return m.length ? Math.max(...m) : null; };
          const titleFrom = (root, lines) => {
            const t = firstText(root, ["h2 a span", "h2", "h3", "[data-testid*=title i]", "[class*=title i]", "a[aria-label]"]);
            if (t && t.length > 8) return t;
            return lines.filter((l) => l.length > 18 && !/[$€£₪]\\s*\\d/.test(l) && !/delivery|stars|cart/i.test(l)).sort((a, b) => b.length - a.length)[0] || "";
          };
          const hrefFrom = (root) => abs(firstAttr(root, ["h2 a[href]", "h3 a[href]", "a[href*='/dp/']", "a[href*='/gp/product/']", "a[href]"], "href"));
          const resultFrom = (root, index) => {
            const lines = linesOf(root), title = titleFrom(root, lines), href = hrefFrom(root), price = priceFrom(root, lines);
            if (!title || (!href && !price)) return null;
            return {
              index, title, href, price, vram_gb: vramFrom(lines), rating: ratingFrom(root, lines), review_count: reviewsFrom(root, lines),
              availability: findLine(lines, ["in stock", "left in stock", "out of stock", "temporarily unavailable", "no featured offers", "see options"]),
              delivery: findLine(lines, ["free delivery", "fastest delivery", "delivery", "pickup", "ships"]),
              badge: findLine(lines, ["overall pick", "amazon's choice", "best seller", "top brand", "limited time deal", "new on amazon"]),
              seller_or_brand: lines.find((l) => l.length <= 40 && l !== title && /[A-Za-z]/.test(l) && !/[$€£₪]\\s*\\d|price|stars|rating|delivery|stock|ships|pickup|cart|sponsored|options/i.test(l) && !/^\\d(?:\\.\\d)?$/.test(l)) || null,
              text_excerpt: Array.from(lines.slice(0, 14).join(" | ")).slice(0, 1200).join("")
            };
          };
          const sels = ["[data-component-type='s-search-result']", "[data-testid*=product i]", "[data-qa*=product i]", "article", "li[role='listitem']", "div[role='listitem']"];
          let cards = [];
          for (const s of sels) { cards = Array.from(document.querySelectorAll(s)).filter(visible); if (cards.length >= 2) break; }
          if (cards.length === 0) cards = Array.from(document.querySelectorAll("h2,h3")).map((h) => h.closest("div,li,article")).filter(Boolean).filter(visible);
          const seen = new Set(), results = [];
          for (const c of cards) {
            if (seen.has(c)) continue; seen.add(c);
            const r = resultFrom(c, results.length + 1);
            if (r && minVramGb !== null && (r.vram_gb === null || r.vram_gb < minVramGb)) continue;
            if (r) results.push(r);
            if (results.length >= maxResults) break;
          }
          return { title: String(document.title || ""), url: String(location.href || ""), result_count: results.length, results };
        })()
        """
    }

    /// Finds the element to click (CSS selector, visible text, or viewport point), scrolls it into
    /// view and returns where to press. The press itself is a DevTools mouse event (trusted).
    static func clickTarget(selector: String?, text: String?, x: Int?, y: Int?) -> String {
        """
        (async () => {
          const selector = \(lit(selector)), textQuery = \(lit(text)), vx = \(x.map(String.init) ?? "null"), vy = \(y.map(String.init) ?? "null");
          const clean = (v) => String(v || "").replace(/\\s+/g, " ").trim();
          const visible = (el) => { if (!el || !(el instanceof Element)) return false; const st = getComputedStyle(el); if (st.visibility === "hidden" || st.display === "none" || Number(st.opacity) === 0) return false; const r = el.getBoundingClientRect(); return r.width > 0 && r.height > 0; };
          const clickable = "button,a,input,select,textarea,label,summary,[role='button'],[role='link'],[role='tab'],[role='menuitem'],[onclick],[tabindex]";
          const describe = (el, kind, cx, cy) => {
            const a = el.closest && el.closest("a[href]");
            return { match_kind: kind, tag_name: String(el.tagName || "").toLowerCase(), role: el.getAttribute("role") || null,
              clicked_text: Array.from(clean(el.innerText || el.textContent || el.value || el.getAttribute("aria-label") || el.title || "")).slice(0, 200).join(""),
              href: el.href || (a && a.href) || null, x: cx, y: cy, viewport_width: innerWidth, viewport_height: innerHeight };
          };
          // behavior "instant": the new position is final at once, so no frame needs to pass (frames and
          // timers are paused or throttled in a covered window)
          const at = async (raw, kind) => {
            const el = (raw.closest && raw.closest(clickable)) || raw;
            if (el.disabled || el.getAttribute("aria-disabled") === "true") throw new Error("the matched element is disabled");
            el.scrollIntoView({ block: "center", inline: "center", behavior: "instant" });
            const r = el.getBoundingClientRect();
            return describe(el, kind, Math.round(r.left + Math.max(1, r.width / 2)), Math.round(r.top + Math.max(1, r.height / 2)));
          };
          if (selector !== null) {
            const el = document.querySelector(selector);
            if (!el) throw new Error("no element matched selector " + selector);
            if (!visible(el)) throw new Error("element matched selector " + selector + " but is not visible");
            return await at(el, "selector");
          }
          if (textQuery !== null) {
            const needle = clean(textQuery).toLowerCase();
            if (!needle) throw new Error("text cannot be empty");
            const cands = [...document.querySelectorAll(clickable), ...document.querySelectorAll("body *")].filter(visible)
              .map((el) => ({ el, t: clean(el.innerText || el.textContent || el.value || el.getAttribute("aria-label") || el.title || "") }))
              .filter((c) => c.t.toLowerCase().includes(needle)).sort((a, b) => a.t.length - b.t.length);
            if (!cands.length) throw new Error("no visible element contains text " + textQuery);
            return await at(cands[0].el, "text");
          }
          if (vx < 0 || vy < 0 || vx >= innerWidth || vy >= innerHeight) throw new Error("viewport point " + vx + "," + vy + " is outside the page viewport " + innerWidth + "x" + innerHeight);
          const el = document.elementFromPoint(vx, vy);
          if (!el) throw new Error("no element at viewport point " + vx + "," + vy);
          return describe(el, "viewport", vx, vy);
        })()
        """
    }

    static func focus(_ selector: String) -> String {
        """
        (() => {
          const el = document.querySelector(\(lit(selector)));
          if (!el) throw new Error("no element matched selector " + \(lit(selector)));
          el.scrollIntoView({ block: "center" }); el.focus();
          if (typeof el.setSelectionRange === "function" && typeof el.value === "string") { try { el.setSelectionRange(el.value.length, el.value.length); } catch (_) {} }
          return el.tagName.toLowerCase();
        })()
        """
    }
}

extension Workspace {
    /// Browser bundles tried in order when browser_path is not given. Chromium and Chrome for
    /// Testing have their own bundle ids, so they never share anything with the user's Chrome;
    /// Google Chrome is the last choice, started as a separate instance on its own profile.
    static func defaultBrowser() -> URL? {
        let fm = FileManager.default
        let home = NSHomeDirectory()
        var c = ["/Applications/Chromium.app", home + "/Applications/Chromium.app",
                 "/Applications/Google Chrome for Testing.app", home + "/Applications/Google Chrome for Testing.app"]
        // Chrome for Testing that Playwright downloaded, newest first
        let pw = home + "/Library/Caches/ms-playwright"
        let dirs = ((try? fm.contentsOfDirectory(atPath: pw)) ?? []).filter { $0.hasPrefix("chromium-") }
            .sorted { (Int($0.dropFirst(9)) ?? 0) > (Int($1.dropFirst(9)) ?? 0) }
        for d in dirs { for arch in ["chrome-mac-arm64", "chrome-mac"] { c.append("\(pw)/\(d)/\(arch)/Google Chrome for Testing.app") } }
        c += ["/Applications/Google Chrome.app", home + "/Applications/Google Chrome.app"]
        return c.first { fm.fileExists(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }

    /// The user's own browser profile folders; a workspace browser never opens these.
    static func isUserBrowserProfile(_ path: String) -> Bool {
        let p = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path.lowercased()
        let base = (NSHomeDirectory() + "/Library/Application Support/").lowercased()
        for d in ["google/chrome", "google/chrome beta", "google/chrome dev", "google/chrome canary", "chromium", "bravesoftware", "microsoft edge", "arc", "vivaldi", "com.operasoftware.opera"] {
            let root = base + d
            if p == root || p.hasPrefix(root + "/") { return true }
        }
        return false
    }

    /// A profile folder in use by a running browser (Chrome keeps a SingletonLock symlink "host-pid").
    static func profileInUse(_ dir: String) -> Int? {
        guard let dest = try? FileManager.default.destinationOfSymbolicLink(atPath: dir + "/SingletonLock"),
              let pid = Int32(dest.split(separator: "-").last ?? "") else { return nil }
        return Darwin.kill(pid, 0) == 0 ? Int(pid) : nil
    }

    static func validateURL(_ url: String) throws {
        let l = url.trimmingCharacters(in: .whitespaces).lowercased()
        if l.hasPrefix("http://") || l.hasPrefix("https://") || l.hasPrefix("data:") || l == "about:blank" { return }
        throw AWError("the URL must start with http://, https:// or data:, or be about:blank")
    }

    func openBrowser(_ s: J, allow: Allow) throws -> J {
        let t0 = Date()
        let url = str(s, "url") ?? "about:blank"
        try Workspace.validateURL(url)
        let bundleURL: URL
        if let p = str(s, "browser_path") {
            guard let u = appURL(target: p, bundleID: nil) else { throw AWError("browser \(p) not found") }
            bundleURL = u
        } else {
            guard let u = Workspace.defaultBrowser() else { throw AWError("no Chromium, Chrome for Testing or Google Chrome found; pass browser_path") }
            bundleURL = u
        }
        var dir: String
        var disposable = false
        if let d = str(s, "user_data_dir") {
            dir = URL(fileURLWithPath: (d as NSString).expandingTildeInPath).standardizedFileURL.path
            if Workspace.isUserBrowserProfile(dir) { throw AWError("\(dir) is one of the user's own browser profiles; a workspace browser uses its own folder (omit user_data_dir, or give a copy elsewhere)") }
        } else {
            lock.lock(); let n = nextApp; lock.unlock()
            dir = wsDir(id).appendingPathComponent("browser-\(n)").path
            disposable = true
            if Workspace.profileInUse(dir) == nil { try? FileManager.default.removeItem(atPath: dir) }
        }
        if let pid = Workspace.profileInUse(dir) { throw AWError("the profile \(dir) is already open in process \(pid)") }
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        unlink(dir + "/DevToolsActivePort")
        let args = ["--user-data-dir=\(dir)", "--remote-debugging-address=127.0.0.1", "--remote-debugging-port=0",
                    "--no-first-run", "--no-default-browser-check", "--use-mock-keychain", "--password-store=basic",
                    "--disable-features=MacAppCodeSignClone",
                    // workspace windows are never frontmost and often covered: keep their pages running at full speed
                    "--disable-backgrounding-occluded-windows", "--disable-renderer-backgrounding", "--disable-background-timer-throttling", "--window-size=\(width),\(height)", "--window-position=\(Int(origin.x)),\(Int(origin.y))", url]
        let waitWin = bool(s, "wait_window") ?? true
        var step: J = ["app": bundleURL.path, "args": args, "restore_state": true, "name": str(s, "name") ?? "browser",
                       "wait_window_ms": waitWin ? (int(s, "window_timeout_ms") ?? 15000) : 0]
        step["action"] = "launch"
        let r = try launch(step, allow: allow)
        guard let appJ = r["app"] as? J, let appId = appJ["app_id"] as? String, let pid = int(appJ, "pid") else { throw AWError("the browser did not start") }
        let info = BrowserInfo(appId: appId, pid: pid_t(pid), userDataDir: dir, disposable: disposable, browser: bundleURL.deletingPathExtension().lastPathComponent)
        lock.lock(); browsers[appId] = info; lock.unlock()
        saveManifest()
        // DevTools writes its port to DevToolsActivePort once it listens.
        let limit = Double(min(max(int(s, "timeout_ms") ?? 20000, 1000), 120000)) / 1000
        var port: Int?
        while Date().timeIntervalSince(t0) < limit {
            if let p = devtoolsPort(info) { port = p; break }
            Thread.sleep(forTimeInterval: 0.05)
        }
        guard let p = port else { throw AWError("the browser started (\(appId)) but DevTools did not come up within \(Int(limit * 1000)) ms") }
        var targets: [J] = []
        while Date().timeIntervalSince(t0) < limit {
            targets = (try? pageTargets(port: p, timeout: 2)) ?? []
            if !targets.isEmpty { break }
            Thread.sleep(forTimeInterval: 0.1)
        }
        if let first = targets.first?["id"] as? String { lock.lock(); lastTarget[appId] = first; lock.unlock() }
        return ["app_id": appId, "pid": pid, "browser": info.browser, "browser_path": bundleURL.path, "user_data_dir": dir, "disposable_profile": disposable,
                "devtools": "127.0.0.1:\(p)", "browser_target_id": targets.first?["id"] ?? NSNull(), "targets": targets.map(compactTarget),
                "window": r["window"] ?? NSNull(), "ms_on_user_screen": r["ms_on_user_screen"] ?? 0, "ms": Int(Date().timeIntervalSince(t0) * 1000)]
    }

    /// Delete the throwaway browser profiles this workspace made (after its browsers quit).
    func removeDisposableProfiles() {
        lock.lock(); let dirs = browsers.values.filter { $0.disposable }.map { $0.userDataDir }; lock.unlock()
        for d in dirs where d.hasPrefix(wsDir(id).path + "/browser-") { try? FileManager.default.removeItem(atPath: d) }
    }

    func devtoolsPort(_ b: BrowserInfo) -> Int? {
        guard let s = try? String(contentsOfFile: b.userDataDir + "/DevToolsActivePort", encoding: .utf8),
              let first = s.split(separator: "\n").first, let p = Int(first.trimmingCharacters(in: .whitespaces)), p > 0 else { return nil }
        return p
    }

    func pageTargets(port: Int, timeout: Double) throws -> [J] {
        let list = (try CDP.http("http://127.0.0.1:\(port)/json/list", timeout: timeout) as? [J]) ?? []
        return list.filter { ($0["type"] as? String) == "page" }
    }

    func compactTarget(_ t: J) -> J { ["id": t["id"] ?? "", "title": t["title"] ?? "", "url": t["url"] ?? ""] }

    /// The workspace browser a step means: app_id (or name), user_data_dir, or the only one.
    func pickBrowser(_ s: J) throws -> (BrowserInfo, Int) {
        let running = Set(appList().filter { $0.alive }.map { $0.appId })
        lock.lock(); var list = browsers.values.filter { running.contains($0.appId) }.sorted { $0.appId < $1.appId }; lock.unlock()
        if let a = str(s, "app_id") ?? str(s, "browser") {
            let byName = appList().first { $0.name == a }?.appId
            list = list.filter { $0.appId == a || $0.appId == byName || "\($0.pid)" == a }
        }
        if let d = str(s, "user_data_dir") { list = list.filter { $0.userDataDir == URL(fileURLWithPath: (d as NSString).expandingTildeInPath).standardizedFileURL.path } }
        if list.isEmpty { throw AWError("no running workspace browser matches; call workspace_open_browser first") }
        if list.count > 1 && str(s, "app_id") == nil && str(s, "browser") == nil { throw AWError("several workspace browsers run (\(list.map { $0.appId }.joined(separator: ", "))); pass app_id") }
        guard let port = devtoolsPort(list[0]) else { throw AWError("browser \(list[0].appId) has no DevTools port yet") }
        return (list[0], port)
    }

    /// The page a step means: the one named by target_id / title_contains / url_contains, else
    /// the page this browser's tools last used (or opened with), else the only page. DevTools
    /// lists pages in no useful order, so several pages and no choice is an error.
    func pickTarget(_ s: J, appId: String, port: Int, timeout: Double) throws -> J {
        let all = try pageTargets(port: port, timeout: timeout)
        var t = all
        let named = s["target_id"] != nil || s["title_contains"] != nil || s["url_contains"] != nil
        if let id = str(s, "target_id") { t = t.filter { ($0["id"] as? String) == id } }
        if let x = str(s, "title_contains")?.lowercased() { t = t.filter { (($0["title"] as? String) ?? "").lowercased().contains(x) } }
        if let x = str(s, "url_contains")?.lowercased() { t = t.filter { (($0["url"] as? String) ?? "").lowercased().contains(x) } }
        if named {
            guard let first = t.first else { throw AWError("no browser page target matches") }
            if t.count > 1 { throw AWError("\(t.count) pages match; pass target_id: \(t.map { "\($0["id"] ?? "") (\($0["title"] ?? ""))" }.joined(separator: ", "))") }
            return first
        }
        lock.lock(); let last = lastTarget[appId]; lock.unlock()
        if let l = last, let m = all.first(where: { ($0["id"] as? String) == l }) { return m }
        if all.count == 1 { return all[0] }
        if all.isEmpty { throw AWError("the browser has no page open") }
        throw AWError("the browser has \(all.count) pages; pass target_id: \(all.map { "\($0["id"] ?? "") (\($0["title"] ?? ""))" }.joined(separator: ", "))")
    }

    func cdp(_ s: J, timeout: Double) throws -> (CDPSession, J, BrowserInfo) {
        let (b, port) = try pickBrowser(s)
        let target = try pickTarget(s, appId: b.appId, port: port, timeout: timeout)
        guard let ws = target["webSocketDebuggerUrl"] as? String else { throw AWError("target \(target["id"] ?? "") is attached to another DevTools client") }
        if let tid = target["id"] as? String { lock.lock(); lastTarget[b.appId] = tid; lock.unlock() }
        return (try CDPSession(ws), target, b)
    }

    func browserStep(_ action: String, _ s: J) throws -> J {
        let t0 = Date()
        let timeout = Double(min(max(int(s, "timeout_ms") ?? 10000, 500), 120000)) / 1000
        let maxText = min(max(int(s, "max_text_chars") ?? 6000, 0), 200000)
        func ms() -> Int { Int(Date().timeIntervalSince(t0) * 1000) }
        switch action {
        case "browser_targets":
            let (b, port) = try pickBrowser(s)
            lock.lock(); let cur = lastTarget[b.appId]; lock.unlock()
            return ["app_id": b.appId, "devtools": "127.0.0.1:\(port)", "current_target_id": nn(cur), "targets": try pageTargets(port: port, timeout: timeout).map(compactTarget), "ms": ms()]
        case "browser_snapshot":
            let (c, t, b) = try cdp(s, timeout: timeout)
            return ["app_id": b.appId, "target_id": t["id"] ?? "", "snapshot": try c.eval(BrowserJS.snapshot(maxText), timeout: timeout), "ms": ms()]
        case "browser_search_results":
            let (c, t, b) = try cdp(s, timeout: timeout)
            let r = try c.eval(BrowserJS.searchResults(min(max(int(s, "max_results") ?? 10, 1), 100), minVram: int(s, "min_vram_gb")), timeout: timeout)
            return ["app_id": b.appId, "target_id": t["id"] ?? "", "results": r, "ms": ms()]
        case "browser_navigate":
            guard let url = str(s, "url") else { throw AWError("browser_navigate needs url") }
            try Workspace.validateURL(url)
            let (c, t, b) = try cdp(s, timeout: timeout)
            // A marker on the old document tells when the new one has replaced it.
            let marker = "aw\(UInt32.random(in: 1...UInt32.max))"
            _ = try? c.eval("window.__awNav = '\(marker)'", timeout: timeout)
            let nav = try c.call("Page.navigate", ["url": url], timeout: timeout)
            if let e = nav["errorText"] as? String, !e.isEmpty { throw AWError("navigation failed: \(e)") }
            let wait = Double(min(max(int(s, "wait_ms") ?? 15000, 0), 120000)) / 1000
            var loaded = false
            let tw = Date()
            while Date().timeIntervalSince(tw) < wait {
                if let st = try? c.eval("window.__awNav === '\(marker)' ? 'old' : document.readyState", timeout: 2) as? String, st == "complete" { loaded = true; break }
                Thread.sleep(forTimeInterval: 0.1)
            }
            var j: J = ["app_id": b.appId, "target_id": t["id"] ?? "", "url": url, "loaded": loaded, "ms": ms()]
            if !loaded { j["note"] = "the page had not finished loading after \(Int(wait * 1000)) ms (or the URL changed only its #fragment)" }
            if bool(s, "snapshot") ?? true { j["snapshot"] = (try? c.eval(BrowserJS.snapshot(maxText), timeout: timeout)) ?? NSNull() }
            return j
        case "browser_click":
            let sel = str(s, "selector").flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
            let text = str(s, "text").flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
            let vx = int(s, "viewport_x"), vy = int(s, "viewport_y")
            let modes = (sel != nil ? 1 : 0) + (text != nil ? 1 : 0) + (vx != nil || vy != nil ? 1 : 0)
            if modes != 1 { throw AWError("give exactly one of selector, text, or viewport_x + viewport_y") }
            if (vx != nil) != (vy != nil) { throw AWError("viewport clicks need both viewport_x and viewport_y") }
            let (c, t, b) = try cdp(s, timeout: timeout)
            guard let hit = try c.eval(BrowserJS.clickTarget(selector: sel, text: text, x: vx, y: vy), timeout: timeout) as? J,
                  let x = dbl(hit, "x"), let y = dbl(hit, "y") else { throw AWError("could not locate the element") }
            // Trusted mouse events through DevTools: they reach the page without the window being active.
            for (type, count) in [("mouseMoved", 0), ("mousePressed", 1), ("mouseReleased", 1)] {
                var p: J = ["type": type, "x": x, "y": y]
                if count > 0 { p["button"] = "left"; p["clickCount"] = count; p["buttons"] = type == "mousePressed" ? 1 : 0 }
                _ = try c.call("Input.dispatchMouseEvent", p, timeout: timeout)
            }
            let wait = min(max(int(s, "wait_ms") ?? 500, 0), 60000)
            if wait > 0 { Thread.sleep(forTimeInterval: Double(wait) / 1000) }
            var j: J = ["app_id": b.appId, "target_id": t["id"] ?? "", "click": hit, "ms": ms()]
            if bool(s, "snapshot") ?? true {
                // a click that navigated may have replaced the page; ask again
                if let (c2, _, _) = try? cdp(["app_id": b.appId, "target_id": t["id"] ?? ""], timeout: timeout) {
                    j["snapshot"] = (try? c2.eval(BrowserJS.snapshot(maxText), timeout: timeout)) ?? NSNull()
                }
            }
            return j
        case "browser_type":
            guard let text = str(s, "text") else { throw AWError("browser_type needs text") }
            let (c, t, b) = try cdp(s, timeout: timeout)
            var focused: Any = NSNull()
            if let sel = str(s, "selector") { focused = try c.eval(BrowserJS.focus(sel), timeout: timeout) }
            if !text.isEmpty { _ = try c.call("Input.insertText", ["text": text], timeout: timeout) }
            if let k = str(s, "key") ?? (bool(s, "submit") == true ? "Enter" : nil) { try browserKey(c, k, timeout: timeout) }
            return ["app_id": b.appId, "target_id": t["id"] ?? "", "typed_chars": text.count, "focused": focused, "ms": ms()]
        default:
            throw AWError("unknown browser action \(action)")
        }
    }

    func browserKey(_ c: CDPSession, _ key: String, timeout: Double) throws {
        let keys: [String: (String, Int, String?)] = ["enter": ("Enter", 13, "\r"), "return": ("Enter", 13, "\r"), "tab": ("Tab", 9, nil), "escape": ("Escape", 27, nil),
                                                      "esc": ("Escape", 27, nil), "backspace": ("Backspace", 8, nil)]
        guard let (name, code, text) = keys[key.lowercased()] else { throw AWError("browser key must be Enter, Tab, Escape or Backspace") }
        var down: J = ["type": text == nil ? "rawKeyDown" : "keyDown", "key": name, "code": name, "windowsVirtualKeyCode": code]
        if let t = text { down["text"] = t }
        _ = try c.call("Input.dispatchKeyEvent", down, timeout: timeout)
        _ = try c.call("Input.dispatchKeyEvent", ["type": "keyUp", "key": name, "code": name, "windowsVirtualKeyCode": code], timeout: timeout)
    }

    /// Text inserted into the focused element of a workspace browser page.
    func browserInsert(pid: pid_t, text: String, timeout: Double = 10) throws -> Bool {
        lock.lock(); let b = browsers.values.first { $0.pid == pid }; lock.unlock()
        guard let info = b else { return false }
        let (c, _, _) = try cdp(["app_id": info.appId], timeout: timeout)
        _ = try c.call("Input.insertText", ["text": text], timeout: timeout)
        return true
    }
}
