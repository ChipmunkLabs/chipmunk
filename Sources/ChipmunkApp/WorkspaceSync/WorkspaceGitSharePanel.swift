#if os(macOS)
import SwiftUI

/// No Git scan starts by opening this panel. The owner explicitly captures a
/// bounded local raw snapshot, selects exact rows/optional branch/one peer,
/// then reviews the redacted wire projection separately before confirmation.
struct WorkspaceGitSharePanel: View {
    @ObservedObject var model: ChatViewModel
    @ObservedObject var coding: CodingWorkspace
    @ObservedObject var host: WorkspaceHost
    @State private var service: ProjectGitChanges?
    @State private var source: ProjectGitChanges.Snapshot?
    @State private var selected = Set<String>()
    @State private var peerID: UUID?
    @State private var includeBranch = false
    @State private var query = ""
    @State private var preview: WorkspaceHost.GitSharePreview?
    @State private var operation: UUID?
    @State private var task: Task<Void, Never>?
    @State private var issue: String?
    @State private var confirming = false

    private var busy: Bool { operation != nil }
    private var peers: [DeviceLinkPeer] {
        host.transport.devices.filter { $0.expires > Date() && host.transport.isAuthorized($0) }
    }
    private var rows: [ProjectGitChanges.Row] { source?.rows.filter { $0.layer != .candidates } ?? [] }
    private var filtered: [ProjectGitChanges.Row] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return rows.filter { text.isEmpty || $0.path.localizedStandardContains(text) || $0.kind.rawValue.localizedStandardContains(text) || $0.layer.rawValue.localizedStandardContains(text) }
    }
    private var selectedRows: [ProjectGitChanges.Row] { rows.filter { selected.contains($0.id) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Share selected local raw Git status rows, not a complete porcelain status, source diff, commit identifier or editing capability. No remote Git command or file access is granted.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let grant = host.gitGrant {
                Label("\(grant.snapshot.rows.count) selected rows shared until \(grant.expires.formatted(date: .omitted, time: .shortened))", systemImage: "lock.shield")
                    .font(.callout).foregroundStyle(Color.accentColor).fixedSize(horizontal: false, vertical: true)
                Button("Withdraw Git snapshot", role: .destructive) { host.withdrawGit() }.buttonStyle(.bordered)
            }
            Button { capture() } label: { Label(source == nil ? "Inspect local Git status" : "Refresh local Git status", systemImage: "arrow.clockwise") }
                .buttonStyle(.bordered).disabled(busy || coding.root == nil || model.resetting || model.changingProvider)
            if coding.root == nil {
                Text("Open a local Git project in Code first.").font(.caption).foregroundStyle(.secondary)
            }
            if let source {
                Text("Observed \(source.captured.formatted(date: .abbreviated, time: .shortened)). \(rows.count) eligible raw status rows; untracked candidates are not shared.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if source.partial {
                    Label("Underlying local scan was partial. Selected rows are observations, not an overall clean/dirty claim.", systemImage: "exclamationmark.circle")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                TextField("Filter local row paths or status", text: $query).textFieldStyle(.roundedBorder).disabled(busy)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(filtered.prefix(100))) { row in
                            Button { toggle(row) } label: {
                                HStack(alignment: .top, spacing: 8) {
                                    Image(systemName: selected.contains(row.id) ? "checkmark.square.fill" : "square")
                                        .foregroundStyle(selected.contains(row.id) ? Color.accentColor : Color.secondary)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(verbatim: row.path).font(.caption.monospaced()).fixedSize(horizontal: false, vertical: true)
                                        Text(row.layer.rawValue + " · " + row.kind.rawValue).font(.caption2).foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength: 0)
                                }.padding(6).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                            }.buttonStyle(.plain).disabled(busy || (!selected.contains(row.id) && selected.count >= SyncGitStatus.maximumRows))
                                .accessibilityAddTraits(selected.contains(row.id) ? .isSelected : [])
                        }
                    }
                }.frame(maxHeight: 240)
                if filtered.count > 100 {
                    Text("Showing first 100 matches. Use the filter to find other rows. Your selections are retained.")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                Text("\(selectedRows.count) of \(SyncGitStatus.maximumRows) selected").font(.callout.weight(.medium))
                Toggle("Include the local branch label if available", isOn: $includeBranch).font(.caption).disabled(busy)
                Picker("Paired device", selection: $peerID) {
                    Text("Choose a device").tag(UUID?.none)
                    ForEach(peers) { peer in Text(peer.name).tag(Optional(peer.id)) }
                }.disabled(busy)
                Button("Review exact disclosure…") { prepare() }
                    .buttonStyle(.borderedProminent)
                    .disabled(busy || selectedRows.isEmpty || !peers.contains(where: { $0.id == peerID }))
            }
            if busy { ProgressView(confirming ? "Rechecking exact status…" : "Reading selected local Git evidence…").controlSize(.small) }
            if let issue { Text(issue).font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
        }
        .sheet(item: $preview, onDismiss: cancelPreview) { value in reviewSheet(value) }
        .onChange(of: coding.root) { _ in resetLocal() }
        .onChange(of: model.current?.id) { _ in resetLocal() }
        .onChange(of: model.endpoint) { _ in resetLocal() }
        .onDisappear { resetLocal() }
    }

    private func reviewSheet(_ value: WorkspaceHost.GitSharePreview) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            Label("Share this exact Git snapshot?", systemImage: "lock.shield").font(.title3.weight(.semibold))
            Text("To \(value.peerName) · live access up to 15 minutes. An observed changed Git receipt, project/session/provider change or revocation withdraws access. No commands or file source are shared.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text("Observed \(value.projection.observedAt.formatted(date: .abbreviated, time: .shortened))")
                .font(.caption).foregroundStyle(.secondary)
            if let branch = value.projection.branch {
                LabeledContent("Branch label") { Text(verbatim: branch).font(.callout.monospaced()).textSelection(.enabled) }
            } else { Text("Branch label is not disclosed.").font(.caption).foregroundStyle(.secondary) }
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(value.projection.rows) { row in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: row.path).font(.callout.monospaced()).textSelection(.enabled)
                            Text(row.layer.label + " · " + row.kind.label).font(.caption).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(8)
                            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }.frame(maxHeight: 280)
            if value.projection.partial {
                Text("Underlying scan is partial; only the selected rows above are disclosed.").font(.caption).foregroundStyle(.secondary)
            }
            if let issue { Text(issue).font(.callout).foregroundStyle(.orange) }
            HStack {
                Button("Cancel") { cancelPreview() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Share selected status") { confirm(value) }.buttonStyle(.borderedProminent).disabled(confirming)
            }
        }.padding(18).frame(width: 520)
    }

    private func toggle(_ row: ProjectGitChanges.Row) {
        guard !busy, rows.contains(row) else { return }
        if selected.contains(row.id) { selected.remove(row.id) }
        else if selected.count < SyncGitStatus.maximumRows { selected.insert(row.id) }
        issue = nil
    }

    private func capture() {
        guard !busy, let root = coding.root else { return }
        resetLocal()
        let token = UUID(); operation = token; issue = nil
        let session = model.current?.id, endpoint = model.endpoint
        task = Task { @MainActor in
            defer { if operation == token { operation = nil; task = nil } }
            do {
                let repository = try ProjectGitChanges(root: root)
                let snapshot = try await repository.capture(includeCandidates: false)
                guard operation == token, !Task.isCancelled, coding.root == root,
                      model.current?.id == session, model.endpoint == endpoint else { return }
                service = repository; source = snapshot
            } catch { if operation == token && !Task.isCancelled { issue = error.localizedDescription } }
        }
    }

    private func prepare() {
        guard !busy, let service, let source, let peerID, let peer = peers.first(where: { $0.id == peerID }),
              !selectedRows.isEmpty else { return }
        let rows = selectedRows, branch = includeBranch, token = UUID()
        operation = token; issue = nil
        task = Task { @MainActor in
            defer { if operation == token { operation = nil; task = nil } }
            do {
                let value = try await host.prepareGitShare(service: service, source: source, selection: rows, includeBranch: branch, with: peer)
                guard operation == token, !Task.isCancelled else { host.cancelGitShare(value.id); return }
                preview = value
            } catch { if operation == token && !Task.isCancelled { issue = error.localizedDescription } }
        }
    }

    private func confirm(_ value: WorkspaceHost.GitSharePreview) {
        guard !busy, preview?.id == value.id else { return }
        let token = UUID(); operation = token; confirming = true; issue = nil
        task = Task { @MainActor in
            defer { if operation == token { operation = nil; confirming = false; task = nil } }
            do {
                try await host.confirmGitShare(value.id)
                guard operation == token, !Task.isCancelled else { return }
                preview = nil
            } catch {
                if operation == token && !Task.isCancelled {
                    issue = error.localizedDescription + " Prepare a new exact review."
                    preview = nil
                }
            }
        }
    }

    private func cancelPreview() {
        if let preview { host.cancelGitShare(preview.id) }
        if confirming { task?.cancel(); task = nil; operation = nil; confirming = false }
        preview = nil
    }

    private func resetLocal() {
        cancelPreview(); task?.cancel(); task = nil; operation = nil
        source = nil; service = nil; selected.removeAll(); peerID = nil; includeBranch = false; query = ""; issue = nil
    }
}
#endif
