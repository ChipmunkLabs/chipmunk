import SwiftUI

/// Permission alone never dispatches a request. The next screen still shows
/// the actual query (or pull request) and requires an explicit action.
struct ProjectPluginPermission: View {
    @ObservedObject var library: PluginLibrary
    let plugin: WorkspacePlugin
    let project: ChatProjects.Project
    var granted: () -> Void = {}
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                plugin.icon
                VStack(alignment: .leading, spacing: 3) {
                    Text("Allow \(plugin.name) in this project?").font(.title3.weight(.semibold))
                    Text(verbatim: project.name).foregroundStyle(Color.readableSecondary).lineLimit(2)
                }
            }
            VStack(alignment: .leading, spacing: 9) {
                Label("Read only", systemImage: "lock").font(.headline)
                Text(plugin.summary).fixedSize(horizontal: false, vertical: true)
                Text(verbatim: library.destination(plugin)).font(.callout.monospaced())
                if let account = library.label(plugin) {
                    Text(verbatim: account).font(.callout).lineLimit(2).truncationMode(.middle)
                }
                Text(plugin == .github
                     ? "GitHub receives the search or PR you submit. A private PR can include source code."
                     : "Only the searches you submit go to this service. Your chat and project files stay here.")
                    .foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            }.padding(15).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 14))
            Text("Access ends when you pause, disconnect or quit. You can also revoke it under Plugins.")
                .font(.callout).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet))
                Spacer()
                Button("Allow in project") {
                    library.setAllowed(true, plugin: plugin, project: project.id)
                    if library.canUse(plugin) { granted() }
                }.buttonStyle(ActionStyle(.primary))
                    .disabled(!library.enabled.contains(plugin) || library.projectID != project.id)
            }
        }.padding(23).frame(width: 433)
    }
}
