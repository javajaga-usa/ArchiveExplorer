import Foundation
import AppKit

/// Everything that keeps "permission denied" out of the user's way.
enum PermissionsHelper {

    /// Folders macOS protects behind Full Disk Access / per-folder consent.
    static func isProtected(_ url: URL) -> Bool {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let protectedRoots = ["Desktop", "Documents", "Downloads", "Library"].map { home + "/" + $0 }
        let path = url.standardizedFileURL.path
        if path.hasPrefix("/Volumes/") { return true }
        return protectedRoots.contains { path == $0 || path.hasPrefix($0 + "/") }
    }

    /// True when the app can enumerate a folder that is normally protected.
    static func hasFullDiskAccess() -> Bool {
        let probe = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Safari", isDirectory: true)
        guard FileManager.default.fileExists(atPath: probe.path) else { return true }
        return (try? FileManager.default.contentsOfDirectory(atPath: probe.path)) != nil
    }

    static func openFullDiskAccessSettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!
        NSWorkspace.shared.open(url)
    }

    static func openFilesAndFoldersSettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders")!
        NSWorkspace.shared.open(url)
    }

    /// Gives the user read/write/search permission on `root` and every folder under it,
    /// so the files inside can be listed and deleted. Archives often store read-only
    /// folders (r-x), which would otherwise block media-only pruning and clean-up.
    /// Folders are fixed as they are reached, before the enumerator descends into them.
    static func makeFoldersWritable(_ root: URL) {
        func fix(_ path: String) {
            var st = stat()
            guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { return }
            let mode = st.st_mode & 0o7777
            if mode & S_IRWXU != S_IRWXU { chmod(path, mode | S_IRWXU) }
        }
        fix(root.path)
        guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                                     options: [], errorHandler: { _, _ in true }) else { return }
        for case let u as URL in e where (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            fix(u.path)
        }
    }

    /// Deletes a folder tree even when the archive stored some of its folders read-only.
    static func removeTree(_ url: URL) {
        makeFoldersWritable(url)
        try? FileManager.default.removeItem(at: url)
    }

    /// Deletes everything inside `url`, keeping the folder itself.
    static func emptyFolder(_ url: URL) {
        makeFoldersWritable(url)
        let fm = FileManager.default
        for k in (try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? [] {
            try? fm.removeItem(at: k)
        }
    }

    /// Make every extracted file and folder readable and writable by the user,
    /// and drop the quarantine flag so Finder opens them without warnings.
    static func normalize(extractedAt root: URL, removeQuarantine: Bool) {
        let fm = FileManager.default
        var urls: [URL] = [root]
        if let e = fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                 options: [], errorHandler: { _, _ in true }) {
            for case let u as URL in e { urls.append(u) }
        }
        for u in urls {
            let isDir = (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            var attrs = (try? fm.attributesOfItem(atPath: u.path)) ?? [:]
            let current = (attrs[.posixPermissions] as? NSNumber)?.int16Value ?? 0
            let wanted: Int16 = isDir ? (current | 0o700) : (current | 0o600)
            if wanted != current {
                attrs = [.posixPermissions: NSNumber(value: wanted)]
                try? fm.setAttributes(attrs, ofItemAtPath: u.path)
            }
            if removeQuarantine {
                try? (u as NSURL).setResourceValue(nil, forKey: .quarantinePropertiesKey)
            }
        }
    }
}
