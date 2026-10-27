import Foundation

/// Walks a folder tree and reports every archive it finds.
///
/// Speed: the root's subfolders are split into work units and scanned in parallel
/// (one worker per CPU core). Files are identified by name first; the file is only
/// opened to read its signature when it has no extension at all.
/// Unreadable folders are reported as problems instead of stopping the scan.
final class ArchiveScanner: @unchecked Sendable {
    struct Progress: Sendable {
        var foldersVisited = 0
        var filesChecked = 0
        var found: [ArchiveItem] = []
        var problems: [AccessProblem] = []
    }

    private let state = ScanState()

    func cancel() { state.cancelled = true }

    func scan(root: URL,
              sniffSignatures: Bool,
              onUpdate: @escaping @Sendable (Progress) -> Void) async -> Progress {
        state.reset()

        let workers = max(2, ProcessInfo.processInfo.activeProcessorCount)

        // Work units: shallow units (files only) for the top few levels, deep units below.
        // Splitting up to three levels down keeps every core busy even when one subfolder
        // holds most of the tree.
        var units: [(url: URL, deep: Bool)] = []
        var frontier = [root]
        for level in 0..<3 {
            var nextFrontier: [URL] = []
            for folder in frontier {
                units.append((folder, false))
                guard let children = Self.subfolders(of: folder) else {
                    if level == 0 {
                        state.add(problem: AccessProblem(path: root.path, reason: "Folder could not be opened."))
                    }
                    continue
                }
                nextFrontier.append(contentsOf: children)
            }
            frontier = nextFrontier
            if frontier.count >= workers * 4 { break }
        }
        units.append(contentsOf: frontier.map { ($0, true) })
        let state = self.state
        await withTaskGroup(of: Void.self) { group in
            var next = 0
            func enqueue() {
                guard next < units.count else { return }
                let unit = units[next]; next += 1
                group.addTask(priority: .userInitiated) {
                    Self.walk(unit.url, deep: unit.deep, sniff: sniffSignatures, state: state, onUpdate: onUpdate)
                }
            }
            for _ in 0..<min(workers, units.count) { enqueue() }
            for await _ in group { enqueue() }
        }

        var final = state.snapshot()
        final.found.sort { $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending }
        return final
    }

    // MARK: - Worker

