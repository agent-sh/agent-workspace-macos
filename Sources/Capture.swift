import Foundation
import ScreenCaptureKit
import AppKit

enum Capture {
    /// Synchronous wrapper: ScreenCaptureKit is async.
    static func sync<T>(_ f: @escaping () async throws -> T) throws -> T {
        let sem = DispatchSemaphore(value: 0)
        var result: Result<T, Error>!
        Task.detached { do { result = .success(try await f()) } catch { result = .failure(error) }; sem.signal() }
        sem.wait()
        return try result.get()
    }

    static func display(_ id: CGDirectDisplayID, maxWidth: Int?) throws -> CGImage {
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

    static func window(_ wid: Int, maxWidth: Int?) throws -> CGImage {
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

    static func png(_ img: CGImage) -> Data {
        NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:]) ?? Data()
    }
}
