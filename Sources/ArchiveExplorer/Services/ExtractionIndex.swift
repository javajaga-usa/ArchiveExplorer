import Foundation
import CryptoKit

/// Remembers which archives were already extracted into a Playground, so a rescan of
/// the same folders doesn't extract them again. Stored as
/// `<Playground>/.archiveexplorer-index.json`.
///
/// An archive counts as "already extracted" when its path, total size and modification
/// date match an entry, its fast fingerprint (SHA-256 of the first and last 64 KB of the
/// first part, plus the size) still matches, and the destination folder still exists.
final class ExtractionIndex: @unchecked Sendable {
    static let fileName = ".archiveexplorer-index.json"

    struct Entry: Codable {
        let sourcePath: String
        let size: Int64
        let modified: Date
        let fingerprint: String
        let destination: String
        let extractedAt: Date
    }

    private struct FileFormat: Codable {
        var version = 1
        var entries: [String: Entry]
    }

    let playground: URL
    private let lock = NSLock()
    private var entries: [String: Entry] = [:]

    init(playground: URL) {
        self.playground = playground
        if let data = try? Data(contentsOf: fileURL),
           let file = try? Self.decoder.decode(FileFormat.self, from: data) {
            entries = file.entries
        }
    }

    var fileURL: URL { playground.appendingPathComponent(Self.fileName) }

    static func key(for item: ArchiveItem) -> String {
        "\(item.url.path)|\(item.size)|\(Int64(item.modified.timeIntervalSince1970 * 1000))"
    }

    /// Cheap check for the list badge: path + size + mtime match and the folder exists.
    func destination(for item: ArchiveItem) -> URL? {
        lock.lock(); let entry = entries[Self.key(for: item)]; lock.unlock()
        guard let entry, !entry.destination.isEmpty else { return nil }
        let url = URL(fileURLWithPath: entry.destination, isDirectory: true)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Full check before skipping an extraction: also re-reads the fingerprint.
    func verifiedDestination(for item: ArchiveItem) -> URL? {
        guard let dest = destination(for: item) else { return nil }
        lock.lock(); let entry = entries[Self.key(for: item)]; lock.unlock()
        guard let entry, let fp = Self.fingerprint(of: item), fp == entry.fingerprint else { return nil }
        return dest
    }

    /// True when a media-only run already found this exact archive (same path, size,
    /// date and fingerprint) to hold no media. Stored as an entry with an empty destination.
    func isKnownNoMedia(_ item: ArchiveItem) -> Bool {
        lock.lock(); let entry = entries[Self.key(for: item)]; lock.unlock()
        guard let entry, entry.destination.isEmpty else { return false }
        return Self.fingerprint(of: item) == entry.fingerprint
    }

    /// Records that a media-only extraction found no media in this archive.
    func recordNoMedia(_ item: ArchiveItem) { save(item, destinationPath: "") }

    /// Records a successful extraction and saves the index.
    func record(_ item: ArchiveItem, destination: URL) { save(item, destinationPath: destination.path) }

    private func save(_ item: ArchiveItem, destinationPath: String) {
        let entry = Entry(sourcePath: item.url.path, size: item.size, modified: item.modified,
                          fingerprint: Self.fingerprint(of: item) ?? "",
                          destination: destinationPath, extractedAt: Date())
        lock.lock()
        entries[Self.key(for: item)] = entry
        let snapshot = FileFormat(entries: entries)
        // Saving under the lock keeps concurrent extractions from writing an older snapshot last.
        if let data = try? Self.encoder.encode(snapshot) { try? data.write(to: fileURL, options: .atomic) }
        lock.unlock()
    }

    // MARK: - Fingerprint

    static func fingerprint(of item: ArchiveItem) -> String? {
        guard let h = try? FileHandle(forReadingFrom: item.url) else {
            // Bundles such as .sparsebundle are folders: fall back to size + mtime only.
            return "dir-\(item.size)"
        }
        defer { try? h.close() }
        let chunk = 64 * 1024
        var hasher = SHA256()
        guard let head = try? h.read(upToCount: chunk) else { return nil }
        hasher.update(data: head)
        if let end = try? h.seekToEnd(), end > UInt64(chunk) {
            try? h.seek(toOffset: max(UInt64(chunk), end - UInt64(chunk)))
            if let tail = try? h.read(upToCount: chunk) { hasher.update(data: tail) }
        }
        withUnsafeBytes(of: item.size.littleEndian) { hasher.update(bufferPointer: $0) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()
    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()
}
