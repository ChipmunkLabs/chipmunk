import SwiftUI

/// One shared disclosure for the current actual runner. This is a UI
/// explanation, not a persisted trust grant or execution isolation mode.
enum CodingExecutionSafety {
    static let title = "Ordinary checks are not OS-sandboxed"
    static let compactTitle = "Ordinary checks not sandboxed"
    static let trustedTitle = "Trusted projects only · not OS-sandboxed"
    static let detail = "Approved project scripts, wrappers and dependencies run with your Mac account’s permissions. They may access files outside this folder or the network."
    static let limits = "Each run requires its own approval. Two-minute timeout · 256 KB output limit · no automatic retry. Offline flags and these limits do not isolate a process."
}

struct CodingExecutionWarning: View {
    var showLimits = true
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(CodingExecutionSafety.trustedTitle, systemImage: "exclamationmark.shield")
                .font(.callout.weight(.semibold)).foregroundStyle(Color.warmAccent)
                .fixedSize(horizontal: false, vertical: true)
            Text(CodingExecutionSafety.detail).font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            if showLimits {
                Text(CodingExecutionSafety.limits).font(.caption).foregroundStyle(Color.readableSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct CodingExecutionSafetyView: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SheetHeading(icon: "exclamationmark.shield", title: "Code execution safety",
                         detail: "Ordinary local checks · no OS sandbox")
            ScrollView {
                VStack(alignment: .leading, spacing: 13) {
                    row(icon: "folder", title: "Inspection is scoped",
                        detail: "The source browser uses the chosen local project index. Hidden/private paths and symbolic links are excluded. Opening a folder may inspect read-only Git metadata; it does not run project scripts, write source or send it to a model.")
                    row(icon: "eye", title: "Source disclosure and edits are reviewed",
                        detail: "Model actions use explicitly reviewed source selections. Proposed changes are previewed before a separate local apply decision. Check approval never authorizes sending source to a model.")
                    VStack(alignment: .leading, spacing: 5) {
                        CodingExecutionWarning()
                    }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.warmAccent.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
                    row(icon: "checkmark.shield", title: "Separate isolated Python check",
                        detail: "Test Navigator can review explicitly selected fixture text for one supported unittest in a disposable restricted copy, when the packaged worker is included and verified. It never falls back to ordinary checks, sends source to a model or applies edits to the original project.")
                    row(icon: "shield.lefthalf.filled", title: "If the project is unfamiliar",
                        detail: "Use browsing, search and manual review without ordinary checks. Review scripts and dependencies first. For unsupported untrusted execution, use a separately isolated environment.")
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 2)
            }
            HStack {
                Text("Closing this sheet does not grant any permission.").font(.caption).foregroundStyle(Color.readableSecondary)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.primary))
            }
        }.padding(22).frame(width: 620, height: 575).background(WorkspaceBackground())
    }
    private func row(icon: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 11) {
            Image(systemName: icon).foregroundStyle(Color.readableSecondary).frame(width: 24)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(detail).font(.callout).foregroundStyle(Color.readableSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
    }
}
