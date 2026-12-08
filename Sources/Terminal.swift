import Foundation
import Darwin

/// Text attributes of one cell. Colours: -1 default, 0-255 palette, 0x1000000 | rgb for 24-bit.
struct VTAttr: Equatable {
    var fg: Int32 = -1, bg: Int32 = -1
    var bold = false, dim = false, italic = false, underline = false, inverse = false, strike = false
    static let plain = VTAttr()
    var isPlain: Bool { self == VTAttr.plain }

    static let names = ["black", "red", "green", "yellow", "blue", "magenta", "cyan", "white",
                        "bright_black", "bright_red", "bright_green", "bright_yellow", "bright_blue", "bright_magenta", "bright_cyan", "bright_white"]
    static func color(_ c: Int32) -> Any {
        if c < 0 { return NSNull() }
        if c < 16 { return names[Int(c)] }
        if c < 256 { return "palette:\(c)" }
        return String(format: "#%06x", Int(c & 0xFFFFFF))
    }
    var json: J {
        var j: J = [:]
        if fg >= 0 { j["fg"] = VTAttr.color(fg) }
        if bg >= 0 { j["bg"] = VTAttr.color(bg) }
        for (k, v) in [("bold", bold), ("dim", dim), ("italic", italic), ("underline", underline), ("inverse", inverse), ("strike", strike)] where v { j[k] = true }
        return j
    }
}

struct VTCell { var ch: Character = " "; var a = VTAttr.plain }

/// A small VT100/xterm screen model: enough for shells and full-screen TUIs (cursor movement,
/// erase, scroll regions, insert/delete, the alternate screen, cursor reports, SGR colours and
/// attributes). Every character takes one cell.
final class VTScreen {
    let rows: Int, cols: Int
    var grid: [[VTCell]]
    var mainGrid: [[VTCell]]?   // the normal screen while the alternate one is shown
    var cx = 0, cy = 0
    var saved = (0, 0)
    var savedAttr = VTAttr.plain
    var top = 0, bottom: Int
    var wrapPending = false
    var history: [String] = []
    var title = ""
    var appCursor = false
    var cursorVisible = true
    /// The attributes new characters get (SGR).
    var pen = VTAttr.plain
    enum State { case ground, esc, csi, osc, oscEsc, charset }
    var state = State.ground
    var params = ""
    var osc = ""
    var utf8: [UInt8] = []
    var need = 0
    /// Answers the terminal owes the program (cursor position, device attributes), written by the
    /// session after it lets go of its lock.
    var replies: [String] = []
    func reply(_ s: String) { if replies.count < 16 { replies.append(s) } }

    init(rows: Int, cols: Int) {
        self.rows = rows; self.cols = cols
        bottom = rows - 1
        grid = Array(repeating: Array(repeating: VTCell(), count: cols), count: rows)
    }

    /// Erased cells keep the current background (as xterm does), nothing else.
    var eraseCell: VTCell { var c = VTCell(); c.a.bg = pen.bg; return c }
    func blank() -> [VTCell] { Array(repeating: eraseCell, count: cols) }
    func line(_ r: [VTCell], keepSpaces: Bool) -> String {
        let s = String(r.map { $0.ch })
        if keepSpaces { return s }
        var t = Substring(s)
        while t.last == " " { t = t.dropLast() }
        return String(t)
    }
    func text(keepSpaces: Bool) -> [String] { grid.map { line($0, keepSpaces: keepSpaces) } }

    /// Runs of cells with the same non-default attributes: {row, col, text, fg, bg, bold, ...}.
    func styledRuns() -> [J] {
        var out: [J] = []
        for (y, r) in grid.enumerated() {
            var x = 0
            while x < r.count {
                let a = r[x].a
                var e = x
                while e < r.count && r[e].a == a { e += 1 }
                if !a.isPlain {
                    var j = a.json
                    j["row"] = y; j["col"] = x; j["text"] = String(r[x..<e].map { $0.ch })
                    out.append(j)
                    if out.count >= 2000 { return out }
                }
                x = e
            }
        }
        return out
    }

