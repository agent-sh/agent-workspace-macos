import Foundation

/// Minimal Unix-domain socket server and client: one JSON line in, one JSON line out.
enum Sock {
    static func addr(_ path: String) throws -> sockaddr_un {
        var a = sockaddr_un()
        a.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let cap = MemoryLayout.size(ofValue: a.sun_path)
        if bytes.count >= cap { throw AWError("socket path too long: \(path)") }
        withUnsafeMutableBytes(of: &a.sun_path) { p in
            for (i, b) in bytes.enumerated() { p[i] = b }
            p[bytes.count] = 0
        }
        return a
    }

    static func noSigPipe(_ fd: Int32) {
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    }

    static func readLine(_ fd: Int32) -> String? {
        var data = Data()
        var buf = [UInt8](repeating: 0, count: 1 << 20)
        while true {
            let n = read(fd, &buf, buf.count)
            if n <= 0 { return data.isEmpty ? nil : String(data: data, encoding: .utf8) }
            let start = data.count
            data.append(buf, count: n)
            // look for the newline only in the bytes just read
            if let i = data[start...].firstIndex(of: 10) { return String(data: data[..<i], encoding: .utf8) }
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
        if fd < 0 { throw AWError("socket() failed: \(errno)") }
        var a = try addr(path)
        let r = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        if r != 0 { throw AWError("bind \(path) failed: \(errno)") }
        chmod(path, 0o600)
        if listen(fd, 16) != 0 { throw AWError("listen failed: \(errno)") }
        Thread.detachNewThread {
            while true {
                let c = accept(fd, nil, nil)
                if c < 0 { usleep(50_000); continue }
                noSigPipe(c)
                Thread.detachNewThread {
                    if let line = readLine(c) { writeAll(c, handle(line)) }
                    close(c)
                }
            }
        }
    }

    static func call(path: String, _ request: J, timeout: Double = 900) throws -> J {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        if fd < 0 { throw AWError("socket() failed") }
        defer { close(fd) }
        noSigPipe(fd)
        var a = try addr(path)
        let r = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        if r != 0 { throw AWError("workspace daemon not running") }
        var tv = timeval(tv_sec: Int(timeout), tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        writeAll(fd, toJSON(request))
        guard let line = readLine(fd), let j = fromJSON(line) as? J else { throw AWError("no answer from the workspace daemon") }
        return j
    }
}
