import Foundation
import AppKit

let version = "0.5.1"

// The pty helper becomes the user's program at once, before any handler is set.
if CommandLine.arguments.count > 1 && CommandLine.arguments[1] == "pty-exec" { PtyExec.main(CommandLine.arguments) }

signal(SIGPIPE, SIG_IGN)
var argv = CommandLine.arguments
// --permissions FILE (before or after the command) becomes the environment variable the
// daemon reads; it is never taken from positional arguments.
if let i = argv.firstIndex(of: "--permissions"), i + 1 < argv.count {
    setenv("AGENT_WORKSPACE_PERMISSIONS", argv[i + 1], 1)
    argv.removeSubrange(i...(i + 1))
}
MCP.allow = Allow.load()

switch argv.count > 1 ? argv[1] : "mcp" {
case "mcp":
    signal(SIGCHLD, SIG_IGN) // daemons and viewers are reaped automatically
    MCP.serve()
case "daemon":
    let id = argv.count > 2 ? argv[2] : "default"
    let env = ProcessInfo.processInfo.environment
    Daemon.main(id: id, width: Int(env["AGENT_WORKSPACE_WIDTH"] ?? "") ?? 1440, height: Int(env["AGENT_WORKSPACE_HEIGHT"] ?? "") ?? 900,
                purpose: env["AGENT_WORKSPACE_PURPOSE"].flatMap { $0.isEmpty ? nil : $0 }, allow: MCP.allow)
case "capture":
    Capture.main(argv)
case "viewer":
    Viewer.main(id: argv.count > 2 ? argv[2] : "default")
case "doctor":
    print(toJSON(MCP.doctor(skipTCC: argv.contains("--no-tcc")), pretty: true))
case "version", "--version":
    print("agent-workspace-macos \(version)")
default:
    FileHandle.standardError.write("usage: agent-workspace-macos [mcp|daemon ID|viewer ID|doctor [--no-tcc]|version] [--permissions FILE]\n".data(using: .utf8)!)
    exit(2)
}