    func feed(_ data: [UInt8]) { for b in data { byte(b) } }

    func byte(_ b: UInt8) {
        switch state {
        case .ground:
            if need > 0 {
                if b & 0xC0 == 0x80 {
                    utf8.append(b); need -= 1
                    if need == 0 { put(String(decoding: utf8, as: UTF8.self).first ?? "?"); utf8 = [] }
                    return
                }
                put("?"); utf8 = []; need = 0
            }
            if b >= 0xC0 && b < 0xF8 { utf8 = [b]; need = b >= 0xF0 ? 3 : b >= 0xE0 ? 2 : 1; return }
            if b >= 0x80 { put("?"); return }
            control(b)
        case .esc:
            state = .ground
            switch b {
            case 0x5B: state = .csi; params = ""
            case 0x5D: state = .osc; osc = ""
            case 0x28, 0x29, 0x2A, 0x2B: state = .charset
            case 0x37: saved = (cx, cy); savedAttr = pen
            case 0x38: (cx, cy) = saved; pen = savedAttr; wrapPending = false
            case 0x4D: if cy == top { scrollDown(1) } else { cy = max(0, cy - 1) }
            case 0x44: lineFeed()
            case 0x45: cx = 0; lineFeed()
            case 0x63: reset()
            default: break
            }
        case .charset:
            state = .ground
        case .csi:
            if b >= 0x40 && b <= 0x7E { state = .ground; csi(b) }
            else if b >= 0x20 {
                // a runaway sequence is dropped instead of growing without bound
                if params.utf8.count < 64 { params.append(Character(UnicodeScalar(b))) } else { state = .ground; params = "" }
            }
            else { control(b) }
        case .osc:
            if b == 0x07 { endOSC() } else if b == 0x1B { state = .oscEsc } else if osc.utf8.count < 4096 { osc.append(Character(UnicodeScalar(b))) }
        case .oscEsc:
            endOSC()
            if b != 0x5C { byte(b) }
        }
    }

    func endOSC() {
        state = .ground
        if osc.hasPrefix("0;") || osc.hasPrefix("2;") { title = String(osc.dropFirst(2)) }
    }

    func control(_ b: UInt8) {
        switch b {
        case 0x08: if cx > 0 { cx -= 1 }; wrapPending = false
        case 0x09: cx = min(cols - 1, (cx / 8 + 1) * 8); wrapPending = false
        case 0x0A, 0x0B, 0x0C: lineFeed()
        case 0x0D: cx = 0; wrapPending = false
        case 0x1B: state = .esc
        default: if b >= 0x20 && b < 0x7F { put(Character(UnicodeScalar(b))) }
        }
    }

    func put(_ c: Character) {
        if wrapPending { cx = 0; lineFeed(); wrapPending = false }
        grid[cy][cx] = VTCell(ch: c, a: pen)
        if cx == cols - 1 { wrapPending = true } else { cx += 1 }
    }

    func lineFeed() {
        wrapPending = false
        if cy == bottom { scrollUp(1) } else if cy < rows - 1 { cy += 1 }
    }

    func scrollUp(_ n: Int) {
        for _ in 0..<min(n, rows) {
            let gone = grid.remove(at: top)
            if top == 0 && mainGrid == nil {
                history.append(line(gone, keepSpaces: false))
                if history.count > 2000 { history.removeFirst(history.count - 2000) }
            }
            grid.insert(blank(), at: bottom)
        }
    }

    func scrollDown(_ n: Int) {
        for _ in 0..<min(n, rows) { grid.remove(at: bottom); grid.insert(blank(), at: top) }
    }

    func reset() {
        pen = .plain
        grid = Array(repeating: blank(), count: rows); mainGrid = nil
        cx = 0; cy = 0; top = 0; bottom = rows - 1; wrapPending = false; appCursor = false; cursorVisible = true
    }

