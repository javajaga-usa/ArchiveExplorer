import SwiftUI

/// The File Explorer screen.
struct ContentView: View {
    @EnvironmentObject private var viewModel: ExplorerViewModel
    @ViewState private var showProblems = false

    var body: some View {
        VStack(spacing: 0) {
            if viewModel.needsFullDiskAccess { fullDiskAccessBanner }
            if viewModel.scanFolder == nil {
                emptyState
            } else {
                ArchiveTable()
            }
            Divider()
            statusBar
        }
        .toolbar { toolbarContent }
        .searchable(text: $viewModel.searchText, placement: .toolbar, prompt: "Search name or path")
        .sheet(isPresented: $viewModel.showResults) {
            ExtractionResultsView().environmentObject(viewModel)
        }
        .sheet(isPresented: $showProblems) {
            AccessProblemsView(problems: viewModel.problems)
        }
        .overlay {
            if viewModel.isExtracting { extractionOverlay }
        }
    }

    // MARK: - Pieces

    private var emptyState: some View {
        VStack(spacing: 16) {
            Image(systemName: "magnifyingglass.circle")
                .font(.system(size: 56))
                .foregroundStyle(.secondary)
            Text("Choose a folder to scan for archives")
                .font(.title2)
            Button("Choose Scan Folder…") { viewModel.chooseScanFolder() }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            if !viewModel.playground.recentScanFolders.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Recent").font(.caption).foregroundStyle(.secondary)
                    ForEach(viewModel.playground.recentScanFolders, id: \.self) { url in
                        Button {
                            viewModel.startScan(url)
                        } label: {
                            Label(url.path, systemImage: "clock.arrow.circlepath")
                                .lineLimit(1).truncationMode(.middle)
                        }
                        .buttonStyle(.link)
                    }
                }
                .padding(.top, 12)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var fullDiskAccessBanner: some View {
        HStack {
            Image(systemName: "lock.shield").foregroundStyle(.orange)
            Text("This folder is protected by macOS. Grant Full Disk Access so no file is skipped.")
            Spacer()
            Button("Open System Settings") { PermissionsHelper.openFullDiskAccessSettings() }
            Button { viewModel.needsFullDiskAccess = false } label: { Image(systemName: "xmark") }
                .buttonStyle(.plain)
        }
        .padding(10)
        .background(.orange.opacity(0.12))
    }

    private var statusBar: some View {
        HStack(spacing: 16) {
            if viewModel.isScanning {
                ProgressView().controlSize(.small)
                Text("Scanning… \(viewModel.foldersVisited) folders, \(viewModel.filesChecked) files, \(viewModel.items.count) archives")
                Button("Stop") { viewModel.cancelScan() }.controlSize(.small)
            } else if viewModel.scanFolder != nil {
                Text("\(viewModel.filteredItems.count) of \(viewModel.items.count) archives")
                if !viewModel.selection.isEmpty {
                    Text("·").foregroundStyle(.tertiary)
                    Text("\(viewModel.selectedItems.count) selected (\(viewModel.totalSelectedSize))")
                }
            }
            if viewModel.isInspectingMedia {
                ProgressView().controlSize(.small)
                Text("Checking archive contents for media…")
            } else if viewModel.mediaOnly {
                Text("·").foregroundStyle(.tertiary)
                Text("\(viewModel.mediaCount) with media")
            }
            if !viewModel.problems.isEmpty {
                Button {
                    showProblems = true
                } label: {
                    Label("\(viewModel.problems.count) couldn't be accessed", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
                .buttonStyle(.plain)
            }
            Spacer()
            if viewModel.scanFolder != nil, !viewModel.filteredItems.isEmpty {
                if viewModel.selectedItems.count == viewModel.filteredItems.count {
                    Button("Deselect All") { viewModel.clearSelection() }.controlSize(.small)
                } else {
                    Button("Select All") { viewModel.selectAll() }.controlSize(.small)
                }
            }
            if let playground = viewModel.playground.url {
                Menu {
                    Button("Open in Finder") { viewModel.openPlayground() }
                    Button("Change Playground…") { viewModel.choosePlayground() }
                } label: {
                    Label("Playground: \(playground.lastPathComponent)", systemImage: "tray.full")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Playground: \(playground.path)\nExtracted archives go here. Local or network folders both work.")
            }
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private var extractionOverlay: some View {
        VStack(spacing: 14) {
            ProgressView(value: Double(viewModel.extractIndex), total: Double(max(viewModel.extractTotal, 1)))
                .frame(width: 320)
            Text("Extracted \(viewModel.extractIndex) of \(viewModel.extractTotal) (parallel)")
                .font(.headline)
            // One line per archive being extracted right now.
            VStack(alignment: .leading, spacing: 6) {
                ForEach(viewModel.running) { job in
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.mini)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(job.name).font(.callout).lineLimit(1).truncationMode(.middle)
                            Text(job.message).font(.caption).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.middle)
                        }
                    }
                }
            }
            .frame(width: 380, alignment: .leading)
            .frame(maxHeight: 260)
            Button("Cancel") { viewModel.cancelExtraction() }
        }
        .padding(28)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .shadow(radius: 20)
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button { viewModel.chooseScanFolder() } label: { Label("Scan Folder", systemImage: "folder") }
                .help("Choose a folder to scan (⌘O)")
            Button { viewModel.rescan() } label: { Label("Rescan", systemImage: "arrow.clockwise") }
                .disabled(viewModel.scanFolder == nil || viewModel.isScanning)
                .help("Scan the same folder again (⌘R)")
        }
        ToolbarItemGroup(placement: .principal) {
            if let folder = viewModel.scanFolder {
                Text(folder.path).font(.callout).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).frame(maxWidth: 420)
            }
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Toggle(isOn: Binding(get: { viewModel.mediaOnly },
                                 set: { viewModel.setMediaOnly($0) })) {
                Label("Media only", systemImage: "photo.on.rectangle.angled")
            }
            .toggleStyle(.button)
            .help("Show only archives that contain photos, video or audio (code and setup archives are hidden). "
                  + "Archives that can't be inspected are shown with a “Can't tell” badge unless turned off in Settings.")
            Picker("Type", selection: $viewModel.kindFilter) {
                Text("All Types").tag(ArchiveKind?.none)
                ForEach(viewModel.kindsPresent) { kind in
                    Text(kind.displayName).tag(ArchiveKind?.some(kind))
                }
            }
            .frame(minWidth: 130)
            Button { viewModel.selectAll() } label: { Label("Select All", systemImage: "checklist") }
                .disabled(viewModel.filteredItems.isEmpty)
            Button {
                viewModel.extractSelected()
            } label: {
                Label("Extract \(viewModel.selectedItems.isEmpty ? "" : "(\(viewModel.selectedItems.count))")",
                      systemImage: "square.and.arrow.down.on.square")
            }
            .buttonStyle(.borderedProminent)
            .disabled(viewModel.selectedItems.isEmpty || viewModel.isExtracting)
            .help("Extract selected archives into the Playground (⌘E)")
        }
    }
}

