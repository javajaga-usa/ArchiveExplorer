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

        // Work units: the root itself (files only) plus each immediate subfolder (deep).
        var units: [(url: URL, deep: Bool)] = [(root, false)]
        let fm = FileManager.default
        if let top = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey],
                                                 options: [.skipsHiddenFiles]) {
            for u in top {
                let v = try? u.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
                if v?.isDirectory == true && v?.isPackage != true { units.append((u, true)) }
            }
        } else {
            state.add(problem: AccessProblem(path: root.path, reason: "Folder could not be opened."))
        }

        let workers = max(2, ProcessInfo.processInfo.activeProcessorCount)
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

    private static func walk(_ folder: URL, deep: Bool, sniff: Bool, state: ScanState,
                             onUpdate: @escaping @Sendable (Progress) -> Void) {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .fileSizeKey,
                                         .contentModificationDateKey, .isPackageKey]
        var options: FileManager.DirectoryEnumerationOptions = [.skipsHiddenFiles]
        if !deep { options.insert(.skipsSubdirectoryDescendants) }

        guard let enumerator = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: Array(keys), options: options,
            errorHandler: { url, error in
                state.add(problem: AccessProblem(path: url.path, reason: error.localizedDescription))
                return true
            }) else {
            state.add(problem: AccessProblem(path: folder.path, reason: "Folder could not be opened."))
            return
        }

        var localFound: [ArchiveItem] = []
        var folders = deep ? 1 : 0
        var files = 0
        var lastFlush = Date()

        func flush() {
            state.merge(found: localFound, folders: folders, files: files)
            localFound.removeAll(keepingCapacity: true)
            folders = 0; files = 0
            onUpdate(state.snapshot())
        }

        for case let url as URL in enumerator {
            if state.cancelled { break }
            guard let values = try? url.resourceValues(forKeys: keys) else { continue }

            if values.isDirectory == true {
                folders += 1
                if values.isPackage == true {
                    enumerator.skipDescendants()
                    if let kind = ArchiveKind.kind(forFileName: url.lastPathComponent) {
                        localFound.append(ArchiveItem(url: url, kind: kind, size: folderSize(url),
                                                      modified: values.contentModificationDate ?? .distantPast))
                    }
                }
                continue
            }
            guard values.isRegularFile == true else { continue }
            files += 1

            var kind = ArchiveKind.kind(forFileName: url.lastPathComponent)
            if kind == nil, sniff, url.pathExtension.isEmpty, (values.fileSize ?? 0) > 0 {
                kind = sniffKind(url)
            }
            if let kind {
                localFound.append(ArchiveItem(url: url, kind: kind, size: Int64(values.fileSize ?? 0),
                                              modified: values.contentModificationDate ?? .distantPast))
            }
            if Date().timeIntervalSince(lastFlush) > 0.2 {
                lastFlush = Date()
                flush()
            }
        }
        flush()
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