    /// SGR (CSI ... m): colours and attributes of the pen, applied in order. Extended colours come
    /// as 38;5;N / 38;2;R;G;B (semicolons) or as one colon group 38:5:N / 38:2:[space]:R:G:B;
    /// 4:N is an underline style (4:0 off).
    func sgr(_ groups: [[Int?]]) {
        func rgb(_ r: Int?, _ g: Int?, _ b: Int?) -> Int32 {
            0x1000000 | (Int32(min(max(r ?? 0, 0), 255)) << 16) | (Int32(min(max(g ?? 0, 0), 255)) << 8) | Int32(min(max(b ?? 0, 0), 255))
        }
        let gs = groups.isEmpty ? [[0]] : groups
        var i = 0
        func next(_ k: Int) -> Int? { i + k < gs.count ? (gs[i + k].first ?? nil) : nil }
        while i < gs.count {
            let g = gs[i]
            let n = (g.first ?? nil) ?? 0
            if g.count > 1 {
                if n == 38 || n == 48 {
                    var c: Int32?
                    if g[1] == 5, g.count > 2 { c = Int32(min(max(g[2] ?? 0, 0), 255)) }
                    else if g[1] == 2 { c = g.count >= 6 ? rgb(g[3], g[4], g[5]) : g.count == 5 ? rgb(g[2], g[3], g[4]) : nil }
                    if let c = c { if n == 38 { pen.fg = c } else { pen.bg = c } }
                } else if n == 4 {
                    pen.underline = (g[1] ?? 1) != 0
                }
                i += 1
                continue
            }
            switch n {
            case 0: pen = .plain
            case 1: pen.bold = true
            case 2: pen.dim = true
            case 3: pen.italic = true
            case 4: pen.underline = true
            case 7: pen.inverse = true
            case 9: pen.strike = true
            case 21, 22: pen.bold = false; pen.dim = false
            case 23: pen.italic = false
            case 24: pen.underline = false
            case 27: pen.inverse = false
            case 29: pen.strike = false
            case 30...37: pen.fg = Int32(n - 30)
            case 39: pen.fg = -1
            case 40...47: pen.bg = Int32(n - 40)
            case 49: pen.bg = -1
            case 90...97: pen.fg = Int32(n - 90 + 8)
            case 100...107: pen.bg = Int32(n - 100 + 8)
            case 38, 48:
                var c: Int32?
                if next(1) == 5, let p = next(2) { c = Int32(min(max(p, 0), 255)); i += 2 }
                else if next(1) == 2, i + 4 < gs.count { c = rgb(next(2), next(3), next(4)); i += 4 }
                if let c = c { if n == 38 { pen.fg = c } else { pen.bg = c } }
            default: break
            }
            i += 1
        }
    }

