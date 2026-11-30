import SwiftUI

/// Summary shown after a batch finishes, with retry for password-protected archives.
struct ExtractionResultsView: View {
    @EnvironmentObject private var viewModel: ExplorerViewModel
    @Environment(\.dismiss) private var dismiss
    @ViewState private var passwordTarget: ExtractionResult?
    @ViewState private var password = ""

    private var succeeded: Int { viewModel.results.filter { $0.status == .success }.count }
    private var failed: Int { viewModel.results.filter { $0.status == .failed }.count }
    private var other: Int { viewModel.results.count - succeeded - failed }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: failed == 0 ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(failed == 0 ? .green : .orange)
                    .font(.title)
                VStack(alignment: .leading) {
                    Text(failed == 0 ? "All done" : "Finished with problems").font(.title2.bold())
                    Text("\(succeeded) extracted, \(failed) failed" + (other > 0 ? ", \(other) skipped" : ""))
                        .foregroundStyle(.secondary)
                }
            }

            List(viewModel.results) { result in
                HStack {
                    Image(systemName: icon(for: result.status)).foregroundStyle(color(for: result.status))
                    VStack(alignment: .leading) {
                        Text(result.archive.name)
                        Text(result.message).font(.caption).foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    Spacer()
                    if let dest = result.destination {
                        Button("Show") { viewModel.reveal(dest) }.controlSize(.small)
                    } else if result.status == .failed, result.message.lowercased().contains("password") {
                        Button("Enter Password…") { passwordTarget = result; password = "" }.controlSize(.small)
                    }
                }
                .padding(.vertical, 2)
            }

            HStack {
                Button("Open Playground") { viewModel.openPlayground() }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 600, height: 440)
        .sheet(item: $passwordTarget) { target in
            VStack(alignment: .leading, spacing: 14) {
                Text("Password for \(target.archive.name)").font(.headline)
                SecureField("Password", text: $password)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 320)
                HStack {
                    Spacer()
                    Button("Cancel") { passwordTarget = nil }
                    Button("Extract") {
                        passwordTarget = nil
                        viewModel.retry(target, password: password)
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(password.isEmpty)
                }
            }
            .padding(20)
        }
    }

    private func icon(for status: ExtractionResult.Status) -> String {
        switch status {
        case .success: return "checkmark.circle.fill"
        case .failed: return "xmark.circle.fill"
        case .skipped, .alreadyExtracted: return "minus.circle"
        case .cancelled: return "stop.circle"
        case .noMedia: return "photo.badge.exclamationmark"
        }
    }

    private func color(for status: ExtractionResult.Status) -> Color {
        switch status {
        case .success: return .green
        case .failed: return .red
        case .skipped, .alreadyExtracted, .cancelled, .noMedia: return .secondary
        }
    }
}
