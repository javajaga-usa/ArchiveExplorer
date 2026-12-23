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
    @AppStorage("skipAlreadyExtracted") var skipAlreadyExtracted = true
    @AppStorage("extractNested") var extractNested = false
    /// In the Media-only view, also list archives whose contents can't be inspected
    /// (encrypted, disk images), so they aren't silently hidden.
    @AppStorage("includeUninspectable") var includeUninspectable = true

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
    /// Archives being extracted right now, with their latest status line.
    @Published private(set) var running: [RunningExtraction] = []
    /// Archives the Playground index says were already extracted (for the badge).
    @Published private(set) var alreadyExtracted: Set<URL> = []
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
    /// Bumped by every new scan, so progress from an older scan is ignored.
    private var scanGeneration = 0
    private var extractTask: Task<Void, Never>?
    private var registry: ProcessRegistry?
    private var index: ExtractionIndex?
    private var cancellables = Set<AnyCancellable>()

    init() {
        mediaOnly = mediaOnlyDefault
        // Forward nested changes (Playground folder, recent folders) to views observing this model.
        playground.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        // Items hidden by a filter change must not stay selected (and get extracted).
        Publishers.Merge3($searchText.map { _ in () }, $kindFilter.map { _ in () }, $mediaOnly.map { _ in () })
            .debounce(for: .milliseconds(150), scheduler: RunLoop.main)
            .sink { [weak self] in self?.pruneSelection() }
            .store(in: &cancellables)
        if let url = playground.url { index = ExtractionIndex(playground: url) }
        // @AppStorage inside an ObservableObject doesn't publish; settings such as
        // "include archives that can't be inspected" change the list, so forward them.
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
    }

    struct RunningExtraction: Identifiable, Equatable {
        let id: URL
        let name: String
        var message: String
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
            let includeUnknown = includeUninspectable
            list = list.filter {
                switch mediaStatus[$0.url] {
                case .contains: return true
                case .unknown: return includeUnknown
                default: return false
                }
            }
        }
        return list.sorted(using: sortOrder)
    }

    var kindsPresent: [ArchiveKind] {
        Array(Set(items.map(\.kind))).sorted { $0.displayName < $1.displayName }
    }

    /// Only what is selected *and visible*: a filter never lets hidden items be extracted.
    var selectedItems: [ArchiveItem] { filteredItems.filter { selection.contains($0.id) } }

    func pruneSelection() {
        guard !selection.isEmpty else { return }
        let visible = Set(filteredItems.map(\.id))
        let pruned = selection.intersection(visible)
        if pruned != selection { selection = pruned }
    }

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
        index = ExtractionIndex(playground: url)
        refreshAlreadyExtracted()
    }

    /// Re-reads which listed archives the index says are already extracted.
    func refreshAlreadyExtracted() {
        guard let index else { alreadyExtracted = []; return }
        let list = items
        Task.detached(priority: .utility) { [weak self] in
            let done = Set(list.filter { index.destination(for: $0) != nil }.map(\.url))
            await MainActor.run { [weak self] in self?.alreadyExtracted = done }
        }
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
        scanGeneration += 1
        let generation = scanGeneration
        scanTask = Task { [scanner] in
            let final = await scanner.scan(root: url, sniffSignatures: sniff) { progress in
                Task { @MainActor [weak self] in
                    // Late updates from an earlier scan must not replace this scan's list.
                    guard let self, self.isScanning, self.scanGeneration == generation else { return }
                    self.items = progress.found
                    self.problems = progress.problems
                    self.foldersVisited = progress.foldersVisited
                    self.filesChecked = progress.filesChecked
                }
            }
            guard !Task.isCancelled, self.scanGeneration == generation else { return }
            self.items = final.found
            self.problems = final.problems
            self.foldersVisited = final.foldersVisited
            self.filesChecked = final.filesChecked
            self.isScanning = false
            self.refreshAlreadyExtracted()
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
                    group.addTask { (item.url, await Self.offPool { MediaInspector.inspect(item) }) }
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
        // The Playground may be on a drive that is no longer connected.
        if let problem = PlaygroundStore.problem(with: playgroundURL) {
            playgroundUnavailable(problem)
            return
        }
        if index?.playground != playgroundURL { index = ExtractionIndex(playground: playgroundURL) }
        isExtracting = true
        extractIndex = 0
        extractTotal = list.count
        results = []
        running = []
        let opts = Extractor.Options(removeQuarantine: removeQuarantine, password: password,
                                     passwordCandidates: password == nil ? passwordCandidates : [],
                                     mediaFilesOnly: mediaFilesOnly,
                                     skipAlreadyExtracted: skipAlreadyExtracted && password == nil,
                                     extractNested: extractNested,
                                     writeFolderManifest: writeManifest)
        let registry = ProcessRegistry()
        self.registry = registry
        let extractor = Extractor(playground: playgroundURL, options: opts, registry: registry, index: index)

        // One extraction per CPU core locally; network volumes choke on many parallel
        // writers, so at most 3 there.
        let cores = max(2, ProcessInfo.processInfo.activeProcessorCount)
        let concurrency = PlaygroundStore.isNetworkVolume(playgroundURL) ? min(3, cores) : cores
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
                        if registry.isCancelled {
                            return (i, ExtractionResult(archive: item, status: .cancelled, destination: nil, message: "Cancelled"))
                        }
                        await MainActor.run { [weak self] in self?.setRunning(item, "Starting…") }
                        let result = await Self.offPool {
                            Self.runOne(extractor, item) { message in
                                Task { @MainActor [weak self] in self?.setRunning(item, message) }
                            }
                        }
                        await MainActor.run { [weak self] in self?.running.removeAll { $0.id == item.url } }
                        return (i, result)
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
                self.running = []
                self.isExtracting = false
                self.registry = nil
                self.showResults = true
                self.refreshAlreadyExtracted()
                if self.writeManifest, let pg = self.playground.url {
                    if done.contains(where: { $0.status == .success }) {
                        self.lastManifest = ManifestWriter.write(results: done, playground: pg)
                    }
                }
                if self.revealAfterExtract, let first = done.first(where: { $0.status == .success })?.destination {
                    NSWorkspace.shared.activateFileViewerSelecting([first])
                }
                // A drive unplugged mid-run shows up as failures; explain it once.
                if done.contains(where: { $0.status == .failed }), let pgURL = self.playground.url,
                   let problem = PlaygroundStore.problem(with: pgURL) {
                    self.playgroundUnavailable(problem)
                }
            }
        }
    }

    /// Runs blocking work (tools we wait on) on a GCD thread instead of one of Swift
    /// concurrency's few cooperative threads, so a long extraction can't starve a scan
    /// or media inspection running at the same time.
    nonisolated static func offPool<T>(_ work: @escaping () -> T) async -> T {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: work()) }
        }
    }

    /// Extracts one archive and turns the outcome into a result row.
    nonisolated static func runOne(_ extractor: Extractor, _ item: ArchiveItem,
                                   progress: @escaping (String) -> Void) -> ExtractionResult {
        do {
            let (dest, notes) = try extractor.extractReporting(item, progress: progress)
            return ExtractionResult(archive: item, status: .success, destination: dest,
                                    message: (["Extracted to \(dest.lastPathComponent)"] + notes).joined(separator: ". "))
        } catch Extractor.ExtractError.cancelled {
            return ExtractionResult(archive: item, status: .cancelled, destination: nil, message: "Cancelled")
        } catch Extractor.ExtractError.noMedia {
            return ExtractionResult(archive: item, status: .noMedia, destination: nil,
                                    message: Extractor.ExtractError.noMedia.localizedDescription)
        } catch Extractor.ExtractError.alreadyExtracted(let url) {
            return ExtractionResult(archive: item, status: .alreadyExtracted, destination: url,
                                    message: "Already extracted to \(url.lastPathComponent) (skipped)")
        } catch let e as Extractor.ExtractError {
            if case .notEnoughSpace = e {
                return ExtractionResult(archive: item, status: .skipped, destination: nil, message: e.localizedDescription)
            }
            return ExtractionResult(archive: item, status: .failed, destination: nil, message: e.localizedDescription)
        } catch {
            return ExtractionResult(archive: item, status: .failed, destination: nil, message: error.localizedDescription)
        }
    }

    private func setRunning(_ item: ArchiveItem, _ message: String) {
        if let i = running.firstIndex(where: { $0.id == item.url }) {
            running[i].message = message
        } else {
            running.append(RunningExtraction(id: item.url, name: item.name, message: message))
        }
    }

    /// Stops every running tool, removes half-written folders (the Extractor does that
    /// as each one fails) and marks the rest Cancelled.
    func cancelExtraction() {
        registry?.cancelAll()
        extractTask?.cancel()
    }

    private func playgroundUnavailable(_ problem: String) {
        let a = NSAlert()
        a.messageText = "The Playground isn't available"
        a.informativeText = problem
        a.addButton(withTitle: "Change Playground…")
        a.addButton(withTitle: "Cancel")
        if a.runModal() == .alertFirstButtonReturn { choosePlayground() }
    }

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
