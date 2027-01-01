import AppKit
import SwiftUI

/// Read-only graph explorer. The user explicitly chooses two refs from a
/// bounded local inventory. The service operates on exact full tip IDs and
/// cannot fetch, merge, update refs, stage, or run model/plugin actions.
struct ProjectGitDivergenceView: View {
    @ObservedObject var model: ChatViewModel
    @ObservedObject var work: CodingWorkspace
    let root: ProjectFolderScope
    let inspect: (String, String) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var repository: ProjectGitHistory?
    @State private var refs: [ProjectGitHistory.Ref] = []
    @State private var leftIndex = -1
    @State private var rightIndex = -1
    @State private var refsPartial = false
    @State private var refFilter = ""
    @State private var result: ProjectGitHistory.Divergence?
    @State private var selectedBase: String?
    @State private var loading = false
    @State private var issue: String?
    @State private var stale = false
    @State private var request = UUID()
    @State private var task: Task<Void, Never>?

    private var current: Bool { work.root == root && !model.resetting }
    private var left: ProjectGitHistory.Ref? { refs.indices.contains(leftIndex) ? refs[leftIndex] : nil }
    private var right: ProjectGitHistory.Ref? { refs.indices.contains(rightIndex) ? refs[rightIndex] : nil }
    private var canAnalyze: Bool { current && !loading && left != nil && right != nil && repository != nil }
    private var refSearch: ProjectGitLocalSearchResult<ProjectGitHistory.Ref> {
        ProjectGitLocalSearch.refs(refs, query: refFilter, retaining: Set([leftIndex, rightIndex].filter { refs.indices.contains($0) }))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SheetHeading(icon: "point.3.connected.trianglepath.dotted", title: "Compare branch snapshots", detail: root.url.lastPathComponent)
            HStack {
                Text("Compare exact local branch, tag or remote-tracking tips without fetching or merging. Remote-tracking refs are saved local snapshots, not live server status.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer()
                if loading { ProgressView().controlSize(.small) }
                Button("Refresh local snapshots") { reload() }.buttonStyle(ActionStyle(.quiet)).disabled(loading || !current)
                ProjectGitCompareDoneButton(action: { dismiss() })
            }
            if !current {
                Label("The authorized project changed. Reopen Git history.", systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange)
            } else {
                ProjectGitRefSearchField(query: $refFilter, result: refSearch, partial: refsPartial, loading: loading && refs.isEmpty)
                HStack(alignment: .top, spacing: 12) {
                    picker("Left snapshot", index: $leftIndex, ref: left)
                    ProjectGitCompareSwapButton(enabled: !loading && left != nil && right != nil, action: {
                        let previous = leftIndex; leftIndex = rightIndex; rightIndex = previous
                    })
                    picker("Right snapshot", index: $rightIndex, ref: right)
                }
                if refsPartial {
                    Text("Ref inventory is limited to the first \(ProjectGitHistory.maxRefs) local refs; missing refs are not claimed deleted.")
                        .font(.caption).foregroundStyle(.orange)
                }
                HStack {
                    Text("Compare the exact saved commits above, not a changing branch name.").font(.caption2).foregroundStyle(.secondary)
                    Spacer()
                    if loading { Button("Cancel") { task?.cancel() }.buttonStyle(ActionStyle(.quiet, compact: true)) }
                    Button("Compare local history") { analyze() }.buttonStyle(ActionStyle(.primary)).disabled(!canAnalyze)
                }
                Divider()
                if let result {
                    graph(result)
                } else if loading {
                    Spacer()
                    ProgressView("Reading local ancestry…").frame(maxWidth: .infinity)
                    Spacer()
                } else {
                    Spacer()
                    VStack(spacing: 9) {
                        Image(systemName: "point.3.connected.trianglepath.dotted").font(.system(size: 36)).foregroundStyle(.secondary)
                        Text("Choose two local snapshots").font(.headline)
                        Text("See which commits are unique to each snapshot, whether one includes the other, and their common ancestors. Nothing is merged.")
                            .font(.callout).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity)
                    Spacer()
                }
            }
            if let issue { Label(issue, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange).textSelection(.enabled) }
        }.padding(20)
            .onAppear { if repository == nil { reload() } }
            .onDisappear { task?.cancel(); task = nil }
            .onChange(of: leftIndex) { _ in clearResult() }
            .onChange(of: rightIndex) { _ in clearResult() }
    }

