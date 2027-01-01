import Foundation
import SwiftUI

/// A read-only projection of exact-root coding journals and model reports.
/// No commands, replacement contents, raw output, credentials or recorded
/// source snapshots are copied into the dashboard.
enum ProjectTaskBoardFilter: String, CaseIterable {
    case all = "All", attention = "Needs attention", active = "In progress", history = "History"
}

struct ProjectTaskBoardEntry: Identifiable, Equatable {
    enum Kind: String, CaseIterable {
        case guided = "Guided", subagents = "Subagents", batch = "Batch recovery", creation = "File creation"
        var icon: String {
            switch self {
            case .guided: "checklist"
            case .subagents: "person.3"
            case .batch: "square.stack"
            case .creation: "doc.badge.plus"
            }
        }
    }
    struct ID: Hashable {
        let kind: Kind
        let record: UUID
    }
    let id: ID
    let category: ProjectTaskBoardFilter
    let title: String
    let status: String
    let detail: String
    let date: Date
    let paths: [String]
    let evidence: [String]
    let completed: Int?
    let total: Int?

    var actionTitle: String {
        switch id.kind {
        case .guided: "Inspect saved setup…"
        case .subagents: "Inspect saved report…"
        case .batch: "Inspect recovery record…"
        case .creation: "Inspect creation receipt…"
        }
    }
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.category == rhs.category &&
            lhs.title.utf8.elementsEqual(rhs.title.utf8) && lhs.status.utf8.elementsEqual(rhs.status.utf8) &&
            lhs.detail.utf8.elementsEqual(rhs.detail.utf8) && lhs.date == rhs.date &&
            lhs.paths.map { Data($0.utf8) } == rhs.paths.map { Data($0.utf8) } &&
            lhs.evidence.map { Data($0.utf8) } == rhs.evidence.map { Data($0.utf8) } &&
            lhs.completed == rhs.completed && lhs.total == rhs.total
    }
    var progress: Double? {
        guard let completed, let total, total > 0 else { return nil }
        return Double(completed) / Double(total)
    }
    func matches(_ query: String) -> Bool {
        let terms = query.trimmingCharacters(in: .whitespacesAndNewlines).split(whereSeparator: \.isWhitespace)
        return terms.allSatisfy { term in
            ([title, status, detail, id.kind.rawValue] + paths + evidence).contains { $0.localizedStandardContains(term) }
        }
    }
}

struct ProjectTaskBoardSnapshot {
    let entries: [ProjectTaskBoardEntry]
    let route: ProjectSubagentScope?

