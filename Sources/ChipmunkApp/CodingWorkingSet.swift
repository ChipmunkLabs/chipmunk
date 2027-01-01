import Foundation
import SwiftUI

/// Prepared candidate names shared by local Code workflows. This is not a
/// snapshot, grant, permission, or model context. Each receiving action still
/// loads fresh source versions through its existing exact-review gate.
struct CodingWorkingSet: Equatable, Sendable {
    static let maxFiles = min(ProjectBatchSelection.maxFiles, ProjectQuestion.maxFiles)
    static let maxBytes = min(ProjectBatchSelection.maxBytes, ProjectQuestion.maxBytes)

    struct Item: Equatable, Identifiable, Sendable {
        let path: String
        /// Source bytes plus relative path, measured on an explicit local read.
        /// nil marks a selected but currently unavailable file. No text is kept.
        let estimatedBytes: Int?
        let measuredSnapshot: UUID?
        var id: String { path }
        var pathKey: Data { CodingExactPath.key(path) }
        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.pathKey == rhs.pathKey && lhs.estimatedBytes == rhs.estimatedBytes && lhs.measuredSnapshot == rhs.measuredSnapshot
        }
    }

    private(set) var root: ProjectFolderScope?
    private(set) var snapshot: UUID?
    private(set) var items: [Item] = []

    var paths: [String] { items.map(\.path) }
    var names: Set<String> { Set(paths) }
    var estimatedBytes: Int { items.compactMap(\.estimatedBytes).reduce(0, +) }
    var unavailableCount: Int { items.filter { $0.estimatedBytes == nil }.count }
    var staleEstimates: Bool { items.contains { $0.estimatedBytes != nil && $0.measuredSnapshot != snapshot } }
    var issue: String? {
        if unavailableCount > 0 {
            return "\(unavailableCount) selected \(unavailableCount == 1 ? "file is" : "files are") unavailable. Remove or refresh before starting a new source task."
        }
        if estimatedBytes > Self.maxBytes { return "Selected files now exceed the 48 KB source-review budget. Remove one or more paths." }
        return nil
    }
    func additionHint(current: Bool, checking: Bool, canModify: Bool) -> String {
        if !current { return "Reopen the working set for the current project index" }
        if checking { return "Checking the chosen source paths…" }
        if items.count >= Self.maxFiles { return "Set is full; remove a path to add another" }
        if staleEstimates { return "Recheck sizes before adding another path" }
        if !canModify { return "Finish current coding work before adding paths" }
        return "Choose a relative file"
    }
    func isCurrent(_ index: ProjectIndex) -> Bool { root == index.root && snapshot == index.snapshot }
    func contains(_ path: String) -> Bool { items.contains { CodingExactPath.same($0.path, path) } }

    /// A fresh index may remove or replace a previously chosen source. Keep
    /// its name visible as unavailable rather than silently omitting it from
    /// a new task. Changing folder identity always clears the old set.
    mutating func reconcile(in index: ProjectIndex) {
        if root != index.root { items.removeAll() }
        root = index.root
        snapshot = index.snapshot
        items = items.map { item in
            guard index.entries.contains(where: { CodingExactPath.same($0.id, item.path) && !$0.missing }),
                  ProjectFolderScope.permitted(item.path) else {
                return Item(path: item.path, estimatedBytes: nil, measuredSnapshot: nil)
            }
            // Refresh changes metadata only. Do not implicitly reopen
            // previous source paths or present an old size as current.
            return item
        }
    }

    mutating func add(_ entry: ProjectEntry, in index: ProjectIndex) throws {
        try validate(index)
        guard index.entries.contains(where: { CodingExactPath.same($0.id, entry.id) && $0 == entry }), !entry.missing, ProjectFolderScope.permitted(entry.id) else {
            throw ProjectProblem("Choose an existing indexed source file in this project.")
        }
        guard !contains(entry.id) else { return }
        guard !items.contains(where: { $0.path == entry.id }) else {
            throw ProjectProblem("These two filenames have different UTF-8 spellings but the same visible name. Remove the first path before preparing the other one.")
        }
        guard !staleEstimates else { throw ProjectProblem("Recheck the previous sizes before adding more files.") }
        guard items.count < Self.maxFiles else { throw ProjectProblem("The working set holds up to five source paths. Remove one first.") }
        let remaining = Self.maxBytes - estimatedBytes - entry.id.utf8.count
        guard remaining > 0 else { throw ProjectProblem("These candidates must fit the 48 KB source-review budget. Remove a path.") }
        let file = try index.root.read(entry.id, byteLimit: remaining)
        let bytes = file.byteCount + file.id.utf8.count
        guard bytes <= Self.maxBytes, estimatedBytes + bytes <= Self.maxBytes else {
            throw ProjectProblem("These candidates must fit the 48 KB source-review budget. Choose a smaller file or remove another path.")
        }
        items.append(Item(path: entry.id, estimatedBytes: bytes, measuredSnapshot: index.snapshot))
    }

    /// Called only after the owner explicitly requested sizes and the
    /// controller validated exact current eligibility. No source is retained.
    /// A failed bounded read leaves all existing estimates unchanged.
    func remeasured(in index: ProjectIndex) throws -> Self {
        try validate(index)
        var result = self
        result.items = []
        for item in items {
            guard let entry = index.entries.first(where: { CodingExactPath.same($0.id, item.path) && !$0.missing }) else {
                result.items.append(.init(path: item.path, estimatedBytes: nil, measuredSnapshot: nil))
                continue
            }
            try result.add(entry, in: index)
        }
        return result
    }

    mutating func invalidateEstimates() {
        items = items.map { .init(path: $0.path, estimatedBytes: $0.estimatedBytes, measuredSnapshot: nil) }
    }

    mutating func remove(_ path: String, in index: ProjectIndex) throws {
        try validate(index)
        items.removeAll { CodingExactPath.same($0.path, path) }
    }

    mutating func clear(in index: ProjectIndex) throws {
        try validate(index)
        items.removeAll()
    }

    func sourceNames(in index: ProjectIndex, current: ProjectEntry?) throws -> Set<String> {
        try validate(index)
        // A prepared set replaces the current-file default instead of
        // quietly adding an unselected active file to the review.
        if !items.isEmpty {
            if let issue { throw ProjectProblem(issue) }
            guard names.count == items.count else { throw ProjectProblem("Review distinct UTF-8 path spellings separately.") }
            guard items.allSatisfy({ item in
                index.entries.contains(where: { CodingExactPath.same($0.id, item.path) && !$0.missing }) && ProjectFolderScope.permitted(item.path)
            }) else { throw ProjectProblem("The working set changed. Refresh and review its paths again.") }
            return names
        }
        guard let current, !current.missing, index.entries.contains(where: { CodingExactPath.same($0.id, current.id) && $0 == current }), ProjectFolderScope.permitted(current.id) else { return [] }
        return [current.id]
    }

    /// Selected rows remain visible before filtered or capped choices, so a
    /// prefilled set can always be inspected/removed in the action sheet.
    static func visibleChoices(index: ProjectIndex, selected: Set<String>, query: String, limit: Int = 150) -> [ProjectEntry] {
        guard limit > 0 else { return [] }
        let candidates = index.entries.lazy.filter { !$0.missing && ProjectFolderScope.permitted($0.id) }
        let selectedKeys = Set(selected.map(CodingExactPath.key))
        let chosen = Array(candidates.filter { selectedKeys.contains(CodingExactPath.key($0.id)) }.prefix(limit))
        let remainder = candidates.filter {
            // Set<String> callers cannot represent canonical-equivalent
            // spellings together. Keep exactly chosen rows visible and
            // never present a different spelling as already selected.
            !selectedKeys.contains(CodingExactPath.key($0.id)) && !selected.contains($0.id) &&
                (query.isEmpty || $0.id.localizedStandardContains(query))
        }
        return chosen + Array(remainder.prefix(max(0, limit - chosen.count)))
    }

    private func validate(_ index: ProjectIndex) throws {
        guard isCurrent(index) else { throw ProjectProblem("The working set belongs to an older project index. Open it again.") }
    }
}

