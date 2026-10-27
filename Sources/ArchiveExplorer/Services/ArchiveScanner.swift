import Foundation

/// Walks a folder tree and reports every archive it finds.
/// Unreadable folders are reported as problems instead of stopping the scan.
actor ArchiveScanner {
    struct Progress {
        var foldersVisited = 0
        var filesChecked = 0
        var found: [ArchiveItem] = []
        var problems: [AccessProblem] = []
    }

    private var cancelled = false

    func cancel() { cancelled = true }

    func scan(root: URL,
              sniffSignatures: Bool,
              onUpdate: @escaping @Sendable (Progress) -> Void) async -> Progress {
        cancelled = false
        var progress = Progress()
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .fileSizeKey,
                                         .contentModificationDateKey, .isReadableKey, .isPackageKey]

        let problemsBox = ProblemsBox()
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles],
            errorHandler: { url, error in
                problemsBox.add(AccessProblem(path: url.path, reason: error.localizedDescription))
                return true
            }
        ) else {
            progress.problems.append(AccessProblem(path: root.path, reason: "Folder could not be opened."))
            return progress
        }

        var lastReport = Date()
        for case let url as URL in enumerator {
            if cancelled { break }
            guard let values = try? url.resourceValues(forKeys: keys) else { continue }

            if values.isDirectory == true {
                progress.foldersVisited += 1
                // Descend into .sparsebundle etc. is pointless; treat bundles as leaves.
                if values.isPackage == true {
                    enumerator.skipDescendants()
                    if let kind = ArchiveKind.kind(forFileName: url.lastPathComponent) {
                        progress.found.append(ArchiveItem(url: url, kind: kind,
                                                          size: Self.folderSize(url),
                                                          modified: values.contentModificationDate ?? .distantPast))
                    }
                }
                continue
            }
            guard values.isRegularFile == true else { continue }
            progress.filesChecked += 1

            var kind = ArchiveKind.kind(forFileName: url.lastPathComponent)
            if kind == nil, sniffSignatures, (values.fileSize ?? 0) > 0 {
                kind = Self.sniff(url)
            }
            if let kind {
                progress.found.append(ArchiveItem(url: url, kind: kind,
                                                  size: Int64(values.fileSize ?? 0),
                                                  modified: values.contentModificationDate ?? .distantPast))
            }

            if Date().timeIntervalSince(lastReport) > 0.15 {
                lastReport = Date()
                progress.problems = problemsBox.snapshot()
                onUpdate(progress)
            }
        }
        progress.problems = problemsBox.snapshot()
        progress.found.sort { $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending }
        return progress
    }

    private static func sniff(_ url: URL) -> ArchiveKind? {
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

/// Thread-safe collector for enumerator error callbacks.
private final class ProblemsBox: @unchecked Sendable {
    private var items: [AccessProblem] = []
    private let lock = NSLock()
    func add(_ p: AccessProblem) { lock.lock(); items.append(p); lock.unlock() }
    func snapshot() -> [AccessProblem] { lock.lock(); defer { lock.unlock() }; return items }
}
