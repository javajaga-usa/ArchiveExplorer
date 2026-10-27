import Foundation

/// Extracts any supported archive into a fresh, uniquely named folder.
///
/// Strategy: macOS ships `bsdtar` (built on libarchive) which reads zip, rar,
/// 7z, tar + every compressor, iso9660, cpio, xar, ar, cab, lha and warc.
/// Disk images go through `hdiutil`. Nothing needs to be installed on the Mac.
///
/// Passwords: the user supplies them. When an archive is encrypted, each candidate
/// password the user provided is tried in turn (the explicit one from the retry
/// prompt, otherwise the saved "my passwords" list). Nothing is guessed or generated.
struct Extractor {
    struct Options {
        var removeQuarantine = true
        /// A single password from the retry prompt. When set, only this one is tried.
        var password: String? = nil
        /// The user's own saved passwords, tried in order when an archive is encrypted.
        var passwordCandidates: [String] = []
        /// When true, keep only media files (images/video/audio) in the output folder.
        var mediaFilesOnly = false
    }

    enum ExtractError: LocalizedError {
        case toolFailed(String)
        case unsafeEntry(String)
        case passwordRequired
        case wrongPassword(tried: Int)
        case cancelled

        var errorDescription: String? {
            switch self {
            case .toolFailed(let s): return s
            case .unsafeEntry(let e): return "Archive contains an unsafe path: \(e)"
            case .passwordRequired: return "This archive is password protected. Enter the password to extract it."
            case .wrongPassword(let n):
                return "Password protected. \(n) saved password\(n == 1 ? "" : "s") didn't work; enter the right one."
            case .cancelled: return "Cancelled."
            }
        }
    }

    let playground: URL
    let options: Options

    /// Returns the folder the archive was extracted into.
    func extract(_ item: ArchiveItem, progress: @escaping (String) -> Void) throws -> URL {
        let destination = try UniqueName.createFolder(for: item.name, in: playground)

        // Build the list of passwords to try. nil means "no password".
        var candidates: [String?]
        if let explicit = options.password, !explicit.isEmpty {
            candidates = [explicit]
        } else {
            candidates = [nil] + options.passwordCandidates.map { Optional($0) }
        }

        var wrongTried = 0
        do {
            for (index, candidate) in candidates.enumerated() {
                if index > 0 {
                    // Clear whatever a failed encrypted attempt may have left.
                    emptyFolder(destination)
                    if candidate != nil { progress("Trying saved password \(index) of \(candidates.count - 1)…") }
                }
                do {
                    try extractOnce(item, to: destination, password: candidate, progress: progress)
                    if options.mediaFilesOnly {
                        progress("Keeping media files only…")
                        pruneToMedia(destination)
                    }
                    PermissionsHelper.normalize(extractedAt: destination, removeQuarantine: options.removeQuarantine)
                    return destination
                } catch ExtractError.passwordRequired {
                    if candidate != nil { wrongTried += 1 }
                    continue  // try the next candidate
                }
            }
            // Every candidate was rejected as the wrong password.
            throw wrongTried > 0 ? ExtractError.wrongPassword(tried: wrongTried) : ExtractError.passwordRequired
        } catch {
            try? FileManager.default.removeItem(at: destination)   // leave nothing half-written
            throw error
        }
    }

    private func extractOnce(_ item: ArchiveItem, to dest: URL, password: String?,
                             progress: (String) -> Void) throws {
        switch item.kind {
        case .dmg:
            try extractDiskImage(item.url, to: dest, password: password, progress: progress)
        case .gzip, .bzip2, .xz, .zstd, .lzma, .lz4:
            try extractSingleFileCompressor(item, to: dest, progress: progress)
        case .zip, .jar:
            try extractZip(item.url, to: dest, password: password, progress: progress)
        case .rar, .sevenZip:
            try extractRarOr7z(item.url, to: dest, password: password, progress: progress)
        default:
            try extractWithTar(item.url, to: dest, password: password, progress: progress)
        }
    }

    /// RAR and 7z: libarchive reads unencrypted ones (and some RAR) quickly, so try it
    /// first. If it fails — which for an encrypted 7z/RAR it will, since libarchive can't
    /// decrypt them — hand off to an external tool (unar / 7zz) with the same password.
    private func extractRarOr7z(_ archive: URL, to dest: URL, password: String?,
                                progress: (String) -> Void) throws {
        do {
            try extractWithTar(archive, to: dest, password: password, progress: progress)
            return
        } catch let tarError {
            guard let tool = ExternalArchiveTool.available else {
                // No helper installed: surface the "install The Unarchiver / 7-Zip" guidance.
                throw tarError
            }
            emptyFolder(dest)   // tar may have written a partial file before failing
            progress("Extracting with \(tool.name)…")
            switch ExternalArchiveTool.extract(tool, archive: archive, to: dest, password: password) {
            case .extracted:
                return
            case .needsPassword:
                throw ExtractError.passwordRequired   // the candidate loop tries the next password
            case .failed(let message):
                throw ExtractError.toolFailed(message)
            }
        }
    }

