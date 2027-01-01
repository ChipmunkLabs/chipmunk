#if os(macOS)
import SwiftUI

/// Diagnostics are selected and reviewed locally. Nothing leaves the Mac
/// when opening the chooser, toggling rows, or closing an unconfirmed review.
struct WorkspaceDiagnosticSharePanel: View {
    @ObservedObject var model: ChatViewModel
    @ObservedObject var actions: ProjectActions
    @ObservedObject var coding: CodingWorkspace
    @ObservedObject var host: WorkspaceHost
    var showHeading = true
    @State private var source: WorkspaceHost.DiagnosticSource?
    @State private var choosing = false
    @State private var issue: String?

    private var canChoose: Bool {
        !model.resetting && !model.changingProvider && !actions.busy &&
        actions.lastTestObservation != nil && actions.outputDiagnosticsReceipt != nil && actions.outputRoot != nil &&
        actions.outputRoot == coding.root && actions.outputSession == model.current?.id &&
        !host.transport.devices.isEmpty
    }

    var body: some View {
        if host.transport.hosting {
            VStack(alignment: .leading, spacing: 10) {
                if showHeading {
                    Divider()
                    Label("Share check diagnostics", systemImage: "exclamationmark.bubble")
                        .font(.headline).accessibilityAddTraits(.isHeader)
                }
                Text("Choose problem rows from the last captured local check. Share selected historical messages and relative locations mapped against the check’s original index, not the command or raw output.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let grant = host.diagnosticGrant {
                    TimelineView(.periodic(from: .now, by: 1)) { timeline in
                        VStack(alignment: .leading, spacing: 6) {
                            Label("\(grant.snapshot.rows.count) selected problem(s)", systemImage: "lock.shield")
                                .font(.subheadline.weight(.medium))
                            let peer = host.transport.devices.first { $0.id == grant.device }
                            Text("To \(peer?.name ?? "Selected device") · \(timeline.date < grant.expires ? "Available" : "Expired")")
                                .font(.caption).foregroundStyle(.secondary)
                            Text(grant.expires, style: .time).font(.caption).foregroundStyle(.secondary)
                            Button("Withdraw diagnostics", role: .destructive) { host.withdrawDiagnostics() }
                                .buttonStyle(.bordered)
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
                            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 9))
                    }
                }
                Button("Choose check problems…") {
                    do { source = try host.diagnosticSource(); choosing = true; issue = nil }
                    catch let problem as SyncProblem where problem == .missing {
                        issue = "The last captured output contains no recognized shareable diagnostic rows. Review the full check locally on the Mac."
                    } catch { issue = error.localizedDescription }
                }.buttonStyle(.bordered).disabled(!canChoose)
                    .accessibilityIdentifier("share-coding-diagnostics")
                if !canChoose {
                    Text("Pair a device and complete a recorded check in the active project to choose diagnostics.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let issue { Text(issue).font(.callout).foregroundStyle(.orange) }
            }
            .sheet(isPresented: $choosing, onDismiss: { source = nil }) {
                if let source {
                    WorkspaceDiagnosticShareChooser(source: source, host: host)
                }
            }
        }
    }
}

private struct WorkspaceDiagnosticShareChooser: View {
    let source: WorkspaceHost.DiagnosticSource
    @ObservedObject var host: WorkspaceHost
    @Environment(\.dismiss) private var dismiss
    @State private var selected = Set<Int>()
    @State private var peerID: UUID?
    @State private var severity: SyncCodingDiagnostics.Row.Severity?
    @State private var query = ""
    @State private var review: WorkspaceHost.DiagnosticSharePreview?
    @State private var issue: String?
    private var peer: DeviceLinkPeer? { host.transport.devices.first { $0.id == peerID } }
    private var filtered: [SyncCodingDiagnostics.Row] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return source.rows.filter { (severity == nil || $0.severity == severity) &&
            (term.isEmpty || $0.exactText.localizedCaseInsensitiveContains(term)) }
    }
    private var selectedRows: [SyncCodingDiagnostics.Row] { source.rows.filter { selected.contains($0.id) } }
    private var selectedBytes: Int { selectedRows.reduce(0) { $0 + $1.exactText.utf8.count } }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            if let review { reviewed(review) } else { chooser }
            if let issue { Text(issue).font(.callout).foregroundStyle(.orange) }
        }
        .padding(22).frame(width: 680, height: 640)
        .onDisappear { if let review { host.cancelDiagnosticShare(review.id) } }
    }
    private var chooser: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text("Choose problem rows").font(.title2.bold())
            Text(source.evidence.runner.rawValue + " · Exit \(source.evidence.actualExit) · " + source.evidence.explanation)
                .font(.caption).foregroundStyle(.secondary)
            Text("These are historical, untrusted tool messages, not a current source inspection. Messages can contain sensitive text. Unmapped paths are withheld; choose only rows you want to disclose.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if source.parserLimited {
                Label("Some captured rows were omitted by parser or safe display limits.", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            }
            HStack {
                TextField("Filter local diagnostics", text: $query)
                Picker("Severity", selection: $severity) {
                    Text("All").tag(SyncCodingDiagnostics.Row.Severity?.none)
                    ForEach(SyncCodingDiagnostics.Row.Severity.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
                }
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 9) {
                    ForEach(filtered) { row in
                        Toggle(isOn: Binding(get: { selected.contains(row.id) }, set: { value in
                            if value { selected.insert(row.id) } else { selected.remove(row.id) }; issue = nil
                        })) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(row.severity.rawValue + " · " + row.format.rawValue)
                                    .font(.caption.weight(.semibold))
                                Text(verbatim: row.location).font(.caption.monospaced()).foregroundStyle(.secondary)
                                Text(verbatim: row.message).font(.callout)
                                if row.occurrences > 1 { Text("\(row.occurrences) captured occurrences").font(.caption2) }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }.toggleStyle(.checkbox).padding(9)
                            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
            Text("\(selected.count) selected · \(selectedBytes.formatted(.byteCount(style: .file))) exact row text")
                .font(.caption).foregroundStyle(.secondary)
            Picker("Paired device", selection: $peerID) {
                Text("Choose a device").tag(UUID?.none)
                ForEach(host.transport.devices) { peer in
                    Text(verbatim: peer.name).tag(Optional(peer.id))
                }
            }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Review exact selected rows…") {
                    guard let peer else { return }
                    do { review = try host.prepareDiagnosticShare(source, selected: selected, with: peer); issue = nil }
                    catch { issue = error.localizedDescription }
                }.buttonStyle(.borderedProminent)
                    .disabled(peer == nil || selected.isEmpty || selected.count > 100 || selectedBytes > SyncCodingDiagnostics.maximumBytes)
            }
        }
    }
    private func reviewed(_ value: WorkspaceHost.DiagnosticSharePreview) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Review exact diagnostics disclosure", systemImage: "lock.shield")
                .font(.title2.bold())
            Text("To: " + value.peerName).font(.headline)
            Text("Read-only for up to 15 minutes; withdraw any time. No commands, raw stream, unselected rows or file permissions are included. Previously viewed text cannot be recalled.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text(value.projection.evidence.runner.rawValue + " · Exit \(value.projection.evidence.actualExit) · " + value.projection.evidence.explanation)
                .font(.caption)
            if value.projection.parserLimited { Text("Some parser rows were omitted.").font(.caption).foregroundStyle(.orange) }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(value.projection.rows) { row in
                        Text(verbatim: row.exactText).font(.system(.callout, design: .monospaced))
                            .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                            .padding(9).background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
            HStack {
                Button("Back to selection") { host.cancelDiagnosticShare(value.id); review = nil; issue = nil }
                Spacer()
                Button("Share exact diagnostics") {
                    do { try host.confirmDiagnosticShare(value.id); issue = nil; dismiss() }
                    catch { issue = error.localizedDescription; review = nil }
                }.buttonStyle(.borderedProminent)
            }
        }
    }
}
#endif
