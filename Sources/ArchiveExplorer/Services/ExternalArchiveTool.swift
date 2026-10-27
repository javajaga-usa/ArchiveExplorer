import Foundation

/// Extracts formats the built-in libarchive can't decrypt — encrypted 7z and RAR —
/// using a free command-line tool already on the Mac: The Unarchiver's `unar`, else
/// 7-Zip's `7zz`/`7z`. Only passwords the caller supplies are used; nothing is guessed.
enum ExternalArchiveTool {

    enum Kind { case unar, sevenZip }

    struct Tool {
        let kind: Kind
        let path: String
        var name: String { kind == .unar ? "The Unarchiver (unar)" : "7-Zip (\((path as NSString).lastPathComponent))" }
    }

    /// Result of one extraction attempt with one password candidate.
    enum Outcome {
        case extracted
        case needsPassword          // wrong or missing password; caller tries the next candidate
        case failed(String)         // some other failure
    }

    private static let unarPaths = [
        "/opt/homebrew/bin/unar", "/usr/local/bin/unar",
        "/Applications/The Unarchiver.app/Contents/MacOS/unar",
    ]
    private static let sevenPaths = [
        "/opt/homebrew/bin/7zz", "/usr/local/bin/7zz",
        "/opt/homebrew/bin/7z", "/usr/local/bin/7z",
    ]

    /// The tool to use, located once at first access. PATH is checked first, then
    /// the known Homebrew and app-bundle locations. unar is preferred (handles both
    /// RAR and 7z); 7zz is the fallback.
    static let available: Tool? = locate()

    private static func locate() -> Tool? {
        if let p = onPath("unar") ?? firstExisting(unarPaths) { return Tool(kind: .unar, path: p) }
        if let p = onPath("7zz") ?? onPath("7z") ?? firstExisting(sevenPaths) { return Tool(kind: .sevenZip, path: p) }
        return nil
    }

    /// Extracts `archive` into `dest` (which already exists). Success is judged by files
    /// actually appearing in `dest`, because `unar` exits 0 even on a wrong password.
    static func extract(_ tool: Tool, archive: URL, to dest: URL, password: String?) -> Outcome {
        let args: [String]
        switch tool.kind {
        case .unar:
            var a = ["-force-overwrite", "-quiet", "-no-directory", "-output-directory", dest.path]
            if let pw = password, !pw.isEmpty { a += ["-password", pw] }
            a.append(archive.path)
            args = a
        case .sevenZip:
            // -p with no value means "no password"; -ppw sets one. -y answers prompts.
            args = ["x", "-y", "-o" + dest.path, "-p" + (password ?? ""), archive.path]
        }

        let r = run(tool.path, args)
        if dirHasFiles(dest) { return .extracted }

        let text = (r.stdout + "\n" + r.stderr).lowercased()
        // unar: "requires a password", or "parsing failed / decrunching" on a wrong one.
        // 7zz: exit code 2 with "wrong password".
        if r.status == 2 || text.contains("password") || text.contains("parsing failed")
            || text.contains("decrunching") || text.contains("wrong") {
            return .needsPassword
        }
        let msg = r.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        return .failed(msg.isEmpty ? "\(tool.name) exited with status \(r.status)" : msg)
    }

    // MARK: - Helpers

    private static func dirHasFiles(_ dir: URL) -> Bool {
        guard let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey],
                                                     options: [], errorHandler: { _, _ in true }) else { return false }
        for case let u as URL in e {
            if (try? u.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true { return true }
        }
        return false
    }

    private static func firstExisting(_ paths: [String]) -> String? {
        paths.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private static func onPath(_ name: String) -> String? {
        let r = run("/usr/bin/which", [name])
        guard r.status == 0 else { return nil }
        let p = r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return p.isEmpty ? nil : p
    }

    @discardableResult
    private static func run(_ tool: String, _ args: [String]) -> (status: Int32, stdout: String, stderr: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.standardInput = FileHandle.nullDevice   // never block on an interactive prompt
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        do { try p.run() } catch { return (-1, "", error.localizedDescription) }
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus,
                String(decoding: outData, as: UTF8.self),
                String(decoding: errData, as: UTF8.self))
    }
}
