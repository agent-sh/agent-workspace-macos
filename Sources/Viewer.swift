import AppKit

/// A small always-on-top window on the user's screen that mirrors the workspace display.
/// P pauses the agent, R resumes, S stops the workspace (after a confirmation).
final class ViewerDelegate: NSObject, NSApplicationDelegate {
    let id: String
    var window: NSWindow!
    let imageView = NSImageView()
    let label = NSTextField(labelWithString: "")
    var displayID: CGDirectDisplayID = 0

    init(id: String) { self.id = id }

    func applicationDidFinishLaunching(_ n: Notification) {
        window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 560, height: 380), styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        window.title = "Agent workspace: \(id)"
        window.level = .floating
        let v = NSView(frame: window.contentView!.bounds)
        v.autoresizingMask = [.width, .height]
        imageView.frame = NSRect(x: 0, y: 24, width: v.bounds.width, height: v.bounds.height - 24)
        imageView.autoresizingMask = [.width, .height]
        imageView.imageScaling = .scaleProportionallyUpOrDown
        label.frame = NSRect(x: 8, y: 4, width: v.bounds.width - 16, height: 18)
        label.autoresizingMask = [.width]
        v.addSubview(imageView); v.addSubview(label)
        window.contentView = v
        window.makeKeyAndOrderFront(nil)
        if AeroSpace.available { run(["aerospace", "layout", "floating", "--window-id", "\(window.windowNumber)"], timeout: 3) }
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in self?.key(e.charactersIgnoringModifiers ?? ""); return nil }
        Timer.scheduledTimer(withTimeInterval: 0.8, repeats: true) { [weak self] _ in self?.refresh() }
        refresh()
    }

    func refresh() {
        if displayID == 0, let d = try? Data(contentsOf: wsDir(id).appendingPathComponent("manifest.json")), let m = try? JSONSerialization.jsonObject(with: d) as? J { displayID = CGDirectDisplayID(int(m, "display") ?? 0) }
        let mode = MCP.control()["mode"] as? String ?? "active"
        let live = MCP.daemonAlive(id)
        label.stringValue = live ? "\(id): \(mode)     P pause   R resume   S stop" : "\(id): not running"
        guard live, displayID != 0 else { return }
        DispatchQueue.global().async { [weak self] in
            guard let self = self, let img = try? Capture.display(self.displayID, maxWidth: 1100) else { return }
            DispatchQueue.main.async { self.imageView.image = NSImage(cgImage: img, size: NSSize(width: img.width, height: img.height)) }
        }
    }

    func key(_ c: String) {
        switch c.lowercased() {
        case "p": MCP.setControl("paused", "paused from the viewer")
        case "r": MCP.setControl("active", "resumed from the viewer")
        case "s":
            let a = NSAlert(); a.messageText = "Stop workspace \(id)?"; a.informativeText = "Every app in it will quit."
            a.addButton(withTitle: "Stop"); a.addButton(withTitle: "Cancel")
            if a.runModal() == .alertFirstButtonReturn {
                MCP.setControl("paused", "stopped from the viewer")
                _ = try? Sock.call(path: socketPath(id), ["tool": "workspace_stop", "args": [:]])
            }
        default: break
        }
        refresh()
    }
}

enum Viewer {
    static func main(id: String) -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let d = ViewerDelegate(id: id)
        app.delegate = d
        app.run()
        exit(0)
    }
}
