import Foundation

/// Minimal Unix-domain socket server and client: one JSON line in, one JSON line out.
enum Sock {
    static func addr(_ path: String) -> sockaddr_un {
        var a = sockaddr_un()
        a.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        withUnsafeMutableBytes(of: &a.sun_path) { p in
            for (i, b) in bytes.prefix(p.count - 1).enumerated() { p[i] = b }
            p[min(bytes.count, p.count - 1)] = 0
        }
        return a
    }

    static func readLine(_ fd: Int32) -> String? {
        var data = Data()
        var buf = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = read(fd, &buf, buf.count)
            if n <= 0 { return data.isEmpty ? nil : String(data: data, encoding: .utf8) }
            data.append(buf, count: n)
            if let i = data.firstIndex(of: 10) { return String(data: data[..<i], encoding: .utf8) }
        }
    }

    static func writeAll(_ fd: Int32, _ s: String) {
        let d = Array((s + "\n").utf8)
        var off = 0
        while off < d.count {
            let n = d[off...].withUnsafeBufferPointer { write(fd, $0.baseAddress, $0.count) }
            if n <= 0 { return }
            off += n
        }
    }

    static func serve(path: String, handle: @escaping (String) -> String) throws {
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var a = addr(path)
        let r = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        if r != 0 { throw AWError("bind \(path) failed: \(errno)") }
        chmod(path, 0o600)
        listen(fd, 16)
        Thread.detachNewThread {
            while true {
                let c = accept(fd, nil, nil)
                if c < 0 { continue }
                // one request per connection, handled on its own thread
                Thread.detachNewThread {
                    if let line = readLine(c) { writeAll(c, handle(line)) }
                    close(c)
                }
            }
        }
    }

    static func call(path: String, _ request: J, timeout: Double = 600) throws -> J {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        defer { close(fd) }
        var a = addr(path)
        let r = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        if r != 0 { throw AWError("workspace daemon not running") }
        var tv = timeval(tv_sec: Int(timeout), tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        writeAll(fd, toJSON(request))
        guard let line = readLine(fd), let j = fromJSON(line) as? J else { throw AWError("no answer from the workspace daemon") }
        return j
    }
}
