import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var viewModel: ExplorerViewModel

    var body: some View {
        Form {
            Section("Archival Playground") {
                HStack {
                    Text(viewModel.playground.url?.path ?? "Not set")
                        .lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Change…") { viewModel.choosePlayground() }
                }
                Toggle("Reveal in Finder when extraction finishes", isOn: viewModel.$revealAfterExtract)
            }
            Section("Scanning") {
                Toggle("Detect archives by file contents, not only by extension", isOn: viewModel.$sniffSignatures)
            }
            Section("Permissions") {
                Toggle("Remove quarantine flag from extracted files", isOn: viewModel.$removeQuarantine)
                HStack {
                    Image(systemName: PermissionsHelper.hasFullDiskAccess() ? "checkmark.shield" : "exclamationmark.shield")
                        .foregroundStyle(PermissionsHelper.hasFullDiskAccess() ? .green : .orange)
                    Text(PermissionsHelper.hasFullDiskAccess()
                         ? "Full Disk Access is granted."
                         : "Full Disk Access is not granted. Protected folders may be skipped.")
                    Spacer()
                    Button("Open Settings") { PermissionsHelper.openFullDiskAccessSettings() }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .padding(.bottom, 8)
    }
}
