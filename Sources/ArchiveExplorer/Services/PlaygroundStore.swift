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
