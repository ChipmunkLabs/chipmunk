import SwiftUI

struct CodingBlockedProjectView: View {
    let issue: String?
    let available: Bool
    let chooseFolder: () -> Void
    let refresh: () -> Void
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "folder.badge.questionmark").font(.system(size: 36, weight: .medium)).foregroundStyle(Color.warmAccent)
            Text("Project indexing is paused").font(.headline)
            Text(issue ?? "This folder could not be indexed safely.")
                .font(.callout).foregroundStyle(Color.readableSecondary).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            Text("Choose the supported repository root yourself, or refresh after fixing the local metadata. Chipmunk will not silently widen your selected folder. Source preparation, edits and project checks are paused.")
                .font(.caption).foregroundStyle(Color.readableSecondary).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Choose folder…", action: chooseFolder).buttonStyle(ActionStyle(.primary))
                Button("Refresh index", action: refresh).buttonStyle(ActionStyle(.secondary))
            }.disabled(!available)
        }.padding(25).frame(maxWidth: 510).frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityIdentifier("coding-blocked-project")
    }
}