    private func picker(_ title: String, index: Binding<Int>, ref: ProjectGitHistory.Ref?) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.caption.weight(.semibold))
            Picker(title, selection: index) {
                Text("Choose a local snapshot").tag(-1)
                ForEach(refSearch.rows) { row in
                    Text(verbatim: row.value.historyPickerLabel + " · " + row.value.oid.prefix(8) + (row.retainedOutsideSearch ? " · selected (outside filter)" : ""))
                        .tag(row.inventoryIndex)
                }
            }.labelsHidden().disabled(loading || refs.isEmpty)
            Text(verbatim: ref?.oid ?? "Choose a branch or tag").font(.caption2.monospaced()).foregroundStyle(.secondary).textSelection(.enabled).lineLimit(2)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func graph(_ item: ProjectGitHistory.Divergence) -> some View {
        ProjectGitDivergenceResultView(item: item, selectedBase: $selectedBase, loading: loading, stale: stale,
            inspect: { base, target in openComparison(item, base: base, target: target) })
    }

    private func clearResult() {
        if result != nil { result = nil; selectedBase = nil; stale = false; issue = nil }
    }

    private func reload() {
        guard current, !loading else { return }
        clearResult(); issue = nil; loading = true; request = UUID()
        let ticket = request
        task = Task { @MainActor in
            defer { if request == ticket { loading = false; task = nil } }
            do {
                let service = try ProjectGitHistory(root: root)
                let captured = try await service.refs()
                guard current, !Task.isCancelled, request == ticket else { return }
                repository = service; refs = captured.items; refsPartial = captured.partial
                leftIndex = refs.isEmpty ? -1 : 0
                rightIndex = refs.count > 1 ? 1 : leftIndex
            } catch { if !Task.isCancelled, request == ticket { issue = error.localizedDescription; refs = []; repository = nil } }
        }
    }

    private func analyze() {
        guard canAnalyze, let repository, let left, let right else { return }
        let selectedLeft = leftIndex, selectedRight = rightIndex
        request = UUID(); let ticket = request
        loading = true; result = nil; selectedBase = nil; stale = false; issue = nil
        task = Task { @MainActor in
            defer { if request == ticket { loading = false; task = nil } }
            do {
                let graph = try await repository.divergence(left: left, right: right)
                guard current, !Task.isCancelled, request == ticket, leftIndex == selectedLeft, rightIndex == selectedRight else { return }
                result = graph
                selectedBase = graph.mergeBases.count == 1 ? graph.mergeBases.first : nil
            } catch { if !Task.isCancelled, request == ticket { issue = error.localizedDescription } }
        }
    }

    private func openComparison(_ graph: ProjectGitHistory.Divergence, base: String, target: String) {
        guard current, !loading, !stale, let repository, result?.id == graph.id,
              base == graph.left.oid || graph.mergeBases.contains(base),
              [graph.left.oid, graph.right.oid].contains(target) else { return }
        let ticket = request
        loading = true; issue = nil
        task = Task { @MainActor in
            defer { if request == ticket { loading = false; task = nil } }
            do {
                try await repository.revalidateDivergence(graph)
                guard current, !Task.isCancelled, request == ticket, result?.id == graph.id else { return }
                inspect(base, target)
            } catch {
                if !Task.isCancelled, request == ticket {
                    stale = true; issue = error.localizedDescription
                }
            }
        }
    }


}