    init(root: ProjectFolderScope, route: ProjectSubagentScope?, workflows: [CodingWorkflowRecoveryRecord],
         subagents: [ProjectSubagentRecord], batches: [ProjectBatchRecord], creations: [ProjectCreationRecord] = []) {
        // Ensure a caller cannot accidentally display another project route.
        self.route = route?.project == root.identity ? route : nil
        var rows: [ProjectTaskBoardEntry] = []
        for record in workflows where record.rootIdentity == root.identity {
            guard let last = record.events.last, record.valid else { continue }
            let recent = record.events.dropFirst(record.events.lastIndex(where: { $0.step == .repairPrepared }).map { $0 + 1 } ?? 0)
            let successful = recent.filter { [.verificationObserved, .additionalObserved].contains($0.step) && $0.positive }.count
            let expected = 1 + record.checks.count
            let status: String, category: ProjectTaskBoardFilter
            switch record.phase {
            case .active: status = "Recorded active"; category = .active
            case .paused: status = "Paused"; category = .attention
            case .interrupted: status = "Interrupted"; category = .attention
            case .completed:
                if record.terminalKnown && last.positive && successful == expected {
                    status = "Recorded checks passed"; category = .history
                } else if last.failed {
                    status = "Recorded check failed"; category = .attention
                } else {
                    status = "Outcome not fully confirmed"; category = .attention
                }
            }
            let checks = [record.verificationOnly ? "Purpose: verification only" : "Purpose: reviewed repair", "Primary: " + record.runnerName + " / " + record.filter] +
                record.checks.map { "Additional: " + $0.spec.label }
            let steps = recent.suffix(4).map { event in
                event.step.label + (event.status.map { " · exit " + String($0) } ?? "")
            }
            rows.append(.init(id: .init(kind: .guided, record: record.id), category: category,
                              title: record.goal, status: status,
                              detail: (record.verificationOnly ? "Verification only · " : "") + last.step.label, date: record.updated, paths: record.paths + record.protected.map(\.id),
                              evidence: checks + steps, completed: min(successful, expected), total: expected))
        }
        if let route = self.route {
            for record in subagents where record.scope == route && record.valid {
                let category: ProjectTaskBoardFilter = record.phase == .working ? .active
                    : record.completedCount == record.results.count && record.phase == .finished ? .history : .attention
                rows.append(.init(id: .init(kind: .subagents, record: record.id), category: category,
                                  title: record.title, status: record.status,
                                  detail: record.canContinue ? "Exact-source continuation may be available for explicit review" : "Independent model report · historical observations",
                                  date: record.updated, paths: record.paths,
                                  evidence: [record.scope.provider.rawValue + " · " + record.modelName] +
                                    record.results.map { $0.title + " · " + $0.state.rawValue },
                                  completed: record.completedCount, total: record.results.count))
            }
        }
        for record in batches where record.rootIdentity == root.identity && record.valid {
            let status: String
            switch record.state {
            case .applying: status = "Write attempt recorded"
            case .interrupted: status = "Interrupted write"
            case .needsRecovery: status = "Manual recovery needed"
            case .applied: status = "Write checkpoints recorded"
            case .notApplied: status = "Not applied"
            case .rolledBack: status = "Rollback recorded"
            case .undone: status = "Undo recorded"
            case .acknowledged: status = "Recovery acknowledged"
            }
            let category: ProjectTaskBoardFilter = record.state == .applying ? .active :
                record.state.unresolved ? .attention : .history
            rows.append(.init(id: .init(kind: .batch, record: record.id), category: category,
                              title: "Batch edit · \(record.entries.count) \(record.entries.count == 1 ? "file" : "files")",
                              status: status, detail: record.state.unresolved ? "Inspect exact journal evidence before making changes" :
                                "Historical write or recovery record",
                              date: record.created, paths: record.entries.map(\.id),
                              evidence: record.entries.map { entry in
                                  entry.id + " · " + (entry.restored != nil ? "Rollback checkpoint" :
                                    entry.written != nil ? "Write checkpoint" : "No verified write checkpoint")
                              }, completed: nil, total: nil))
        }
        for record in creations where record.rootIdentity == root.identity && record.valid {
            let status: String, category: ProjectTaskBoardFilter
            switch record.state {
            case .preparing: status = "Creation attempt recorded"; category = .active
            case .interrupted: status = "Interrupted creation"; category = .attention
            case .needsInspection: status = "Current file inspection needed"; category = .attention
            case .created: status = "Exact publication recorded"; category = .history
            case .notCreated: status = "Not created"; category = .history
            case .acknowledged: status = "Recovery acknowledged"; category = .history
            }
            rows.append(.init(id: .init(kind: .creation, record: record.id), category: category,
                              title: "New file · " + (ProjectFolderScope.rawPathParts(record.path).last ?? record.path),
                              status: status, detail: record.state.unresolved ? "Inspect the exact recorded destination before retrying" : "Historical creation receipt, not proof of current bytes",
                              date: record.updated, paths: [record.path], evidence: ["Intended source bytes: " + String(record.intendedBytes),
                                record.written != nil ? "Exact publication fingerprint recorded" : "No verified publication fingerprint"], completed: nil, total: nil))
        }
        // Never hand off a visually ambiguous duplicated record if a
        // damaged/competing archive supplied the same exact typed ID twice.
        let counts = Dictionary(grouping: rows, by: \.id).mapValues(\.count)
        entries = rows.filter { counts[$0.id] == 1 }.sorted {
            func rank(_ category: ProjectTaskBoardFilter) -> Int {
                switch category {
                case .attention: 0
                case .active: 1
                case .history, .all: 2
                }
            }
            if rank($0.category) != rank($1.category) { return rank($0.category) < rank($1.category) }
            if $0.date != $1.date { return $0.date > $1.date }
            if $0.id.kind != $1.id.kind { return $0.id.kind.rawValue < $1.id.kind.rawValue }
            return $0.id.record.uuidString < $1.id.record.uuidString
        }
    }