/// The multi-select table of archives.
struct ArchiveTable: View {
    @EnvironmentObject private var viewModel: ExplorerViewModel

    var body: some View {
        Table(viewModel.filteredItems, selection: $viewModel.selection, sortOrder: $viewModel.sortOrder) {
            TableColumn("Name", value: \.name) { item in
                HStack(spacing: 6) {
                    Image(systemName: item.kind.systemImage).foregroundStyle(.secondary)
                    Text(item.name)
                    if item.isMultiPart {
                        Badge(text: item.partsLabel, color: .blue)
                    }
                }
            }
            .width(min: 180, ideal: 260)
            TableColumn("Status") { item in
                HStack(spacing: 4) {
                    if viewModel.alreadyExtracted.contains(item.url) {
                        Badge(text: "Already extracted", color: .green)
                    }
                    switch viewModel.mediaStatus[item.url] {
                    case .contains: Badge(text: "Media", color: .purple)
                    case .unknown(let why): Badge(text: "Can't tell (encrypted/disk image)", color: .orange).help(why)
                    case .none?: Badge(text: "Not media", color: .gray)
                    case nil: EmptyView()
                    }
                }
            }
            .width(min: 90, ideal: 170)
            TableColumn("Type", value: \.kind.displayName) { item in
                Text(item.kind.displayName)
            }
            .width(min: 70, ideal: 90)
            TableColumn("Size", value: \.size) { item in
                Text(item.formattedSize).monospacedDigit()
            }
            .width(min: 70, ideal: 90)
            TableColumn("Modified", value: \.modified) { item in
                Text(item.modified, format: .dateTime.year().month().day().hour().minute())
            }
            .width(min: 120, ideal: 150)
            TableColumn("Location", value: \.directory) { item in
                Text(item.directory).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
        }
        .contextMenu(forSelectionType: URL.self) { ids in
            let targets = viewModel.filteredItems.filter { ids.contains($0.id) }
            Button("Extract") { viewModel.extract(targets, password: nil) }
            Button("Reveal in Finder") { targets.forEach { viewModel.reveal($0.url) } }
        } primaryAction: { ids in
            let targets = viewModel.filteredItems.filter { ids.contains($0.id) }
            viewModel.extract(targets, password: nil)
        }
    }
}

/// Lists folders the scanner could not read.
struct AccessProblemsView: View {
    @Environment(\.dismiss) private var dismiss
    let problems: [AccessProblem]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Folders that couldn't be accessed").font(.title2.bold())
            Text("These were skipped so the scan could finish. Granting Full Disk Access usually fixes this.")
                .foregroundStyle(.secondary)
            List(problems) { p in
                VStack(alignment: .leading) {
                    Text(p.path).lineLimit(1).truncationMode(.middle)
                    Text(p.reason).font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack {
                Button("Open Full Disk Access Settings") { PermissionsHelper.openFullDiskAccessSettings() }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 560, height: 400)
    }
}

/// Small coloured capsule label used in the table.
struct Badge: View {
    let text: String
    let color: Color
    var body: some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
            .lineLimit(1)
    }
}
