import AppKit
import SwiftUI

/// Local owner-reviewed Git state. Listing a row is not an edit proposal;
/// opening a patch in Code Review is a second explicit action with a fresh
/// service revalidation. No model request is triggered by this view.
struct ProjectGitChangesView: View {
    @ObservedObject var model: ChatViewModel
    @ObservedObject var work: CodingWorkspace
    let root: ProjectFolderScope
    @Environment(\.dismiss) private var dismiss
    @Environment(\.runWorkspaceCommand) private var navigate

    @State private var repository: ProjectGitChanges?
    @State private var snapshot: ProjectGitChanges.Snapshot?
    @State private var layer: ProjectGitChanges.Layer = .staged
    @State private var selectedID: String?
    @State private var conflictChoice: ProjectGitChanges.ConflictComparison = .oursToTheirs
    @State private var conflictAnalysis: ProjectGitChanges.ConflictAnalysis?
    @State private var preparingConflict = false
    @State private var conflictIssue: String?
    @State private var conflictNotice: String?
    @State private var conflictTask: Task<Void, Never>?
    @State private var query = ""
    @State private var checked = Set<String>()
    @State private var batchPreview: BatchReview?
    @State private var preparingBatch = false
    @State private var batchIssue: String?
    @State private var batchTask: Task<Void, Never>?
    @State private var indexPlan: ProjectGitChanges.IndexRestorePlan?
    @State private var indexRecord: ProjectGitIndexRecoveryRecord?
    @State private var recoveryStatus: ProjectGitChanges.IndexRecoveryStatus?
    @State private var recoveryIssue: String?
    @State private var confirmingDiscardRecovery = false
    @State private var indexNotice: String?
    @State private var indexIssue: String?
    @State private var preparingIndex = false
    @State private var indexTask: Task<Void, Never>?
    @State private var patchPreview: ProjectGitChanges.ExportPlan?
    @State private var preparingExport = false
    @State private var exportIssue: String?
    @State private var exportNotice: String?
    @State private var exportTask: Task<Void, Never>?
    @State private var includeCandidates = false
    @State private var refresh = UUID()
    @State private var loading = false
    @State private var loadingDifference = false
    @State private var issue: String?
    @State private var difference: ProjectGitChanges.Difference?
    @State private var shown: DifferenceRequest?
    @State private var handoff: ReviewRequest?
    @State private var confirmingReplacement = false
    @State private var transferring = false
    @State private var transferTask: Task<Void, Never>?

    private struct LoadRequest: Equatable {
        let refresh: UUID
        let candidates: Bool
    }
    private struct DifferenceRequest: Equatable {
        let snapshot: UUID
        let row: String
        let conflict: ProjectGitChanges.ConflictComparison
    }
    private struct ReviewRequest {
        let difference: DifferenceRequest
        let text: String
        let replaceID: UUID?
    }
    private struct BatchReview: Identifiable {
        let bundle: ProjectGitChanges.ReviewBundle
        let replaceID: UUID?
        var id: UUID { bundle.id }
    }

