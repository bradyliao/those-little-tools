import Foundation

struct ShellResult {
    let status: Int32
    let stdout: String
    let stderr: String
    var ok: Bool { status == 0 }
}

/// Runs built-in command-line tools (networkquality, dot_clean, ...).
enum Shell {
    /// Runs a program and waits for it off the main thread.
    /// `onStart` receives the Process so callers can cancel it.
    static func run(_ path: String, _ args: [String], onStart: ((Process) -> Void)? = nil) async -> ShellResult {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: path)
                p.arguments = args
                let out = Pipe(), err = Pipe()
                p.standardOutput = out
                p.standardError = err
                do {
                    try p.run()
                } catch {
                    cont.resume(returning: ShellResult(status: -1, stdout: "", stderr: error.localizedDescription))
                    return
                }
                onStart?(p)
                // Read both pipes at once so a full pipe can't block the process.
                var outData = Data(), errData = Data()
                let group = DispatchGroup()
                group.enter()
                DispatchQueue.global().async {
                    outData = out.fileHandleForReading.readDataToEndOfFile()
                    group.leave()
                }
                group.enter()
                DispatchQueue.global().async {
                    errData = err.fileHandleForReading.readDataToEndOfFile()
                    group.leave()
                }
                group.wait()
                p.waitUntilExit()
                cont.resume(returning: ShellResult(
                    status: p.terminationStatus,
                    stdout: String(decoding: outData, as: UTF8.self),
                    stderr: String(decoding: errData, as: UTF8.self)
                ))
            }
        }
    }

    /// Runs a shell script as root after the standard macOS admin password prompt.
    static func runAsAdmin(_ command: String) async -> ShellResult {
        await withCheckedContinuation { cont in
            DispatchQueue.main.async {
                let escaped = command
                    .replacingOccurrences(of: "\\", with: "\\\\")
                    .replacingOccurrences(of: "\"", with: "\\\"")
                let source = "do shell script \"\(escaped)\" with administrator privileges"
                var error: NSDictionary?
                let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
                if let error {
                    let msg = error[NSAppleScript.errorMessage] as? String ?? "Failed"
                    let code = error[NSAppleScript.errorNumber] as? Int ?? -1
                    cont.resume(returning: ShellResult(status: Int32(code), stdout: "", stderr: msg))
                } else {
                    cont.resume(returning: ShellResult(status: 0, stdout: result?.stringValue ?? "", stderr: ""))
                }
            }
        }
    }

    /// Quotes a string for /bin/sh.
    static func quote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
