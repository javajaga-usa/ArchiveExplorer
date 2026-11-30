import Foundation
import AppKit

/// Remembers the Archival Playground and recent scan folders using
/// security-scoped bookmarks so access survives restarts.
final class PlaygroundStore: ObservableObject {
    private enum Keys {
        static let playground = "playgroundBookmark"
        static let recentScans = "recentScanBookmarks"
    }

    @Published private(set) var url: URL?
    @Published private(set) var recentScanFolders: [URL] = []

    private let defaults = UserDefaults.standard

    init() {
        if let data = defaults.data(forKey: Keys.playground) {
            url = Self.resolve(bookmark: data)
        }
        if let list = defaults.array(forKey: Keys.recentScans) as? [Data] {
            recentScanFolders = list.compactMap(Self.resolve(bookmark:))
        }
    }

    func setPlayground(_ newURL: URL) {
        url = newURL
        defaults.set(Self.bookmark(for: newURL), forKey: Keys.playground)
    }

    func rememberScanFolder(_ folder: URL) {
        var list = recentScanFolders.filter { $0 != folder }
        list.insert(folder, at: 0)
        list = Array(list.prefix(8))
        recentScanFolders = list
        defaults.set(list.compactMap(Self.bookmark(for:)), forKey: Keys.recentScans)
    }

    /// Pick a folder with NSOpenPanel. Runs on the main thread.
    static func pickFolder(title: String, message: String, initial: URL? = nil) -> URL? {
        let panel = NSOpenPanel()
        panel.title = title
        panel.message = message
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = false
        panel.directoryURL = initial
        panel.prompt = "Choose"
        return panel.runModal() == .OK ? panel.url : nil
    }

    // MARK: - Health checks

    /// Why the Playground can't be used right now, or nil when it is fine. The folder
    /// must already exist (it is never re-created, so an unplugged drive or unmounted
    /// share can't silently turn into an empty local folder under /Volumes) and must
    /// accept a real write (isWritableFile is unreliable on SMB/AFP volumes).
    static func problem(with url: URL) -> String? {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
            return "The Playground folder “\(url.lastPathComponent)” can't be found at \(url.path). "
                + "If it is on an external or network drive, reconnect the drive, or choose another Playground."
        }
        guard isDir.boolValue else { return "\(url.path) is not a folder. Choose another Playground." }
        let probe = url.appendingPathComponent(".archiveexplorer-write-test-\(UniqueName.randomCode())")
        guard FileManager.default.createFile(atPath: probe.path, contents: Data()) else {
            return "The Playground folder at \(url.path) can't be written to. Check that the drive is mounted "
                + "read-write and that you have permission, or choose another Playground."
        }
        try? FileManager.default.removeItem(at: probe)
        return nil
    }

    /// True when the folder is on a network volume (SMB, AFP, NFS…).
    static func isNetworkVolume(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.volumeIsLocalKey]))?.volumeIsLocal == false
    }

    /// Free bytes on the Playground's volume. "Important usage" counts purgeable space
    /// on APFS; network volumes don't report it, so plain available capacity is the fallback.
    static func availableSpace(_ url: URL) -> Int64? {
        let v = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey,
                                                  .volumeAvailableCapacityKey])
        if let important = v?.volumeAvailableCapacityForImportantUsage, important > 0 { return important }
        if let plain = v?.volumeAvailableCapacity { return Int64(plain) }
        return nil
    }

    // MARK: - Bookmarks

    private static func bookmark(for url: URL) -> Data? {
        try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    private static func resolve(bookmark: Data) -> URL? {
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: bookmark,
                                 options: .withSecurityScope,
                                 relativeTo: nil,
                                 bookmarkDataIsStale: &stale) else { return nil }
        _ = url.startAccessingSecurityScopedResource()
        return url
    }
}
