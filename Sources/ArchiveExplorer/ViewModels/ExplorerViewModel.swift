import Foundation
import SwiftUI
import AppKit
import Combine

@MainActor
final class ExplorerViewModel: ObservableObject {
    // Persistent settings
    @AppStorage("sniffSignatures") var sniffSignatures = true
    @AppStorage("removeQuarantine") var removeQuarantine = true
    @AppStorage("revealAfterExtract") var revealAfterExtract = false
    @AppStorage("mediaFilesOnly") var mediaFilesOnly = true
    @AppStorage("writeManifest") var writeManifest = true

    let playground = PlaygroundStore()

    // Scanning
    @Published var scanFolder: URL?
    @Published private(set) var items: [ArchiveItem] = []
    @Published private(set) var problems: [AccessProblem] = []
    @Published private(set) var isScanning = false
    @Published private(set) var foldersVisited = 0
    @Published private(set) var filesChecked = 0
    @Published var needsFullDiskAccess = false

    // Explorer
    @Published var selection = Set<URL>()
    @Published var searchText = ""
    @Published var kindFilter: ArchiveKind? = nil
    @Published var mediaOnly = false
    // Remembers the toolbar filter across launches; on by default so code/setup
    // archives are hidden unless the user turns it off.
    @AppStorage("mediaOnlyDefault") private var mediaOnlyDefault = true
    @Published var mediaStatus: [URL: MediaInspector.MediaResult] = [:]
    @Published private(set) var isInspectingMedia = false
    private var inspectTask: Task<Void, Never>?
    @Published var sortOrder = [KeyPathComparator(\ArchiveItem.name)]

    // Extraction
    @Published private(set) var isExtracting = false
    @Published private(set) var extractIndex = 0
    @Published private(set) var extractTotal = 0
    @Published private(set) var extractMessage = ""
    @Published private(set) var results: [ExtractionResult] = []
    @Published var showResults = false
    @Published var lastManifest: URL? = nil
    @Published var passwordPrompt: ArchiveItem? = nil

