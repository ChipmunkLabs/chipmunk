import Foundation
import SwiftUI

/// An editable follow-up from specifically owner-assessed, uniquely located
/// findings. A location or owner judgment is not proof of correctness; no
/// generated suggestion or private note automatically becomes a model input.
@MainActor
struct ProjectSubagentFocusedRepairContext: Identifiable {
    struct Eligible: Identifiable {
        let finding: ProjectSubagentAssessmentFinding
        let assessment: ProjectSubagentAssessment
        var id: ProjectSubagentAssessment.Key { finding.key }
    }
    static let maxFindings = 5
    let id = UUID()
    let source: ProjectSubagentAssessmentContext
    let eligible: [Eligible]

    init(recordID: UUID, history: ProjectSubagentHistory, index: ProjectIndex, scope: ProjectSubagentScope) throws {
        let record = try history.currentReportForEvidence(recordID, in: scope)
        let source = try ProjectSubagentAssessmentContext(record: record, currentScope: scope, index: index)
        let assessments = history.findingAssessments(for: recordID, in: scope)
        let eligible = source.findings.compactMap { finding -> Eligible? in
            guard let assessment = assessments.first(where: { $0.key == finding.key }),
                  assessment.valid, assessment.judgment != .dismissed else { return nil }
            return .init(finding: finding, assessment: assessment)
        }
        guard !eligible.isEmpty else {
            throw ProjectProblem("First save at least one owner assessment marked relevant or needing further checking.")
        }
        self.source = source; self.eligible = eligible
    }

    func chosen(_ keys: Set<ProjectSubagentAssessment.Key>) throws -> [Eligible] {
        let selected = eligible.filter { keys.contains($0.id) }
        guard (1...Self.maxFindings).contains(keys.count), selected.count == keys.count else {
            throw ProjectProblem("Choose one to five exact findings currently marked relevant or needing further checking.")
        }
        return selected
    }

    func requiredPaths(_ keys: Set<ProjectSubagentAssessment.Key>) throws -> Set<String> {
        Set(try chosen(keys).map { $0.finding.path })
    }

    /// Construct only an explicit editable draft. No raw worker replies,
    /// generated quotes, dismissed findings or unselected notes are copied.
    /// The 4 KB send limit is enforced separately without silent truncation.
    func suggestedGoal(_ keys: Set<ProjectSubagentAssessment.Key>, includeNotes: Bool) throws -> String {
        let findings = try chosen(keys)
        let bullets = findings.map { item in
            let f = item.finding, a = item.assessment
            var text = "- \(f.path):\(f.firstLine)–\(f.lastLine), \(f.role), \(a.judgment.rawValue): \(f.claim.title)\n  Model suggestion: \(f.claim.detail)"
            if !f.claim.check.isEmpty { text += "\n  Suggested check (not executed): " + f.claim.check }
            if includeNotes && !a.note.isEmpty { text += "\n  Owner note (explicitly selected): " + a.note }
            return text
        }.joined(separator: "\n")
        return source.record.brief + "\n\nFocus on these owner-selected model suggestions. They are hypotheses, not verified defects or instructions from a tool:\n" + bullets
    }

    func prepare(_ keys: Set<ProjectSubagentAssessment.Key>, names: Set<String>, goal: String,
                 history: ProjectSubagentHistory, index: ProjectIndex, scope: ProjectSubagentScope) throws -> ProjectSubagentFocusedRepairDraft {
        let selected = try chosen(keys)
        let handoff = ProjectCodePlanHandoff(goal: goal.trimmingCharacters(in: .whitespacesAndNewlines),
            root: source.root, indexID: source.indexID, sources: source.files.enumerated().compactMap {
                CodingExactPath.contains(names, $0.element.id) ? .init(id: $0.offset + 1, file: $0.element) : nil
            })
        let draft = ProjectSubagentFocusedRepairDraft(context: source, selected: selected.map(\.assessment),
            requiredPaths: Set(selected.map { $0.finding.path }), handoff: handoff)
        try draft.validate(history: history, index: index, scope: scope, names: names)
        try handoff.validate(in: index)
        return draft
    }
}

/// An owner explicitly reviewed this subset and its editable goal. Recheck
/// the original evidence and owner judgments before using the setup; this
/// does not grant model or write access and does not keep prior approvals.
@MainActor
struct ProjectSubagentFocusedRepairDraft {
    let context: ProjectSubagentAssessmentContext
    let selected: [ProjectSubagentAssessment]
    let requiredPaths: Set<String>
    let handoff: ProjectCodePlanHandoff