    func csi(_ f: UInt8) {
        let priv = params.first == "?" || params.first == ">" || params.first == "="
        let lead = params.first
        // counts are clamped so no value from the program can overflow the arithmetic below
        // parameters are separated by ";", sub-parameters (ISO 8613-6, e.g. 38:2::R:G:B, 4:3) by ":"
        let groups: [[Int?]] = params.trimmingCharacters(in: CharacterSet(charactersIn: "?>= ")).split(separator: ";", omittingEmptySubsequences: false).map { g in
            g.split(separator: ":", omittingEmptySubsequences: false).map { s -> Int? in
                if s.isEmpty { return nil }
                guard s.allSatisfy({ $0.isASCII && $0.isNumber }) else { return 0 }
                return s.count > 5 ? 99999 : Int(s)
            }
        }
        let nums: [Int?] = groups.map { $0.first ?? nil }
        func p(_ i: Int, _ d: Int) -> Int { i < nums.count ? (nums[i] ?? d) : d }
        func n1(_ i: Int = 0) -> Int { max(1, p(i, 1)) }
        func clampX(_ v: Int) -> Int { min(max(v, 0), cols - 1) }
        func clampY(_ v: Int) -> Int { min(max(v, 0), rows - 1) }
        if f == 0x6D { if !priv { sgr(groups) }; return }
        wrapPending = false
        let e = eraseCell
        switch Character(UnicodeScalar(f)) {
        case "A": cy = max(cy >= top ? top : 0, cy - n1())
        case "B": cy = min(cy <= bottom ? bottom : rows - 1, cy + n1())
        case "C": cx = clampX(cx + n1())
        case "D": cx = clampX(cx - n1())
        case "E": cx = 0; cy = clampY(cy + n1())
        case "F": cx = 0; cy = clampY(cy - n1())
        case "G", "\u{60}": cx = clampX(n1() - 1)
        case "H", "f": cy = clampY(n1(0) - 1); cx = clampX(n1(1) - 1)
        case "d": cy = clampY(n1() - 1)
        case "J":
            switch p(0, 0) {
            case 0: for x in cx..<cols { grid[cy][x] = e }; for y in (cy + 1)..<max(cy + 1, rows) { grid[y] = blank() }
            case 1: for y in 0..<cy { grid[y] = blank() }; for x in 0...cx { grid[cy][x] = e }
            default: grid = Array(repeating: blank(), count: rows); if p(0, 0) == 3 { history = [] }
            }
        case "K":
            switch p(0, 0) {
            case 0: for x in cx..<cols { grid[cy][x] = e }
            case 1: for x in 0...cx { grid[cy][x] = e }
            default: grid[cy] = blank()
            }
        case "L": if cy >= top && cy <= bottom { for _ in 0..<min(n1(), bottom - cy + 1) { grid.remove(at: bottom); grid.insert(blank(), at: cy) } }
        case "M": if cy >= top && cy <= bottom { for _ in 0..<min(n1(), bottom - cy + 1) { grid.remove(at: cy); grid.insert(blank(), at: bottom) } }
        case "@": for _ in 0..<min(n1(), cols - cx) { grid[cy].insert(e, at: cx); grid[cy].removeLast() }
        case "P": for _ in 0..<min(n1(), cols - cx) { grid[cy].remove(at: cx); grid[cy].append(e) }
        case "X": for x in cx..<min(cols, cx + n1()) { grid[cy][x] = e }
        case "S": scrollUp(n1())
        case "T": if !priv { scrollDown(n1()) }
        case "r":
            let t = p(0, 1) - 1, b = p(1, rows) - 1
            if t >= 0 && b < rows && t < b { top = t; bottom = b } else { top = 0; bottom = rows - 1 }
            cx = 0; cy = 0
        case "s": saved = (cx, cy)
        case "u": (cx, cy) = saved
        case "h", "l":
            let on = f == 0x68
            if lead == "?" {
                for m in nums.compactMap({ $0 }) {
                    switch m {
                    case 1: appCursor = on
                    case 25: cursorVisible = on
                    case 47, 1047, 1049:
                        if on && mainGrid == nil {
                            if m == 1049 { saved = (cx, cy); savedAttr = pen }
                            mainGrid = grid; grid = Array(repeating: blank(), count: rows)
                        } else if !on, let g = mainGrid {
                            grid = g; mainGrid = nil
                            if m == 1049 { (cx, cy) = saved; pen = savedAttr }
                        }
                    default: break
                    }
                }
            }
        case "n":
            if p(0, 0) == 6 { reply("\u{1b}[\(cy + 1);\(cx + 1)R") } else if p(0, 0) == 5 { reply("\u{1b}[0n") }
        case "c":
            if lead == ">" { reply("\u{1b}[>0;10;1c") } else if !priv { reply("\u{1b}[?1;2c") }
        default: break // t (window ops) and the rest change nothing on a text grid
        }
    }
}

/// A command running on a pseudo-terminal the daemon owns: no window, no focus. Output feeds a
/// VTScreen (what terminal_read returns) and the app's log file.
final class TermSession {
    let terminalId: String
    let appId: String
    let master: Int32
    let pid: pid_t
    let screen: VTScreen
    let lock = NSLock()
    var source: DispatchSourceRead?
    var ended = false
    let log: FileHandle?
    var bytesOut = 0

