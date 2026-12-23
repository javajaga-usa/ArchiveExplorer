import Foundation

/// Result of running one command-line tool.
struct ProcessResult {
    var status: Int32
    var stdout: String
    var stderr: String
    var cancelled = false
}

/// Tracks the tool processes of one extraction run so Cancel can stop them at once.
/// Every `ProcessRunner.run` registers its process here; `cancelAll()` terminates
/// them and makes any later run fail immediately.
final class ProcessRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var running: [ObjectIdentifier: Process] = [:]
    private var _cancelled = false

    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return _cancelled }

    func cancelAll() {
        lock.lock()
        _cancelled = true
        let procs = Array(running.values)
        lock.unlock()
        for p in procs where p.isRunning {
            p.terminate()                       // SIGTERM
        }
        // Give tools a moment to exit, then make sure (SIGKILL).
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
            for p in procs where p.isRunning { kill(p.processIdentifier, SIGKILL) }
        }
    }

    /// Registers a process before it starts. Returns false when the run is already cancelled.
    fileprivate func add(_ p: Process) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if _cancelled { return false }
        running[ObjectIdentifier(p)] = p
        return true
    }

    fileprivate func remove(_ p: Process) {
        lock.lock(); running[ObjectIdentifier(p)] = nil; lock.unlock()
    }
}

/// Runs command-line tools without the classic pipe deadlock: stdout and stderr are
/// drained on background threads while the process runs, so a tool that fills one
/// pipe (e.g. thousands of warnings on stderr) can never block waiting for us.
enum ProcessRunner {

    /// Writing a password to a tool that already exited must not kill the app.
    private static let ignoreSigpipe: Void = { signal(SIGPIPE, SIG_IGN) }()

    /// - Parameters:
    ///   - stdin: text written to the tool's standard input exactly as given (no newline
    ///     is added), then closed. When nil the
    ///     tool gets /dev/null so it can never sit waiting on an interactive prompt.
    ///   - stdoutTo: when set, standard output is written to this file instead of captured.
    ///   - environment: extra environment variables for the tool.
    static func run(_ tool: String, _ args: [String],
                    stdin: String? = nil,
                    stdoutTo file: URL? = nil,
                    environment: [String: String] = [:],
                    registry: ProcessRegistry? = nil) -> ProcessResult {
        _ = ignoreSigpipe
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        if !environment.isEmpty {
            p.environment = ProcessInfo.processInfo.environment.merging(environment) { _, new in new }
        }

        let outPipe = Pipe(), errPipe = Pipe()
        var outHandle: FileHandle? = nil
        if let file {
            FileManager.default.createFile(atPath: file.path, contents: nil)
            guard let h = try? FileHandle(forWritingTo: file) else {
                return ProcessResult(status: -1, stdout: "", stderr: "Could not create \(file.lastPathComponent)")
            }
            outHandle = h
            p.standardOutput = h
        } else {
            p.standardOutput = outPipe
        }
        defer { try? outHandle?.close() }
        p.standardError = errPipe

        var inPipe: Pipe? = nil
        if stdin != nil {
            inPipe = Pipe()
            p.standardInput = inPipe
        } else {
            p.standardInput = FileHandle.nullDevice
        }

        if let registry, !registry.add(p) {
            return ProcessResult(status: -1, stdout: "", stderr: "Cancelled.", cancelled: true)
        }
        defer { registry?.remove(p) }

        do { try p.run() } catch {
            return ProcessResult(status: -1, stdout: "", stderr: error.localizedDescription)
        }

        // Drain both pipes concurrently.
        let group = DispatchGroup()
        var outData = Data(), errData = Data()
        if file == nil {
            group.enter()
            DispatchQueue.global(qos: .utility).async {
                outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                group.leave()
            }
        }
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        if let stdin, let inPipe {
            // Write on a background thread too, in case the tool doesn't read stdin at all.
            DispatchQueue.global(qos: .utility).async {
                let h = inPipe.fileHandleForWriting
                try? h.write(contentsOf: Data(stdin.utf8))
                try? h.close()
            }
        }

        p.waitUntilExit()
        group.wait()
        return ProcessResult(status: p.terminationStatus,
                             stdout: String(decoding: outData, as: UTF8.self),
                             stderr: String(decoding: errData, as: UTF8.self),
                             cancelled: registry?.isCancelled ?? false)
    }
}
