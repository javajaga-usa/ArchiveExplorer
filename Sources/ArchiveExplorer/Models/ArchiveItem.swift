import Foundation

/// One archive found by the scanner.
struct ArchiveItem: Identifiable, Hashable {
    let id: URL
    let url: URL
    let kind: ArchiveKind
    let size: Int64
    let modified: Date
    /// Every volume of a multi-part set, first part first. A single file has one entry.
    let parts: [URL]

    var name: String { url.lastPathComponent }
    var directory: String { url.deletingLastPathComponent().path }
    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }

    var isMultiPart: Bool { parts.count > 1 }
    var partsLabel: String { isMultiPart ? "\(parts.count) parts" : "" }

    init(url: URL, kind: ArchiveKind, size: Int64, modified: Date, parts: [URL]? = nil) {
        self.id = url
        self.url = url
        self.kind = kind
        self.size = size
        self.modified = modified
        self.parts = parts ?? [url]
    }
}

/// Outcome of extracting a single archive.
struct ExtractionResult: Identifiable {
    enum Status: String {
        case success, failed, skipped, cancelled
        /// Media-only extraction found nothing to keep; the folder was removed.
        case noMedia
        /// Skipped because the Playground index shows it was extracted before.
        case alreadyExtracted
    }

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