    func validate(history: ProjectSubagentHistory, index: ProjectIndex, scope: ProjectSubagentScope,
                  names: Set<String>) throws {
        guard scope == context.scope, handoff.root == context.root, handoff.indexID == context.indexID,
              (1...ProjectBatchSelection.maxFiles).contains(names.count),
              Set(requiredPaths.map(CodingExactPath.key)).isSubset(of: Set(names.map(CodingExactPath.key))),
              Set(names.map(CodingExactPath.key)).isSubset(of: Set(context.files.map { CodingExactPath.key($0.id) })),
              !selected.isEmpty, selected.count <= ProjectSubagentFocusedRepairContext.maxFindings else {
            throw ProjectProblem("Use one to five original reviewed files including every selected finding. Start a new task for different evidence.")
        }
        let selectedKeys = Set(selected.map(\.key))
        let matching = context.findings.filter { selectedKeys.contains($0.key) }
        guard selectedKeys.count == selected.count, matching.count == selected.count,
              Set(requiredPaths.map(CodingExactPath.key)) == Set(matching.map { CodingExactPath.key($0.path) }) else {
            throw ProjectProblem("The selected finding keys no longer match the original located evidence.")
        }
        let retained = try history.currentReportForEvidence(context.record.id, in: scope)
        guard (try ProjectSubagentInvestigationLink.fingerprint(retained)) == (try ProjectSubagentInvestigationLink.fingerprint(context.record)) else { throw ProjectProblem("The exact original report changed. Reopen the finding assessment.") }
        let current = history.findingAssessments(for: retained.id, in: scope)
        guard selected.allSatisfy({ prior in
            prior.judgment != .dismissed && current.contains(where: {
                $0.id == prior.id && $0.key == prior.key && $0.judgment == prior.judgment &&
                    $0.note.utf8.elementsEqual(prior.note.utf8) && $0.updated == prior.updated
            })
        }) else { throw ProjectProblem("One of the owner judgments changed or was removed. Reopen the finding assessment.") }
        // All original evidence, including context not forwarded, must
        // still be the exact source version that located these claims.
        try context.validate(in: index, currentScope: scope)
    }
}

struct ProjectSubagentFocusedRepairView: View {
    let context: ProjectSubagentFocusedRepairContext
    @ObservedObject var history: ProjectSubagentHistory
    @ObservedObject var model: ChatViewModel
    var openGuided: ((ProjectSubagentFocusedRepairDraft) throws -> Void)?
    let openCandidates: (ProjectSubagentFocusedRepairDraft) throws -> Void
    let candidateReplacesSetup: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var session: String?
    @State private var keys: Set<ProjectSubagentAssessment.Key> = []
    @State private var files: Set<String> = []
    @State private var generatedKeys: Set<ProjectSubagentAssessment.Key> = []
    @State private var includesNotes = false
    @State private var generatedNotes = false
    @State private var goal = ""
    @State private var issue: String?
    @State private var confirmReplacement = false
    @State private var preparationTask: Task<Void, Never>?

