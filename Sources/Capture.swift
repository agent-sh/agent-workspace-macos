import Foundation
import ScreenCaptureKit
import AppKit

/// macOS keeps one ScreenCaptureKit connection per program: a second process of the same program
/// takes it from the first, which takes it back, and neither ever gets a picture. So no daemon
/// holds one. Each capture is a short process of its own (`capture`), and a file lock lets one run
/// at a time over all workspaces of this user.
enum Capture {
    /// wait: how long to stand in line for the lock; 0 gives up at once.
    static func display(_ id: CGDirectDisplayID, maxWidth: Int?, wait: TimeInterval = 60) throws -> CGImage { try shot("display", Int(id), maxWidth, wait) }
    static func window(_ wid: Int, maxWidth: Int?) throws -> CGImage { try shot("window", wid, maxWidth, 60) }

    private static func shot(_ kind: String, _ id: Int, _ maxWidth: Int?, _ wait: TimeInterval) throws -> CGImage {
        let fd = open(stateRoot.appendingPathComponent("capture.lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw AWError("no capture lock: \(String(cString: strerror(errno)))") }
        defer { close(fd) }
        let until = Date().addingTimeInterval(wait)
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            if Date() > until { throw AWError("another workspace is still taking a screenshot") }
            usleep(10_000)
        }
        let p = Process(), out = Pipe(), err = Pipe()
        guard let exe = Bundle.main.executableURL else { throw AWError("screen capture could not start") }
        p.executableURL = exe
        p.arguments = ["capture", kind, String(id), String(maxWidth ?? 0)]
        // The child has the lock as its stdin, so the lock lasts as long as the capture, also when this daemon ends first.
        p.standardInput = FileHandle(fileDescriptor: fd, closeOnDealloc: false); p.standardOutput = out; p.standardError = err
        try p.run()
        let pid = p.processIdentifier
        let late = DispatchWorkItem { kill(pid, SIGKILL) }
        DispatchQueue.global().asyncAfter(deadline: .now() + 17, execute: late)
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let said = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        late.cancel()
        guard let img = NSBitmapImageRep(data: data)?.cgImage else { throw AWError(said.isEmpty ? "screen capture failed" : said) }
        return img
    }

    /// The short process: capture display|window ID MAXWIDTH, PNG on stdout.
    static func main(_ a: [String]) -> Never {
        do {
            guard a.count == 5, let id = Int(a[3]), let mw = Int(a[4]) else { throw AWError("usage: capture display|window ID MAXWIDTH") }
            let max = mw > 0 ? mw : nil
            _ = CGMainDisplayID() // connects this process to the window server; a window capture asserts without it
            FileHandle.standardOutput.write(png(a[2] == "window" ? try ownWindow(id, maxWidth: max) : try ownDisplay(CGDirectDisplayID(id), maxWidth: max)))
            exit(0)
        } catch { FileHandle.standardError.write("\(error)".data(using: .utf8)!); exit(1) }
    }

    /// Synchronous wrapper: ScreenCaptureKit is async.
    private static func sync<T>(_ f: @escaping () async throws -> T) throws -> T {
        let sem = DispatchSemaphore(value: 0)
        var result: Result<T, Error>!
        Task.detached { do { result = .success(try await f()) } catch { result = .failure(error) }; sem.signal() }
        if sem.wait(timeout: .now() + 15) == .timedOut { throw AWError("screen capture timed out") }
        return try result.get()
    }

    private static func ownDisplay(_ id: CGDirectDisplayID, maxWidth: Int?) throws -> CGImage {
        try sync {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let d = content.displays.first(where: { $0.displayID == id }) else { throw AWError("workspace display not capturable") }
            let conf = SCStreamConfiguration()
            var w = d.width, h = d.height
            if let m = maxWidth, w > m { h = h * m / w; w = m }
            conf.width = w; conf.height = h; conf.showsCursor = false
            return try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(display: d, excludingWindows: []), configuration: conf)
        }
    }

    private static func ownWindow(_ wid: Int, maxWidth: Int?) throws -> CGImage {
        try sync {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            guard let w = content.windows.first(where: { Int($0.windowID) == wid }) else { throw AWError("window \(wid) not capturable") }
            let conf = SCStreamConfiguration()
            var ww = Int(w.frame.width), hh = Int(w.frame.height)
            if let m = maxWidth, ww > m { hh = hh * m / ww; ww = m }
            conf.width = ww; conf.height = hh; conf.showsCursor = false; conf.ignoreShadowsSingleWindow = true
            return try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: w), configuration: conf)
        }
    }

    /// JPEG (quality 0.82) by default: 5-10x smaller than PNG for screen content with photos;
    /// AGENT_WORKSPACE_IMAGE=png for exact pixels.
    static let usePNG = ProcessInfo.processInfo.environment["AGENT_WORKSPACE_IMAGE"] == "png"
    static var mime: String { usePNG ? "image/png" : "image/jpeg" }
    static func encode(_ img: CGImage) -> Data {
        let rep = NSBitmapImageRep(cgImage: img)
        if usePNG { return rep.representation(using: .png, properties: [:]) ?? Data() }
        return rep.representation(using: .jpeg, properties: [.compressionFactor: 0.82]) ?? Data()
    }

    static func png(_ img: CGImage) -> Data {
        NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:]) ?? Data()
    }
}
