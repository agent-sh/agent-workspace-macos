import Foundation
import AppKit

let version = "0.1.0"

var argv = CommandLine.arguments
var permissions: String?
if let i = argv.firstIndex(of: "--permissions"), i + 1 < argv.count {
    permissions = argv[i + 1]
    argv.removeSubrange(i...(i + 1))
}
if let p = permissions ?? ProcessInfo.processInfo.environment["AGENT_WORKSPACE_PERMISSIONS"],
   let d = try? Data(contentsOf: URL(fileURLWithPath: p)), let j = try? JSONSerialization.jsonObject(with: d) as? J {
    MCP.allow = (j["apps"] as? [String]) ?? []
    MCP.permissionsPath = p
}

switch argv.count > 1 ? argv[1] : "mcp" {
case "mcp":
    MCP.serve()
case "daemon":
    let id = argv.count > 2 ? argv[2] : "default"
    Daemon.main(id: id, width: argv.count > 3 ? Int(argv[3]) ?? 1440 : 1440, height: argv.count > 4 ? Int(argv[4]) ?? 900 : 900,
                purpose: argv.count > 5 && !argv[5].isEmpty ? argv[5] : nil, allow: MCP.allow)
case "viewer":
    Viewer.main(id: argv.count > 2 ? argv[2] : "default")
case "doctor":
    print(toJSON(MCP.doctor(), pretty: true))
case "version", "--version":
    print("agent-workspace-macos \(version)")
default:
    FileHandle.standardError.write("usage: agent-workspace-macos [mcp|daemon ID|viewer ID|doctor|version] [--permissions FILE]\n".data(using: .utf8)!)
    exit(2)
}