    private var loadRequest: LoadRequest { LoadRequest(refresh: refresh, candidates: includeCandidates) }
    private var current: Bool { work.root == root && !model.resetting }
    private var busy: Bool { transferring || preparingBatch || preparingIndex || preparingExport || preparingConflict }
    private var canStartIndexRestore: Bool {
        model.gitIndexRecovery.persistent && recoveryIssue == nil && (indexRecord == nil || indexRecord?.phase == .undone)
    }
    private var rows: [ProjectGitChanges.Row] { snapshot?.rows(in: layer) ?? [] }
    private var filteredRows: [ProjectGitChanges.Row] {
        rows.filter { query.isEmpty || $0.path.localizedStandardContains(query) || $0.kind.rawValue.localizedStandardContains(query) }
    }
    private var selected: ProjectGitChanges.Row? { filteredRows.first { $0.id == selectedID } }
    private var differenceRequest: DifferenceRequest? {
        guard let snapshot, let selected else { return nil }
        let choice = selected.conflict?.available.contains(conflictChoice) == false ? selected.conflict?.available.first ?? .oursToTheirs : conflictChoice
        return DifferenceRequest(snapshot: snapshot.id, row: selected.id, conflict: choice)
    }
    private var exportRows: [ProjectGitChanges.Row] {
        if !checked.isEmpty { return snapshot?.rows.filter { checked.contains($0.id) } ?? [] }
        return selected.map { [$0] } ?? []
    }
    private var canExport: Bool { current && !busy && !loading && !exportRows.isEmpty && layer != .conflicts }
    private var canReview: Bool {
        current && !loading && !loadingDifference && !busy && shown == differenceRequest
            && difference?.patch != nil && !model.codeReview.loading && !model.codeReview.reviewing
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            heading
            if !current {
                Text("The authorized project changed. Close this window.").foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let snapshot {
                summary(snapshot)
                layerPicker
                if layer == .candidates && !snapshot.includedCandidates {
                    VStack(alignment: .leading, spacing: 10) {
                        Image(systemName: "doc.badge.plus").font(.largeTitle).foregroundStyle(Color.readableSecondary)
                        Text("Include untracked candidates").font(.headline)
                        Text("Scans the authorized regular project files that aren't in the exact index and are eligible under project .gitignore and local info/exclude rules. Global excludes aren't consulted. Hidden, private, linked, nested-repository, or unsupported files remain excluded.")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        Button("Include and refresh") { includeCandidates = true }.buttonStyle(ActionStyle(.secondary))
                            .disabled(loading || busy)
                    }.padding(20).frame(maxWidth: 520).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    TextField("Find changed paths or change type", text: $query).workspaceField()
                    HSplitView {
                        rowsPane.frame(minWidth: 240, idealWidth: 330, maxWidth: 420)
                        previewPane.frame(minWidth: 440, maxWidth: .infinity)
                    }
                }
            } else if loading {
                ProgressView("Reading exact local Git snapshots…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "arrow.triangle.branch").font(.largeTitle).foregroundStyle(Color.readableSecondary)
                    Text("Working changes unavailable").font(.headline)
                    Text("Open a standard local repository with a readable, non-split index.")
                        .font(.callout).foregroundStyle(.secondary)
                    Button("Retry") { refresh = UUID() }.buttonStyle(ActionStyle(.secondary))
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if let exportNotice {
                Label(exportNotice, systemImage: "checkmark.circle").font(.caption).foregroundStyle(Color.readableSecondary)
            }
            if let indexNotice {
                Label(indexNotice, systemImage: "checkmark.circle").font(.caption).foregroundStyle(Color.readableSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let recoveryStatus {
                Label(recoveryStatus.message, systemImage: recoveryStatus.canUndo ? "arrow.uturn.backward.circle" : "info.circle")
                    .font(.caption).foregroundStyle(recoveryStatus.canUndo ? Color.readableSecondary : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if indexRecord != nil {
                Text("A private saved index undo record exists; refresh Git before preparing an undo.").font(.caption).foregroundStyle(.orange)
            } else if layer == .staged, model.gitIndexRecovery.persistent, recoveryIssue == nil {
                Label("Saved undo: none. A reviewed unstage keeps a private undo receipt when available.", systemImage: "info.circle")
                    .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            }
            if let recoveryIssue { Text(verbatim: recoveryIssue).font(.caption).foregroundStyle(.orange).textSelection(.enabled) }
            if !model.gitIndexRecovery.persistent, layer == .staged {
                Text("A persistent workspace is required for durable reviewed index mutations. Read-only inspection remains available.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let issue { Text(verbatim: issue).font(.callout).foregroundStyle(.orange).textSelection(.enabled) }
            HStack {
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet))
                    .disabled(busy)
                Spacer()
                if layer == .staged || indexRecord != nil {
                    Menu {
                        Button("Unstage checked changes… (index only)") { prepareIndexRestore() }
                            .disabled(layer != .staged || checked.isEmpty || busy || loading || !current || !canStartIndexRestore)
                        Button("Undo last reviewed unstage…") { prepareIndexUndo() }
                            .disabled(recoveryStatus?.canUndo != true || busy || loading || !current)
                        if indexRecord != nil {
                            Divider()
                            Button("Discard saved recovery metadata…", role: .destructive) { confirmingDiscardRecovery = true }
                                .disabled(busy || loading || !current)
                        }
                    } label: { Label("Index actions", systemImage: "arrow.uturn.backward") }
                        .disabled(busy || loading || !current || ((checked.isEmpty || layer != .staged) && indexRecord == nil))
                        .help("Explicit owner-reviewed index actions and private durable undo metadata; no source, refs or commit changes")
                }
                if busy { ProgressView().controlSize(.small) }
                Button(checked.isEmpty ? "Export patch…" : "Export checked patch…") { prepareExport() }
                    .buttonStyle(ActionStyle(.secondary, compact: true)).disabled(!canExport)
                Button("Open in Code Review") { requestReview() }
                    .buttonStyle(ActionStyle(checked.isEmpty ? .primary : .secondary)).disabled(!canReview)
                if !checked.isEmpty {
                    Button("Review \(checked.count) checked…") { prepareChecked() }
                        .buttonStyle(ActionStyle(.primary))
                        .disabled(busy || loading || !current || model.codeReview.loading || model.codeReview.reviewing)
                }
            }
        }.padding(20)
            .task(id: loadRequest) { await load(loadRequest) }
            .task(id: differenceRequest) { await loadDifference(differenceRequest) }
            .onChange(of: filteredRows.map(\.id)) { ids in
                if selectedID.map(ids.contains) != true { selectedID = ids.first }
            }
            .onChange(of: selectedID) { _ in
                if let available = selected?.conflict?.available, !available.contains(conflictChoice) { conflictChoice = available.first ?? .oursToTheirs }
            }
            .onChange(of: layer) { _ in checked.removeAll() }
            .onDisappear {
                transferTask?.cancel(); transferTask = nil; batchTask?.cancel(); batchTask = nil
                indexTask?.cancel(); indexTask = nil; exportTask?.cancel(); exportTask = nil
                conflictTask?.cancel(); conflictTask = nil
            }
            .sheet(item: $conflictAnalysis) { analysis in
                ProjectGitConflictAnalysisSheet(analysis: analysis, copying: $transferring,
                    issue: $conflictIssue, notice: $conflictNotice,
                    copyCandidate: { copyReviewedCandidate(analysis) })
                    .interactiveDismissDisabled(transferring)
            }
            .sheet(item: $patchPreview) { plan in
                ProjectGitPatchExportSheet(review: plan.review, saving: $transferring, issue: $exportIssue,
                                           choose: { saveExport(plan, to: $0, kind: $1) })
                    .interactiveDismissDisabled(transferring)
            }
            .sheet(item: $indexPlan) { plan in
                GitIndexRestoreSheet(plan: plan, applying: $transferring, issue: $indexIssue,
                                     apply: { applyIndexRestore(plan) })
                    .interactiveDismissDisabled(transferring)
            }
            .sheet(item: $batchPreview) { reviewed in
                GitCheckedReviewSheet(bundle: reviewed.bundle, replacing: reviewed.replaceID != nil,
                                      transferring: $transferring, issue: $batchIssue,
                                      open: { revalidateAndOpenBatch(reviewed) })
                    .interactiveDismissDisabled(transferring)
            }
            .confirmationDialog("Discard saved index recovery?", isPresented: $confirmingDiscardRecovery, titleVisibility: .visible) {
                Button("Discard saved receipt", role: .destructive) { discardRecovery() }
            } message: {
                Text("Only private saved undo metadata is removed. The actual Git index and all source files stay as they are. The discarded receipt cannot be used for undo.")
            }
            .confirmationDialog("Replace the current Code Review?", isPresented: $confirmingReplacement, titleVisibility: .visible) {
                Button("Replace review", role: .destructive) { if let handoff { revalidateAndOpen(handoff) } }
                Button("Cancel", role: .cancel) { handoff = nil }
            } message: { Text("The previous patch, results and local notes will be cleared. Only the freshly checked local patch is opened; no model request is automatic.") }
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                SheetHeading(icon: "list.bullet.rectangle", title: "Working changes", detail: root.url.lastPathComponent)
                Spacer()
                if loading { ProgressView().controlSize(.small) }
                Button { refresh = UUID() } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                    .buttonStyle(ActionStyle(.quiet)).disabled(loading || busy || !current)
            }
            Text("Review staged changes (the next commit) separately from unstaged changes on disk. HEAD is the current committed snapshot. This is a raw comparison, not full Git status; filters and renames are not evaluated. Index-only actions always require an explicit review.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func summary(_ snapshot: ProjectGitChanges.Snapshot) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 9) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Current committed snapshot (HEAD)").font(.caption.weight(.semibold))
                    Text(verbatim: snapshot.head ?? "Unborn branch (empty committed tree)")
                        .font(.caption.monospaced()).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 0)
                Text(snapshot.objectFormat.uppercased()).font(.caption2.monospaced()).foregroundStyle(.secondary)
                Text(snapshot.captured.formatted(date: .omitted, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                Button { copy(snapshot.copySummary) } label: { Label("Copy IDs & paths", systemImage: "doc.on.doc") }
                    .buttonStyle(ActionStyle(.quiet, compact: true)).disabled(busy)
                    .help("Copy the bounded snapshot summary, not source text")
            }
            HStack(alignment: .top, spacing: 8) {
                if snapshot.partial || snapshot.excludedEntries > 0 || snapshot.unreadPaths > 0 {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                    Text((snapshot.partial ? "Partial scan. " : "") + "\(snapshot.excludedEntries) metadata entries filtered/unsupported; \(snapshot.unreadPaths) working paths not evaluated. Counts are not changed-file totals.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else {
                    Image(systemName: "checkmark.circle").foregroundStyle(.secondary)
                    Text("\(snapshot.rows.count) displayed raw changes. Refresh if another process modifies this repository.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Toggle("Untracked candidates", isOn: $includeCandidates).toggleStyle(.checkbox).font(.caption)
                    .disabled(busy || loading).help("Show eligible untracked regular files under this project’s local ignore rules")
            }
        }.padding(10).background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
    }

    private var layerPicker: some View {
        HStack {
            Picker("Version comparison", selection: $layer) {
                ForEach(ProjectGitChanges.Layer.allCases) { kind in
                    let count = snapshot?.rows(in: kind).count ?? 0
                    Text("\(kind.workspaceDisplayName) · \(count)").tag(kind)
                }
            }.pickerStyle(.segmented).labelsHidden().disabled(busy)
            Spacer(minLength: 2)
            Text(layer.workspaceDisplayCaption).font(.caption).foregroundStyle(Color.readableSecondary).lineLimit(2)
        }
    }

    private var rowsPane: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("\(filteredRows.count) paths").font(.caption.weight(.semibold))
                Spacer()
                if layer != .conflicts {
                    if !checked.isEmpty {
                        let hidden = checked.subtracting(filteredRows.map(\.id)).count
                        Text("\(checked.count) checked" + (hidden > 0 ? " · \(hidden) hidden" : ""))
                            .font(.caption).foregroundStyle(.secondary)
                        Button("Clear") { checked.removeAll() }.buttonStyle(.plain).font(.caption).disabled(busy)
                    } else { Text("Check up to \(ProjectGitChanges.maxBundleRows)").font(.caption).foregroundStyle(.secondary) }
                } else { Text("Inspect sides individually").font(.caption).foregroundStyle(.secondary) }
            }
            if filteredRows.isEmpty {
                Text(rows.isEmpty ? layer.workspaceEmptyMessage : "No matching changed paths.")
                    .font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(selection: $selectedID) {
                    ForEach(filteredRows) { row in
                        HStack(alignment: .top, spacing: 6) {
                            if layer != .conflicts {
                                Toggle(isOn: Binding(get: { checked.contains(row.id) }, set: { enabled in
                                    if enabled, checked.count < ProjectGitChanges.maxBundleRows { checked.insert(row.id) }
                                    else if !enabled { checked.remove(row.id) }
                                })) { EmptyView() }
                                    .toggleStyle(.checkbox).labelsHidden()
                                    .accessibilityLabel("Include \(row.path) in checked review")
                                    .disabled(busy || !checked.contains(row.id) && checked.count >= ProjectGitChanges.maxBundleRows)
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                Text(verbatim: row.path).font(.callout.monospaced()).lineLimit(2).truncationMode(.middle)
                                HStack {
                                    Text(row.kind.rawValue).font(.caption2.weight(.medium))
                                        .foregroundStyle(row.kind == .conflict ? Color.orange : Color.readableSecondary)
                                    Spacer(minLength: 2)
                                    if row.layer != .conflicts, let oid = row.after.oid {
                                        Text(verbatim: String(oid.prefix(10))).font(.caption2.monospaced()).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }.tag(row.id).padding(.vertical, 4)
                    }
                }.disabled(busy)
            }
        }
    }

    private func side(_ name: String, value: ProjectGitChanges.Side) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(name).font(.caption.weight(.semibold))
            if let oid = value.oid {
                Text(verbatim: oid).font(.caption2.monospaced()).textSelection(.enabled).lineLimit(2)
                Text(value.mode ?? "").font(.caption2).foregroundStyle(.secondary)
            } else { Text("Absent").font(.caption).foregroundStyle(.secondary) }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var previewPane: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let row = selected {
                Text(verbatim: row.path).font(.callout.weight(.medium).monospaced()).textSelection(.enabled).lineLimit(2)
                if let conflict = row.conflict {
                    HStack {
                        side("Merge base (stage 1)", value: conflict.base.map(ProjectGitChanges.Side.object) ?? .absent)
                        side("Ours (stage 2)", value: conflict.ours.map(ProjectGitChanges.Side.object) ?? .absent)
                        side("Theirs (stage 3)", value: conflict.theirs.map(ProjectGitChanges.Side.object) ?? .absent)
                    }.padding(9).background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 7))
                    Picker("Compare conflict sides", selection: $conflictChoice) {
                        ForEach(conflict.available) { choice in Text(choice.rawValue).tag(choice) }
                    }.disabled(busy)
                    HStack {
                        if preparingConflict { ProgressView().controlSize(.small) }
                        Button("Analyze three-way text…") { prepareConflictAnalysis() }
                            .buttonStyle(ActionStyle(.secondary, compact: true))
                            .disabled(busy || loading || !current || !conflict.permitsTextSimulation)
                        if !conflict.permitsTextSimulation {
                            Text("Requires three regular stages of the same mode.").font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    Text("Conflict sides are immutable index blobs. Resolve conflicts deliberately in your editor; this review never writes or marks a resolution.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else {
                    let names = row.layer == .staged ? ("HEAD", "Index") : row.layer == .unstaged ? ("Index", "Physical file") : ("Absent from index", "Candidate file")
                    HStack(alignment: .top, spacing: 5) {
                        side(names.0, value: row.before)
                        Image(systemName: "arrow.right").foregroundStyle(.secondary)
                        side(names.1, value: row.after)
                    }.padding(9).background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 7))
                }
                if loadingDifference { ProgressView("Checking exact selected versions…").frame(maxWidth: .infinity, maxHeight: .infinity) }
                else if shown == differenceRequest, let difference {
                    if let note = difference.note { Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                    if let patch = difference.patch { DiffViewer(files: patch.files).id(patch.id) }
                    else { Text("No supported text patch is available for this selection.").font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity) }
                } else { Spacer() }
            } else {
                Text("Select a changed path to review the exact two versions.").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func load(_ request: LoadRequest) async {
        loading = true; repository = nil; snapshot = nil; selectedID = nil; difference = nil; shown = nil; issue = nil; checked.removeAll()
        indexRecord = nil; recoveryStatus = nil; recoveryIssue = nil
        defer { if !Task.isCancelled && loadRequest == request { loading = false } }
        do {
            guard current else { return }
            let service = try ProjectGitChanges(root: root)
            await refreshRecovery(service)
            guard current, !Task.isCancelled, loadRequest == request else { return }
            let next = try await service.capture(includeCandidates: request.candidates)
            guard current, !Task.isCancelled, loadRequest == request else { return }
            repository = service; snapshot = next
            if next.rows(in: layer).isEmpty, layer != .candidates, let first = next.rows.first { layer = first.layer }
            selectedID = next.rows(in: layer).first?.id
        } catch {
            if !Task.isCancelled && loadRequest == request {
                issue = error.localizedDescription
                if indexRecord == nil, recoveryIssue == nil { await refreshRecovery(nil) }
            }
        }
    }

    private func refreshRecovery(_ service: ProjectGitChanges?) async {
        guard current, !Task.isCancelled else { return }
        do {
            let record = try model.gitIndexRecovery.record(for: root.identity)
            guard current, !Task.isCancelled else { return }
            indexRecord = record; recoveryStatus = nil; recoveryIssue = nil
            if let record, let service {
                let status = try await service.indexRecoveryStatus(record)
                if current, !Task.isCancelled, indexRecord?.id == record.id { recoveryStatus = status }
            }
        } catch { if current, !Task.isCancelled { recoveryIssue = error.localizedDescription } }
    }

    private func discardRecovery() {
        guard current, !busy, !loading, let record = indexRecord else { return }
        do {
            try model.gitIndexRecovery.discard(record)
            indexRecord = nil; recoveryStatus = nil; recoveryIssue = nil
            indexNotice = "Saved recovery receipt discarded. No Git index or source files changed."
        } catch { recoveryIssue = error.localizedDescription }
    }

    private func loadDifference(_ request: DifferenceRequest?) async {
        difference = nil; shown = nil; loadingDifference = false
        guard current, let request, let repository, let snapshot, let selected else { return }
        loadingDifference = true
        defer { if !Task.isCancelled && differenceRequest == request { loadingDifference = false } }
        do {
            let next = try await repository.difference(selected, in: snapshot, conflict: request.conflict)
            guard current, !Task.isCancelled, differenceRequest == request else { return }
            difference = next; shown = request
        } catch {
            if !Task.isCancelled && differenceRequest == request {
                difference = ProjectGitChanges.Difference(patch: nil, note: error.localizedDescription); shown = request
            }
        }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func prepareConflictAnalysis() {
        guard current, !busy, !loading, let repository, let snapshot, let row = selected, row.layer == .conflicts,
              row.conflict?.permitsTextSimulation == true else { return }
        preparingConflict = true; conflictIssue = nil; conflictNotice = nil; issue = nil
        conflictTask = Task { @MainActor in
            defer { preparingConflict = false; conflictTask = nil }
            do {
                let plan = try await repository.analyzeConflict(row, in: snapshot)
                guard current, !Task.isCancelled, self.snapshot?.id == snapshot.id,
                      layer == .conflicts, selected?.id == row.id else {
                    throw ProjectProblem("The exact unmerged index selection changed. Prepare a fresh analysis.")
                }
                conflictAnalysis = plan
            } catch { if !Task.isCancelled { issue = error.localizedDescription } }
        }
    }

    private func copyReviewedCandidate(_ analysis: ProjectGitChanges.ConflictAnalysis) {
        guard current, !busy, let repository, let snapshot, snapshot.id == analysis.snapshot,
              selected?.id == analysis.row.id, layer == .conflicts, conflictAnalysis?.id == analysis.id else {
            conflictIssue = "The unmerged index selection changed. Close this preview and prepare a fresh analysis."; return
        }
        transferring = true; conflictIssue = nil; conflictNotice = nil
        conflictTask = Task { @MainActor in
            defer { transferring = false; conflictTask = nil }
            do {
                let fresh = try await repository.revalidateConflictAnalysis(analysis, in: snapshot)
                guard current, !Task.isCancelled, self.snapshot?.id == snapshot.id,
                      selected?.id == analysis.row.id, layer == .conflicts, conflictAnalysis?.id == analysis.id else {
                    throw ProjectProblem("The reviewed conflict stages changed. Nothing was copied.")
                }
                copy(fresh.text)
                conflictNotice = "Copied rechecked candidate text. No project files or index entries changed."
            } catch { if !Task.isCancelled { conflictIssue = error.localizedDescription } }
        }
    }

    private func prepareExport() {
        guard canExport, let repository, let snapshot else { return }
        let rows = exportRows, ids = rows.map(\.id), chosenLayer = layer
        preparingExport = true; issue = nil; exportIssue = nil; exportNotice = nil
        exportTask = Task { @MainActor in
            defer { preparingExport = false; exportTask = nil }
            do {
                let plan = try await repository.preparePatchExport(rows, in: snapshot)
                guard !Task.isCancelled, current, self.snapshot?.id == snapshot.id,
                      layer == chosenLayer, exportRows.map(\.id) == ids else {
                    throw ProjectProblem("The selected export changed. Prepare a fresh verified patch.")
                }
                patchPreview = plan
            } catch { if !Task.isCancelled { issue = error.localizedDescription } }
        }
    }

    private func saveExport(_ plan: ProjectGitChanges.ExportPlan, to url: URL, kind: ProjectGitExportKind) {
        guard current, !busy, let repository, let snapshot, snapshot.id == plan.snapshot,
              layer == plan.layer, exportRows.map(\.id) == plan.rows.map(\.id), patchPreview?.id == plan.id else {
            exportIssue = "The actual reviewed selection changed. Close it and prepare a new verified patch."; return
        }
        transferring = true; exportIssue = nil
        exportTask = Task { @MainActor in
            defer { transferring = false; exportTask = nil }
            do {
                try model.libraries?.checkDestination(url)
                let patch = try await repository.revalidatePatchExport(plan, in: snapshot)
                guard !Task.isCancelled, current, self.snapshot?.id == snapshot.id, layer == plan.layer,
                      exportRows.map(\.id) == plan.rows.map(\.id), patchPreview?.id == plan.id else {
                    throw ProjectProblem("The reviewed selection changed while verifying the export. Nothing was saved.")
                }
                try model.libraries?.checkDestination(url)
                if kind == .patch {
                    try patch.writeNew(to: url)
                    exportNotice = "Saved verified patch: " + url.lastPathComponent
                } else {
                    let checkpoint = try ProjectGitReviewCheckpoint.capture(plan.review)
                    try checkpoint.writeNew(to: url)
                    exportNotice = "Saved private review checkpoint: " + url.lastPathComponent
                }
                patchPreview = nil
            } catch { if !Task.isCancelled { exportIssue = error.localizedDescription } }
        }
    }

    private func prepareIndexRestore() {
        guard current, !busy, !loading, canStartIndexRestore, layer == .staged, let repository, let snapshot, !checked.isEmpty else { return }
        let ids = checked, rows = snapshot.rows.filter { ids.contains($0.id) }
        preparingIndex = true; issue = nil; indexIssue = nil
        indexTask = Task { @MainActor in
            defer { preparingIndex = false; indexTask = nil }
            do {
                let plan = try await repository.prepareIndexRestore(rows, in: snapshot)
                guard !Task.isCancelled, current, self.snapshot?.id == snapshot.id, layer == .staged, checked == ids else {
                    throw ProjectProblem("The checked index selection changed. Prepare a fresh preview.")
                }
                indexPlan = plan
            } catch { if !Task.isCancelled { issue = error.localizedDescription } }
        }
    }

    private func prepareIndexUndo() {
        guard current, !busy, !loading, let repository, let record = indexRecord, recoveryStatus?.canUndo == true else { return }
        preparingIndex = true; issue = nil; indexIssue = nil
        indexTask = Task { @MainActor in
            defer { preparingIndex = false; indexTask = nil }
            do {
                let plan = try await repository.prepareDurableIndexUndo(record)
                guard !Task.isCancelled, current, indexRecord?.id == record.id, recoveryStatus?.canUndo == true else {
                    throw ProjectProblem("The index restore receipt changed. Prepare a fresh preview.")
                }
                indexPlan = plan
            } catch { if !Task.isCancelled { issue = error.localizedDescription } }
        }
    }

    private func applyIndexRestore(_ plan: ProjectGitChanges.IndexRestorePlan) {
        guard !busy, current, let repository, indexPlan?.id == plan.id, plan.available,
              (plan.isUndo ? (indexRecord?.id == plan.durableRecordID && recoveryStatus?.canUndo == true) :
                (canStartIndexRestore && snapshot?.id == plan.review.snapshot && checked == Set(plan.review.rows.map(\.id)) && layer == .staged)) else {
            indexIssue = "The exact preview changed or expired. Close it and prepare fresh approval."; return
        }
        transferring = true; indexIssue = nil
        indexTask = Task { @MainActor in
            defer { transferring = false; indexTask = nil }
            do {
                // This call consumes the single-use preview ID before any
                // attempted write. No failure is retried using that approval.
                let result = try await repository.applyIndexRestore(plan, approved: plan.id, recovery: model.gitIndexRecovery)
                indexNotice = (plan.isUndo ? "Exact previous index restored; saved undo consumed." : "Restored \(plan.review.rows.count) index paths to reviewed HEAD. Working files untouched; private durable undo saved.")
                    + (result.warning.map { " " + $0 } ?? "")
                indexPlan = nil; checked.removeAll(); refresh = UUID()
            } catch {
                if !Task.isCancelled { indexIssue = error.localizedDescription; await refreshRecovery(repository) }
            }
        }
    }

    private func prepareChecked() {
        guard current, !busy, !loading, let repository, let snapshot, !checked.isEmpty,
              !model.codeReview.loading, !model.codeReview.reviewing else { return }
        let ids = checked, capturedLayer = layer, existing = model.codeReview.patch?.id
        let rows = snapshot.rows.filter { ids.contains($0.id) }
        preparingBatch = true; issue = nil; batchIssue = nil
        batchTask = Task { @MainActor in
            defer { preparingBatch = false; batchTask = nil }
            do {
                let bundle = try await repository.prepareBundle(rows, in: snapshot)
                guard !Task.isCancelled, current, self.snapshot?.id == snapshot.id, layer == capturedLayer,
                      checked == ids, model.codeReview.patch?.id == existing,
                      !model.codeReview.loading, !model.codeReview.reviewing else {
                    throw ProjectProblem("The checked selection or Code Review destination changed. Prepare a fresh review.")
                }
                batchPreview = BatchReview(bundle: bundle, replaceID: existing)
            } catch { if !Task.isCancelled { issue = error.localizedDescription } }
        }
    }

    private func revalidateAndOpenBatch(_ reviewed: BatchReview) {
        guard !busy, current, let repository, let snapshot,
              snapshot.id == reviewed.bundle.snapshot, layer == reviewed.bundle.layer,
              checked == Set(reviewed.bundle.rows.map(\.id)), model.codeReview.patch?.id == reviewed.replaceID,
              !model.codeReview.loading, !model.codeReview.reviewing else {
            batchIssue = "The checked selection or destination changed. Close this preview and prepare it again."; return
        }
        transferring = true; batchIssue = nil
        transferTask = Task { @MainActor in
            defer { transferring = false; transferTask = nil }
            do {
                let fresh = try await repository.prepareBundle(reviewed.bundle.rows, in: snapshot)
                guard !Task.isCancelled, current, self.snapshot?.id == snapshot.id, layer == reviewed.bundle.layer,
                      checked == Set(reviewed.bundle.rows.map(\.id)), model.codeReview.patch?.id == reviewed.replaceID,
                      !model.codeReview.loading, !model.codeReview.reviewing,
                      fresh.patch.text.utf8.elementsEqual(reviewed.bundle.patch.text.utf8) else {
                    throw ProjectProblem("The exact checked patch or review destination changed. Close this preview and refresh.")
                }
                model.codeReview.openLocal(fresh.patch, name: fresh.title)
                batchPreview = nil; dismiss(); navigate(.review)
            } catch { if !Task.isCancelled { batchIssue = error.localizedDescription } }
        }
    }

    private func requestReview() {
        guard canReview, let request = differenceRequest, let patch = difference?.patch else { return }
        let review = ReviewRequest(difference: request, text: patch.text, replaceID: model.codeReview.patch?.id)
        handoff = review
        if review.replaceID == nil { revalidateAndOpen(review) } else { confirmingReplacement = true }
    }

    private func revalidateAndOpen(_ review: ReviewRequest) {
        guard canReview, differenceRequest == review.difference,
              model.codeReview.patch?.id == review.replaceID, let repository, let snapshot, let selected else {
            issue = "The review selection or destination changed. Choose the patch again."; return
        }
        transferTask?.cancel(); transferring = true; issue = nil
        transferTask = Task { @MainActor in
            defer { transferring = false; handoff = nil; transferTask = nil }
            do {
                let fresh = try await repository.difference(selected, in: snapshot, conflict: review.difference.conflict)
                guard current, !Task.isCancelled, differenceRequest == review.difference,
                      model.codeReview.patch?.id == review.replaceID, !model.codeReview.loading, !model.codeReview.reviewing,
                      let patch = fresh.patch, patch.text.utf8.elementsEqual(review.text.utf8) else {
                    throw ProjectProblem("The reviewed patch or Code Review destination changed. Refresh and inspect again.")
                }
                model.codeReview.openLocal(patch, name: "\(selected.layer.rawValue) · \(selected.path)")
                dismiss(); navigate(.review)
            } catch { if !Task.isCancelled { issue = error.localizedDescription } }
        }
    }
}


/// Explicit second-stage confirmation for the checked layer, including the
/// complete bounded review text before opening Code Review. It is an
/// inspection copy, not a Git apply command or automatic model request.
private struct GitCheckedReviewSheet: View {
    let bundle: ProjectGitChanges.ReviewBundle
    let replacing: Bool
    @Binding var transferring: Bool
    @Binding var issue: String?
    let open: () -> Void

    var body: some View {
        ProjectGitReviewBundleSheet(title: "Review checked changes", detail: bundle.title,
            explanation: "\(bundle.layer.caption). All checked versions were re-read. Confirming opens this inspection copy in Code Review without staging, editing, executing a command, or sending anything to a model.",
            rows: bundle.rows.map { .init(path: $0.path, kind: $0.kind.rawValue,
                versions: "\($0.before.oid?.prefix(12) ?? "absent") → \($0.after.oid?.prefix(12) ?? "absent")") },
            patch: bundle.patch, replacing: replacing, transferring: $transferring, issue: $issue, open: open)
    }
}

struct ProjectGitReviewBundleSheet: View {
    struct Row: Identifiable {
        let path: String
        let kind: String
        let versions: String
        var id: String { path }
    }
    let title: String
    let detail: String
    let explanation: String
    let rows: [Row]
    let patch: ReviewPatch
    let replacing: Bool
    @Binding var transferring: Bool
    @Binding var issue: String?
    let open: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SheetHeading(icon: "list.bullet.rectangle", title: title, detail: detail)
            Text(explanation)
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if replacing {
                Label("Opening this replaces the current Code Review patch, results and local notes.", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            }
            if patch.text.utf8.count > ReviewPatch.reviewLimit {
                Text("This patch exceeds the full-model review limit. You can still inspect all files and choose individual files later.")
                    .font(.caption).foregroundStyle(.orange)
            }
            HSplitView {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Exact reviewed paths").font(.headline)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 5) {
                            ForEach(rows) { row in
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(verbatim: row.path).font(.caption.monospaced()).textSelection(.enabled)
                                    Text(row.kind).font(.caption2).foregroundStyle(.secondary)
                                    Text(verbatim: row.versions)
                                        .font(.caption2.monospaced()).foregroundStyle(.secondary)
                                }.padding(6).frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
                            }
                        }
                    }
                }.frame(minWidth: 220, idealWidth: 275, maxWidth: 330)
                DiffViewer(files: patch.files).id(patch.id).frame(minWidth: 440, maxWidth: .infinity)
            }
            if let issue { Text(verbatim: issue).font(.callout).foregroundStyle(.orange).textSelection(.enabled) }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet)).disabled(transferring)
                Spacer()
                if transferring { ProgressView().controlSize(.small) }
                Button(replacing ? "Replace and open review" : "Open in Code Review", action: open)
                    .buttonStyle(ActionStyle(.primary)).disabled(transferring)
            }
        }.padding(20).frame(width: 960, height: 620)
    }
}