    init(terminalId: String, appId: String, master: Int32, pid: pid_t, rows: Int, cols: Int, logPath: String) {
        self.terminalId = terminalId; self.appId = appId; self.master = master; self.pid = pid
        screen = VTScreen(rows: rows, cols: cols)
        FileManager.default.createFile(atPath: logPath, contents: nil, attributes: [.posixPermissions: 0o600])
        log = FileHandle(forWritingAtPath: logPath)
        let src = DispatchSource.makeReadSource(fileDescriptor: master, queue: DispatchQueue(label: "term-\(terminalId)"))
        src.setEventHandler { [weak self] in self?.pump() }
        src.setCancelHandler { [master] in close(master) }
        source = src
        src.resume()
    }

    func pump() {
        var buf = [UInt8](repeating: 0, count: 65536)
        let n = read(master, &buf, buf.count)
        if n < 0 && (errno == EAGAIN || errno == EINTR) { return }
        if n <= 0 { lock.lock(); ended = true; lock.unlock(); source?.cancel(); try? log?.close(); return }
        let chunk = Array(buf[0..<n])
        lock.lock(); screen.feed(chunk); bytesOut += n; let answers = screen.replies; screen.replies = []; lock.unlock()
        // answers are best effort and never block the reader (the master is non-blocking)
        for a in answers { _ = a.withCString { write(master, $0, strlen($0)) } }
        try? log?.write(contentsOf: Data(chunk))
    }

    func send(_ bytes: [UInt8]) throws {
        lock.lock(); let gone = ended; lock.unlock()
        if gone { throw AWError("terminal \(terminalId) has ended") }
        // The master is non-blocking: a program that stops reading fills the pty buffer, and then
        // this gives up after 2 s instead of stalling the daemon.
        var off = 0
        let deadline = Date().addingTimeInterval(2)
        while off < bytes.count {
            let n = bytes[off...].withUnsafeBufferPointer { write(master, $0.baseAddress, $0.count) }
            if n > 0 { off += n; continue }
            if n < 0 && (errno == EAGAIN || errno == EINTR) {
                if Date() > deadline { throw AWError("terminal \(terminalId) is not reading its input (\(off) of \(bytes.count) bytes sent)") }
                var pfd = pollfd(fd: master, events: Int16(POLLOUT), revents: 0)
                _ = poll(&pfd, 1, 50)
                continue
            }
            throw AWError("could not write to terminal \(terminalId) (\(errno))")
        }
    }

    /// Keys in tmux send-keys grammar (Enter, Escape, Tab, Space, BSpace, Up, C-c, ctrl+c, M-x,
    /// F1-F12, Home, End, PageUp, PageDown, ...); anything else is sent as literal text.
    func keyBytes(_ k: String) -> [UInt8] {
        let esc: UInt8 = 0x1B
        var key = k
        var ctrl = false, meta = false
        let lower = k.lowercased()
        for (pre, isCtrl) in [("c-", true), ("ctrl+", true), ("ctrl-", true), ("control+", true), ("m-", false), ("alt+", false), ("meta+", false), ("option+", false)] where lower.hasPrefix(pre) && k.count > pre.count {
            key = String(k.dropFirst(pre.count)); if isCtrl { ctrl = true } else { meta = true }; break
        }
        lock.lock(); let app = screen.appCursor; lock.unlock()
        let arrows: [String: String] = ["up": "A", "down": "B", "right": "C", "left": "D"]
        func e(_ s: String) -> [UInt8] { [esc] + Array(s.utf8) }
        let named: [String: [UInt8]] = [
            "enter": [0x0D], "return": [0x0D], "kpenter": [0x0D], "escape": [esc], "esc": [esc], "tab": [0x09], "btab": e("[Z"),
            "space": [0x20], "bspace": [0x7F], "backspace": [0x7F], "delete": e("[3~"), "dc": e("[3~"),
            "insert": e("[2~"), "ic": e("[2~"), "home": e("[H"), "end": e("[F"),
            "pageup": e("[5~"), "ppage": e("[5~"), "pgup": e("[5~"), "pagedown": e("[6~"), "npage": e("[6~"), "pgdn": e("[6~"),
            "f1": e("OP"), "f2": e("OQ"), "f3": e("OR"), "f4": e("OS"), "f5": e("[15~"), "f6": e("[17~"), "f7": e("[18~"), "f8": e("[19~"),
            "f9": e("[20~"), "f10": e("[21~"), "f11": e("[23~"), "f12": e("[24~")]
        var out: [UInt8]
        if let a = arrows[key.lowercased()] { out = e((app ? "O" : "[") + a) }
        else if let b = named[key.lowercased()] { out = b }
        else { out = Array(key.utf8) }
        if ctrl, out.count == 1 {
            let c = out[0]
            if c >= 0x40 && c <= 0x7F { out = [c & 0x1F] } else if c == 0x20 || c == 0x32 { out = [0] } else if c == 0x3F { out = [0x7F] }
        }
        if meta { out = [esc] + out }
        return out
    }
}

