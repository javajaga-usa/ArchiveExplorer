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
                var mutable = u
                try? mutable.setResourceValue(nil, forKey: .quarantinePropertiesKey)
            }
        }
    }
}
