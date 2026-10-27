import Foundation

/// One archive found by the scanner.
struct ArchiveItem: Identifiable, Hashable {
    let id: URL
    let url: URL
    let kind: ArchiveKind
    let size: Int64
    let modified: Date

    var name: String { url.lastPathComponent }
    var directory: String { url.deletingLastPathComponent().path }
    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }

    init(url: URL, kind: ArchiveKind, size: Int64, modified: Date) {
        self.id = url
        self.url = url
        self.kind = kind
        self.size = size
        self.modified = modified
    }
}

/// Outcome of extracting a single archive.
struct ExtractionResult: Identifiable {
    enum Status { case success, failed, skipped }

    let id = UUID()
    let archive: ArchiveItem
    let status: Status
    let destination: URL?
    let message: String
}

/// A folder the scanner could not read.
struct AccessProblem: Identifiable, Hashable {
    let id = UUID()
    let path: String
    let reason: String
}