    // MARK: - Format handlers

    private func extractWithTar(_ archive: URL, to dest: URL, password: String?,
                                progress: (String) -> Void) throws {
        progress("Extracting with libarchive…")
        let r = run("/usr/bin/tar", ["-x", "--no-same-owner", "--no-same-permissions",
                                     "--passphrase", tarPassphrase(password),
                                     "-f", archive.path, "-C", dest.path])
        guard r.status == 0 else { throw interpret(r, fallback: "tar exited with status \(r.status)") }
    }

    private func extractZip(_ archive: URL, to dest: URL, password: String?,
                            progress: (String) -> Void) throws {
        if let password, !password.isEmpty {
            progress("Extracting encrypted ZIP…")
            // bsdtar reads both classic ZipCrypto and AES zips; unzip only knows ZipCrypto.
            let t = run("/usr/bin/tar", ["-x", "--no-same-owner", "--no-same-permissions",
                                         "--passphrase", password, "-f", archive.path, "-C", dest.path])
            if t.status == 0 { return }
            let tarError = interpret(t, fallback: "tar exited with status \(t.status)")
            if case ExtractError.passwordRequired = tarError { throw tarError }
            emptyFolder(dest)
            let r = run("/usr/bin/unzip", ["-o", "-q", "-P", password, archive.path, "-d", dest.path])
            // unzip -q prints nothing for a bad password; status 82 means exactly that.
            if r.status == 82 { throw ExtractError.passwordRequired }
            guard r.status == 0 else { throw interpret(r, fallback: "unzip exited with status \(r.status)") }
            return
        }
        progress("Extracting ZIP…")
        var r = run("/usr/bin/ditto", ["-x", "-k", archive.path, dest.path])
        if r.status != 0 {
            let e = r.stderr.lowercased()
            if e.contains("decompress") || e.contains("passphrase") || e.contains("password") {
                throw ExtractError.passwordRequired
            }
            r = run("/usr/bin/tar", ["-x", "--no-same-owner", "--no-same-permissions",
                                     "--passphrase", tarPassphrase(nil),
                                     "-f", archive.path, "-C", dest.path])
        }
        guard r.status == 0 else { throw interpret(r, fallback: "ZIP extraction failed") }
    }

    private func extractSingleFileCompressor(_ item: ArchiveItem, to dest: URL,
                                             progress: (String) -> Void) throws {
        let list = run("/usr/bin/tar", ["-tf", item.url.path])
        if list.status == 0, !list.stdout.isEmpty {
            try extractWithTar(item.url, to: dest, password: nil, progress: progress)
            return
        }
        progress("Decompressing…")
        let tool: String
        switch item.kind {
        case .gzip: tool = "/usr/bin/gunzip"
        case .bzip2: tool = "/usr/bin/bunzip2"
        case .xz: tool = "/usr/bin/xz"
        case .zstd: tool = "/usr/bin/zstd"
        case .lzma: tool = "/usr/bin/xz"
        case .lz4: tool = "/usr/bin/lz4"
        default: tool = "/usr/bin/gunzip"
        }
        let outName = UniqueName.baseName(for: item.name)
        let outURL = dest.appendingPathComponent(outName.isEmpty ? "file" : outName)
        let r = runRedirectingStdout(tool, ["-d", "-c", item.url.path], to: outURL)
        guard r.status == 0 else { throw interpret(r, fallback: "Decompression failed") }
    }

    private func extractDiskImage(_ image: URL, to dest: URL, password: String?,
                                  progress: (String) -> Void) throws {
        progress("Attaching disk image…")
        let mountPoint = FileManager.default.temporaryDirectory
            .appendingPathComponent("archiveexplorer-\(UUID().uuidString)", isDirectory: true)
        var args = ["attach", image.path, "-nobrowse", "-readonly", "-noverify",
                    "-noautoopen", "-mountpoint", mountPoint.path]
        if let password, !password.isEmpty { args.append("-stdinpass") }
        let attach = run("/usr/bin/hdiutil", args, stdin: (password?.isEmpty == false) ? password : nil)
        guard attach.status == 0 else {
            let e = attach.stderr.lowercased()
            if e.contains("authentication") || e.contains("password") || e.contains("passphrase") {
                throw ExtractError.passwordRequired
            }
            throw interpret(attach, fallback: "hdiutil could not attach the image")
        }
        defer { _ = run("/usr/bin/hdiutil", ["detach", mountPoint.path, "-force"]) }

        progress("Copying disk image contents…")
        let copy = run("/usr/bin/ditto", [mountPoint.path, dest.path])
        guard copy.status == 0 else { throw interpret(copy, fallback: "Copy from disk image failed") }
    }

