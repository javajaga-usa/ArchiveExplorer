import SwiftUI

/// Entry point. `ArchiveExplorer --self-test` runs the built-in test suite and exits
/// (XCTest and Swift Testing's macros aren't available with only the Command Line Tools).
@main
enum Entry {
    static func main() {
        if CommandLine.arguments.contains("--self-test") {
            exit(SelfTest.run() ? 0 : 1)
        }
        ArchiveExplorerApp.main()
    }
}

struct ArchiveExplorerApp: App {
    @StateObject private var viewModel = ExplorerViewModel()

    var body: some Scene {
        WindowGroup("Archive Explorer") {
            RootView()
                .environmentObject(viewModel)
                .frame(minWidth: 900, minHeight: 560)
        }
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandMenu("Archives") {
                Button("Choose Scan Folder…") { viewModel.chooseScanFolder() }
                    .keyboardShortcut("o", modifiers: .command)
                Button("Rescan") { viewModel.rescan() }
                    .keyboardShortcut("r", modifiers: .command)
                    .disabled(viewModel.scanFolder == nil || viewModel.isScanning)
                Divider()
                Button("Select All") { viewModel.selectAll() }
                    .keyboardShortcut("a", modifiers: .command)
                Button("Extract Selected") { viewModel.extractSelected() }
                    .keyboardShortcut("e", modifiers: .command)
                    .disabled(viewModel.selectedItems.isEmpty || viewModel.isExtracting)
                Divider()
                Button("Change Playground Folder…") { viewModel.choosePlayground() }
                    .keyboardShortcut("p", modifiers: [.command, .shift])
                Button("Open Playground in Finder") { viewModel.openPlayground() }
                    .disabled(viewModel.playground.url == nil)
            }
        }

        Settings {
            SettingsView()
                .environmentObject(viewModel)
        }
    }
}

/// Shows onboarding until a Playground folder has been chosen, then the explorer.
struct RootView: View {
    @EnvironmentObject private var viewModel: ExplorerViewModel

    var body: some View {
        if viewModel.playground.url == nil {
            OnboardingView()
        } else {
            ContentView()
        }
    }
}