/// Stateless graph-result presentation shared by the native branch view and
/// the opt-in real backend layout fixture.
struct ProjectGitDivergenceResultView: View {
    let item: ProjectGitHistory.Divergence
    @Binding var selectedBase: String?
    let loading: Bool
    let stale: Bool
    let inspect: (String, String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Label(item.relationship.rawValue, systemImage: "point.3.connected.trianglepath.dotted").font(.headline)
                    Text(item.relationship.detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Text("Pinned from local refs at " + item.captured.formatted(date: .omitted, time: .shortened) + " · counts by commit identity, not patch equivalence.")
                        .font(.caption2).foregroundStyle(.secondary)
                    if stale { Label("Ref freshness check failed. Refresh refs before inspecting files.", systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange) }
                }
                Spacer(minLength: 8)
                Button { copy(item.copySummary) } label: { Label("Copy graph summary", systemImage: "doc.on.doc") }
                    .buttonStyle(ActionStyle(.quiet, compact: true))
                Button("Compare exact tips…") { inspect(item.left.oid, item.right.oid) }
                    .buttonStyle(ActionStyle(.secondary, compact: true)).disabled(loading || stale)
            }.padding(10).background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8))
            HStack {
                ProjectGitCompareSideSummary(side: .left, name: item.left.title, count: item.leftOnlyCount)
                Divider().frame(height: 45)
                ProjectGitCompareSideSummary(side: .right, name: item.right.title, count: item.rightOnlyCount)
            }.padding(10).background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("Best common ancestors · " + item.mergeBases.count.formatted()).font(.caption.weight(.semibold))
                    Spacer()
                    if let selectedBase {
                        Button("Base → left…") { inspect(selectedBase, item.left.oid) }
                            .buttonStyle(ActionStyle(.quiet, compact: true)).disabled(loading || stale)
                        Button("Base → right…") { inspect(selectedBase, item.right.oid) }
                            .buttonStyle(ActionStyle(.secondary, compact: true)).disabled(loading || stale)
                    }
                }
                if item.mergeBases.isEmpty {
                    Text("No common ancestor in the complete local graph.").font(.caption).foregroundStyle(.secondary)
                } else {
                    Picker("Common ancestor", selection: $selectedBase) {
                        Text("Select an exact ancestor").tag(String?.none)
                        ForEach(item.mergeBases, id: \.self) { oid in Text(verbatim: oid).tag(Optional(oid)) }
                    }.labelsHidden().disabled(loading)
                    if item.mergeBases.count > 1 {
                        Text("Several equally valid best common ancestors exist. Choose one explicitly for a read-only file comparison; this does not emulate a merge.")
                            .font(.caption2).foregroundStyle(.orange)
                    }
                }
            }
            HSplitView {
                commitList(item.leftOnly, title: "Unique to left · " + item.left.title, total: item.leftOnlyCount)
                commitList(item.rightOnly, title: "Unique to right · " + item.right.title, total: item.rightOnlyCount)
            }
        }
    }

    private func commitList(_ commits: [ProjectGitHistory.Commit], title: String, total: UInt64) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: title).font(.caption.weight(.semibold)).lineLimit(2).accessibilityAddTraits(.isHeader)
            if total > UInt64(commits.count) {
                Text("Showing \(commits.count) of \(total.formatted()) exact unique commits.").font(.caption2).foregroundStyle(.secondary)
            }
            if commits.isEmpty {
                Text("No unique commits on this side.").font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(commits) { commit in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(verbatim: commit.subject.isEmpty ? "(No subject)" : commit.subject).font(.callout.weight(.medium)).lineLimit(2)
                            Spacer(minLength: 0)
                            Button { copy(commit.id) } label: { Image(systemName: "doc.on.doc") }.buttonStyle(.plain)
                                .help("Copy full commit ID").accessibilityLabel("Copy full commit ID")
                        }
                        Text(verbatim: commit.id).font(.caption2.monospaced()).lineLimit(2).textSelection(.enabled)
                        Text(verbatim: commit.author + " · " + commit.date.formatted(date: .abbreviated, time: .omitted))
                            .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                }.listStyle(.sidebar)
            }
        }.frame(minWidth: 270, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
    }
}
