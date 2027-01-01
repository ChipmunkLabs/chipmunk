import SwiftUI
import AppKit

struct ProjectGitHistoryView: View {
    @ObservedObject var model: ChatViewModel
    @ObservedObject var work: CodingWorkspace
    let root: ProjectFolderScope
    @Environment(\.dismiss) private var dismiss
    @Environment(\.runWorkspaceCommand) private var navigate
    @State private var repository: ProjectGitHistory?
    @State private var refs: [ProjectGitHistory.Ref] = []
    @State private var commits: [ProjectGitHistory.Commit] = []
    @State private var refID = ""
    @State private var commitID: String?
    @State private var base: String?
    @State private var target: String?
    @State private var comparison: ProjectGitHistory.Comparison?
    @State private var changeID: String?
    @State private var difference: ProjectGitHistory.Difference?
    @State private var differenceFor: String?
    @State private var differenceTicket: UUID?
    @State private var issue: String?
    @State private var loadingRefs = false
    @State private var loadingCommits = false
    @State private var loadingComparison = false
    @State private var loadingDifference = false
    @State private var refsPartial = false
    @State private var commitsPartial = false
    @State private var refresh = UUID()
    @State private var refFilter = ""
    @State private var commitFilter = ""
    @State private var changeFilter = ""
    @State private var checked: Set<String> = []
    @State private var reviewPreview: ReviewPreview?
    @State private var preparingReview = false
    @State private var openingReview = false
    @State private var reviewIssue: String?
    @State private var reviewTask: Task<Void, Never>?
    @State private var request: ComparisonRequest?
    @State private var exportPlan: ProjectGitHistory.ExportPlan?
    @State private var exportTicket: UUID?
    @State private var preparingExport = false
    @State private var savingExport = false
    @State private var exportIssue: String?
    @State private var exportNotice: String?
    @State private var exportTask: Task<Void, Never>?
    @State private var page = Page.history
    @State private var pendingGraphComparison: ComparisonRequest?

    private enum Page: String, CaseIterable { case history = "Commit history", working = "Working changes", divergence = "Branch compare", checkpoint = "Offline review" }

    private struct ComparisonRequest: Equatable {
        let id = UUID()
        let base: String
        let target: String
    }

    private struct ReviewPreview: Identifiable {
        let bundle: ProjectGitHistory.ReviewBundle
        let ticket: UUID
        let replaceID: UUID?
        var id: UUID { bundle.id }
    }

    private var selectedCommit: ProjectGitHistory.Commit? { commits.first { $0.id == commitID } }
    private var selectedChange: ProjectGitHistory.Change? { comparison?.changes.first { $0.id == changeID } }
    private var selectedRef: ProjectGitHistory.Ref? { refs.first { $0.id == refID } }
    private var current: Bool { work.root == root && !model.resetting }
    private var busy: Bool { preparingExport || savingExport || preparingReview || openingReview }
    private var chosenChanges: [ProjectGitHistory.Change] {
        if !checked.isEmpty { return comparison?.changes.filter { checked.contains($0.id) } ?? [] }
        return selectedChange.map { [$0] } ?? []
    }
    private var canExport: Bool { current && !loadingComparison && !busy && !chosenChanges.isEmpty }
    private var canReview: Bool { current && !loadingComparison && !busy && !chosenChanges.isEmpty &&
        (!checked.isEmpty || differenceFor == changeID && differenceTicket == request?.id && difference?.patch != nil) &&
        !model.codeReview.loading && !model.codeReview.reviewing }
    private var chosenPathIDs: [String] { chosenChanges.map(\.id) }
    private var refSearch: ProjectGitLocalSearchResult<ProjectGitHistory.Ref> {
        let selected = ProjectGitLocalSearch.selectedRefIndex(refs, id: refID)
        return ProjectGitLocalSearch.refs(refs, query: refFilter, retaining: Set([selected].compactMap { $0 }))
    }
    private var commitSearch: ProjectGitLocalSearchResult<ProjectGitHistory.Commit> {
        ProjectGitLocalSearch.commits(commits, query: commitFilter, selectedID: commitID)
    }
    private var filteredChanges: [ProjectGitHistory.Change] {
        (comparison?.changes ?? []).filter { changeFilter.isEmpty || $0.id.localizedStandardContains(changeFilter) || $0.kind.rawValue.localizedStandardContains(changeFilter) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("Git workspace", selection: $page) {
                    ForEach(Page.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 740)
                Spacer()
            }.padding(.horizontal, 20).padding(.vertical, 10)
            Divider()
            switch page {
            case .history: historyBody
            case .working: ProjectGitChangesView(model: model, work: work, root: root)
            case .divergence: ProjectGitDivergenceView(model: model, work: work, root: root, inspect: { base, target in
                pendingGraphComparison = ComparisonRequest(base: base, target: target)
                page = .history
            })
            case .checkpoint: ProjectGitReviewCheckpointView(model: model)
            }
        }.frame(width: 1080, height: 725)
    }