    // The user's own passwords to try on encrypted archives. Kept in memory for the
    // session only; never written to disk, so no plaintext passwords are stored.
    @Published var savedPasswords: String = ""
    var passwordCandidates: [String] {
        savedPasswords.split(whereSeparator: \.isNewline).map(String.init)
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private let scanner = ArchiveScanner()
    private var scanTask: Task<Void, Never>?
    private var extractTask: Task<Void, Never>?
    private var cancellables = Set<AnyCancellable>()

    init() {
        mediaOnly = mediaOnlyDefault
        // Forward nested changes (Playground folder, recent folders) to views observing this model.
        playground.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
    }

    // MARK: - Derived

    var filteredItems: [ArchiveItem] {
        var list = items
        if let kindFilter { list = list.filter { $0.kind == kindFilter } }
        if !searchText.isEmpty {
            list = list.filter {
                $0.name.localizedCaseInsensitiveContains(searchText) ||
                $0.directory.localizedCaseInsensitiveContains(searchText)
            }
        }
        if mediaOnly {
            list = list.filter { mediaStatus[$0.url] == .contains }
        }
        return list.sorted(using: sortOrder)
    }

    var kindsPresent: [ArchiveKind] {
        Array(Set(items.map(\.kind))).sorted { $0.displayName < $1.displayName }
    }

    var selectedItems: [ArchiveItem] { items.filter { selection.contains($0.id) } }

    var totalSelectedSize: String {
        ByteCountFormatter.string(fromByteCount: selectedItems.reduce(0) { $0 + $1.size }, countStyle: .file)
    }

    // MARK: - Playground

    func choosePlayground() {
        guard let url = PlaygroundStore.pickFolder(
            title: "Choose Archival Playground",
            message: "All extracted archives will be placed in this folder, each in its own uniquely named subfolder.",
            initial: playground.url) else { return }
        // Probe with a real write: isWritableFile is unreliable on network (SMB/AFP) volumes.
        let probe = url.appendingPathComponent(".archiveexplorer-write-test-\(UniqueName.randomCode())")
        guard FileManager.default.createFile(atPath: probe.path, contents: Data()) else {
            alert("That folder can't be written to",
                  "Choose a folder you have write access to. Local and network folders both work, as long as the volume is mounted and writable.")
            return
        }
        try? FileManager.default.removeItem(at: probe)
        playground.setPlayground(url)
    }

    // MARK: - Scanning

    func chooseScanFolder() {
        guard let url = PlaygroundStore.pickFolder(
            title: "Choose Folder to Scan",
            message: "Archive Explorer will look through this folder and every subfolder for archives.",
            initial: scanFolder) else { return }
        startScan(url)
    }

    func startScan(_ url: URL) {
        scanTask?.cancel()
        scanFolder = url
        playground.rememberScanFolder(url)
        items = []
        problems = []
        selection = []
        mediaStatus = [:]
        inspectTask?.cancel()
        isInspectingMedia = false
        foldersVisited = 0
        filesChecked = 0
        isScanning = true
        needsFullDiskAccess = PermissionsHelper.isProtected(url) && !PermissionsHelper.hasFullDiskAccess()

        let sniff = sniffSignatures
        scanTask = Task { [scanner] in
            let final = await scanner.scan(root: url, sniffSignatures: sniff) { progress in
                Task { @MainActor [weak self] in
                    guard let self, self.isScanning else { return }
                    self.items = progress.found
                    self.problems = progress.problems
                    self.foldersVisited = progress.foldersVisited
                    self.filesChecked = progress.filesChecked
                }
            }
            guard !Task.isCancelled else { return }
            self.items = final.found
            self.problems = final.problems
            self.foldersVisited = final.foldersVisited
            self.filesChecked = final.filesChecked
            self.isScanning = false
            if self.mediaOnly { self.inspectMedia() }
        }
    }

    func rescan() { if let scanFolder { startScan(scanFolder) } }

    func cancelScan() {
        scanner.cancel()
        isScanning = false
    }

    // MARK: - Media inspection

    func setMediaOnly(_ on: Bool) {
        mediaOnly = on
        mediaOnlyDefault = on
        if on { inspectMedia() }
    }

    /// Lists each archive's contents in the background (parallel) and records
    /// whether it holds media. Results are cached, so this runs once per archive.
    func inspectMedia() {
        let pending = items.filter { mediaStatus[$0.url] == nil }
        guard !pending.isEmpty else { return }
        inspectTask?.cancel()
        isInspectingMedia = true
        let workers = max(2, ProcessInfo.processInfo.activeProcessorCount)
        inspectTask = Task.detached(priority: .utility) { [weak self] in
            await withTaskGroup(of: (URL, MediaInspector.MediaResult).self) { group in
                var next = 0
                func enqueue() {
                    guard next < pending.count, !Task.isCancelled else { return }
                    let item = pending[next]; next += 1
                    group.addTask { (item.url, MediaInspector.inspect(item)) }
                }
                for _ in 0..<min(workers, pending.count) { enqueue() }
                for await (url, result) in group {
                    // A rescan cancels this task and clears the cache; drop stale results.
                    if Task.isCancelled { continue }
                    await MainActor.run { [weak self] in self?.mediaStatus[url] = result }
                    enqueue()
                }
            }
            if Task.isCancelled { return }
            await MainActor.run { [weak self] in self?.isInspectingMedia = false }
        }
    }

    var mediaCount: Int { items.filter { mediaStatus[$0.url] == .contains }.count }

    // MARK: - Selection

    func selectAll() { selection = Set(filteredItems.map(\.id)) }
    func clearSelection() { selection = [] }

    // MARK: - Extraction

    func extractSelected() { extract(selectedItems, password: nil) }

    func extract(_ list: [ArchiveItem], password: String?) {
        guard !list.isEmpty, let playgroundURL = playground.url, !isExtracting else { return }
        isExtracting = true
        extractIndex = 0
        extractTotal = list.count
        results = []
        let opts = Extractor.Options(removeQuarantine: removeQuarantine, password: password,
                                     passwordCandidates: password == nil ? passwordCandidates : [],
                                     mediaFilesOnly: mediaFilesOnly)
        let extractor = Extractor(playground: playgroundURL, options: opts)

        // Run up to one extraction per CPU core at a time. Each archive is a separate
        // process, so this keeps every core busy without any shared state.
        let concurrency = max(2, ProcessInfo.processInfo.activeProcessorCount)
        extractTask = Task.detached(priority: .userInitiated) { [weak self] in
            var collected: [ExtractionResult?] = Array(repeating: nil, count: list.count)
            await withTaskGroup(of: (Int, ExtractionResult).self) { group in
                var next = 0
                func enqueue() {
                    guard next < list.count else { return }
                    let i = next
                    let item = list[i]
                    next += 1
                    group.addTask {
                        if Task.isCancelled {
                            return (i, ExtractionResult(archive: item, status: .skipped, destination: nil, message: "Cancelled"))
                        }
                        await MainActor.run { [weak self] in self?.extractMessage = "Extracting \(item.name)…" }
                        do {
                            let dest = try extractor.extract(item) { message in
                                Task { @MainActor [weak self] in self?.extractMessage = "\(item.name): \(message)" }
                            }
                            return (i, ExtractionResult(archive: item, status: .success, destination: dest,
                                                        message: "Extracted to \(dest.lastPathComponent)"))
                        } catch {
                            return (i, ExtractionResult(archive: item, status: .failed, destination: nil,
                                                        message: error.localizedDescription))
                        }
                    }
                }
                for _ in 0..<min(concurrency, list.count) { enqueue() }
                for await (i, result) in group {
                    collected[i] = result
                    let finished = collected.compactMap { $0 }.count
                    await MainActor.run { [weak self] in self?.extractIndex = finished }
                    enqueue()
                }
            }
            let done = collected.compactMap { $0 }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.results = done
                self.extractIndex = done.count
                self.isExtracting = false
                self.showResults = true
                if self.writeManifest, let pg = self.playground.url {
                    if done.contains(where: { $0.status == .success }) {
                        self.lastManifest = ManifestWriter.write(results: done, playground: pg)
                    }
                }
                if self.revealAfterExtract, let first = done.first(where: { $0.status == .success })?.destination {
                    NSWorkspace.shared.activateFileViewerSelecting([first])
                }
            }
        }
    }

    func cancelExtraction() { extractTask?.cancel() }

    /// Retry one failed archive with a password supplied by the user.
    func retry(_ result: ExtractionResult, password: String) {
        showResults = false
        extract([result.archive], password: password)
    }

    // MARK: - Finder helpers

    func reveal(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    func openPlayground() { if let url = playground.url { NSWorkspace.shared.open(url) } }

    private func alert(_ title: String, _ text: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.runModal()
    }
}
