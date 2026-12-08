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
    guard JSONSerialization.isValidJSONObject(v) else { return "\(v)" }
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
func int(_ j: J, _ k: String) -> Int? {
    if let i = j[k] as? Int { return i }
    if let d = j[k] as? Double { return Int(d) }
    if let s = j[k] as? String { return Int(s) }
    return nil
}
func dbl(_ j: J, _ k: String) -> Double? {
    if let d = j[k] as? Double { return d }
    if let i = j[k] as? Int { return Double(i) }
    if let s = j[k] as? String { return Double(s) }
    return nil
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

func socketPath(_ id: String) -> String { stateRoot.appendingPathComponent("\(id).sock").path }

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
    let deadline = Date().addingTimeInterval(timeout)
    while p.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
    if p.isRunning { p.terminate() }
    let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    return (p.terminationStatus, out.trimmingCharacters(in: .whitespacesAndNewlines))
}