    /// Walks one work unit with BSD `fts` and no per-entry stat (FTS_NOSTAT): directory
    /// type comes from the directory listing itself, and only files whose name matches an
    /// archive type (or extension-less files, when sniffing) are stat'ed.
    private static func walk(_ folder: URL, deep: Bool, sniff: Bool, state: ScanState,
                             onUpdate: @escaping @Sendable (Progress) -> Void) {
        guard let rootPath = strdup(folder.path) else { return }
        defer { free(rootPath) }
        var paths: [UnsafeMutablePointer<CChar>?] = [rootPath, nil]
        guard let fts = fts_open(&paths, FTS_PHYSICAL | FTS_NOCHDIR | FTS_NOSTAT, nil) else {
            state.add(problem: AccessProblem(path: folder.path, reason: "Folder could not be opened."))
            return
        }
        defer { fts_close(fts) }

        var localFound: [ArchiveItem] = []
        var folders = 1   // this unit's own folder; subfolders of a shallow unit count themselves
        var files = 0
        var lastFlush = Date()
        var sinceCheck = 0

        func flush() {
            state.merge(found: localFound, folders: folders, files: files)
            localFound.removeAll(keepingCapacity: true)
            folders = 0; files = 0
            onUpdate(state.snapshot())
        }

        while let entry = fts_read(fts) {
            sinceCheck += 1
            if sinceCheck >= 256 {
                sinceCheck = 0
                if state.cancelled { break }
                if Date().timeIntervalSince(lastFlush) > 0.2 {
                    lastFlush = Date()
                    flush()
                }
            }
            let level = Int(entry.pointee.fts_level)
            let info = Int32(entry.pointee.fts_info)
            if info == FTS_DP { continue }   // post-order visit of a directory
            let path = String(cString: entry.pointee.fts_path)
            let name = (path as NSString).lastPathComponent

            switch info {
            case FTS_DNR, FTS_ERR:
                state.add(problem: AccessProblem(path: path, reason: String(cString: strerror(entry.pointee.fts_errno))))
            case FTS_D:
                guard level > 0 else { continue }
                if name.hasPrefix(".") || isFinderHidden(entry.pointee.fts_path) { fts_set(fts, entry, FTS_SKIP); continue }
                if !(name as NSString).pathExtension.isEmpty,
                   (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.isPackageKey]).isPackage) == true {
                    // Bundles (.app, .photoslibrary…) are leaves; some are archives themselves.
                    fts_set(fts, entry, FTS_SKIP)
                    if deep { folders += 1 }
                    if let kind = ArchiveKind.kind(forFileName: name) {
                        let url = URL(fileURLWithPath: path, isDirectory: true)
                        let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                        localFound.append(ArchiveItem(url: url, kind: kind, size: folderSize(url),
                                                      modified: modified ?? .distantPast))
                    }
                    continue
                }
                // Shallow units leave subfolders to their own work units.
                if deep { folders += 1 } else { fts_set(fts, entry, FTS_SKIP) }
            default:
                if name.hasPrefix(".") { continue }
                var kind = ArchiveKind.kind(forFileName: name)
                let mightSniff = kind == nil && sniff && (name as NSString).pathExtension.isEmpty
                guard kind != nil || mightSniff else { files += 1; continue }

                var st = stat()
                guard lstat(entry.pointee.fts_path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG,
                      st.st_flags & UInt32(UF_HIDDEN) == 0 else { continue }
                files += 1
                let url = URL(fileURLWithPath: path, isDirectory: false)
                if kind == nil, st.st_size > 0 { kind = sniffKind(url) }
                if let kind {
                    let modified = Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec)
                                        + TimeInterval(st.st_mtimespec.tv_nsec) / 1_000_000_000)
                    localFound.append(ArchiveItem(url: url, kind: kind, size: Int64(st.st_size), modified: modified))
                }
            }
        }
        flush()
    }

    /// Matches FileManager's `.skipsHiddenFiles`, which also skips items flagged hidden in Finder.
    private static func isFinderHidden(_ path: UnsafePointer<CChar>) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0 && st.st_flags & UInt32(UF_HIDDEN) != 0
    }

    /// Immediate, non-hidden, non-package subfolders; nil when the folder can't be read.
    private static func subfolders(of folder: URL) -> [URL]? {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey]
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return nil }
        return items.filter {
            let v = try? $0.resourceValues(forKeys: Set(keys))
            return v?.isDirectory == true && v?.isPackage != true
        }
    }

    private static func sniffKind(_ url: URL) -> ArchiveKind? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 300) else { return nil }
        return ArchiveKind.kind(forSignature: [UInt8](data))
    }

    private static func folderSize(_ url: URL) -> Int64 {
        var total: Int64 = 0
        if let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey],
                                                  options: [], errorHandler: { _, _ in true }) {
            for case let u as URL in e {
                total += Int64((try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            }
        }
        return total
    }
}

/// Lock-protected shared state for the parallel workers.
private final class ScanState: @unchecked Sendable {
    private let lock = NSLock()
    private var progress = ArchiveScanner.Progress()
    private var _cancelled = false

    var cancelled: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _cancelled }
        set { lock.lock(); _cancelled = newValue; lock.unlock() }
    }

    func reset() { lock.lock(); progress = .init(); _cancelled = false; lock.unlock() }

    func add(problem: AccessProblem) { lock.lock(); progress.problems.append(problem); lock.unlock() }

    func merge(found: [ArchiveItem], folders: Int, files: Int) {
        lock.lock()
        progress.found.append(contentsOf: found)
        progress.foldersVisited += folders
        progress.filesChecked += files
        lock.unlock()
    }

    func snapshot() -> ArchiveScanner.Progress { lock.lock(); defer { lock.unlock() }; return progress }
}
