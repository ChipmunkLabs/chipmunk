import SwiftUI

/// Displays only the redacted revision summaries and the newly selected
/// portable manifest. Saved arguments from inactive/project scopes never
/// enter the view, copied text or any export.
struct CustomMCPRevisionReviewView: View {
    let preview: CustomMCPRevisionPreview
    let canConfirm: Bool
    let cancel: () -> Void
    let confirm: () -> Void

    private var actionLabel: String {
        switch preview.kind {
        case .update: return "Activate new local revision (disabled)"
        case .rollback: return "Restore previous revision (disabled)"
        case .forget: return "Permanently forget previous revision"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text(preview.kind.title).font(.headline)
            Text("Workspace-wide local configuration only. No server process is installed, updated, launched or contacted. No external action or server data is undone.")
                .font(.callout).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            summary("Currently active", preview.current)
            if let replacement = preview.replacement { summary("Will become active, with no grants", replacement) }
            if let previous = preview.previous, preview.kind != .rollback { summary("Existing inactive rollback slot", previous) }
            switch preview.kind {
            case .update:
                Label("Every current profile in this plugin is disabled and privately archived. Runbooks referencing those profiles cannot run until their exact templates are restored and re-enabled. Incoming manifest profiles are workspace templates only; no grants or saved arguments are copied.",
                      systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                if preview.previous != nil {
                    Text("Only one rollback slot is kept. This update permanently replaces the older inactive slot, including its private saved arguments and templates.")
                        .font(.caption.weight(.medium)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
            case .rollback:
                Label("The current revision becomes the next inactive rollback slot. Prior saved templates return to their original scopes, disabled. Rediscover the server and explicitly re-enable exact matching profiles. This does not roll back external effects or the installed server program.",
                      systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            case .forget:
                Label("Permanently removes the inactive local definition and its archived private profile templates/arguments. Its missing runbook steps remain unavailable. The active revision, its grants and all external actions remain unchanged.",
                      systemImage: "trash")
                    .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if let digest = preview.manifestFingerprint {
                Text("Canonical manifest fingerprint").font(.caption.weight(.medium))
                Text(verbatim: digest).font(.caption.monospaced()).textSelection(.enabled)
                Text("A fingerprint is not a publisher signature or proof of server identity.").font(.caption).foregroundStyle(Color.readableSecondary)
            }
            if let manifest = preview.incomingManifest {
                Text("Exact canonical incoming data-only manifest").font(.caption.weight(.medium))
                ScrollView {
                    Text(verbatim: manifest).font(.caption.monospaced()).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.frame(minHeight: 80, maxHeight: 185)
                    .padding(7).background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 7))
            }
            HStack {
                Button("Cancel", action: cancel).buttonStyle(ActionStyle(.quiet))
                Spacer()
                Button(actionLabel, action: confirm).buttonStyle(ActionStyle(.primary))
                    .disabled(!canConfirm).accessibilityIdentifier("custom-mcp-confirm-revision")
            }
        }
    }

    private func summary(_ title: String, _ item: CustomMCPRevisionSummary) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(Color.readableSecondary)
            Text(verbatim: item.definition.name).font(.callout.weight(.medium))
            Text(verbatim: item.definition.endpoint).font(.caption.monospaced()).textSelection(.enabled)
            Text(item.definition.mode.label).font(.caption)
            if let fingerprint = item.definition.manifestDigest {
                Text("Manifest revision " + String(fingerprint.prefix(12))).font(.caption.monospaced()).foregroundStyle(Color.readableSecondary)
            } else {
                Text("Local definition without imported manifest fingerprint").font(.caption).foregroundStyle(Color.readableSecondary)
            }
            Text("\(item.workspaceTemplates) workspace templates · \(item.projectTemplates) private project templates")
                .font(.caption).foregroundStyle(Color.readableSecondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
            .padding(9).background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
    }
}
