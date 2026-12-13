import Darwin
import Foundation

public struct CommandResult: Sendable {
    public let status: Int32
    public let output: Data
    public let errors: String
    /// It ran past its time limit and was stopped.
    public let timedOut: Bool

    public init(status: Int32, output: Data, errors: String, timedOut: Bool = false) {
        self.status = status; self.output = output; self.errors = errors; self.timedOut = timedOut
    }
}

/// Runs a command-line tool off the main thread. Arguments are passed as an array, never through a shell.
public enum Shell {
    /// Output beyond this is dropped, so a runaway tool can't fill memory.
    static let outputLimit = 32 << 20

    /// - Parameter input: what the tool reads, if anything; otherwise it reads nothing.
    public static func run(_ path: String, _ arguments: [String], environment: [String: String] = [:],
                           input: Data? = nil, timeout: TimeInterval = 120) async -> CommandResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: runNow(path, arguments, environment: environment, input: input, timeout: timeout))
            }
        }
    }

    private static func runNow(_ path: String, _ arguments: [String], environment: [String: String], input: Data?,
                               timeout: TimeInterval) -> CommandResult {
        let fm = FileManager.default
        // Both streams go to private files, not pipes: nothing can block on a full pipe, and a helper a tool leaves
        // running can't keep us waiting by holding a pipe open.
        let base = fm.temporaryDirectory.appendingPathComponent("updater-\(UUID().uuidString)")
        let outFile = base.appendingPathExtension("out"), errFile = base.appendingPathExtension("err")
        let inFile = base.appendingPathExtension("in")
        for file in [outFile, errFile] { fm.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]) }
        if let input { fm.createFile(atPath: inFile.path, contents: input, attributes: [.posixPermissions: 0o600]) }
        defer { for file in [outFile, errFile, inFile] { try? fm.removeItem(at: file) } }
        guard let out = try? FileHandle(forWritingTo: outFile), let err = try? FileHandle(forWritingTo: errFile) else {
            return CommandResult(status: 127, output: Data(), errors: "Couldn't create a temporary file.")
        }
        defer { try? out.close(); try? err.close() }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        var env = ProcessInfo.processInfo.environment
        // The tool's own folder first: npm is a script that needs the `node` beside it.
        env["PATH"] = (path as NSString).deletingLastPathComponent + ":/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        // Nothing may ask for a password behind your back; a step that needs one fails and says so.
        env["SUDO_ASKPASS"] = nil
        env["HOMEBREW_NO_ENV_HINTS"] = "1"
        for (key, value) in environment { env[key] = value }
        process.environment = env
        let reading = input == nil ? nil : try? FileHandle(forReadingFrom: inFile)
        defer { try? reading?.close() }
        process.standardInput = reading ?? FileHandle.nullDevice
        process.standardOutput = out
        process.standardError = err
        process.qualityOfService = .utility      // never competes with what you're doing

        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        do { try process.run() } catch {
            return CommandResult(status: 127, output: Data(), errors: error.localizedDescription)
        }
        var timedOut = false
        if finished.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            process.terminate()
            if finished.wait(timeout: .now() + 10) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
                finished.wait()
            }
        }
        let output = (try? FileHandle(forReadingFrom: outFile)).flatMap { handle -> Data? in
            defer { try? handle.close() }
            return try? handle.read(upToCount: outputLimit)
        } ?? Data()
        let errors = (try? String(contentsOf: errFile, encoding: .utf8)) ?? ""
        return CommandResult(status: process.terminationStatus, output: output,
                             errors: String(errors.suffix(4000)).trimmingCharacters(in: .whitespacesAndNewlines),
                             timedOut: timedOut)
    }
}

public enum Tools {
    public static var brew: String? {
        ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// npm from Homebrew or the installer, or the newest one a version manager keeps.
    public static var npm: String? {
        let fm = FileManager.default, home = NSHomeDirectory()
        var candidates = ["/opt/homebrew/bin/npm", "/usr/local/bin/npm", home + "/.volta/bin/npm"]
        for root in [home + "/.nvm/versions/node", home + "/.local/share/fnm/node-versions"] {
            let versions = ((try? fm.contentsOfDirectory(atPath: root)) ?? [])
                .sorted { Version.compare($0, $1) == .orderedDescending }
            candidates += versions.flatMap { ["\(root)/\($0)/bin/npm", "\(root)/\($0)/installation/bin/npm"] }
        }
        return candidates.first { fm.isExecutableFile(atPath: $0) }
    }
}
