import Foundation
import SwiftUI

/// An owner-editable setup, never an edit proposal or permission transfer.
/// Re-evaluating the exact source excerpts on handoff protects against stale
/// or manually altered historical location metadata.
struct ProjectSubagentHandoffContext: Identifiable {
    struct Finding: Identifiable {
        struct ID: Hashable { let receipt: UUID; let finding: Int }
        let id: ID
        let role: ProjectSubagentRole
        let value: ProjectSubagentLocatedFinding
        let path: String
        let label: String
    }

    let id = UUID()
    let root: ProjectFolderScope
    let source: UUID
    let brief: String
    let files: [ProjectFile]
    let findings: [Finding]

    @MainActor
    init(review: ProjectSubagentReview, index: ProjectIndex) throws {
        guard review.hasReport, review.completedCount > 0,
              review.plan.request.root == index.root,
              review.plan.request.source == index.snapshot else {
            throw ProjectProblem("A completed review and its unchanged project index are required.")
        }
        try review.plan.validateSources()
        self.init(request: review.plan.request, results: review.results, format: review.plan.format)
    }

    init(record: ProjectSubagentRecord, scope: ProjectSubagentScope, index: ProjectIndex) throws {
        guard record.valid, record.phase != .working, record.completedCount > 0,
              record.scope == scope, scope.project == index.root.identity,
              let originalReceipts = record.sourceReceipts else {
            throw ProjectProblem("The report is incomplete or does not contain original exact-source receipts. Start a fresh Guided task instead.")
        }
        let request = try ProjectQuestion(question: record.brief, names: Set(record.paths), index: index)
        guard request.files.map(ProjectSubagentSourceReceipt.init) == originalReceipts else {
            throw ProjectProblem("Original reviewed source changed. Start a new review before using prior findings.")
        }
        self.init(request: request, results: record.results, format: record.reviewFormat ?? .narrative)
    }

    private init(request: ProjectQuestion, results: [ProjectSubagentResult], format: ProjectSubagentReviewFormat) {
        root = request.root; source = request.source; brief = request.question; files = request.files
        let paths = request.files.map(\.id)
        findings = format == .sourceLocated ? results.flatMap { result -> [Finding] in
            guard let role = result.role, result.state == .complete else { return [] }
            let fresh = ProjectSubagentEvidencePacket.evaluate(result.text, files: request.files)
            // Only exact uniquely located quotes are eligible for handoff.
            // Unsupported claims remain visible in the actual report.
            return fresh.findings.compactMap { value in
                guard value.location.matched, paths.indices.contains(value.claim.file - 1) else { return nil }
                return .init(id: .init(receipt: result.id, finding: value.id), role: role,
                             value: value, path: paths[value.claim.file - 1], label: value.locationLabel(paths: paths))
            }
        } : []
    }

    func paths(for selected: Set<Finding.ID>) throws -> Set<String> {
        guard selected.isSubset(of: Set(findings.map(\.id))) else {
            throw ProjectProblem("Select only the source-located findings in this reviewed report.")
        }
        return Set(findings.filter { selected.contains($0.id) }.map(\.path))
    }

    /// Explicit button action only. Show this as an editable draft to the
    /// owner; no model is contacted, and no commands or quote excerpts are
    /// automatically forwarded. The findings are model suggestions.
    func suggestedGoal(for selected: Set<Finding.ID>) throws -> String {
        _ = try paths(for: selected)
        guard !selected.isEmpty else { return brief }
        let bullets = findings.filter { selected.contains($0.id) }.map {
            "- \($0.role.rawValue), \($0.path): \($0.value.claim.title)\n  Suggestion: \($0.value.claim.detail)" + ($0.value.claim.check.isEmpty ? "" : "\n  Suggested verification (not run): " + $0.value.claim.check)
        }.joined(separator: "\n")
        let text = brief + "\n\nModel suggestions selected for owner review (not verified correctness):\n" + bullets
        if text.utf8.count <= 4096 { return text }
        let suffix = "\n[Suggested excerpt truncated; edit this goal before continuing.]"
        let shortest = String(decoding: text.utf8.prefix(4096 - suffix.utf8.count - 3), as: UTF8.self)
        return shortest + suffix
    }

    func handoff(goal: String, names: Set<String>, selected: Set<Finding.ID>, index: ProjectIndex) throws -> ProjectCodePlanHandoff {
        guard index.root == root, index.snapshot == source,
              (1...ProjectBatchSelection.maxFiles).contains(names.count),
              names.isSubset(of: Set(files.map(\.id))),
              try paths(for: selected).isSubset(of: names) else {
            throw ProjectProblem("Choose one to five reviewed sources including every selected finding's file. Refresh if the project changed.")
        }
        // Validate *all* originally reviewed files, not just the selected
        // edit sources, because model findings might depend on the others.
        for file in files {
            guard try root.read(file.id).sameVersion(as: file) else {
                throw ProjectProblem("A source from the original review changed. Start a fresh review: " + file.id)
            }
        }
        let proposal = ProjectCodePlanHandoff(goal: goal.trimmingCharacters(in: .whitespacesAndNewlines), root: root,
            indexID: source, sources: files.enumerated().compactMap { pair in
                names.contains(pair.element.id) ? .init(id: pair.offset + 1, file: pair.element) : nil
            })
        try proposal.validate(in: index)
        return proposal
    }
}

