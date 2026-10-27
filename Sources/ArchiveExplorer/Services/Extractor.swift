import Foundation

/// Extracts any supported archive into a fresh, uniquely named folder.
///
/// Strategy: macOS ships `bsdtar` (built on libarchive) which reads zip, rar,
/// 7z, tar + every compressor, iso9660, cpio, xar, ar, cab, lha and warc.
/// Disk images go through `hdiutil`. Password-protected zips use `unzip`.
/// Nothing needs to be installed on the user's Mac.
struct Extractor {
    struct Options {
        var removeQuarantine = true
        var password: String? = nil
    }

    enum ExtractError: LocalizedError {
        case toolFailed(String)
        case unsafeEntry(String)
        case passwordRequired
        case cancelled

        var errorDescription: String? {
            switch self {
            case .toolFailed(let s): return s
            case .unsafeEntry(let e): return "Archive contains an unsafe path: \(e)"
            case .passwordRequired: return "This archive is password protected."
            case .cancelled: return "Cancelled."
            }
        }
    }

    let playground: URL
    let options: Options

    /// Returns the folder the archive was extracted into.
    func extract(_ item: ArchiveItem, progress: @escaping (String) -> Void) throws -> URL {
        let destination = try UniqueName.createFolder(for: item.name, in: playground)

        do {
            switch item.kind {
            case .dmg:
                try extractDiskImage(item.url, to: destination, progress: progress)
            case .gzip, .bzip2, .xz, .zstd, .lzma, .lz4:
                try extractSingleFileCompressor(item, to: destination, progress: progress)
            case .zip, .jar:
                try extractZip(item.url, to: destination, progress: progress)
            default:
                try extractWithTar(item.url, to: destination, progress: progress)
            }
        } catch {
            // Leave nothing half-written behind.
            try? FileManager.default.removeItem(at: destination)
            throw error
        }

        PermissionsHelper.normalize(extractedAt: destination, removeQuarantine: options.removeQuarantine)
        return destination
    }

    // MARK: - Format handlers

    private func extractWithTar(_ archive: URL, to dest: URL, progress: (String) -> Void) throws {
        // No pre-listing pass: for tar.gz/7z/rar that would decompress the whole archive
        // twice. bsdtar already refuses entries containing ".." and strips leading "/"
        // unless -P is given, so it is zip-slip safe on its own.
        progress("Extracting with libarchive…")
        // --no-same-owner / -p off: don't try to restore owners or odd perms.
        let r = run("/usr/bin/tar", ["-x", "--no-same-owner", "--no-same-permissions",
                                     "-f", archive.path, "-C", dest.path])
        guard r.status == 0 else {
            throw interpret(r, fallback: "tar exited with status \(r.status)")
        }
    }

    private func extractZip(_ archive: URL, to dest: URL, progress: (String) -> Void) throws {
        try checkEntriesAreSafe(archive)
        if let password = options.password, !password.isEmpty {
            progress("Extracting encrypted ZIP…")
            let r = run("/usr/bin/unzip", ["-o", "-q", "-P", password, archive.path, "-d", dest.path])
            guard r.status == 0 else { throw interpret(r, fallback: "unzip exited with status \(r.status)") }
            return
        }
        progress("Extracting ZIP…")
        // ditto preserves Finder metadata, resource forks and Unicode names best.
        var r = run("/usr/bin/ditto", ["-x", "-k", archive.path, dest.path])
        if r.status != 0 {
            // Fall back to libarchive for zipx / unusual compression methods.
            r = run("/usr/bin/tar", ["-x", "--no-same-owner", "--no-same-permissions",
                                     "-f", archive.path, "-C", dest.path])
        }
        guard r.status == 0 else { throw interpret(r, fallback: "ZIP extraction failed") }
    }

    private func extractSingleFileCompressor(_ item: ArchiveItem, to dest: URL, progress: (String) -> Void) throws {
        // A .gz may really be a .tar.gz with an odd name; let tar try first.
        let list = run("/usr/bin/tar", ["-tf", item.url.path])
        if list.status == 0, !list.stdout.isEmpty {
            try extractWithTar(item.url, to: dest, progress: progress)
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

    private func extractDiskImage(_ image: URL, to dest: URL, progress: (String) -> Void) throws {
        progress("Attaching disk image…")
        let mountPoint = FileManager.default.temporaryDirectory
            .appendingPathComponent("archiveexplorer-\(UUID().uuidString)", isDirectory: true)
        var args = ["attach", image.path, "-nobrowse", "-readonly", "-noverify",
                    "-noautoopen", "-mountpoint", mountPoint.path]
        if options.password != nil { args.append("-stdinpass") }
        let attach = run("/usr/bin/hdiutil", args, stdin: options.password)
        guard attach.status == 0 else {
            if attach.stderr.lowercased().contains("authentication") || attach.stderr.lowercased().contains("password") {
                throw ExtractError.passwordRequired
            }
            throw interpret(attach, fallback: "hdiutil could not attach the image")
        }
        defer { _ = run("/usr/bin/hdiutil", ["detach", mountPoint.path, "-force"]) }

        progress("Copying disk image contents…")
        let copy = run("/usr/bin/ditto", [mountPoint.path, dest.path])
        guard copy.status == 0 else { throw interpret(copy, fallback: "Copy from disk image failed") }
    }

    // MARK: - Safety

    /// Rejects entries that would escape the destination (zip-slip).
    private func checkEntriesAreSafe(_ archive: URL) throws {
        let r = run("/usr/bin/tar", ["-tf", archive.path])
        guard r.status == 0 else {
            if r.stderr.lowercased().contains("encrypt") || r.stderr.lowercased().contains("password") {
                if options.password == nil { throw ExtractError.passwordRequired }
                return
            }
            return // listing failed for another reason; extraction will report it
        }
        for line in r.stdout.split(separator: "\n") {
            let entry = String(line)
            if entry.hasPrefix("/") || entry.split(separator: "/").contains("..") {
                throw ExtractError.unsafeEntry(entry)
            }
        }
    }

    private func interpret(_ r: ProcessResult, fallback: String) -> Error {
        let err = r.stderr.lowercased()
        if err.contains("encrypt") || err.contains("password") || err.contains("incorrect password") {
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