    @MainActor init(model: ChatViewModel, root: ProjectFolderScope) {
        self.init(root: root, route: model.endpoint.map { ProjectSubagentScope(root: root, endpoint: $0) },
                  workflows: model.workflowRecovery.records, subagents: model.subagentHistory.records,
                  batches: model.projectActions.batchRecords + model.projectActions.batchInspectionRecords,
                  creations: model.projectActions.creationRecords + model.projectActions.creationInspectionRecords)
    }

    func rows(query: String, filter: ProjectTaskBoardFilter, kind: ProjectTaskBoardEntry.Kind? = nil) -> [ProjectTaskBoardEntry] {
        entries.filter { row in (filter == .all || filter == row.category) && (kind == nil || row.id.kind == kind) && row.matches(query) }
    }
}

struct ProjectTaskBoardPresentation: Identifiable {
    let id = UUID()
    let root: ProjectFolderScope
    let snapshot: UUID
    let session: String?
    let route: ProjectSubagentScope?
    @MainActor init?(model: ChatViewModel) {
        guard let index = model.coding.index else { return nil }
        root = index.root; snapshot = index.snapshot; session = model.current?.id
        route = model.endpoint.map { ProjectSubagentScope(root: index.root, endpoint: $0) }
    }
    @MainActor func validate(model: ChatViewModel) throws {
        guard model.coding.index?.snapshot == snapshot, model.coding.root == root, model.current?.id == session,
              !model.resetting, !model.changingProvider, !model.branchingChat,
              model.endpoint.map({ ProjectSubagentScope(root: root, endpoint: $0) }) == route else {
            throw ProjectProblem("The project, chat or provider route changed. Reopen the task board.")
        }
    }
}

struct ProjectTaskBoardRequest: Equatable, Identifiable {
    let id = UUID()
    let root: ProjectFolderScope
    let snapshot: UUID
    let session: String?
    let route: ProjectSubagentScope?
    let entry: ProjectTaskBoardEntry

    @MainActor init(entry: ProjectTaskBoardEntry, presentation: ProjectTaskBoardPresentation, model: ChatViewModel) throws {
        try presentation.validate(model: model)
        let current = ProjectTaskBoardSnapshot(model: model, root: presentation.root)
        guard current.entries.contains(entry) else { throw ProjectProblem("This saved record changed. Review the updated row first.") }
        root = presentation.root; snapshot = presentation.snapshot; session = presentation.session
        route = entry.id.kind == .subagents ? current.route : nil
        self.entry = entry
        try validate(model: model)
    }

    @MainActor func validate(model: ChatViewModel) throws {
        guard model.coding.index?.snapshot == snapshot, model.coding.root == root, model.current?.id == session,
              !model.coding.reading, !model.coding.workingSetChecking, !model.resetting, !model.changingProvider, !model.branchingChat,
              !model.projectActions.waiting, !model.projectActions.busy, !model.isGenerating else {
            throw ProjectProblem("Finish current work and reopen the task board before inspecting another setup.")
        }
        let current = ProjectTaskBoardSnapshot(model: model, root: root)
        guard current.entries.contains(entry), entry.id.kind != .subagents || current.route == route else {
            throw ProjectProblem("This saved record or provider route changed. Reopen the task board.")
        }
    }
}

struct ProjectTaskBoardView: View {
    @ObservedObject var model: ChatViewModel
    @ObservedObject var work: CodingWorkspace
    @ObservedObject var actions: ProjectActions
    @ObservedObject var workflows: CodingWorkflowRecovery
    @ObservedObject var subagents: ProjectSubagentHistory
    let presentation: ProjectTaskBoardPresentation
    let open: (ProjectTaskBoardRequest) throws -> Void
    @State private var query = ""
    @State private var filter = ProjectTaskBoardFilter.all
    @State private var kind: ProjectTaskBoardEntry.Kind?
    @State private var selected: ProjectTaskBoardEntry.ID?
    @State private var issue: String?
    @Environment(\.dismiss) private var dismiss

