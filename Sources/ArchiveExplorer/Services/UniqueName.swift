import Foundation

/// Builds `originalname_ab3k9` style folder names that never collide.
enum UniqueName {
    private static let alphabet = Array("abcdefghjkmnpqrstuvwxyz23456789")

    static func randomCode(length: Int = 5) -> String {
        String((0..<length).map { _ in alphabet.randomElement()! })
    }

    /// Strips every archive extension (`photos.tar.gz` → `photos`).
    static func baseName(for fileName: String) -> String {
        let lower = fileName.lowercased()
        for entry in ArchiveKind.extensionMap where lower.hasSuffix("." + entry.ext) {
            let cut = fileName.index(fileName.endIndex, offsetBy: -(entry.ext.count + 1))
            let base = String(fileName[..<cut])
            return base.isEmpty ? fileName : base
        }
        return fileName
    }

    /// Returns a folder URL inside `parent` that does not exist yet.
    static func folder(for archiveName: String, in parent: URL) -> URL {
        let base = baseName(for: archiveName)
        var candidate: URL
        repeat {
            candidate = parent.appendingPathComponent("\(base)_\(randomCode())", isDirectory: true)
        } while FileManager.default.fileExists(atPath: candidate.path)
        return candidate
    }
}