    // MARK: - Helpers

    /// bsdtar with no --passphrase prompts for one on an encrypted entry and, with no
    /// terminal attached, retries thousands of times (seconds per try for AES). A
    /// placeholder that is never a real password makes it fail at once instead;
    /// unencrypted archives ignore it.
    private func tarPassphrase(_ password: String?) -> String {
        if let password, !password.isEmpty { return password }
        return "\u{7F}archiveexplorer-no-password"
    }

    /// Deletes every non-media file under `root`, then removes the folders left empty.
    private func pruneToMedia(_ root: URL) {
        let fm = FileManager.default
        guard let e = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey],
                                    options: [], errorHandler: { _, _ in true }) else { return }
        var dirs: [URL] = []
        for case let u as URL in e {
            let isFile = (try? u.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? false
            if isFile {
                if !MediaInspector.hasExtension(u.lastPathComponent, in: MediaInspector.mediaExtensions) {
                    try? fm.removeItem(at: u)
                }
            } else {
                dirs.append(u)
            }
        }
        for dir in dirs.sorted(by: { $0.pathComponents.count > $1.pathComponents.count }) {
            if ((try? fm.contentsOfDirectory(atPath: dir.path))?.isEmpty) == true {
                try? fm.removeItem(at: dir)
            }
        }
    }

    private func emptyFolder(_ url: URL) {
        let fm = FileManager.default
        let kids = (try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
        for k in kids { try? fm.removeItem(at: k) }
    }

    private func interpret(_ r: ProcessResult, fallback: String) -> Error {
        let err = r.stderr.lowercased()
        // libarchive can't decrypt 7z or RAR at all; trying more passwords won't help.
        if err.contains("encrypt"), err.contains("not supported") || err.contains("unsupported") {
            return ExtractError.toolFailed("This archive uses encryption macOS's built-in tools can't open "
                                           + "(encrypted 7z/RAR). Install The Unarchiver (`brew install unar`) or "
                                           + "7-Zip (`brew install sevenzip`) and Archive Explorer will use it automatically.")
        }
        if err.contains("incorrect password") || err.contains("wrong password")
            || err.contains("passphrase") || err.contains("encrypt")
            || err.contains("password") {
            return ExtractError.passwordRequired
        }
        let trimmed = r.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        return ExtractError.toolFailed(trimmed.isEmpty ? fallback : trimmed)
    }

    // MARK: - Process helpers

    struct ProcessResult {
        var status: Int32
        var stdout: String
        var stderr: String
    }

    @discardableResult
    private func run(_ tool: String, _ args: [String], stdin: String? = nil) -> ProcessResult {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        if let stdin {
            let inPipe = Pipe()
            p.standardInput = inPipe
            inPipe.fileHandleForWriting.write(Data((stdin + "\n").utf8))
            try? inPipe.fileHandleForWriting.close()
        } else {
            p.standardInput = FileHandle.nullDevice   // never let a tool wait on a passphrase prompt
        }
        do { try p.run() } catch {
            return ProcessResult(status: -1, stdout: "", stderr: error.localizedDescription)
        }
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return ProcessResult(status: p.terminationStatus,
                             stdout: String(decoding: outData, as: UTF8.self),
                             stderr: String(decoding: errData, as: UTF8.self))
    }

    private func runRedirectingStdout(_ tool: String, _ args: [String], to file: URL) -> ProcessResult {
        FileManager.default.createFile(atPath: file.path, contents: nil)
        guard let handle = try? FileHandle(forWritingTo: file) else {
            return ProcessResult(status: -1, stdout: "", stderr: "Could not create \(file.lastPathComponent)")
        }
        defer { try? handle.close() }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let err = Pipe()
        p.standardOutput = handle
        p.standardError = err
        do { try p.run() } catch {
            return ProcessResult(status: -1, stdout: "", stderr: error.localizedDescription)
        }
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return ProcessResult(status: p.terminationStatus, stdout: "",
                             stderr: String(decoding: errData, as: UTF8.self))
    }
}