    init(model: ChatViewModel, presentation: ProjectTaskBoardPresentation,
         open: @escaping (ProjectTaskBoardRequest) throws -> Void) {
        self.model = model; self.work = model.coding; self.actions = model.projectActions
        self.workflows = model.workflowRecovery; self.subagents = model.subagentHistory
        self.presentation = presentation; self.open = open
    }
    private var current: Bool { (try? presentation.validate(model: model)) != nil }
    private var snapshot: ProjectTaskBoardSnapshot { ProjectTaskBoardSnapshot(model: model, root: presentation.root) }
    private var canInspect: Bool {
        current && !work.reading && !work.workingSetChecking && !actions.busy && !actions.waiting && !model.isGenerating
    }
    private var rows: [ProjectTaskBoardEntry] { current ? snapshot.rows(query: query, filter: filter, kind: kind) : [] }
    private var selection: ProjectTaskBoardEntry? { rows.first { $0.id == selected } }
    private var archiveIssues: [String] {
        [workflows.issue, subagents.issue, actions.batchJournalIssue, actions.creationJournalIssue].compactMap { $0 }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SheetHeading(icon: "rectangle.grid.1x2", title: "Project task board", detail: presentation.root.url.lastPathComponent)
            Text("Saved Guided tasks, independent Code Subagent reports, edit recovery and file creation receipts in this exact project. These are historical receipts, not proof of the current tree or restored approvals.")
                .font(.callout).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            if current {
                let board = snapshot
                let displayed = board.rows(query: query, filter: filter, kind: kind)
                HStack(spacing: 8) {
                    ForEach(ProjectTaskBoardFilter.allCases, id: \.self) { group in
                        summary(group, count: board.rows(query: "", filter: group).count)
                    }
                }
                HStack(spacing: 9) {
                    TextField("Search goals, paths or recorded status", text: $query).workspaceField()
                        .accessibilityIdentifier("project-task-board-search")
                    Menu {
                        Button("All types") { kind = nil }
                        Divider()
                        ForEach(ProjectTaskBoardEntry.Kind.allCases, id: \.self) { type in
                            Button(type.rawValue) { kind = type }
                        }
                    } label: { Label(kind?.rawValue ?? "All types", systemImage: "line.3.horizontal.decrease.circle") }
                        .menuStyle(.borderlessButton).fixedSize()
                }
                if board.route == nil {
                    Label("Code Subagent reports require their original provider route to be connected.", systemImage: "info.circle")
                        .font(.caption).foregroundStyle(Color.readableSecondary)
                }
                HStack(alignment: .top, spacing: 12) {
                    if displayed.isEmpty {
                        VStack(spacing: 7) {
                            Image(systemName: "rectangle.stack").font(.system(size: 29)).foregroundStyle(Color.readableSecondary)
                            Text(board.entries.isEmpty ? "No saved coding tasks" : "No matching tasks").font(.headline)
                            Text(board.entries.isEmpty ? "Start a Guided task, Code Subagent review, reviewed edit or new-file creation to save the first receipt." :
                                    "Try another filter or search term.")
                                .font(.callout).foregroundStyle(Color.readableSecondary).multilineTextAlignment(.center)
                        }.frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 6) {
                                ForEach(displayed) { row in
                                    Button { selected = row.id; issue = nil } label: { rowView(row) }
                                        .buttonStyle(.plain).accessibilityAddTraits(selected == row.id ? .isSelected : [])
                                }
                            }
                        }.frame(width: 365, alignment: .leading)
                        Divider()
                        if let row = displayed.first(where: { $0.id == selected }) { detail(row) }
                        else {
                            Text("Choose a saved task to inspect its recorded evidence.")
                                .foregroundStyle(Color.readableSecondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableViewCompat(icon: "exclamationmark.triangle", title: "Project changed",
                                             detail: "Reopen the task board in the original project and chat.")
            }
            if let issue { Label(issue, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(Color.warmAccent) }
            ForEach(Array(archiveIssues.enumerated()), id: \.offset) { pair in
                Label(pair.element, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(Color.warmAccent)
                    .lineLimit(2).help(pair.element)
            }
            HStack {
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet))
                Spacer(minLength: 8)
                if let selection {
                    Button(selection.actionTitle) {
                        do {
                            let request = try ProjectTaskBoardRequest(entry: selection, presentation: presentation, model: model)
                            try open(request); dismiss()
                        } catch { issue = error.localizedDescription }
                    }.buttonStyle(ActionStyle(.primary)).disabled(!canInspect)
                        .help(canInspect ? "Open the exact saved record to inspect. Nothing will run." : "Finish current activity first.")
                }
            }
        }
        .padding(22).frame(width: 840, height: 600)
        .onAppear(perform: ensureSelection)
        .onChange(of: rows.map(\.id)) { _ in ensureSelection() }
        .onChange(of: filter) { _ in issue = nil }
        .onChange(of: kind) { _ in issue = nil }
    }
    private func summary(_ group: ProjectTaskBoardFilter, count: Int) -> some View {
        Button { filter = group } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(group.rawValue).font(.caption.weight(.medium)).lineLimit(1)
                    Spacer(minLength: 0)
                    if group == filter { Image(systemName: "checkmark").font(.caption.weight(.semibold)) }
                }
                Text(count.formatted()).font(.system(size: 24, weight: .semibold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(group == .attention && count > 0 ? Color.warmAccent : Color.primary)
            }.padding(10).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                .background(Color.primary.opacity(group == filter ? 0.08 : 0.035), in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(group == filter ? Color.warmAccent.opacity(0.7) :
                    Color.primary.opacity(0.08), lineWidth: 1))
        }.buttonStyle(.plain).accessibilityAddTraits(group == filter ? .isSelected : [])
            .accessibilityLabel("\(group.rawValue), \(count) tasks")
    }

