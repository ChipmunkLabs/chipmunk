import SwiftUI
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// One immutable owner-reviewed set of diagnostic rows, never a live stream.
struct CompanionSharedDiagnostics: View {
    let snapshot: SyncCodingDiagnostics
    @EnvironmentObject private var client: WorkspaceClient
    @State private var severity: SyncCodingDiagnostics.Row.Severity?
    @State private var query = ""
    @State private var copied: Int?

    private var visible: [SyncCodingDiagnostics.Row] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return snapshot.rows.filter { (severity == nil || severity == $0.severity) &&
            (term.isEmpty || $0.exactText.localizedCaseInsensitiveContains(term)) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            VStack(alignment: .leading, spacing: 8) {
                Label("Selected diagnostics · live link", systemImage: "lock.shield")
                    .font(.caption.weight(.medium)).foregroundStyle(Color.companionAccent)
                Text(snapshot.evidence.runner.rawValue).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Text("Actual process exit \(snapshot.evidence.actualExit)")
                    .font(.subheadline.weight(.medium))
                Text(snapshot.evidence.explanation).font(.callout)
                Text("Observed \(snapshot.observedAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption).foregroundStyle(.secondary)
                Text("Available until \(snapshot.expires.formatted(date: .omitted, time: .shortened))")
                    .font(.caption).foregroundStyle(.secondary)
                Text("Historical tool output selected on the Mac; it may refer to an older source version. Locations are plain text, not file access. Unselected rows and the raw command/output stay on the Mac.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if snapshot.parserLimited {
                    Label("Some captured rows were omitted by parser or display limits.", systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).companionCard()
            VStack(alignment: .leading, spacing: 10) {
                Text("Shared problem rows").font(.headline).accessibilityAddTraits(.isHeader)
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Filter shared rows", text: $query).textFieldStyle(.plain).companionInput()
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill").frame(minWidth: 44, minHeight: 44) }
                            .buttonStyle(.plain).accessibilityLabel("Clear diagnostic filter")
                    }
                }.padding(10).background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
                Picker("Severity", selection: $severity) {
                    Text("All").tag(SyncCodingDiagnostics.Row.Severity?.none)
                    ForEach(SyncCodingDiagnostics.Row.Severity.allCases, id: \.self) { row in
                        Text(row.rawValue).tag(Optional(row))
                    }
                }.pickerStyle(.segmented)
                Text("\(visible.count) of \(snapshot.rows.count) selected rows")
                    .font(.caption).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading).companionCard()
            if visible.isEmpty {
                CompanionEmpty(symbol: "line.3.horizontal.decrease.circle", title: "No matching diagnostics",
                               hint: "Adjust the filter; only Mac-selected rows are available.")
            }
            ForEach(visible) { row in
                VStack(alignment: .leading, spacing: 8) {
                    Label(row.severity.rawValue + " · " + row.format.rawValue,
                          systemImage: row.severity == .error ? "xmark.circle.fill" : row.severity == .warning ? "exclamationmark.triangle.fill" : "info.circle")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(row.severity == .error ? Color.red : row.severity == .warning ? Color.orange : Color.secondary)
                    Text(verbatim: row.location).font(.caption.monospaced()).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(verbatim: row.message).font(.body).fixedSize(horizontal: false, vertical: true)
                    ForEach(Array(row.context.enumerated()), id: \.offset) { item in
                        Text(verbatim: item.element).font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text("\(row.occurrences) captured occurrence(s)").font(.caption)
                        .foregroundStyle(.secondary)
                    Button { copy(row) } label: {
                        Label(copied == row.id ? "Copied locally" : "Copy exact row", systemImage: copied == row.id ? "checkmark" : "doc.on.doc")
                            .font(.caption.weight(.medium))
                    }.buttonStyle(.bordered)
                        .accessibilityHint("Copies only this selected historical problem to this device.")
                }.frame(maxWidth: .infinity, alignment: .leading).companionCard()
            }
        }.accessibilityIdentifier("phoneSharedCodingDiagnostics")
    }

    private func copy(_ row: SyncCodingDiagnostics.Row) {
        let now = Date()
        guard client.connected, client.online, snapshot.available(at: now),
              let doc = client.document, doc.ref == snapshot.ref, doc.actions.isEmpty,
              let current = doc.codingDiagnostics, current.available(at: now), current.grantID == snapshot.grantID,
              current.rows.contains(where: { $0.id == row.id && $0.exactText.utf8.elementsEqual(row.exactText.utf8) }) else { return }
        #if os(iOS)
        UIPasteboard.general.setObjects([row.exactText as NSString], localOnly: true, expirationDate: snapshot.expires)
        #elseif os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(row.exactText, forType: .string)
        #endif
        copied = row.id
    }
}
