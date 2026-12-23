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
        "3gp", "m2ts", "mts", "vob", "ogv", "mxf",   // not "ts": usually TypeScript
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
        // App packages: iOS .ipa, Android .apk/.aab, Java/JAR manifests.
        "payload/", "classes.dex", "androidmanifest.xml", "meta-inf/",
    ]

    /// Installer / executable entries: an archive holding any of these is software.
    static let installerExtensions: Set<String> = ["exe", "msi", "dll", "apk", "ipa", "deb", "rpm", "appimage", "aab", "xapk"]

    static let softwareKinds: Set<ArchiveKind> = [.jar, .pkg]

    /// App and installer packages that are archives by format but software by nature.
    static let softwarePackageExtensions: Set<String> = ["apk", "ipa", "aab", "xapk", "deb", "rpm", "appimage", "msi", "exe"]

    static func isSoftwarePackageName(_ name: String) -> Bool {
        hasExtension(name, in: softwarePackageExtensions)
    }

    static func inspect(_ item: ArchiveItem) -> MediaResult {
        if softwareKinds.contains(item.kind) || isSoftwarePackageName(item.name) { return .none }

        switch item.kind {
        case .dmg, .iso:
            return .unknown("Not inspected (disk image)")
        case .gzip, .bzip2, .xz, .zstd, .lzma, .lz4:
            let inner = UniqueName.baseName(for: item.name)
            return hasExtension(inner, in: mediaExtensions) ? .contains : .none
        case .tarZst, .tarLz4:
            // bsdtar can't read these, and 7-Zip lists only the inner `.tar`, which would
            // wrongly read as "not media". List the tar inside the compressed stream instead.
            guard let paths = listCompressedTar(item) else {
                return .unknown("Couldn't read contents (compressed tar)")
            }
            return classify(entries: paths)
        default:
            break
        }

        let listing = listEntries(item)
        guard let lines = listing.paths else {
            return .unknown(listing.encrypted ? "Encrypted — contents can't be listed" : "Couldn't read contents")
        }
        return classify(entries: lines)
    }

    /// Decides media vs. not from a list of entry paths (exposed for tests).
    static func classify<S: StringProtocol>(entries: [S]) -> MediaResult {
        var media = 0
        var code = 0
        var sawProjectMarker = false
        for rawLine in entries {
            let line = rawLine.lowercased()
            if hasExtension(line, in: installerExtensions) { sawProjectMarker = true }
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

    /// Entry paths of a `.tar.zst` / `.tar.lz4`, by streaming the decompressor into
    /// `tar -t`. Nil when no decompressor is available or the listing fails.
    private static func listCompressedTar(_ item: ArchiveItem) -> [String]? {
        let fm = FileManager.default
        var decompressor: [String]? = nil
        if item.kind == .tarZst {
            if let seven = ExternalArchiveTool.sevenZip {
                decompressor = [seven.path, "x", "-so", "-p"]
            } else if let zstd = ["/opt/homebrew/bin/zstd", "/usr/local/bin/zstd"].first(where: fm.isExecutableFile(atPath:)) {
                decompressor = [zstd, "-d", "-c", "-q"]
            }
        } else if let lz4 = ["/opt/homebrew/bin/lz4", "/usr/local/bin/lz4"].first(where: fm.isExecutableFile(atPath:)) {
            decompressor = [lz4, "-d", "-c", "-q"]
        }
        guard let decompressor else { return nil }
        // Paths go in as positional parameters, never into the script text.
        let script = "\"$@\" 2>/dev/null | /usr/bin/tar -tf -"
        let r = ProcessRunner.run("/bin/sh", ["-c", script, "sh"] + decompressor + [item.url.path])
        let lines = r.stdout.split(whereSeparator: \.isNewline).map(String.init)
        guard r.status == 0, !lines.isEmpty else { return nil }
        return lines
    }

    /// Entry paths via bsdtar, falling back to 7-Zip (multi-part sets, RAR5…).
    private static func listEntries(_ item: ArchiveItem) -> (paths: [String]?, encrypted: Bool) {
        var encrypted = false
        if !item.isMultiPart {
            // A placeholder passphrase and no stdin stop bsdtar from looping on a passphrase prompt.
            let r = ProcessRunner.run("/usr/bin/tar", ["-tf", item.url.path, "--passphrase", "\u{7F}archiveexplorer-no-password"])
            if r.status == 0 { return (r.stdout.split(whereSeparator: \.isNewline).map(String.init), false) }
            let e = r.stderr.lowercased()
            encrypted = e.contains("password") || e.contains("passphrase") || e.contains("encrypt")
        }
        let seven = ExternalArchiveTool.listPaths(item.url)
        if let paths = seven.paths { return (paths, false) }
        return (nil, encrypted || seven.encrypted)
    }
}
