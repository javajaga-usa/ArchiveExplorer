import Foundation

/// Extracts any supported archive into a fresh, uniquely named folder.
///
/// Strategy: macOS ships `bsdtar` (built on libarchive) which reads zip, rar,
/// 7z, tar + gzip/bzip2/xz, iso9660, cpio, xar, ar, cab, lha and warc. Disk images go
/// through `hdiutil`, xz/lzma singles through `compression_tool`, lz4 through a built-in
/// decoder. 7-Zip (`7zz`, bundled in the app) handles the rest: encrypted 7z/RAR,
/// AES zips, multi-part sets and zstd. The Unarchiver's `unar` is used if installed.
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
        /// Skip archives the Playground index says were already extracted.
        var skipAlreadyExtracted = true
        /// Extract archives found inside the extracted folder, up to `maxNestedDepth` levels.
        var extractNested = false
        var maxNestedDepth = 3
        /// Write `.ninaivu.json` into each extracted folder.
        var writeFolderManifest = true
    }

    enum ExtractError: LocalizedError {
        case toolFailed(String)
        case unsafeEntry(String)
        case passwordRequired
        case wrongPassword(tried: Int)
        case cancelled
        case noMedia
        case alreadyExtracted(URL)
        case notEnoughSpace(String)
        case playgroundUnavailable(String)

        var errorDescription: String? {
            switch self {
            case .toolFailed(let s): return s
            case .unsafeEntry(let e): return "Archive contains an unsafe path: \(e)"
            case .passwordRequired: return "This archive is password protected. Enter the password to extract it."
            case .wrongPassword(let n):
                return "Password protected. \(n) saved password\(n == 1 ? "" : "s") didn't work; enter the right one."
            case .cancelled: return "Cancelled."
            case .noMedia: return "No media: the archive held no photos, video or audio, so nothing was kept."
            case .alreadyExtracted(let url): return "Already extracted to \(url.lastPathComponent)"
            case .notEnoughSpace(let s): return s
            case .playgroundUnavailable(let s): return s
            }
        }
    }

    let playground: URL
    let options: Options
    /// Tracks this run's tool processes so Cancel can stop them.
    let registry: ProcessRegistry
    /// Already-extracted index for this Playground (nil disables skipping and recording).
    let index: ExtractionIndex?
    /// Space promised to extractions still running, so parallel jobs don't all pass the check.
    let reservations = SpaceReservations()

    init(playground: URL, options: Options, registry: ProcessRegistry = ProcessRegistry(),
         index: ExtractionIndex? = nil) {
        self.playground = playground
        self.options = options
        self.registry = registry
        self.index = index
    }

    /// Returns the folder the archive was extracted into.
    func extract(_ item: ArchiveItem, progress: @escaping (String) -> Void) throws -> URL {
        try extractReporting(item, progress: progress).destination
    }

    /// Like `extract`, plus notes worth showing in the result (e.g. inner archives
    /// that couldn't be opened and were kept as they are).
    func extractReporting(_ item: ArchiveItem,
                          progress: @escaping (String) -> Void) throws -> (destination: URL, notes: [String]) {
        if registry.isCancelled { throw ExtractError.cancelled }

        if options.skipAlreadyExtracted, let done = index?.verifiedDestination(for: item) {
            throw ExtractError.alreadyExtracted(done)
        }
        // Media-only runs remember archives that held no media, so a rescan doesn't
        // extract them in full again just to delete everything.
        if options.skipAlreadyExtracted, options.mediaFilesOnly, !options.extractNested,
           index?.isKnownNoMedia(item) == true {
            throw ExtractError.noMedia
        }

        // Free-space check. The uncompressed size is rarely known up front, so assume up
        // to 3× the archive (disk images hold about their own size, so 1.1× for those).
        // Parallel jobs each claim only the archive's own size from the shared pool: that
        // much is surely written, and claiming the full estimate would count the space
        // twice once a job's files start landing (free space already shrinks for them).
        let factor: Double = [.dmg, .iso].contains(item.kind) ? 1.1 : 3
        let needed = Int64(Double(item.size) * factor)
        let claim = item.size
        if let free = PlaygroundStore.availableSpace(playground) {
            guard reservations.reserve(claim, ifAvailable: free, alsoNeeding: needed) else {
                let fmt = { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
                throw ExtractError.notEnoughSpace(
                    "Not enough free space in the Playground: needs about \(fmt(needed)), "
                    + "\(fmt(max(0, free - reservations.total))) available. Skipped.")
            }
        } else {
            reservations.reserve(claim, ifAvailable: .max)
        }
        defer { reservations.release(claim) }

        let destination: URL
        do {
            destination = try UniqueName.createFolder(for: item.name, in: playground)
        } catch {
            throw ExtractError.playgroundUnavailable(
                PlaygroundStore.problem(with: playground) ?? "Could not create a folder in the Playground: \(error.localizedDescription)")
        }

        do {
            try extractTryingPasswords(item, to: destination, progress: progress)

            // Inner archives that couldn't be opened (e.g. unknown password). They are
            // kept even in media-only mode so photos inside them aren't silently lost.
            var keptInner: [URL] = []
            if options.extractNested {
                try extractNested(in: destination, depth: 1, progress: progress, kept: &keptInner)
            }
            if options.mediaFilesOnly {
                progress("Keeping media files only…")
                pruneToMedia(destination, keep: Set(keptInner.map(\.standardizedFileURL.path)))
                if !ExternalArchiveTool.dirHasFiles(destination) { throw ExtractError.noMedia }
            }
            if registry.isCancelled { throw ExtractError.cancelled }
            PermissionsHelper.normalize(extractedAt: destination, removeQuarantine: options.removeQuarantine)
            if options.writeFolderManifest {
                ManifestWriter.writeFolderManifest(for: item, destination: destination,
                                                   mediaOnly: options.mediaFilesOnly)
            }
            index?.record(item, destination: destination)
            var notes: [String] = []
            if !keptInner.isEmpty {
                let names = keptInner.map(\.lastPathComponent)
                notes.append("\(names.count) inner archive\(names.count == 1 ? "" : "s") couldn't be opened and "
                             + "\(names.count == 1 ? "was" : "were") kept as-is: "
                             + names.prefix(5).joined(separator: ", ") + (names.count > 5 ? "…" : ""))
            }
            return (destination, notes)
        } catch {
            PermissionsHelper.removeTree(destination)   // leave nothing half-written
            if registry.isCancelled { throw ExtractError.cancelled }
            if case ExtractError.noMedia = error, !options.extractNested { index?.recordNoMedia(item) }
            throw error
        }
    }

    /// Runs one extraction with each password candidate until one works.
    private func extractTryingPasswords(_ item: ArchiveItem, to destination: URL,
                                        progress: @escaping (String) -> Void) throws {
        // nil means "no password".
        var candidates: [String?]
        if let explicit = options.password, !explicit.isEmpty {
            candidates = [explicit]
        } else {
            candidates = [nil] + options.passwordCandidates.map { Optional($0) }
        }

        var wrongTried = 0
        for (index, candidate) in candidates.enumerated() {
            if registry.isCancelled { throw ExtractError.cancelled }
            if index > 0 {
                // Clear whatever a failed encrypted attempt may have left.
                emptyFolder(destination)
                if candidate != nil { progress("Trying saved password \(index) of \(candidates.count - 1)…") }
            }
            do {
                try extractOnce(item, to: destination, password: candidate, progress: progress)
                if registry.isCancelled { throw ExtractError.cancelled }
                return
            } catch ExtractError.passwordRequired {
                if candidate != nil { wrongTried += 1 }
                continue  // try the next candidate
            }
        }
        // Every candidate was rejected as the wrong password.
        throw wrongTried > 0 ? ExtractError.wrongPassword(tried: wrongTried) : ExtractError.passwordRequired
    }

    private func extractOnce(_ item: ArchiveItem, to dest: URL, password: String?,
                             progress: (String) -> Void) throws {
        if item.isMultiPart {
            try extractMultiPart(item, to: dest, password: password, progress: progress)
            return
        }
        switch item.kind {
        case .dmg:
            try extractDiskImage(item.url, to: dest, password: password, progress: progress)
        case .gzip, .bzip2, .xz, .zstd, .lzma, .lz4:
            try extractSingleFileCompressor(item, to: dest, progress: progress)
        case .tarZst, .tarLz4:
            try extractDecompressedTar(item, to: dest, progress: progress)
        case .zip, .jar:
            try extractZip(item.url, to: dest, password: password, progress: progress)
        case .rar, .sevenZip:
            try extractRarOr7z(item.url, to: dest, password: password, progress: progress)
        default:
            try extractWithTar(item.url, to: dest, password: password, progress: progress)
        }
    }

    // MARK: - Multi-part sets

    /// 7-Zip / unar open the first volume and read the rest themselves. Without them,
    /// numbered sets are joined and read by libarchive, and split zips are rejoined
    /// with the system `zip -s 0`. Multi-volume RAR needs one of the tools.
    private func extractMultiPart(_ item: ArchiveItem, to dest: URL, password: String?,
                                  progress: (String) -> Void) throws {
        var toolError: String? = nil
        if let outcome = ExternalArchiveTool.extractWithAny(archive: item.url, to: dest, password: password,
                                                             registry: registry, progress: progress) {
            switch outcome {
            case .extracted: return
            case .needsPassword: throw ExtractError.passwordRequired
            case .cancelled: throw ExtractError.cancelled
            case .failed(let m): toolError = m
            }
        }
        emptyFolder(dest)
        let scheme = MultiPart.volume(forFileName: item.name)?.scheme
        let joined = dest.appendingPathComponent(".archiveexplorer-joined-\(UniqueName.randomCode())")
        defer { try? FileManager.default.removeItem(at: joined) }

        switch scheme {
        case .numbered:
            progress("Joining \(item.parts.count) parts…")
            try join(item.parts, into: joined)
        case .zipSplit:
            progress("Joining split ZIP…")
            let r = ProcessRunner.run("/usr/bin/zip", ["-q", "-s", "0", item.url.path, "--out", joined.path],
                                      registry: registry)
            if r.cancelled { throw ExtractError.cancelled }
            guard r.status == 0 else { throw interpret(r, fallback: "zip could not join the split archive") }
        default:
            throw ExtractError.toolFailed(toolError ?? "Multi-part RAR archives need 7-Zip. "
                                          + "This copy of the app has no bundled 7zz; install it with `brew install sevenzip`.")
        }
        let joinedKind = MultiPart.kindForNumbered(item.name) ?? item.kind
        switch joinedKind {
        case .zip, .jar: try extractZip(joined, to: dest, password: password, progress: progress)
        default: try extractWithTar(joined, to: dest, password: password, progress: progress)
        }
    }

    private func join(_ parts: [URL], into target: URL) throws {
        FileManager.default.createFile(atPath: target.path, contents: nil)
        guard let out = try? FileHandle(forWritingTo: target) else {
            throw ExtractError.toolFailed("Could not create a temporary file in the Playground.")
        }
        defer { try? out.close() }
        for part in parts {
            guard let input = try? FileHandle(forReadingFrom: part) else {
                throw ExtractError.toolFailed("Could not read \(part.lastPathComponent).")
            }
            defer { try? input.close() }
            while true {
                if registry.isCancelled { throw ExtractError.cancelled }
                let chunk: Data
                do { chunk = try input.read(upToCount: 4 << 20) ?? Data() } catch {
                    // A read error must not quietly produce a truncated archive.
                    throw ExtractError.toolFailed("Could not read \(part.lastPathComponent): \(error.localizedDescription)")
                }
                if chunk.isEmpty { break }
                try out.write(contentsOf: chunk)
            }
        }
    }

    // MARK: - Format handlers

    /// RAR and 7z: libarchive reads unencrypted ones (and some RAR) quickly, so try it
    /// first. If it fails — which for an encrypted 7z/RAR it will, since libarchive can't
    /// decrypt them — hand off to 7-Zip / unar with the same password.
    private func extractRarOr7z(_ archive: URL, to dest: URL, password: String?,
                                progress: (String) -> Void) throws {
        do {
            try extractWithTar(archive, to: dest, password: password, progress: progress)
            return
        } catch ExtractError.cancelled {
            throw ExtractError.cancelled
        } catch let tarError {
            guard let outcome = ExternalArchiveTool.extractWithAny(archive: archive, to: dest, password: password,
                                                                    registry: registry, progress: progress) else {
                // No helper available: surface the "install 7-Zip" guidance.
                throw tarError
            }
            switch outcome {
            case .extracted: return
            case .needsPassword: throw ExtractError.passwordRequired   // the candidate loop tries the next password
            case .cancelled: throw ExtractError.cancelled
            case .failed(let message): throw ExtractError.toolFailed(message)
            }
        }
    }

    /// bsdtar. In media-only mode (without nested extraction) only media entries are
    /// written at all, via case-insensitive `--include` patterns; pruning still runs after.
    private func extractWithTar(_ archive: URL, to dest: URL, password: String?,
                                progress: (String) -> Void) throws {
        progress("Extracting with libarchive…")
        // bsdtar reads a passphrase only from --passphrase or a terminal prompt, so it
        // has to be passed as an argument.
        var args = ["-x", "--no-same-owner", "--no-same-permissions",
                    "--passphrase", tarPassphrase(password),
                    "-f", archive.path, "-C", dest.path]
        let filtered = options.mediaFilesOnly && !options.extractNested
        if filtered { args += Self.mediaIncludeArgs }
        let r = ProcessRunner.run("/usr/bin/tar", args, registry: registry)
        if r.cancelled { throw ExtractError.cancelled }
        // bsdtar exits 1 when an --include pattern matched nothing; that alone is fine.
        if filtered, r.status != 0, r.stderr.split(whereSeparator: \.isNewline).allSatisfy({
            $0.hasSuffix("Not found in archive") || $0.contains("Error exit delayed")
        }) { return }
        guard r.status == 0 else { throw interpret(r, fallback: "tar exited with status \(r.status)") }
    }

    /// `--include *.[jJ][pP][gG]` … for every media extension.
    static let mediaIncludeArgs: [String] = MediaInspector.mediaExtensions.sorted().flatMap { ext -> [String] in
        let pattern = ext.map { c -> String in
            let l = String(c).lowercased(), u = String(c).uppercased()
            return l == u ? l : "[\(l)\(u)]"
        }.joined()
        return ["--include", "*.\(pattern)"]
    }

    /// ZIP. Without a password: ditto (keeps macOS metadata), then libarchive, then 7-Zip.
    /// With one: unzip (ZipCrypto), then libarchive (also AES), then 7-Zip.
    private func extractZip(_ archive: URL, to dest: URL, password: String?,
                            progress: (String) -> Void) throws {
        if let password, !password.isEmpty {
            progress("Extracting encrypted ZIP…")
            // unzip has no stdin/env option for -P; the password goes on the command line.
            let u = ProcessRunner.run("/usr/bin/unzip", ["-o", "-q", "-P", password, archive.path, "-d", dest.path],
                                      registry: registry)
            if u.cancelled { throw ExtractError.cancelled }
            if u.status == 0 { return }
            // unzip -q prints nothing for a bad ZipCrypto password; status 82 means exactly that.
            if u.status == 82 { throw ExtractError.passwordRequired }

            // Most likely AES (unzip can't do it). bsdtar can.
            emptyFolder(dest)
            let t = ProcessRunner.run("/usr/bin/tar", ["-x", "--no-same-owner", "--no-same-permissions",
                                                       "--passphrase", password, "-f", archive.path, "-C", dest.path],
                                      registry: registry)
            if t.cancelled { throw ExtractError.cancelled }
            if t.status == 0 { return }
            let tarError = interpret(t, fallback: "tar exited with status \(t.status)")
            if case ExtractError.passwordRequired = tarError, t.stderr.lowercased().contains("incorrect") {
                throw tarError
            }
            try zipViaExternal(archive, to: dest, password: password, progress: progress, otherwise: tarError)
            return
        }

        progress("Extracting ZIP…")
        let d = ProcessRunner.run("/usr/bin/ditto", ["-x", "-k", archive.path, dest.path], registry: registry)
        if d.cancelled { throw ExtractError.cancelled }
        if d.status == 0 { return }
        // Don't decide "password protected" from ditto's errors: its generic
        // decompression failures look the same for damaged or unusual zips. tar and
        // 7-Zip below report encryption reliably, and they also open what ditto can't.
        emptyFolder(dest)
        let t = ProcessRunner.run("/usr/bin/tar", ["-x", "--no-same-owner", "--no-same-permissions",
                                                   "--passphrase", tarPassphrase(nil),
                                                   "-f", archive.path, "-C", dest.path], registry: registry)
        if t.cancelled { throw ExtractError.cancelled }
        if t.status == 0 { return }
        let tarError = interpret(t, fallback: "ZIP extraction failed")
        if case ExtractError.passwordRequired = tarError { throw tarError }
        try zipViaExternal(archive, to: dest, password: nil, progress: progress, otherwise: tarError)
    }

    private func zipViaExternal(_ archive: URL, to dest: URL, password: String?,
                                progress: (String) -> Void, otherwise fallback: Error) throws {
        guard let outcome = ExternalArchiveTool.extractWithAny(archive: archive, to: dest, password: password,
                                                                registry: registry, progress: progress) else {
            throw fallback
        }
        switch outcome {
        case .extracted: return
        case .needsPassword: throw ExtractError.passwordRequired
        case .cancelled: throw ExtractError.cancelled
        case .failed(let m): throw ExtractError.toolFailed(m)
        }
    }

    /// A single compressed file (`photo.jpg.gz`, `notes.txt.zst`). gzip/bzip2/xz files
    /// that are really tarballs go straight to tar.
    private func extractSingleFileCompressor(_ item: ArchiveItem, to dest: URL,
                                             progress: (String) -> Void) throws {
        if [.gzip, .bzip2, .xz, .lzma].contains(item.kind) {
            let list = ProcessRunner.run("/usr/bin/tar", ["-tf", item.url.path], registry: registry)
            if list.cancelled { throw ExtractError.cancelled }
            if list.status == 0, !list.stdout.isEmpty {
                try extractWithTar(item.url, to: dest, password: nil, progress: progress)
                return
            }
        }
        progress("Decompressing…")
        let outName = UniqueName.baseName(for: item.name)
        let outURL = dest.appendingPathComponent(outName.isEmpty || outName == item.name ? "file" : outName)
        try decompress(item.url, kind: item.kind, to: outURL)
        // A `.zst` / `.lz4` that turns out to hold a tarball is unpacked too.
        if Self.looksLikeTar(outURL) {
            try extractWithTar(outURL, to: dest, password: nil, progress: progress)
            try? FileManager.default.removeItem(at: outURL)
        }
    }

    /// `.tar.zst` / `.tar.lz4`: macOS's bsdtar is built without zstd and lz4, so the
    /// stream is decompressed to a temporary `.tar` first.
    private func extractDecompressedTar(_ item: ArchiveItem, to dest: URL, progress: (String) -> Void) throws {
        progress("Decompressing…")
        let tmp = dest.appendingPathComponent(".archiveexplorer-\(UniqueName.randomCode()).tar")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try decompress(item.url, kind: item.kind == .tarZst ? .zstd : .lz4, to: tmp)
        try extractWithTar(tmp, to: dest, password: nil, progress: progress)
    }

    /// Decompresses one stream to `outURL`, using only what this Mac (or the app) has:
    /// gzip/bzip2 → system tools; xz/lzma → `compression_tool`; lz4 → built-in decoder;
    /// zstd → bundled 7-Zip, else Homebrew `zstd`.
    private func decompress(_ file: URL, kind: ArchiveKind, to outURL: URL) throws {
        var r: ProcessResult
        switch kind {
        case .gzip:
            r = ProcessRunner.run("/usr/bin/gunzip", ["-d", "-c", file.path], stdoutTo: outURL, registry: registry)
        case .bzip2:
            r = ProcessRunner.run("/usr/bin/bunzip2", ["-d", "-c", file.path], stdoutTo: outURL, registry: registry)
        case .xz, .lzma:
            // Apple's "lzma" codec reads both .xz and legacy .lzma streams.
            r = ProcessRunner.run("/usr/bin/compression_tool", ["-decode", "-a", "lzma", "-i", file.path, "-o", outURL.path],
                                  registry: registry)
            if r.status != 0, let seven = ExternalArchiveTool.sevenZip {
                r = ExternalArchiveTool.decompress(seven, file: file, to: outURL, registry: registry)
            }
        case .lz4:
            do {
                try LZ4Decoder.decompress(file, to: outURL, isCancelled: { registry.isCancelled })
                return
            } catch is CancellationError {
                throw ExtractError.cancelled
            } catch {
                throw ExtractError.toolFailed(error.localizedDescription)
            }
        case .zstd:
            if let seven = ExternalArchiveTool.sevenZip {
                r = ExternalArchiveTool.decompress(seven, file: file, to: outURL, registry: registry)
            } else if let zstd = ["/opt/homebrew/bin/zstd", "/usr/local/bin/zstd"]
                        .first(where: FileManager.default.isExecutableFile(atPath:)) {
                r = ProcessRunner.run(zstd, ["-d", "-c", "-q", file.path], stdoutTo: outURL, registry: registry)
            } else {
                throw ExtractError.toolFailed("Zstandard (.zst) needs 7-Zip, which isn't bundled in this copy of the app. "
                                              + "Install it with `brew install sevenzip`.")
            }
        default:
            r = ProcessRunner.run("/usr/bin/gunzip", ["-d", "-c", file.path], stdoutTo: outURL, registry: registry)
        }
        if r.cancelled { throw ExtractError.cancelled }
        guard r.status == 0 else { throw interpret(r, fallback: "Decompression failed") }
    }

    private func extractDiskImage(_ image: URL, to dest: URL, password: String?,
                                  progress: (String) -> Void) throws {
        progress("Attaching disk image…")
        let mountPoint = FileManager.default.temporaryDirectory
            .appendingPathComponent("archiveexplorer-\(UUID().uuidString)", isDirectory: true)
        // -stdinpass always: without it hdiutil asks for the password of an encrypted
        // image in a macOS dialog, one per parallel job. With it, the password comes from
        // stdin (never the process list), and "no password" is an empty one, which fails
        // fast so the next saved password can be tried. hdiutil reads up to a NUL and
        // would keep a trailing newline as part of the password, so none is sent.
        let args = ["attach", image.path, "-nobrowse", "-readonly", "-noverify",
                    "-noautoopen", "-stdinpass", "-mountpoint", mountPoint.path]
        let attach = ProcessRunner.run("/usr/bin/hdiutil", args,
                                       stdin: (password ?? "") + "\u{0}", registry: registry)
        if attach.cancelled {
            _ = ProcessRunner.run("/usr/bin/hdiutil", ["detach", mountPoint.path, "-force"])
            throw ExtractError.cancelled
        }
        guard attach.status == 0 else {
            let e = attach.stderr.lowercased()
            if e.contains("authentication") || e.contains("password") || e.contains("passphrase") {
                throw ExtractError.passwordRequired
            }
            throw interpret(attach, fallback: "hdiutil could not attach the image")
        }
        // Detach is deliberately not tied to the registry: it must run even after Cancel.
        defer { _ = ProcessRunner.run("/usr/bin/hdiutil", ["detach", mountPoint.path, "-force"]) }

        progress("Copying disk image contents…")
        let copy = ProcessRunner.run("/usr/bin/ditto", [mountPoint.path, dest.path], registry: registry)
        if copy.cancelled { throw ExtractError.cancelled }
        guard copy.status == 0 else { throw interpret(copy, fallback: "Copy from disk image failed") }
    }

    // MARK: - Nested archives

    /// Kinds never unpacked when found inside an archive: disk images and installers
    /// would be mounted/expanded wholesale, and jars are code.
    private static let nestedExcluded: Set<ArchiveKind> = [.dmg, .iso, .pkg, .xar, .jar]

    /// Finds archives inside `root`, extracts each into a sibling `name_code` folder,
    /// and deletes the inner archive once that worked. Recurses up to `maxNestedDepth`.
    private func extractNested(in root: URL, depth: Int, progress: @escaping (String) -> Void,
                               kept: inout [URL]) throws {
        guard depth <= options.maxNestedDepth else { return }
        let inner = MultiPart.group(Self.archivesInside(root))
            .filter { !Self.nestedExcluded.contains($0.kind) && !MediaInspector.isSoftwarePackageName($0.name) }
        for item in inner {
            if registry.isCancelled { throw ExtractError.cancelled }
            progress("Extracting inner archive \(item.name)…")
            guard let folder = try? UniqueName.createFolder(for: item.name, in: item.url.deletingLastPathComponent())
            else { kept.append(contentsOf: item.parts); continue }
            do {
                try extractTryingPasswords(item, to: folder, progress: progress)
                for part in item.parts { try? FileManager.default.removeItem(at: part) }
                try extractNested(in: folder, depth: depth + 1, progress: progress, kept: &kept)
            } catch ExtractError.cancelled {
                throw ExtractError.cancelled
            } catch {
                // Keep the inner archive as-is (and remember it, so media-only pruning
                // doesn't delete it); drop the empty/partial folder.
                PermissionsHelper.removeTree(folder)
                kept.append(contentsOf: item.parts)
            }
        }
    }

    /// Archive files (by name) anywhere under `root`.
    static func archivesInside(_ root: URL) -> [ArchiveItem] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                                                     options: [], errorHandler: { _, _ in true }) else { return [] }
        var found: [ArchiveItem] = []
        for case let u as URL in e {
            let name = u.lastPathComponent
            guard name != ManifestWriter.folderManifestName, !name.hasPrefix("._") else { continue }
            guard let v = try? u.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { continue }
            var kind = ArchiveKind.kind(forFileName: name)
            if kind == nil, MultiPart.isExtraVolumeName(name), let vol = MultiPart.volume(forFileName: name) {
                switch vol.scheme {
                case .rarOld: kind = .rar
                case .zipSplit: kind = .zip
                case .numbered: kind = MultiPart.kindForNumbered(name)
                case .rarPart: break
                }
            }
            guard let kind else { continue }
            found.append(ArchiveItem(url: u, kind: kind, size: Int64(v.fileSize ?? 0),
                                     modified: v.contentModificationDate ?? .distantPast))
        }
        return found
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

    static func looksLikeTar(_ url: URL) -> Bool {
        guard let h = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? h.close() }
        guard let d = try? h.read(upToCount: 262), d.count >= 262 else { return false }
        return ArchiveKind.kind(forSignature: [UInt8](d)) == .tar
    }

    /// Deletes every non-media file under `root` (except the paths in `keep`), then
    /// removes the folders left empty.
    private func pruneToMedia(_ root: URL, keep: Set<String> = []) {
        PermissionsHelper.makeFoldersWritable(root)   // read-only folders would block the deletes
        let fm = FileManager.default
        guard let e = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey],
                                    options: [], errorHandler: { _, _ in true }) else { return }
        var dirs: [URL] = []
        for case let u as URL in e {
            let isFile = (try? u.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? false
            if isFile {
                if !MediaInspector.hasExtension(u.lastPathComponent, in: MediaInspector.mediaExtensions),
                   !keep.contains(u.standardizedFileURL.path) {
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

    private func emptyFolder(_ url: URL) { PermissionsHelper.emptyFolder(url) }

    private func interpret(_ r: ProcessResult, fallback: String) -> Error {
        if r.cancelled { return ExtractError.cancelled }
        let err = r.stderr.lowercased()
        // libarchive can't decrypt 7z or RAR at all; trying more passwords won't help.
        if err.contains("encrypt"), err.contains("not supported") || err.contains("unsupported") {
            return ExtractError.toolFailed("This archive uses encryption macOS's built-in tools can't open "
                                           + "(encrypted 7z/RAR). This copy of the app has no bundled 7-Zip; install it "
                                           + "with `brew install sevenzip` (or The Unarchiver, `brew install unar`).")
        }
        if err.contains("incorrect password") || err.contains("wrong password")
            || err.contains("passphrase") || err.contains("encrypt")
            || err.contains("password") {
            return ExtractError.passwordRequired
        }
        let trimmed = r.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        return ExtractError.toolFailed(trimmed.isEmpty ? fallback : String(trimmed.prefix(400)))
    }
}

/// Bytes promised to extractions in flight (see the free-space check).
final class SpaceReservations: @unchecked Sendable {
    private let lock = NSLock()
    private var reserved: Int64 = 0

    var total: Int64 { lock.lock(); defer { lock.unlock() }; return reserved }

    /// Claims `bytes` when `free`, minus what other jobs claimed, still leaves room for
    /// `needed` (the job's full estimate; defaults to `bytes`).
    @discardableResult
    func reserve(_ bytes: Int64, ifAvailable free: Int64, alsoNeeding needed: Int64? = nil) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard free == .max || reserved + max(bytes, needed ?? bytes) <= free else { return false }
        reserved += bytes
        return true
    }

    func release(_ bytes: Int64) { lock.lock(); reserved -= bytes; lock.unlock() }
}
