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
                Toggle("Extract media files only (skip non-media)", isOn: viewModel.$mediaFilesOnly)
                Toggle("Write manifests (ninaivu-manifest-*.json per run, .ninaivu.json per folder)", isOn: viewModel.$writeManifest)
                Toggle("Skip archives already extracted into this Playground", isOn: viewModel.$skipAlreadyExtracted)
                Toggle("Extract archives found inside archives (up to 3 levels)", isOn: viewModel.$extractNested)
            }
            Section("Scanning") {
                Toggle("Detect archives by file contents, not only by extension", isOn: viewModel.$sniffSignatures)
                Toggle("Media only: include archives that can't be inspected (encrypted, disk images)", isOn: viewModel.$includeUninspectable)
            }
            Section("Passwords for encrypted archives") {
                Text("Enter passwords you already know, one per line. When an archive is encrypted, each is tried in order. Nothing is guessed, and these are kept only for this session, never saved to disk.")
                    .font(.caption).foregroundStyle(.secondary)
                TextEditor(text: $viewModel.savedPasswords)
                    .font(.system(.body, design: .monospaced))
                    .frame(height: 90)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
                if !viewModel.passwordCandidates.isEmpty {
                    Text("\(viewModel.passwordCandidates.count) password\(viewModel.passwordCandidates.count == 1 ? "" : "s") ready to try.")
                        .font(.caption).foregroundStyle(.secondary)
                }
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
