import Foundation

/// 7-Zip (`7zz`) and The Unarchiver (`unar`): extract what macOS's built-in libarchive
/// can't — encrypted 7z/RAR, AES zips, multi-part sets, zstd, legacy lzma.
///
/// Lookup order: the `7zz` bundled inside the app (Contents/Helpers/7zz), then Homebrew
/// / PATH copies of 7zz or 7z, then `unar` as an optional fallback. Only passwords the
/// caller supplies are used; nothing is guessed.
enum ExternalArchiveTool {

    enum Kind { case unar, sevenZip }

    struct Tool {
        let kind: Kind
        let path: String
        var isBundled: Bool { path.hasPrefix(Bundle.main.bundlePath + "/") }
        var name: String {
            kind == .unar ? "The Unarchiver (unar)"
                : "7-Zip (\((path as NSString).lastPathComponent)\(isBundled ? ", bundled" : ""))"
        }
    }

    /// Result of one extraction attempt with one password candidate.
    enum Outcome {
        case extracted
        case needsPassword          // wrong or missing password; caller tries the next candidate
        case failed(String)         // some other failure
        case cancelled
    }

    private static var bundledPaths: [String] {
        let b = Bundle.main.bundleURL
        return [b.appendingPathComponent("Contents/Helpers/7zz").path,
                b.appendingPathComponent("Contents/Resources/bin/7zz").path]
    }
    private static let sevenPaths = [
        "/opt/homebrew/bin/7zz", "/usr/local/bin/7zz",
        "/opt/homebrew/bin/7z", "/usr/local/bin/7z",
    ]
    private static let unarPaths = [
        "/opt/homebrew/bin/unar", "/usr/local/bin/unar",
        "/Applications/The Unarchiver.app/Contents/MacOS/unar",
    ]

    /// The bundled or installed 7-Zip, located once.
    static let sevenZip: Tool? = {
        if let env = ProcessInfo.processInfo.environment["ARCHIVEEXPLORER_7ZZ"],
           FileManager.default.isExecutableFile(atPath: env) { return Tool(kind: .sevenZip, path: env) }
        if let p = firstExisting(bundledPaths + sevenPaths) ?? onPath("7zz") ?? onPath("7z") {
            return Tool(kind: .sevenZip, path: p)
        }
        return nil
    }()

    /// The Unarchiver's `unar`, when installed.
    static let unar: Tool? = {
        if let p = firstExisting(unarPaths) ?? onPath("unar") { return Tool(kind: .unar, path: p) }
        return nil
    }()

    /// Every available tool, preferred first.
    static var all: [Tool] { [sevenZip, unar].compactMap { $0 } }

    /// The preferred tool (kept for callers that only need one).
    static var available: Tool? { all.first }

    /// Extracts with each available tool in turn until one succeeds. A wrong password
    /// stops the chain (another tool won't accept it either).
    static func extractWithAny(archive: URL, to dest: URL, password: String?,
                               registry: ProcessRegistry?, progress: (String) -> Void) -> Outcome? {
        var last: Outcome? = nil
        for tool in all {
            emptyFolder(dest)
            progress("Extracting with \(tool.name)…")
            let outcome = extract(tool, archive: archive, to: dest, password: password, registry: registry)
            switch outcome {
            case .extracted, .needsPassword, .cancelled: return outcome
            case .failed: last = outcome
            }
        }
        return last
    }

    /// Extracts `archive` into `dest` (which already exists). Success is judged by files
    /// actually appearing in `dest`, because `unar` exits 0 even on a wrong password.
    static func extract(_ tool: Tool, archive: URL, to dest: URL, password: String?,
                        registry: ProcessRegistry? = nil) -> Outcome {
        let args: [String]
        switch tool.kind {
        case .unar:
            // unar has no stdin/env option for the password; it must go on the command line.
            var a = ["-force-overwrite", "-quiet", "-no-directory", "-output-directory", dest.path]
            if let pw = password, !pw.isEmpty { a += ["-password", pw] }
            a.append(archive.path)
            args = a
        case .sevenZip:
            // 7zz only reads a password from -p or an interactive prompt (no stdin/env
            // option), so it goes on the command line. "-p" + "" means "no password", so
            // 7zz fails fast instead of prompting. -y answers overwrite prompts. -snld is
            // off by default: 7zz refuses symlinks pointing outside the output folder.
            args = ["x", "-y", "-bso0", "-bsp0", "-o" + dest.path, "-p" + (password ?? ""), archive.path]
        }

        let r = ProcessRunner.run(tool.path, args, registry: registry)
        if r.cancelled { return .cancelled }
        let text = (r.stdout + "\n" + r.stderr).lowercased()
        switch tool.kind {
        case .sevenZip:
            // 7zz: 0 = OK, 1 = warnings only (non-fatal, files were written), 2+ = error.
            if r.status == 0 || (r.status == 1 && dirHasFiles(dest)) { return .extracted }
        case .unar:
            // unar can exit 0 after a wrong password or a truncated archive, so files
            // appearing isn't enough: the run must also be free of failure messages.
            let failed = text.contains("failed") || text.contains("error") || text.contains("password")
                || text.contains("decrunching") || text.contains("truncated")
            if r.status == 0, !failed, dirHasFiles(dest) { return .extracted }
        }

        // unar: "requires a password", or "parsing failed / decrunching" on a wrong one.
        // 7zz: "Wrong password" / "Cannot open encrypted archive".
        if text.contains("password") || text.contains("encrypted") || text.contains("parsing failed")
            || text.contains("decrunching") {
            return .needsPassword
        }
        let msg = r.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        return .failed(msg.isEmpty ? "\(tool.name) exited with status \(r.status)" : String(msg.prefix(400)))
    }

    /// Decompresses a single-stream file (`.zst`, `.lzma`, `.tar.zst` → `.tar`, …) with
    /// 7-Zip, writing the one output file to `outFile`.
    static func decompress(_ tool: Tool, file: URL, to outFile: URL, registry: ProcessRegistry?) -> ProcessResult {
        ProcessRunner.run(tool.path, ["x", "-so", "-p", file.path], stdoutTo: outFile, registry: registry)
    }

    /// Lists entry paths with 7-Zip (`l -slt`), for archives `tar -t` can't read.
    /// Returns nil when the listing fails; `encrypted` is set when a password is needed.
    static func listPaths(_ archive: URL) -> (paths: [String]?, encrypted: Bool) {
        guard let tool = sevenZip else { return (nil, false) }
        let r = ProcessRunner.run(tool.path, ["l", "-slt", "-ba", "-p", archive.path])
        let text = (r.stdout + r.stderr).lowercased()
        if r.status != 0 {
            return (nil, text.contains("password") || text.contains("encrypted"))
        }
        let paths = r.stdout.split(whereSeparator: \.isNewline).compactMap { line -> String? in
            line.hasPrefix("Path = ") ? String(line.dropFirst(7)) : nil
        }
        return (paths, false)
    }

    // MARK: - Helpers

    static func dirHasFiles(_ dir: URL) -> Bool {
        guard let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey],
                                                     options: [], errorHandler: { _, _ in true }) else { return false }
        for case let u as URL in e {
            if (try? u.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true { return true }
        }
        return false
    }

    private static func emptyFolder(_ url: URL) { PermissionsHelper.emptyFolder(url) }

    private static func firstExisting(_ paths: [String]) -> String? {
        paths.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private static func onPath(_ name: String) -> String? {
        let r = ProcessRunner.run("/usr/bin/which", [name])
        guard r.status == 0 else { return nil }
        let p = r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return p.isEmpty ? nil : p
    }
}