/// The only UI entry to the index-write adapter. The complete proposed
/// before/after metadata, reference diff, exact index fingerprints, expiry
/// and scope are visible before a distinct single-use approval.
private struct GitIndexRestoreSheet: View {
    let plan: ProjectGitChanges.IndexRestorePlan
    @Binding var applying: Bool
    @Binding var issue: String?
    let apply: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            SheetHeading(icon: "arrow.uturn.backward.circle", title: plan.isUndo ? "Undo reviewed unstage" : "Unstage checked changes",
                         detail: "\(plan.review.rows.count) checked regular paths · index only")
            Text(plan.isUndo
                 ? "Restore the exact previous index bytes. Any intervening index or HEAD change invalidates this undo."
                 : "Unstage only the selected paths by restoring the index to the exact reviewed HEAD objects. Newly staged files are removed from staging, not from disk. Your working files are preserved.")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            Text("No object, source file, branch, commit, remote, model or plugin is written or invoked. Only a standard checksum-valid v2 index is supported; Git’s exclusive lock and a verified atomic exchange protect the operation. A failed approval is never retried automatically.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text(plan.isUndo ? "Your fresh approval is consumed in the private recovery journal before undo. Interrupted undo approvals can never be replayed." :
                "Private local recovery metadata (raw Git index paths and object IDs, not source text) is saved and verified before exchange. Undo survives reopening this workspace; exact HEAD/index checks and a fresh preview are always required.")
                .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 3) {
                Text("Reviewed HEAD: " + (plan.head ?? "Unborn branch")).font(.caption.monospaced()).textSelection(.enabled)
                Text("Current index SHA-256: " + plan.beforeDigest).font(.caption2.monospaced()).textSelection(.enabled)
                Text("Target index SHA-256: " + plan.afterDigest).font(.caption2.monospaced()).textSelection(.enabled)
                Text("Approval expires at " + plan.expiresAt.formatted(date: .omitted, time: .shortened)).font(.caption2).foregroundStyle(.secondary)
            }.padding(9).frame(maxWidth: .infinity, alignment: .leading).background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 7))
            HSplitView {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Current index → target index").font(.headline)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 5) {
                            ForEach(plan.review.rows) { row in
                                let before = plan.isUndo ? row.before : row.after
                                let after = plan.isUndo ? row.after : row.before
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(verbatim: row.path).font(.callout.monospaced()).textSelection(.enabled)
                                    Text(verbatim: "From: " + (before.oid ?? "absent")).font(.caption2.monospaced()).textSelection(.enabled)
                                    Text(verbatim: "To: " + (after.oid ?? "absent")).font(.caption2.monospaced()).textSelection(.enabled)
                                    Text(verbatim: (before.mode ?? "—") + " → " + (after.mode ?? "—")).font(.caption2).foregroundStyle(.secondary)
                                }.padding(7).frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
                            }
                        }
                    }
                }.frame(minWidth: 285, idealWidth: 335, maxWidth: 370)
                VStack(alignment: .leading, spacing: 5) {
                    Text("Reference diff: HEAD → prior staged content").font(.caption.weight(.semibold))
                    Text(plan.isUndo ? "Undo restores these reviewed index records." : "Restoring the index reverses these staged records only; disk files stay as they are.")
                        .font(.caption).foregroundStyle(.secondary)
                    DiffViewer(files: plan.review.patch.files).id(plan.review.patch.id)
                }.frame(minWidth: 465, maxWidth: .infinity)
            }
            if let issue { Text(verbatim: issue).font(.callout).foregroundStyle(.orange).textSelection(.enabled) }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet)).disabled(applying)
                Spacer()
                if applying { ProgressView().controlSize(.small) }
                Button(plan.isUndo ? "Approve exact index undo" : "Approve unstage (index only)", action: apply)
                    .buttonStyle(ActionStyle(.primary)).disabled(applying || !plan.available)
            }
        }.padding(20).frame(width: 1000, height: 700)
    }
}

/// Presentation labels deliberately do not change raw layer values used by
/// exact review receipts and bounded summaries.
extension ProjectGitChanges.Layer {
    var workspaceDisplayName: String {
        switch self {
        case .staged: return "Staged"
        case .unstaged: return "Unstaged"
        case .candidates: return "Untracked candidates"
        case .conflicts: return "Conflicts"
        }
    }
    var workspaceDisplayCaption: String {
        switch self {
        case .staged: return "Next commit · HEAD → staging index"
        case .unstaged: return "Disk edits · staging index → working files"
        case .candidates: return "Not staged · eligible under local ignore rules"
        case .conflicts: return "Unmerged stages · inspect each side"
        }
    }
    var workspaceEmptyMessage: String {
        switch self {
        case .staged: return "No included staged changes."
        case .unstaged: return "No included unstaged changes on disk."
        case .candidates: return "No included untracked candidates."
        case .conflicts: return "No included unmerged index stages."
        }
    }
}
