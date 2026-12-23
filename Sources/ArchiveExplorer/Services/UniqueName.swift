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

    /// Strips the volume suffix of a split archive too (`photos.part1.rar`, `photos.7z.001` → `photos`).
    static func folderBaseName(for fileName: String) -> String {
        var name = fileName
        let lower = name.lowercased()
        if let v = MultiPart.volume(forFileName: name) {
            switch v.scheme {
            case .numbered:
                name = (name as NSString).deletingPathExtension          // drop .001
            case .rarPart:
                if lower.hasSuffix(".rar") {
                    let stem = (name as NSString).deletingPathExtension   // drop .rar
                    name = (stem as NSString).deletingPathExtension + ".rar"   // drop .partN
                }
            case .rarOld, .zipSplit:
                break
            }
        }
        return baseName(for: name)
    }

    /// Shortens `name` (on a character boundary) so it is at most `maxBytes` in UTF-8;
    /// macOS file names can't exceed 255 bytes.
    static func fitting(_ name: String, maxBytes: Int) -> String {
        guard name.utf8.count > maxBytes else { return name }
        var out = ""
        for ch in name {
            if out.utf8.count + String(ch).utf8.count > maxBytes { break }
            out.append(ch)
        }
        return out.isEmpty ? "archive" : out
    }

    /// Creates and returns a new folder inside `parent`. Creation is atomic (mkdir fails
    /// if the name is taken), so parallel extractions of same-named archives never share a folder.
    /// `parent` must already exist: the Playground is never re-created here, so an
    /// unplugged drive fails loudly instead of filling a stray local folder.
    static func createFolder(for archiveName: String, in parent: URL) throws -> URL {
        let base = fitting(folderBaseName(for: archiveName), maxBytes: 255 - 6)   // room for "_xxxxx"
        while true {
            let candidate = parent.appendingPathComponent("\(base)_\(randomCode())", isDirectory: true)
            if mkdir(candidate.path, 0o755) == 0 { return candidate }
            let err = errno
            if err != EEXIST {
                throw CocoaError(err == ENOENT ? .fileNoSuchFile : .fileWriteUnknown,
                                 userInfo: [NSFilePathErrorKey: parent.path,
                                            NSUnderlyingErrorKey: POSIXError(POSIXErrorCode(rawValue: err) ?? .EIO)])
            }
        }
    }
}
