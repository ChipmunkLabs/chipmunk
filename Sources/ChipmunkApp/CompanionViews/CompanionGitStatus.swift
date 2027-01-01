import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// Historical selected-path status. No checkout, stage, diff, arbitrary path
/// access or remote command; the enclosing live document expires/revokes.
struct CompanionGitStatus: View {
    let status: SyncGitStatus
    @EnvironmentObject private var client: WorkspaceClient
    @State private var layer: SyncGitStatus.Row.Layer?
    @State private var copied: Int?

    private var visible: [SyncGitStatus.Row] { status.rows.filter { layer == nil || $0.layer == layer } }
    private var live: Bool {
        client.connected && client.online && client.documentCachedAt == nil && status.available(at: Date()) &&
        client.document?.ref == status.ref && client.document?.gitStatus == status && client.document?.actions.isEmpty == true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Owner-reviewed Git status snapshot", systemImage: "point.3.connected.trianglepath.dotted")
                .font(.headline).accessibilityAddTraits(.isHeader)
            Text("Observed on the Mac \(status.observedAt.formatted(date: .abbreviated, time: .shortened)). This is the selected historical raw HEAD/index/working-file comparison, not the repository's complete current status.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if status.partial {
                Label("Underlying scan was partial", systemImage: "exclamationmark.circle")
                    .font(.caption.weight(.medium)).foregroundStyle(.secondary)
            }
            if let branch = status.branch {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Reviewed branch label").font(.caption).foregroundStyle(.secondary)
                    Text(verbatim: branch).font(.callout.monospaced()).fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity, alignment: .leading).companionCard()
            }
            Picker("Filter selected Git rows", selection: $layer) {
                Text("All selected rows").tag(SyncGitStatus.Row.Layer?.none)
                ForEach(SyncGitStatus.Row.Layer.allCases, id: \.rawValue) { value in Text(value.label).tag(Optional(value)) }
            }.pickerStyle(.menu).accessibilityIdentifier("shared-git-row-filter")
            Text("\(visible.count) of \(status.rows.count) reviewed rows · access until \(status.expires.formatted(date: .omitted, time: .shortened))")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ForEach(visible) { row in
                VStack(alignment: .leading, spacing: 7) {
                    Label(row.kind.label, systemImage: row.kind.symbol)
                        .font(.callout.weight(.semibold)).foregroundStyle(row.kind == .conflict ? Color.orange : Color.companionAccent)
                    Text(verbatim: row.path).font(.system(.callout, design: .monospaced))
                        .fixedSize(horizontal: false, vertical: true)
                    Text(row.layer.label).font(.caption).foregroundStyle(.secondary)
                    Button { copy(row) } label: {
                        Label(copied == row.id ? "Copied" : "Copy selected row", systemImage: copied == row.id ? "checkmark" : "doc.on.doc")
                    }.buttonStyle(.borderless).font(.caption).disabled(!live)
                }.frame(maxWidth: .infinity, alignment: .leading).companionCard()
            }
            if visible.isEmpty { Text("No selected rows in this layer.").font(.callout).foregroundStyle(.secondary) }
            Text("Read-only live access. Source, object IDs, other paths and commands remain on the Mac.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .onChange(of: status) { _ in copied = nil; layer = nil }
    }

    private func copy(_ row: SyncGitStatus.Row) {
        guard live, status.rows.contains(row) else { return }
        let text = row.layer.label + "\t" + row.kind.label + "\t" + row.path
        #if os(iOS)
        UIPasteboard.general.setObjects([text as NSString], localOnly: true, expirationDate: status.expires)
        #else
        NSPasteboard.general.clearContents()
        guard NSPasteboard.general.setString(text, forType: .string) else { return }
        #endif
        copied = row.id
    }
}