struct ProjectSubagentHandoffView: View {
    let context: ProjectSubagentHandoffContext
    let currentIndex: @MainActor () -> ProjectIndex?
    let openGuided: (ProjectCodePlanHandoff) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var goal = ""
    @State private var names: Set<String> = []
    @State private var selected: Set<ProjectSubagentHandoffContext.Finding.ID> = []
    @State private var issue: String?
    @State private var eligibilityTask: Task<Void, Never>?

    private var requiredPaths: Set<String> { (try? context.paths(for: selected)) ?? [] }
    private var canCreate: Bool {
        !names.isEmpty && names.count <= ProjectBatchSelection.maxFiles &&
            requiredPaths.isSubset(of: names) && !goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            goal.utf8.count <= 4096 && currentIndex()?.snapshot == context.source
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SheetHeading(icon: "arrow.turn.down.right", title: "Prepare a fresh Guided task",
                         detail: "No previous approvals transfer")
            Text("Filter to one to five previously reviewed files, select any source-located model suggestions and edit the goal. A matching excerpt confirms location only. You will separately choose and approve the baseline, exact edits and checks.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if context.findings.isEmpty {
                Label("No uniquely located structured findings. You can still prepare a fresh task from your own goal.", systemImage: "info.circle")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Source-located findings · model advice only").font(.headline)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(context.findings) { item in
                            VStack(alignment: .leading, spacing: 4) {
                                Toggle(isOn: Binding(get: { selected.contains(item.id) }, set: { enabled in
                                    if enabled {
                                        guard names.contains(item.path) || names.count < ProjectBatchSelection.maxFiles else {
                                            issue = "Deselect an unrelated source first to fit this finding's file."; return
                                        }
                                        names.insert(item.path); selected.insert(item.id)
                                    } else { selected.remove(item.id) }
                                })) {
                                    Text(verbatim: item.value.claim.title).font(.callout.weight(.medium))
                                }
                                Text(verbatim: item.role.rawValue + " · " + item.label)
                                    .font(.caption).foregroundStyle(.secondary)
                                Text(verbatim: item.value.claim.detail).font(.caption).textSelection(.enabled)
                                DisclosureGroup("Exact located excerpt") {
                                    Text(verbatim: item.value.claim.quote).font(.system(.caption, design: .monospaced))
                                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                                    if !item.value.claim.check.isEmpty {
                                        Text("Suggested check (not run): " + item.value.claim.check).font(.caption)
                                    }
                                }.font(.caption)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }.frame(minHeight: 70, maxHeight: 185)
                Button("Use selected suggestions in editable goal") {
                    do { goal = try context.suggestedGoal(for: selected); issue = nil }
                    catch { issue = error.localizedDescription }
                }.buttonStyle(ActionStyle(.quiet, compact: true)).disabled(selected.isEmpty)
            }
            Text("Goal (review and edit)").font(.headline)
            TextEditor(text: $goal).font(.system(.callout, design: .monospaced))
                .scrollContentBackground(.hidden).frame(minHeight: 98).padding(8)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
            Text("Previously reviewed edit sources").font(.headline)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(context.files) { file in
                        Toggle(isOn: Binding(get: { names.contains(file.id) }, set: { flag in
                            if flag { names.insert(file.id) }
                            else if !requiredPaths.contains(file.id) { names.remove(file.id) }
                        })) { Text(verbatim: file.id).lineLimit(1).truncationMode(.middle).help(file.id) }
                            .disabled(requiredPaths.contains(file.id) || (!names.contains(file.id) && names.count >= ProjectBatchSelection.maxFiles))
                    }
                }
            }.frame(maxHeight: 120)
            Text("\(names.count) of \(ProjectBatchSelection.maxFiles) editable source files · \(goal.utf8.count) of 4096 goal bytes")
                .font(.caption).foregroundStyle(.secondary)
            if let issue { Text(issue).foregroundStyle(.orange).font(.callout) }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet))
                Spacer()
                if eligibilityTask != nil { ProgressView().controlSize(.small) }
                Button("Create fresh Guided setup") { prepareGuided() }
                    .buttonStyle(ActionStyle(.primary)).disabled(!canCreate || eligibilityTask != nil)
            }
        }.padding(22).frame(width: 680, height: context.findings.isEmpty ? 500 : 690)
            .onAppear { goal = context.brief; names = Set(context.files.prefix(ProjectBatchSelection.maxFiles).map(\.id)) }
            .onDisappear { eligibilityTask?.cancel() }
    }

    private func prepareGuided() {
        guard canCreate, eligibilityTask == nil else { return }
        do {
            guard let index = currentIndex(), index.root == context.root, index.snapshot == context.source else { throw ProjectProblem("Refresh the exact reviewed indexed project first.") }
            let reviewedGoal = goal, reviewedNames = names, reviewedFindings = selected
            let authority = try ProjectSubagentSourceAuthority(index: index, names: Set(context.files.map(\.id)))
            eligibilityTask = Task { @MainActor in
                defer { eligibilityTask = nil }
                do {
                    try await authority.validate()
                    try Task.checkCancellation()
                    guard let current = currentIndex(), current.snapshot == index.snapshot, current.root == index.root,
                          goal.utf8.elementsEqual(reviewedGoal.utf8), names == reviewedNames, selected == reviewedFindings else {
                        throw ProjectProblem("The reviewed Guided source or goal selection changed. Review it again.")
                    }
                    let handoff = try context.handoff(goal: reviewedGoal, names: reviewedNames, selected: reviewedFindings, index: current)
                    try openGuided(handoff); dismiss()
                } catch is CancellationError { }
                catch { issue = error.localizedDescription }
            }
        } catch { issue = error.localizedDescription }
    }
}
