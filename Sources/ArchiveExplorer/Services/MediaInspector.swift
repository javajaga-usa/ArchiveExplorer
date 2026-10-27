import Foundation

/// Looks inside an archive's table of contents (without extracting) to decide
/// whether it is a *media* archive: one holding images, video or audio, and not a
/// software-setup or source-code bundle that merely contains a stray icon.
enum MediaInspector {

    enum MediaResult: Equatable {
        case contains          // a media archive
        case none              // listed fine, but not media (empty of media, or it's code/software)
        case unknown(String)   // couldn't be listed (encrypted, or a format tar can't list)
    }

    static let mediaExtensions: Set<String> = [
        "jpg", "jpeg", "png", "gif", "bmp", "tiff", "tif", "heic", "heif", "webp",
        "raw", "cr2", "cr3", "nef", "arw", "dng", "orf", "rw2", "psd", "ico",
        "mov", "mp4", "m4v", "avi", "mkv", "wmv", "flv", "webm", "mpg", "mpeg",
        "3gp", "m2ts", "mts", "ts", "vob", "ogv", "mxf",
        "mp3", "wav", "aac", "flac", "m4a", "ogg", "oga", "opus", "wma", "aiff",
        "aif", "alac", "amr", "mid", "midi", "ape", "dsf", "caf",
    ]

    static let codeExtensions: Set<String> = [
        "swift", "m", "mm", "c", "h", "hpp", "cpp", "cc", "cs", "java", "kt", "kts",
        "js", "jsx", "ts", "tsx", "py", "rb", "go", "rs", "php", "pl", "lua", "sh",
        "bat", "ps1", "r", "scala", "clj", "dart", "vue", "svelte",
        "json", "yaml", "yml", "toml", "gradle", "podspec", "lock", "cmake",
        "sln", "csproj", "vcxproj", "pbxproj", "xcconfig", "o", "a", "so", "dylib",
        "class", "pyc", "whl", "egg", "gem",
        "exe", "msi", "dmg", "deb", "rpm", "appimage", "dll",
    ]

    static let projectMarkers: [String] = [
        "node_modules/", ".xcodeproj", ".xcworkspace", "package.json", "package-lock.json",
        "yarn.lock", "pom.xml", "build.gradle", "settings.gradle", "requirements.txt",
        "setup.py", "pyproject.toml", "cargo.toml", "go.mod", "gemfile", "composer.json",
        "makefile", "cmakelists.txt", "dockerfile", ".git/", ".gitignore", "/vendor/",
        "/.venv/", "webpack.config", "tsconfig.json", ".sln", "/bin/", "/obj/",
        "contents/macos/", "contents/info.plist",
    ]

    static let softwareKinds: Set<ArchiveKind> = [.jar, .pkg]

    static func inspect(_ item: ArchiveItem) -> MediaResult {
        if softwareKinds.contains(item.kind) { return .none }

        switch item.kind {
        case .dmg, .iso:
            return .unknown("Not inspected (disk image)")
        case .gzip, .bzip2, .xz, .zstd, .lzma, .lz4:
            let inner = UniqueName.baseName(for: item.name)
            return hasExtension(inner, in: mediaExtensions) ? .contains : .none
        default:
            break
        }

        let r = runList(item.url)
        if r.status != 0 {
            let e = r.stderr.lowercased()
            if e.contains("password") || e.contains("passphrase") || e.contains("encrypt") {
                return .unknown("Encrypted — contents can't be listed")
            }
            return .unknown("Couldn't read contents")
        }

        var media = 0
        var code = 0
        var sawProjectMarker = false
        for rawLine in r.stdout.split(whereSeparator: \.isNewline) {
            let line = rawLine.lowercased()
            if projectMarkers.contains(where: { line.contains($0) }) { sawProjectMarker = true }
            if hasExtension(line, in: mediaExtensions) { media += 1 }
            else if hasExtension(line, in: codeExtensions) { code += 1 }
        }

        if media == 0 { return .none }
        if sawProjectMarker { return .none }
        return media >= max(1, code) ? .contains : .none
    }

    static func hasExtension<S: StringProtocol>(_ path: S, in set: Set<String>) -> Bool {
        guard let dot = path.lastIndex(of: ".") else { return false }
        let ext = path[path.index(after: dot)...].lowercased()
        return set.contains(ext)
    }

    private static func runList(_ url: URL) -> (status: Int32, stdout: String, stderr: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        // A placeholder passphrase and no stdin stop bsdtar from looping on a passphrase
        // prompt when an archive has encrypted headers (see Extractor.tarPassphrase).
        p.arguments = ["-tf", url.path, "--passphrase", "\u{7F}archiveexplorer-no-password"]
        p.standardInput = FileHandle.nullDevice
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        do { try p.run() } catch { return (-1, "", error.localizedDescription) }
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus,
                String(decoding: outData, as: UTF8.self),
                String(decoding: errData, as: UTF8.self))
    }
}