/// Darwin's openpty (util.h), declared here.
@_silgen_name("openpty")
func c_openpty(_ amaster: UnsafeMutablePointer<Int32>, _ aslave: UnsafeMutablePointer<Int32>, _ name: UnsafeMutablePointer<CChar>?,
               _ termp: UnsafeMutablePointer<termios>?, _ winp: UnsafeMutablePointer<winsize>?) -> Int32

enum PtyExec {
    /// "agent-workspace-macos pty-exec PROGRAM ARGS...": runs in the new session posix_spawn made,
    /// takes the pty on stdin as its controlling terminal (so Ctrl-C and job control work), then
    /// becomes the program.
    static func main(_ args: [String]) -> Never {
        guard args.count > 2 else { exit(127) }
        _ = ioctl(0, 0x2000_7461 /* TIOCSCTTY */, 0)
        let argv = Array(args[2...]).map { strdup($0) } + [nil]
        execv(args[2], argv)
        perror("exec \(args[2])")
        exit(127)
    }
}

extension Workspace {
    func runInTerminal(_ s: J, allow: Allow) throws -> J {
        let t0 = Date()
        if let tp = str(s, "terminal_program") { throw AWError("terminal_program (\(tp)) does not apply on macOS: terminals here are daemon-owned pseudo-terminals with no window") }
        var cmd = ((s["command"] as? [Any]) ?? []).compactMap { $0 as? String }
        if cmd.isEmpty, let c = str(s, "command"), !c.isEmpty { cmd = ["/bin/sh", "-c", c] }
        var env = ProcessInfo.processInfo.environment
        for (k, v) in Workspace.envPairs(s["env"]) { env[k] = v }
        for k in env.keys where k.hasPrefix("AGENT_WORKSPACE_") { env.removeValue(forKey: k) }
        if cmd.isEmpty { cmd = [env["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/zsh", "-l"] }
        var cwd: String? = nil
        if let c = str(s, "cwd") {
            let e = (c as NSString).expandingTildeInPath
            if !e.hasPrefix("/") { throw AWError("cwd must be an absolute path (or start with ~): \(c)") }
            var isDir: ObjCBool = false
            if !FileManager.default.fileExists(atPath: e, isDirectory: &isDir) || !isDir.boolValue { throw AWError("cwd \(e) is not a folder") }
            cwd = URL(fileURLWithPath: e).standardizedFileURL.path
        }
        if cmd[0].contains("/") && !(cmd[0] as NSString).expandingTildeInPath.hasPrefix("/") && cwd == nil { throw AWError("\(cmd[0]) is relative to a folder: give cwd, or an absolute path") }
        guard let exe = Workspace.which(cmd[0], path: env["PATH"], cwd: cwd) else { throw AWError("command \(cmd[0]) not found") }
        try allow.checkCommand(exe)
        let rows = min(max(int(s, "rows") ?? 40, 5), 300), cols = min(max(int(s, "columns") ?? 120, 20), 500)
        env["TERM"] = "xterm-256color"
        env["COLUMNS"] = "\(cols)"; env["LINES"] = "\(rows)"
        env["AGENT_WORKSPACE_ID"] = id
        env["AGENT_WORKSPACE_DISPLAY_ID"] = "\(display.id)"
        let tid = str(s, "terminal_id") ?? { lock.lock(); defer { lock.unlock() }; var n = terminals.count + 1; while terminals["term-\(n)"] != nil { n += 1 }; return "term-\(n)" }()
        if tid.isEmpty || tid.count > 40 || !tid.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) { throw AWError("terminal_id must be 1-40 letters, digits, '-' or '_'") }
        lock.lock(); let taken = terminals[tid] != nil; lock.unlock()
        if taken { throw AWError("terminal_id \(tid) is in use") }
        if bool(s, "dry_run") == true { return ["dry_run": true, "terminal_id": tid, "would_run": [exe] + cmd.dropFirst(), "cwd": nn(cwd), "rows": rows, "columns": cols] }

        var m: Int32 = -1, sl: Int32 = -1
        var wsz = winsize(ws_row: UInt16(rows), ws_col: UInt16(cols), ws_xpixel: 0, ws_ypixel: 0)
        if c_openpty(&m, &sl, nil, nil, &wsz) != 0 { throw AWError("openpty failed (\(errno))") }
        defer { close(sl) }
        _ = fcntl(m, F_SETFD, FD_CLOEXEC)
        _ = fcntl(m, F_SETFL, fcntl(m, F_GETFL) | O_NONBLOCK)
        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        var defs = sigset_t()
        sigemptyset(&defs); for sg in [SIGPIPE, SIGCHLD, SIGINT, SIGTERM, SIGHUP, SIGQUIT, SIGTSTP] { sigaddset(&defs, sg) }
        posix_spawnattr_setsigdefault(&attr, &defs)
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_CLOEXEC_DEFAULT))
        var fa: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&fa)
        defer { posix_spawn_file_actions_destroy(&fa) }
        for fd in Int32(0)...2 { posix_spawn_file_actions_adddup2(&fa, sl, fd) }
        if let c = cwd { _ = spawnChdir(&fa, c) }
        let me = Bundle.main.executablePath ?? CommandLine.arguments[0]
        let argv = ([me, "pty-exec", exe] + cmd.dropFirst()).map { strdup($0) } + [nil]
        let envp = env.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { argv.forEach { free($0) }; envp.forEach { free($0) } }
        var pid: pid_t = 0
        let rc = posix_spawn(&pid, me, &fa, &attr, argv, envp)
        if rc != 0 { close(m); throw AWError("could not start the terminal: \(String(cString: strerror(rc)))") }
        lock.lock(); let appId = "app-\(nextApp)"; nextApp += 1; lock.unlock()
        let runs = wsDir(id).appendingPathComponent("runs")
        try? FileManager.default.createDirectory(at: runs, withIntermediateDirectories: true)
        let logPath = runs.appendingPathComponent("\(appId).out").path
        let tty = ttyName(m)
        let t = TermSession(terminalId: tid, appId: appId, master: m, pid: pid, rows: rows, cols: cols, logPath: logPath)
        let app = AgentApp(appId: appId, name: str(s, "title") ?? str(s, "name") ?? tid, pid: pid, command: cmd.joined(separator: " "), started: now(), ref: nil, startTime: Proc.startTime(pid), terminal: tid)
        lock.lock(); apps.append(app); terminals[tid] = t; lock.unlock()
        saveManifest()
        event("run_in_terminal", ["app_id": appId, "terminal_id": tid, "pid": Int(pid), "command": app.command])
        // give the program a moment to draw its first screen
        let wait = Double(min(max(int(s, "timeout_ms") ?? 400, 0), 10000)) / 1000
        let tw = Date()
        while Date().timeIntervalSince(tw) < wait {
            t.lock.lock(); let n = t.bytesOut; t.lock.unlock()
            if n > 0 && Date().timeIntervalSince(tw) > 0.2 { break }
            Thread.sleep(forTimeInterval: 0.02)
        }
        return ["terminal_id": tid, "app_id": appId, "pid": Int(pid), "command": [exe] + cmd.dropFirst(), "rows": rows, "columns": cols,
                "pane_tty": nn(tty), "log_path": logPath, "window": NSNull(),
                "note": "no window: a pseudo-terminal owned by the workspace daemon; read it with workspace_terminal_read, type with workspace_terminal_input",
                "ms": Int(Date().timeIntervalSince(t0) * 1000)]
    }

    func ttyName(_ master: Int32) -> String? {
        guard let p = ptsname(master) else { return nil }
        return String(cString: p)
    }

    func terminal(_ s: J) throws -> TermSession {
        lock.lock(); defer { lock.unlock() }
        if let t = str(s, "terminal_id") {
            guard let x = terminals[t] else { throw AWError("no terminal \(t); terminals: \(terminals.keys.sorted().joined(separator: ", "))") }
            return x
        }
        if terminals.count == 1 { return terminals.values.first! }
        if terminals.isEmpty { throw AWError("no terminal; call workspace_run_in_terminal") }
        // several, but only one still running: that one
        let live = terminals.values.filter { t in t.lock.lock(); defer { t.lock.unlock() }; return !t.ended }
        if live.count == 1 { return live[0] }
        throw AWError("several terminals (\(terminals.keys.sorted().joined(separator: ", "))); pass terminal_id")
    }

    func terminalStep(_ action: String, _ s: J) throws -> J {
        let t = try terminal(s)
        switch action {
        case "terminal_read":
            let keep = bool(s, "preserve_trailing_spaces") ?? false
            let hist = min(max(int(s, "history_lines") ?? 0, 0), 2000)
            t.lock.lock()
            let lines = t.screen.text(keepSpaces: keep)
            let history = hist > 0 ? Array(t.screen.history.suffix(hist)) : []
            let cur: J = ["x": t.screen.cx, "y": t.screen.cy, "visible": t.screen.cursorVisible]
            let title = t.screen.title, alt = t.screen.mainGrid != nil, ended = t.ended
            let runs = bool(s, "attributes") == true ? t.screen.styledRuns() : nil
            t.lock.unlock()
            reap()
            let app = appList().first { $0.appId == t.appId }
            var j: J = ["terminal_id": t.terminalId, "app_id": t.appId, "rows": t.screen.rows, "columns": t.screen.cols, "text": lines.joined(separator: "\n"),
                        "cursor": cur, "title": title, "alternate_screen": alt, "running": !ended && (app?.alive ?? false)]
            if hist > 0 { j["history"] = history.joined(separator: "\n") }
            if let r = runs { j["attributes"] = r; j["attributes_note"] = "runs of cells whose colours or style differ from the default; colours are names (0-15), palette:N (256 colours) or #rrggbb" }
            if let st = exitStatus(t.pid) { if st & 0x7f == 0 { j["exit_code"] = Int((st >> 8) & 0xff) } else { j["signal"] = Int(st & 0x7f) } }
            return j
        case "terminal_input":
            let keys = ((s["keys"] as? [Any]) ?? []).compactMap { $0 as? String }
            let text = str(s, "text")
            if keys.isEmpty && (text ?? "").isEmpty { throw AWError("give text and/or keys") }
            let delay = min(max(int(s, "delay_ms") ?? 0, 0), 5000)
            var sent = 0
            if let x = text, !x.isEmpty { let b = Array(x.utf8); try t.send(b); sent += b.count }
            for (i, k) in keys.enumerated() {
                if (i > 0 || text != nil), delay > 0 { Thread.sleep(forTimeInterval: Double(delay) / 1000) }
                let b = t.keyBytes(k); try t.send(b); sent += b.count
            }
            let settle = min(max(int(s, "wait_ms") ?? 100, 0), 10000)
            if settle > 0 { Thread.sleep(forTimeInterval: Double(settle) / 1000) }
            return ["terminal_id": t.terminalId, "text_chars": (text ?? "").count, "keys": keys, "bytes": sent]
        default:
            throw AWError("unknown terminal action \(action)")
        }
    }
}
