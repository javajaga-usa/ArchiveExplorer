import Foundation

/// Writes a manifest of an extraction run into the Playground, so a downstream
/// pipeline (the Ninaivu project) can read exactly what was produced.
enum ManifestWriter {

    struct Manifest: Codable {
        let generatedAt: Date
        let playground: String
        let archives: [Archive]

        struct Archive: Codable {
            let sourceArchive: String
            let sourceKind: String
            let status: String
            let destination: String?
            let message: String
            let files: [File]
        }
        struct File: Codable {
            let path: String        // relative to the archive's destination folder
            let size: Int64
            let isMedia: Bool
        }
    }

    @discardableResult
    static func write(results: [ExtractionResult], playground: URL) -> URL? {
        let archives: [Manifest.Archive] = results.map { r in
            var files: [Manifest.File] = []
            if let dest = r.destination {
                files = collectFiles(in: dest)
            }
            return Manifest.Archive(
                sourceArchive: r.archive.url.path,
                sourceKind: r.archive.kind.displayName,
                status: r.status.rawValue,
                destination: r.destination?.path,
                message: r.message,
                files: files)
        }
        let manifest = Manifest(generatedAt: Date(), playground: playground.path, archives: archives)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(manifest) else { return nil }

        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        f.locale = Locale(identifier: "en_US_POSIX")
        let url = playground.appendingPathComponent("ninaivu-manifest-\(f.string(from: Date())).json")
        do { try data.write(to: url, options: .atomic); return url } catch { return nil }
    }

    // MARK: - Per-folder manifest

    static let folderManifestName = ".ninaivu.json"

    struct FolderManifest: Codable {
        let sourceArchive: String
        let sourceParts: [String]
        let sourceKind: String
        let sourceSize: Int64
        let extractedAt: Date
        let mediaOnly: Bool
        let files: [Manifest.File]
    }

    /// Writes `.ninaivu.json` into an extracted folder: where it came from and what it holds.
    @discardableResult
    static func writeFolderManifest(for item: ArchiveItem, destination: URL, mediaOnly: Bool) -> URL? {
        let manifest = FolderManifest(sourceArchive: item.url.path, sourceParts: item.parts.map(\.path),
                                      sourceKind: item.kind.displayName, sourceSize: item.size,
                                      extractedAt: Date(), mediaOnly: mediaOnly,
                                      files: collectFiles(in: destination))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(manifest) else { return nil }
        let url = destination.appendingPathComponent(folderManifestName)
        do { try data.write(to: url, options: .atomic); return url } catch { return nil }
    }

    static func collectFiles(in root: URL) -> [Manifest.File] {
        let fm = FileManager.default
        var out: [Manifest.File] = []
        let base = root.path.hasSuffix("/") ? root.path : root.path + "/"
        guard let e = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                                    options: [], errorHandler: { _, _ in true }) else { return out }
        for case let u as URL in e {
            let v = try? u.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard v?.isRegularFile == true, u.lastPathComponent != folderManifestName else { continue }
            let rel = u.path.hasPrefix(base) ? String(u.path.dropFirst(base.count)) : u.lastPathComponent
            out.append(Manifest.File(
                path: rel,
                size: Int64(v?.fileSize ?? 0),
                isMedia: MediaInspector.hasExtension(u.lastPathComponent, in: MediaInspector.mediaExtensions)))
        }
        return out.sorted { $0.path < $1.path }
    }
}
