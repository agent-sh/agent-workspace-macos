import Foundation
import AppKit

typealias J = [String: Any]

func log(_ items: Any...) {
    let s = items.map { "\($0)" }.joined(separator: " ") + "\n"
    FileHandle.standardError.write(s.data(using: .utf8)!)
}

/// An optional as a JSON value (null when missing).
func nn(_ v: Any?) -> Any { v ?? NSNull() }

func now() -> Int { Int(Date().timeIntervalSince1970) }

func toJSON(_ v: Any, pretty: Bool = false) -> String {
    guard JSONSerialization.isValidJSONObject(v) else {
        let d = try? JSONSerialization.data(withJSONObject: ["error": "unserializable value: \(v)"])
        return d.flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }
    let d = try! JSONSerialization.data(withJSONObject: v, options: pretty ? [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes] : [.sortedKeys, .withoutEscapingSlashes])
    return String(data: d, encoding: .utf8)!
}

func fromJSON(_ s: String) -> Any? {
    guard let d = s.data(using: .utf8) else { return nil }
    return try? JSONSerialization.jsonObject(with: d, options: [.fragmentsAllowed])
}

struct AWError: Error, CustomStringConvertible {
    let description: String
    init(_ s: String) { description = s }
}

func str(_ j: J, _ k: String) -> String? { j[k] as? String }
/// Numbers from agents are clamped to a sane range so no input can trap the daemon.
let numLimit = 1_000_000_000.0
func int(_ j: J, _ k: String) -> Int? {
    guard let d = dbl(j, k) else { return nil }
    return Int(d.rounded())
}
func dbl(_ j: J, _ k: String) -> Double? {
    var d: Double?
    // JSON true/false are CFBoolean; "is Bool" would also match the numbers 0 and 1.
    if let n = j[k] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() { d = n.doubleValue }
    else if let s = j[k] as? String { d = Double(s.trimmingCharacters(in: .whitespaces)) }
    guard let v = d, v.isFinite else { return nil }
    return min(max(v, -numLimit), numLimit)
}
func bool(_ j: J, _ k: String) -> Bool? { j[k] as? Bool }

let stateRoot: URL = {
    let u = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/agent-workspace-macos")
    try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u
}()

func wsDir(_ id: String) -> URL {
    let u = stateRoot.appendingPathComponent(id)
    try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u
}

/// Sockets live in a short per-user folder: sun_path holds only 104 bytes.
let socketDir: String = {
    let d = "/tmp/agentws-\(getuid())"
    mkdir(d, 0o700)
    chmod(d, 0o700)
    return d
}()
func socketPath(_ id: String) -> String { "\(socketDir)/\(id).sock" }

func validID(_ id: String) throws {
    let ok = !id.isEmpty && id.count <= 40 && id.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
    if !ok { throw AWError("workspace id must be 1-40 letters, digits, '-' or '_'") }
}

/// Run a command and return its output (stdout+stderr).
@discardableResult
func run(_ args: [String], timeout: Double = 10) -> (Int32, String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    p.arguments = args
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = pipe
    do { try p.run() } catch { return (-1, "\(error)") }
    // Read while it runs: a command that writes more than the pipe holds would block otherwise.
    var data = Data()
    let reader = Thread { data = pipe.fileHandleForReading.readDataToEndOfFile() }
    reader.start()
    let deadline = Date().addingTimeInterval(timeout)
    while p.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
    var timedOut = false
    if p.isRunning { timedOut = true; p.terminate() }
    p.waitUntilExit()
    while !reader.isFinished { Thread.sleep(forTimeInterval: 0.01) }
    let out = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
    return (timedOut ? -2 : p.terminationStatus, out.trimmingCharacters(in: .whitespacesAndNewlines))
}