    private func rowView(_ row: ProjectTaskBoardEntry) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: row.id.kind.icon).font(.system(size: 14, weight: .medium))
                .foregroundStyle(row.category == .attention ? Color.warmAccent : Color.warmAccent)
                .frame(width: 28, height: 28)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: row.title).font(.callout.weight(.medium)).lineLimit(2).help(row.title)
                Text(row.status + " · " + row.id.kind.rawValue).font(.caption).foregroundStyle(
                    row.category == .attention ? Color.warmAccent : Color.readableSecondary).lineLimit(1)
                if let progress = row.progress, let completed = row.completed, let total = row.total {
                    HStack(spacing: 7) {
                        ProgressView(value: progress).controlSize(.small)
                        Text("\(completed)/\(total)").font(.caption2.monospacedDigit()).foregroundStyle(Color.readableSecondary)
                    }.accessibilityLabel("\(completed) of \(total) recorded \(row.id.kind == .guided ? "positive checks" : "completed calls")")
                }
            }
            Spacer(minLength: 0)
            Text(row.date.formatted(date: .abbreviated, time: .omitted)).font(.caption2).foregroundStyle(Color.readableSecondary)
        }.padding(8).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            .background(Color.primary.opacity(selected == row.id ? 0.085 : 0.035), in: RoundedRectangle(cornerRadius: 9))
    }
    private func detail(_ row: ProjectTaskBoardEntry) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 11) {
                Text(verbatim: row.title).font(.headline).textSelection(.enabled)
                Label(row.status, systemImage: row.category == .attention ? "exclamationmark.triangle" : row.category == .active ? "clock" : "archivebox")
                    .font(.callout.weight(.medium)).foregroundStyle(row.category == .attention ? Color.warmAccent : Color.readableSecondary)
                Text(row.date.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(Color.readableSecondary)
                Text(verbatim: row.detail).font(.callout)
                if let completed = row.completed, let total = row.total {
                    Label(row.id.kind == .guided ? "\(completed) of \(total) positive verification receipts in the recorded round" :
                            "\(completed) of \(total) model calls completed", systemImage: "chart.bar.xaxis").font(.caption)
                        .foregroundStyle(Color.readableSecondary)
                }
                Divider()
                Text("Recorded evidence").font(.headline)
                ForEach(Array(row.evidence.enumerated()), id: \.offset) { pair in
                    Label(pair.element, systemImage: "circle.fill").font(.caption).symbolVariant(.none)
                        .foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
                }
                Text("Relative paths").font(.headline)
                ForEach(Array(row.paths.enumerated()), id: \.offset) { pair in
                    Label(pair.element, systemImage: "doc.text").font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled).lineLimit(2).help(pair.element)
                }
                Text("Inspect the original record and current file versions before relying on historical results. Opening it will not run any checks, resend model requests, apply edits or grant access.")
                    .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            }.padding(4).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    private func ensureSelection() {
        let visible = rows
        if selected.map({ id in visible.contains { $0.id == id } }) != true { selected = visible.first?.id; issue = nil }
    }
}

private struct ContentUnavailableViewCompat: View {
    let icon: String, title: String, detail: String
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: icon).font(.largeTitle).foregroundStyle(Color.warmAccent)
            Text(title).font(.headline)
            Text(detail).font(.callout).foregroundStyle(Color.readableSecondary)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