    private var historyBody: some View {
        VStack(alignment: .leading, spacing: 12) {
            SheetHeading(icon: "clock.arrow.circlepath", title: "Git history", detail: root.url.lastPathComponent)
            HStack {
                Text("Inspect local branch and tag snapshots and review exact committed changes. Nothing is fetched, staged, checked out or written in the repository. A verified patch may be exported separately.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button { refresh = UUID() } label: { Label("Refresh refs", systemImage: "arrow.clockwise") }
                    .buttonStyle(ActionStyle(.quiet)).disabled(loadingRefs || !current)
            }
            if !current {
                Text("The authorized project changed. Close this window.").foregroundStyle(.orange)
            } else {
                HSplitView {
                    historyPane.frame(minWidth: 280, idealWidth: 340)
                    comparePane.frame(minWidth: 510, maxWidth: .infinity)
                }
            }
            if let exportNotice { Label(exportNotice, systemImage: "checkmark.circle").font(.caption).foregroundStyle(Color.readableSecondary) }
            if let issue { Text(verbatim: issue).font(.callout).foregroundStyle(.orange).textSelection(.enabled) }
            HStack {
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet))
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button(checked.isEmpty ? "Export exact selected patch…" : "Export \(checked.count) checked paths…") { prepareExport() }
                    .buttonStyle(ActionStyle(.secondary)).disabled(!canExport)
                Button(checked.isEmpty ? "Review selected patch…" : "Review \(checked.count) checked paths…") { prepareReview() }
                    .buttonStyle(ActionStyle(.primary)).disabled(!canReview)
            }
        }.padding(20)
            .task(id: refresh) { await loadRefs() }
            .task(id: refID) { await loadCommits() }
            .task(id: request) { await loadComparison() }
            .task(id: (request?.id.uuidString ?? "") + ":" + (changeID ?? "")) { await loadDifference() }
            .onChange(of: filteredChanges.map(\.id)) { ids in
                if let changeID, ids.contains(changeID) { return }
                changeID = ids.first
            }
            .onDisappear {
                exportTask?.cancel(); exportTask = nil
                reviewTask?.cancel(); reviewTask = nil
            }
            .sheet(item: $exportPlan) { plan in
                ProjectGitPatchExportSheet(review: plan.review, saving: $savingExport, issue: $exportIssue,
                                           choose: { saveExport(plan, to: $0, kind: $1) })
                    .interactiveDismissDisabled(savingExport)
            }
            .sheet(item: $reviewPreview) { preview in
                ProjectGitReviewBundleSheet(title: "Review committed changes", detail: preview.bundle.title,
                    explanation: "Base \(preview.bundle.base.prefix(12)) → target \(preview.bundle.target.prefix(12)). Exact selected commit objects were read. Opening creates an inspection copy in Code Review. No files, index or refs are written, and no model request is sent.",
                    rows: preview.bundle.changes.map { .init(path: $0.id, kind: $0.kind.rawValue,
                        versions: "\($0.old?.oid.prefix(12) ?? "absent") → \($0.new?.oid.prefix(12) ?? "absent")") },
                    patch: preview.bundle.patch, replacing: preview.replaceID != nil, transferring: $openingReview,
                    issue: $reviewIssue, open: { openReview(preview) })
                    .interactiveDismissDisabled(openingReview)
            }
    }

    private var historyPane: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("Branches, tags and commits").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                if loadingRefs || loadingCommits { ProgressView().controlSize(.small) }
            }
            ProjectGitRefSearchField(query: $refFilter, result: refSearch, partial: refsPartial, loading: loadingRefs)
            Picker("Local history snapshot", selection: $refID) {
                Text("Choose a branch or tag").tag("")
                ForEach(refSearch.rows) { row in
                    Text(verbatim: row.value.historyPickerLabel + (row.retainedOutsideSearch ? " · selected (outside filter)" : ""))
                        .tag(row.value.id)
                }
            }.disabled(loadingRefs || refs.isEmpty)
            Text("HEAD is the current checkout's commit. Remote-tracking branches are last-known local snapshots, not live server status.")
                .font(.caption2).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            if let ref = selectedRef {
                HStack(alignment: .top, spacing: 6) {
                    Text(verbatim: ref.oid).font(.caption2.monospaced()).textSelection(.enabled).lineLimit(2)
                    Spacer(minLength: 0)
                    Button { copy(ref.oid) } label: { Image(systemName: "doc.on.doc") }
                        .buttonStyle(.plain).help("Copy selected snapshot’s full commit ID")
                        .accessibilityLabel("Copy selected snapshot’s full commit ID")
                }
            }
            if refsPartial { Text("Showing the first \(ProjectGitHistory.maxRefs) local refs.").font(.caption).foregroundStyle(.orange) }
            HStack(spacing: 6) {
                TextField("Find commit, author or ID", text: Binding(get: { commitFilter }, set: { commitFilter = ProjectGitLocalSearch.boundedQuery($0) })).workspaceField()
                if !commitFilter.isEmpty {
                    Button { commitFilter = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).help("Clear commit search").accessibilityLabel("Clear commit search")
                }
            }
            if commits.isEmpty {
                Text(historyEmptyMessage).font(.callout).foregroundStyle(Color.readableSecondary)
                    .multilineTextAlignment(.center).padding(8).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if commitSearch.rows.isEmpty {
                ProjectGitHistoryNoMatchesView(partial: commitsPartial, clear: { commitFilter = "" })
            } else {
                if let status = ProjectGitLocalSearch.retainedCommitStatus(commitSearch, partial: commitsPartial) {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(status).font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Button("Clear search") { commitFilter = "" }.buttonStyle(ActionStyle(.quiet, compact: true))
                            .accessibilityLabel("Clear commit search")
                    }
                }
                List(selection: $commitID) {
                    ForEach(commitSearch.rows) { row in
                        let commit = row.value
                        VStack(alignment: .leading, spacing: 3) {
                            if row.retainedOutsideSearch {
                                Text("Selected · outside search").font(.caption2.weight(.semibold)).foregroundStyle(Color.readableSecondary)
                            }
                            Text(verbatim: commit.subject.isEmpty ? "(No subject)" : commit.subject).font(.callout.weight(.medium)).lineLimit(2)
                            Text(verbatim: String(commit.id.prefix(12)) + " · " + commit.author)
                                .font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                            Text(commit.date.formatted(date: .abbreviated, time: .shortened)).font(.caption2).foregroundStyle(.secondary)
                        }.accessibilityElement(children: .combine).tag(commit.id)
                    }
                }
            }
            if commitsPartial { Text("Showing at most \(ProjectGitHistory.maxCommits) commits reachable from this ref.").font(.caption).foregroundStyle(.secondary) }
            if let commit = selectedCommit {
                HStack(alignment: .top, spacing: 6) {
                    Text(verbatim: commit.id).font(.caption2.monospaced()).textSelection(.enabled)
                    Spacer(minLength: 0)
                    Button { copy(commit.id) } label: { Image(systemName: "doc.on.doc") }
                        .buttonStyle(.plain).help("Copy full commit ID")
                        .accessibilityLabel("Copy full commit ID")
                }
                HStack {
                    Button("Use as base") { setBase(commit.id) }.buttonStyle(ActionStyle(.quiet, compact: true))
                    Button("Use as target") { setTarget(commit.id) }.buttonStyle(ActionStyle(.quiet, compact: true))
                }
                if !commit.parents.isEmpty {
                    Menu("Compare with parent") {
                        ForEach(Array(commit.parents.enumerated()), id: \.offset) { pair in
                            Button("Parent \(pair.offset + 1) · \(pair.element.prefix(12))") {
                                setBase(pair.element); setTarget(commit.id); runComparison()
                            }
                        }
                    }
                } else { Text("Root commit has no parent; choose another commit as base.").font(.caption).foregroundStyle(.secondary) }
            }
        }
    }

    private var historyEmptyMessage: String {
        if loadingRefs || loadingCommits { return "Reading local commit history…" }
        if refs.isEmpty {
            return issue == nil ? "No local commit snapshots yet. This repository may not have its first commit." : "Local history could not be loaded. See the explanation below and refresh."
        }
        if selectedRef == nil { return "Choose a branch, tag or current checkout to see its commits." }
        if issue != nil { return "No commits could be loaded for this snapshot. See the explanation below and refresh." }
        return "No commits available for this local snapshot."
    }

    private var comparePane: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Compare committed snapshots").font(.headline)
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Base (before)").font(.caption.weight(.medium))
                    Text(verbatim: base ?? "Choose a commit").font(.caption.monospaced()).textSelection(.enabled).lineLimit(2)
                }.frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "arrow.right").foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 5) {
                    Text("Target (after)").font(.caption.weight(.medium))
                    Text(verbatim: target ?? "Choose a commit").font(.caption.monospaced()).textSelection(.enabled).lineLimit(2)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.padding(10).background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
            HStack {
                Button("Use ref tip as target") {
                    if let selectedRef { setTarget(selectedRef.oid) }
                }.buttonStyle(ActionStyle(.quiet, compact: true)).disabled(selectedRef == nil)
                Button("Swap") {
                    let prior = base; setBase(target); setTarget(prior)
                }.buttonStyle(ActionStyle(.quiet, compact: true)).disabled(base == nil || target == nil)
                Spacer()
                if loadingComparison { ProgressView().controlSize(.small) }
                Button("Compare") { runComparison() }.buttonStyle(ActionStyle(.primary, compact: true))
                    .disabled(base == nil || target == nil || loadingComparison)
            }
            if let comparison {
                HStack {
                    Text("\(comparison.changes.count) displayed changes" + (comparison.partial ? " · truncated" : "") +
                         (comparison.omitted > 0 ? " · \(comparison.omitted) filtered/tree entries outside supported scope" : ""))
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Button { copy(comparison.copySummary) } label: { Label("Copy summary", systemImage: "doc.on.doc") }
                        .buttonStyle(ActionStyle(.quiet, compact: true))
                        .help("Copy full base and target IDs and changed relative paths, without source text")
                }
                TextField("Find changed paths or change type", text: $changeFilter).workspaceField()
                HStack {
                    if checked.isEmpty {
                        Text("Check up to \(ProjectGitChanges.maxBundleRows) paths to review or export together.").font(.caption).foregroundStyle(.secondary)
                    } else {
                        let hidden = checked.count - filteredChanges.filter { checked.contains($0.id) }.count
                        Text("\(checked.count) checked" + (hidden > 0 ? " · \(hidden) hidden by filter" : ""))
                            .font(.caption.weight(.semibold))
                        Button("Clear checked") { checked.removeAll() }.buttonStyle(ActionStyle(.quiet, compact: true)).disabled(busy)
                    }
                    Spacer()
                }
                if filteredChanges.isEmpty {
                    Text(comparison.changes.isEmpty ? "No changes among included regular source paths." : "No matching changes.").foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    HSplitView {
                        List(selection: $changeID) {
                            ForEach(filteredChanges) { change in
                                HStack(alignment: .top, spacing: 6) {
                                    Toggle("", isOn: Binding(get: { checked.contains(change.id) }, set: { enabled in
                                        if enabled, checked.count < ProjectGitChanges.maxBundleRows { checked.insert(change.id) }
                                        else if !enabled { checked.remove(change.id) }
                                    })).toggleStyle(.checkbox).labelsHidden()
                                      .accessibilityLabel("Check " + change.id)
                                      .disabled(busy || !checked.contains(change.id) && checked.count >= ProjectGitChanges.maxBundleRows)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(verbatim: change.id).font(.caption.monospaced()).lineLimit(2).truncationMode(.middle)
                                        Text(change.kind.rawValue).font(.caption2).foregroundStyle(Color.readableSecondary)
                                    }
                                }.tag(change.id)
                            }
                        }.frame(minWidth: 160, idealWidth: 220)
                        VStack(alignment: .leading, spacing: 6) {
                            if loadingDifference { ProgressView("Reading exact historical blobs…").frame(maxWidth: .infinity, maxHeight: .infinity) }
                            else if let selectedChange {
                                Text(verbatim: selectedChange.id).font(.caption.monospaced()).textSelection(.enabled).lineLimit(2)
                                if differenceFor == selectedChange.id, let note = difference?.note { Text(note).font(.caption).foregroundStyle(.secondary) }
                                if differenceFor == selectedChange.id, differenceTicket == request?.id, let patch = difference?.patch {
                                    DiffViewer(files: patch.files).id(patch.id)
                                } else {
                                    Text("No text patch is currently available for this historical change.").font(.callout).foregroundStyle(.secondary)
                                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                                }
                            } else { Text("Select a changed file to inspect its historical diff.").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity) }
                        }.frame(minWidth: 300, maxWidth: .infinity)
                    }
                }
            } else {
                Text(loadingComparison ? "Reading committed trees…" : "Choose a base and target or compare a commit with its parent.")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Text("Renames appear as additions and deletions. Hidden, private, linked, oversized and non-text files are not opened. This does not compare the current working tree.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func setBase(_ oid: String?) { base = oid; clearComparison() }
    private func setTarget(_ oid: String?) { target = oid; clearComparison() }
    private func clearComparison() {
        request = nil; comparison = nil; changeID = nil; difference = nil; differenceFor = nil; differenceTicket = nil; issue = nil
        loadingComparison = false; loadingDifference = false; checked.removeAll()
    }
    private func runComparison() {
        guard current, let base, let target, ProjectGitHistory.validOID(base), ProjectGitHistory.validOID(target) else { return }
        clearComparison(); request = ComparisonRequest(base: base, target: target)
    }

    private func loadRefs() async {
        loadingRefs = true; issue = nil
        refs = []; refID = ""; commits = []; commitID = nil
        base = nil; target = nil; clearComparison(); repository = nil
        defer { if !Task.isCancelled { loadingRefs = false } }
        do {
            guard current else { return }
            let service = try ProjectGitHistory(root: root)
            let result = try await service.refs()
            guard current, !Task.isCancelled else { return }
            repository = service; refs = result.items; refsPartial = result.partial
            refID = refs.first?.id ?? ""
            if let pinned = pendingGraphComparison {
                base = pinned.base; target = pinned.target; request = pinned
                pendingGraphComparison = nil
            } else { target = refs.first?.oid }
        } catch {
            if !Task.isCancelled { issue = error.localizedDescription }
        }
    }

    private func loadCommits() async {
        commits = []; commitID = nil; commitsPartial = false; loadingCommits = false
        guard current, let repository, let ref = selectedRef else { return }
        loadingCommits = true; issue = nil
        defer { if !Task.isCancelled && refID == ref.id { loadingCommits = false } }
        do {
            let result = try await repository.commits(at: ref.oid)
            guard current, !Task.isCancelled, refID == ref.id else { return }
            commits = result.items; commitsPartial = result.partial
            commitID = commits.first?.id
        } catch {
            if !Task.isCancelled && refID == ref.id { issue = error.localizedDescription }
        }
    }

    private func loadComparison() async {
        guard current, let repository, let request else { return }
        loadingComparison = true; issue = nil
        defer { if !Task.isCancelled && self.request == request { loadingComparison = false } }
        do {
            let result = try await repository.compare(base: request.base, target: request.target)
            guard current, !Task.isCancelled, self.request == request else { return }
            comparison = result
            if let first = result.changes.first { changeID = first.id }
        } catch {
            if !Task.isCancelled && self.request == request { issue = error.localizedDescription }
        }
    }

    private func loadDifference() async {
        difference = nil; differenceFor = nil; differenceTicket = nil; loadingDifference = false
        guard current, let repository, let comparison, let change = selectedChange else { return }
        let ticket = request
        loadingDifference = true
        defer { if !Task.isCancelled && request == ticket && changeID == change.id { loadingDifference = false } }
        do {
            let result = try await repository.difference(change, in: comparison)
            guard current, !Task.isCancelled, request == ticket, changeID == change.id else { return }
            difference = result; differenceFor = change.id; differenceTicket = ticket?.id
        } catch {
            if !Task.isCancelled && request == ticket && changeID == change.id {
                difference = ProjectGitHistory.Difference(patch: nil, note: error.localizedDescription)
                differenceFor = change.id; differenceTicket = ticket?.id
            }
        }
    }

    private func prepareExport() {
        guard canExport, let repository, let comparison, let request else { return }
        let ticket = request.id, selection = chosenChanges, ids = selection.map(\.id)
        preparingExport = true; exportIssue = nil; issue = nil; exportNotice = nil
        exportTask = Task { @MainActor in
            defer { preparingExport = false; exportTask = nil }
            do {
                let plan = try await repository.preparePatchExport(selection, in: comparison)
                guard current, !Task.isCancelled, self.request?.id == ticket, chosenPathIDs == ids else {
                    throw ProjectProblem("The selected committed change changed. Prepare a new verified patch.")
                }
                exportTicket = ticket; exportPlan = plan
            } catch { if !Task.isCancelled { issue = error.localizedDescription } }
        }
    }

    private func saveExport(_ plan: ProjectGitHistory.ExportPlan, to url: URL, kind: ProjectGitExportKind) {
        guard current, !savingExport, let repository, let comparison, request?.id == exportTicket,
              exportPlan?.id == plan.id, chosenPathIDs == plan.changes.map(\.id) else {
            exportIssue = "The exact committed selection changed. Close this preview and prepare it again."; return
        }
        savingExport = true; exportIssue = nil
        exportTask = Task { @MainActor in
            defer { savingExport = false; exportTask = nil }
            do {
                try model.libraries?.checkDestination(url)
                let patch = try await repository.revalidatePatchExport(plan, in: comparison)
                guard current, !Task.isCancelled, request?.id == exportTicket, exportPlan?.id == plan.id,
                      chosenPathIDs == plan.changes.map(\.id) else { throw ProjectProblem("The reviewed export changed. Nothing was saved.") }
                try model.libraries?.checkDestination(url)
                if kind == .patch {
                    try patch.writeNew(to: url)
                    exportNotice = "Saved verified patch: " + url.lastPathComponent
                } else {
                    let checkpoint = try ProjectGitReviewCheckpoint.capture(plan.review)
                    try checkpoint.writeNew(to: url)
                    exportNotice = "Saved private review checkpoint: " + url.lastPathComponent
                }
                exportPlan = nil; exportTicket = nil
            } catch { if !Task.isCancelled { exportIssue = error.localizedDescription } }
        }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func prepareReview() {
        guard canReview, let repository, let comparison, let request else { return }
        let ticket = request.id, selection = chosenChanges, ids = selection.map(\.id)
        let existing = model.codeReview.patch?.id
        preparingReview = true; reviewIssue = nil; issue = nil
        reviewTask = Task { @MainActor in
            defer { preparingReview = false; reviewTask = nil }
            do {
                let bundle = try await repository.prepareReviewBundle(selection, in: comparison)
                guard current, !Task.isCancelled, self.request?.id == ticket, chosenPathIDs == ids,
                      model.codeReview.patch?.id == existing, !model.codeReview.loading, !model.codeReview.reviewing else {
                    throw ProjectProblem("The committed selection or Code Review destination changed. Prepare a fresh review.")
                }
                reviewPreview = ReviewPreview(bundle: bundle, ticket: ticket, replaceID: existing)
            } catch { if !Task.isCancelled { issue = error.localizedDescription } }
        }
    }

    private func openReview(_ preview: ReviewPreview) {
        let ids = preview.bundle.changes.map(\.id)
        guard current, !busy, let repository, let comparison, request?.id == preview.ticket,
              reviewPreview?.id == preview.id, chosenPathIDs == ids, model.codeReview.patch?.id == preview.replaceID,
              !model.codeReview.loading, !model.codeReview.reviewing else {
            reviewIssue = "The committed selection or review destination changed. Prepare a new preview."; return
        }
        openingReview = true; reviewIssue = nil
        reviewTask = Task { @MainActor in
            defer { openingReview = false; reviewTask = nil }
            do {
                let fresh = try await repository.prepareReviewBundle(preview.bundle.changes, in: comparison)
                guard current, !Task.isCancelled, self.request?.id == preview.ticket,
                      reviewPreview?.id == preview.id, chosenPathIDs == ids, model.codeReview.patch?.id == preview.replaceID,
                      !model.codeReview.loading, !model.codeReview.reviewing,
                      fresh.base == preview.bundle.base, fresh.target == preview.bundle.target,
                      fresh.patch.text.utf8.elementsEqual(preview.bundle.patch.text.utf8) else {
                    throw ProjectProblem("The exact review or destination changed. Close this preview and prepare it again.")
                }
                let name = "\(fresh.title) · \(fresh.base.prefix(12)) → \(fresh.target.prefix(12))"
                model.codeReview.openLocal(fresh.patch, name: name)
                reviewPreview = nil; dismiss(); navigate(.review)
            } catch { if !Task.isCancelled { reviewIssue = error.localizedDescription } }
        }
    }
}

/// Beginner-facing names for locally captured refs; backend identities and
/// raw report labels are unchanged.
extension ProjectGitHistory.Ref {
    var historyPickerLabel: String {
        if id == "HEAD" { return "Current checkout (HEAD)" }
        if id.hasPrefix("refs/heads/") { return "Local branch · " + title }
        if id.hasPrefix("refs/remotes/") { return "Remote-tracking (local) · " + title }
        if id.hasPrefix("refs/tags/") { return "Tag · " + title }
        return kind + " · " + title
    }
}
