import AppKit

/// A small always-on-top window on the user's screen that mirrors the workspace display.
/// P pauses the agent, R resumes, S stops the workspace (after a confirmation).
final class ViewerDelegate: NSObject, NSApplicationDelegate {
    let id: String
    var window: NSWindow!
    let imageView = NSImageView()
    let label = NSTextField(labelWithString: "")
    var displayID: CGDirectDisplayID = 0
    var capturing = false
    var goneSince: Date?

    init(id: String) { self.id = id }

    /// The viewer registry (workspace_list_viewers / workspace_close_viewer): one file per viewer.
    static var registryDir: URL { stateRoot.appendingPathComponent("viewers") }
    var registryFile: URL { ViewerDelegate.registryDir.appendingPathComponent("\(getpid()).json") }

    func applicationWillTerminate(_ n: Notification) { try? FileManager.default.removeItem(at: registryFile) }

    func applicationDidFinishLaunching(_ n: Notification) {
        try? FileManager.default.createDirectory(at: ViewerDelegate.registryDir, withIntermediateDirectories: true)
        let row: J = ["pid": Int(getpid()), "id": id, "start_time": Proc.startTime(getpid()), "started": now(), "executable": Bundle.main.executablePath ?? ""]
        try? JSONSerialization.data(withJSONObject: row).write(to: registryFile, options: .atomic)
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
        // the display id changes when the workspace restarts
        if let d = try? Data(contentsOf: wsDir(id).appendingPathComponent("manifest.json")), let m = try? JSONSerialization.jsonObject(with: d) as? J { displayID = CGDirectDisplayID(int(m, "display") ?? 0) }
        let mode = MCP.control()["mode"] as? String ?? "active"
        let live = MCP.daemonAlive(id)
        label.stringValue = live ? "\(id): \(mode)     P pause   R resume   S stop" : "\(id): not running"
        if !live {
            if goneSince == nil { goneSince = Date() }
            if Date().timeIntervalSince(goneSince!) > 15 { NSApp.terminate(nil) }
            return
        }
        goneSince = nil
        guard !capturing else { return }
        capturing = true
        let path = socketPath(id)
        DispatchQueue.global().async { [weak self] in
            let r = try? Sock.call(path: path, ["tool": "viewer_frame"], timeout: 10)
            let data = (r?["images"] as? [String])?.first.flatMap { Data(base64Encoded: $0) }
            DispatchQueue.main.async {
                self?.capturing = false
                if let d = data, let img = NSImage(data: d) { self?.imageView.image = img }
            }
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