struct CodingWorkingSetPresentation: Identifiable {
    let index: ProjectIndex
    var id: UUID { index.snapshot }
}

struct CodingWorkingSetView: View {
    @ObservedObject var work: CodingWorkspace
    let presentation: CodingWorkingSetPresentation
    let allowModify: () -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var appliedQuery: String?
    @State private var found: CodingQuickOpen.Results?
    @State private var issue: String?
    @State private var addTask: Task<Void, Never>?
    @FocusState private var focused: Bool

    private var index: ProjectIndex { presentation.index }
    private var current: Bool {
        work.index?.snapshot == index.snapshot && work.root == index.root && work.workingSet.isCurrent(index)
    }
    private var state: CodingWorkingSet { current ? work.workingSet : CodingWorkingSet() }
    private var canModify: Bool { current && !work.reading && !work.workingSetChecking && addTask == nil && allowModify() }
    private var choices: [CodingQuickOpen.Hit] {
        guard appliedQuery == query, current else { return [] }
        return (found?.hits ?? []).filter { !$0.entry.missing && !state.contains($0.id) }
    }
    private var canAdd: Bool { canModify && !state.staleEstimates && state.items.count < CodingWorkingSet.maxFiles }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SheetHeading(icon: "tray.2", title: "Working set", detail: index.root.url.lastPathComponent)
            Text("Select paths to prefill new Guided, Ask, Plan, Subagent and multi-file edit tasks. Nothing is sent or approved here. Review the exact source in the chosen task before using it.")
                .foregroundStyle(Color.readableSecondary).font(.callout).fixedSize(horizontal: false, vertical: true)
            HStack {
                Label("\(state.items.count)/\(CodingWorkingSet.maxFiles) files", systemImage: "doc.on.doc")
                    .font(.callout.weight(.medium))
                Text("\(ByteCountFormatter.string(fromByteCount: Int64(state.estimatedBytes), countStyle: .memory)) / 48 KB " + (state.staleEstimates ? "last estimate" : "estimate"))
                    .font(.caption.monospacedDigit()).foregroundStyle(state.estimatedBytes > CodingWorkingSet.maxBytes ? Color.orange : Color.readableSecondary)
                Spacer(minLength: 0)
                if work.workingSetChecking { ProgressView().controlSize(.small).help("Checking current selected path and bounded bytes") }
                Button("Add current") {
                    if let current = work.entry { add(current) }
                }.buttonStyle(ActionStyle(.secondary, compact: true))
                    .disabled(!canAdd || work.entry == nil || work.entry?.missing == true || state.contains(work.entry?.id ?? ""))
                Button("Recheck sizes") { recheck() }
                    .buttonStyle(ActionStyle(.secondary, compact: true))
                    .disabled(!canModify || state.items.isEmpty)
                    .help("Explicitly revalidate and reread only selected paths within 48 KB. Nothing is sent.")
                    .accessibilityIdentifier("coding-working-set-recheck")
                Button("Clear set", action: clear).buttonStyle(ActionStyle(.quiet, compact: true))
                    .disabled(!canModify || state.items.isEmpty)
            }
            if !current {
                Label("The project index changed. Close and reopen the working set.", systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange)
            } else if let warning = state.issue {
                Label(warning, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if current, state.staleEstimates {
                Label("Sizes are from an older index. Recheck sizes before adding files, or start a fresh task review that reads only these selected paths.", systemImage: "clock.arrow.circlepath")
                    .font(.caption).foregroundStyle(Color.warmAccent).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack(alignment: .top, spacing: 14) {
                selectedColumn.frame(width: 290)
                Divider()
                candidateColumn
            }.frame(maxHeight: .infinity)
            if let issue { Text(verbatim: issue).font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            Divider()
            HStack {
                Text("Local names only · clears when the project changes or closes").font(.caption)
                    .foregroundStyle(Color.readableSecondary)
                Spacer()
                Button("Done") { addTask?.cancel(); dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.primary))
            }
        }.padding(20).frame(width: 720, height: 530)
            .background(WorkspaceBackground()).onAppear { focused = true }
            .task(id: query) { await search(query) }
            .onDisappear { addTask?.cancel() }
    }

    private var selectedColumn: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Selected paths").font(.callout.weight(.semibold))
            if state.items.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "tray").font(.title2).foregroundStyle(Color.readableSecondary)
                    Text("No prepared files").font(.callout.weight(.medium))
                    Text("Add from the index or the current file.").font(.caption).foregroundStyle(Color.readableSecondary)
                        .multilineTextAlignment(.center)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(state.items, id: \.pathKey) { item in
                            HStack(alignment: .top, spacing: 7) {
                                Image(systemName: item.estimatedBytes == nil ? "exclamationmark.triangle" : "doc.text")
                                    .foregroundStyle(item.estimatedBytes == nil ? Color.orange : Color.readableSecondary)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(verbatim: (item.path as NSString).lastPathComponent).font(.callout.weight(.medium))
                                        .lineLimit(1).truncationMode(.middle)
                                    Text(verbatim: item.path).font(.caption2.monospaced()).foregroundStyle(Color.readableSecondary)
                                        .lineLimit(1).truncationMode(.middle)
                                    if let bytes = item.estimatedBytes {
                                        Text(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .memory) + (item.measuredSnapshot != index.snapshot ? " · last checked" : ""))
                                            .font(.caption2).foregroundStyle(Color.readableSecondary)
                                    } else { Text("Unavailable — refresh or remove").font(.caption2).foregroundStyle(.orange) }
                                }
                                Spacer(minLength: 1)
                                Button { remove(item.path) } label: { Image(systemName: "xmark.circle").frame(width: 25, height: 24) }
                                    .buttonStyle(WorkspaceButtonStyle()).disabled(!canModify)
                                    .accessibilityLabel("Remove " + item.path)
                            }.padding(7).frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 7))
                        }
                    }
                }
            }
        }.frame(maxHeight: .infinity, alignment: .topLeading)
    }

    private var candidateColumn: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Find indexed files to add", text: $query).workspaceField().focused($focused)
                .accessibilityIdentifier("coding-working-set-query")
            Text(state.additionHint(current: current, checking: work.workingSetChecking || addTask != nil, canModify: canModify))
                .font(.caption).foregroundStyle(Color.readableSecondary)
            if choices.isEmpty {
                VStack(spacing: 5) {
                    if appliedQuery != query { ProgressView().controlSize(.small) }
                    else { Image(systemName: "magnifyingglass").font(.title2).foregroundStyle(Color.readableSecondary) }
                    Text(appliedQuery == query ? "No other matching files" : "Filtering paths…").font(.callout)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 3) {
                        ForEach(choices, id: \.pathKey) { hit in
                            Button { add(hit.entry) } label: {
                                HStack(spacing: 7) {
                                    Image(systemName: "plus.circle").foregroundStyle(Color.warmAccent)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(verbatim: hit.entry.name).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                                        Text(verbatim: hit.id).font(.caption2.monospaced()).foregroundStyle(Color.readableSecondary)
                                            .lineLimit(1).truncationMode(.middle)
                                    }
                                    Spacer(minLength: 1)
                                }.padding(6).contentShape(Rectangle())
                            }.buttonStyle(WorkspaceButtonStyle()).disabled(!canAdd)
                                .accessibilityLabel("Add " + hit.id).help(hit.id)
                        }
                    }
                }
            }
        }
    }

    private func search(_ input: String) async {
        guard current else { return }
        issue = nil
        let index = presentation.index
        let recent = work.navigation.recentPaths, path = work.entry?.id
        let worker = Task.detached(priority: .userInitiated) {
            let query = try CodingQuickOpen.Query(input)
            guard query.line == nil else { throw ProjectProblem("A working set contains file paths, not line locations.") }
            return try CodingQuickOpen.search(input, index: index, recentPaths: recent, currentPath: path, changedOnly: false)
        }
        do {
            let matches = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
            guard current, !Task.isCancelled, input == query else { return }
            found = matches; appliedQuery = input
        } catch {
            guard current, !Task.isCancelled, input == query else { return }
            found = nil; appliedQuery = input; issue = error.localizedDescription
        }
    }

    private func recheck() {
        guard canModify, !state.items.isEmpty else { return }
        addTask = Task { @MainActor in
            defer { addTask = nil }
            do { try await work.recheckWorkingSetSizes(snapshot: index.snapshot); issue = nil }
            catch { if !Task.isCancelled { issue = error.localizedDescription } }
        }
    }

    private func add(_ entry: ProjectEntry) {
        guard canAdd else { return }
        addTask = Task { @MainActor in
            defer { addTask = nil }
            do { try await work.addWorkingPath(entry, snapshot: index.snapshot); issue = nil }
            catch { if !Task.isCancelled { issue = error.localizedDescription } }
        }
    }
    private func remove(_ path: String) {
        guard canModify else { return }
        do { try work.removeWorkingPath(path, snapshot: index.snapshot); issue = nil }
        catch { issue = error.localizedDescription }
    }
    private func clear() {
        guard canModify else { return }
        do { try work.clearWorkingSet(snapshot: index.snapshot); issue = nil }
        catch { issue = error.localizedDescription }
    }
}
