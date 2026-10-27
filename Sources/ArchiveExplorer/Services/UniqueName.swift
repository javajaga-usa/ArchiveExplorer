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

    /// Creates and returns a new folder inside `parent`. Creation is atomic (mkdir fails
    /// if the name is taken), so parallel extractions of same-named archives never share a folder.
    static func createFolder(for archiveName: String, in parent: URL) throws -> URL {
        let base = baseName(for: archiveName)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        while true {
            let candidate = parent.appendingPathComponent("\(base)_\(randomCode())", isDirectory: true)
            if mkdir(candidate.path, 0o755) == 0 { return candidate }
            if errno != EEXIST { throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: candidate.path]) }
        }
    }
}