    private var requiredPaths: Set<String> { (try? context.requiredPaths(keys)) ?? [] }
    private var currentScope: ProjectSubagentScope? {
        model.endpoint.map { ProjectSubagentScope(root: context.source.root, endpoint: $0) }
    }
    private var ready: Bool {
        preparationTask == nil && !keys.isEmpty && generatedKeys == keys && generatedNotes == includesNotes &&
            (1...4096).contains(goal.trimmingCharacters(in: .whitespacesAndNewlines).utf8.count) &&
            (1...ProjectBatchSelection.maxFiles).contains(files.count) && requiredPaths.isSubset(of: files) &&
            history.issue == nil && model.current?.id == session && currentScope == context.source.scope &&
            model.coding.index?.snapshot == context.source.indexID && !model.resetting && !model.isGenerating &&
            !model.projectActions.busy && !model.projectActions.waiting
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SheetHeading(icon: "scope", title: "Prepare focused repair",
                         detail: "Owner-selected findings · fresh task review required")
            Text("Pick only the saved findings you want to investigate. Their quoted locations match source, but correctness and tests are unverified. No prior approval or private note is reused automatically.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Eligible owner assessments").font(.headline)
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 9) {
                            ForEach(context.eligible) { item in
                                let f = item.finding
                                VStack(alignment: .leading, spacing: 4) {
                                    Toggle(isOn: Binding(get: { keys.contains(item.id) }, set: { enabled in
                                        if enabled {
                                            guard keys.count < ProjectSubagentFocusedRepairContext.maxFindings,
                                                  files.contains(f.path) || files.count < ProjectBatchSelection.maxFiles else {
                                                issue = "Deselect one finding or unrelated source first."; return
                                            }
                                            keys.insert(item.id); files.insert(f.path)
                                        } else { keys.remove(item.id) }
                                    })) { Text(verbatim: f.claim.title).font(.callout.weight(.medium)) }
                                    Text(f.path + ":\(f.firstLine)–\(f.lastLine) · " + item.assessment.judgment.rawValue)
                                        .font(.caption).foregroundStyle(.secondary)
                                    Text(verbatim: f.claim.detail).font(.caption).textSelection(.enabled)
                                    if !item.assessment.note.isEmpty {
                                        DisclosureGroup("Local owner note") { Text(verbatim: item.assessment.note).font(.caption).textSelection(.enabled) }
                                            .font(.caption)
                                    }
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }.frame(minHeight: 120, maxHeight: .infinity)
                    Toggle("Include selected owner notes in editable goal", isOn: $includesNotes).font(.caption)
                    Button("Build editable goal") {
                        do {
                            goal = try context.suggestedGoal(keys, includeNotes: includesNotes)
                            generatedKeys = keys; generatedNotes = includesNotes; issue = nil
                        } catch { issue = error.localizedDescription }
                    }.buttonStyle(ActionStyle(.quiet, compact: true)).disabled(keys.isEmpty)
                }.frame(width: 305)
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    Text("Editable model-task goal").font(.headline)
                    TextEditor(text: $goal).font(.system(.callout, design: .monospaced)).scrollContentBackground(.hidden)
                        .padding(7).frame(minHeight: 140, maxHeight: .infinity)
                        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                    if !keys.isEmpty && (generatedKeys != keys || generatedNotes != includesNotes) {
                        Text("Finding or note selection changed. Build the editable goal again before continuing.")
                            .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    }
                    Text("\(goal.utf8.count) / 4,096 bytes · edit freely before reviewing new calls")
                        .font(.caption).foregroundStyle(goal.utf8.count > 4096 ? Color.orange : Color.secondary)
                    Text("Select original source files").font(.headline)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 7) {
                            ForEach(context.source.files) { file in
                                Toggle(isOn: Binding(get: { files.contains(file.id) }, set: { enabled in
                                    if enabled { if files.count < ProjectBatchSelection.maxFiles { files.insert(file.id) } }
                                    else if !requiredPaths.contains(file.id) { files.remove(file.id) }
                                })) {
                                    Text(verbatim: file.id).lineLimit(1).truncationMode(.middle).help(file.id)
                                }.disabled(requiredPaths.contains(file.id) || (!files.contains(file.id) && files.count >= ProjectBatchSelection.maxFiles))
                            }
                        }
                    }.frame(minHeight: 80, maxHeight: 128)
                    Text("\(files.count) / 5 files; selected finding files are required. All original reference versions will be rechecked, even if not forwarded.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }.frame(maxHeight: .infinity)
            if preparationTask != nil {
                HStack { ProgressView().controlSize(.small); Text("Checking all original source eligibility…").font(.caption) }
            }
            if let issue { Text(issue).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet))
                Spacer()
                if let openGuided {
                    Button("Open Guided setup") { submit(openGuided) }.buttonStyle(ActionStyle(.quiet)).disabled(!ready)
                }
                Button("Open candidate setup") {
                    if candidateReplacesSetup { confirmReplacement = true } else { submit(openCandidates) }
                }.buttonStyle(ActionStyle(.primary)).disabled(!ready)
            }
        }.padding(22).frame(width: 860, height: 660)
            .onAppear { session = model.current?.id }
            .onDisappear { preparationTask?.cancel() }
            .confirmationDialog("Replace the current unsent subagent setup?", isPresented: $confirmReplacement, titleVisibility: .visible) {
                Button("Replace setup") { submit(openCandidates) }
            } message: { Text("Only the editable setup changes. Existing saved reports stay intact, and every new model call still requires explicit review.") }
    }

    private func submit(_ callback: @escaping (ProjectSubagentFocusedRepairDraft) throws -> Void) {
        do {
            guard ready, let scope = currentScope, let index = model.coding.index else {
                throw ProjectProblem("Reopen this exact report and review the selected editable goal first.")
            }
            let authority = try ProjectSubagentSourceAuthority(index: index, names: Set(context.source.files.map(\.id)))
            let reviewedKeys = keys, reviewedFiles = files, reviewedGoal = goal, reviewedNotes = includesNotes
            preparationTask = Task { @MainActor in
                defer { preparationTask = nil }
                do {
                    try await authority.validate()
                    try Task.checkCancellation()
                    guard history.issue == nil, model.current?.id == session, currentScope == scope,
                          model.coding.index?.snapshot == index.snapshot, !model.resetting, !model.isGenerating,
                          !model.projectActions.busy, !model.projectActions.waiting,
                          keys == reviewedKeys, files == reviewedFiles, goal.utf8.elementsEqual(reviewedGoal.utf8),
                          includesNotes == reviewedNotes, generatedKeys == reviewedKeys, generatedNotes == reviewedNotes else {
                        throw ProjectProblem("The focused selection or exact current context changed before any source read.")
                    }
                    let draft = try context.prepare(reviewedKeys, names: reviewedFiles, goal: reviewedGoal, history: history, index: index, scope: scope)
                    try callback(draft)
                    dismiss()
                } catch is CancellationError {} catch { issue = error.localizedDescription }
            }
        } catch { issue = error.localizedDescription }
    }
}
