import SwiftUI

/// First-launch screen: choose the Archival Playground once.
struct OnboardingView: View {
    @EnvironmentObject private var viewModel: ExplorerViewModel

    var body: some View {
        VStack(spacing: 24) {
            Image(systemName: "archivebox.fill")
                .font(.system(size: 64))
                .foregroundStyle(.tint)
            Text("Welcome to Archive Explorer")
                .font(.largeTitle.bold())
            Text("First, choose your **Archival Playground**. Every archive you extract will be placed there, each in its own folder named after the archive plus a short random code, so nothing ever overwrites anything.")
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)
                .foregroundStyle(.secondary)
            Button {
                viewModel.choosePlayground()
            } label: {
                Label("Choose Playground Folder…", systemImage: "folder.badge.plus")
                    .padding(.horizontal, 8)
            }
            .controlSize(.large)
            .buttonStyle(.borderedProminent)
            Text("You can change this later in Settings (⌘,).")
                .font(.footnote)
                .foregroundStyle(.tertiary)
        }
        .padding(48)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
