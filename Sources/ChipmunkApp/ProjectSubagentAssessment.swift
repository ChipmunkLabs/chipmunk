import Foundation
import CryptoKit
import SwiftUI

/// An owner judgment is a separate local receipt. A matched model excerpt
/// locates reviewed source; neither it nor an owner note is proof that a
/// test passed. The receipt is tied to the exact immutable generated claim.
struct ProjectSubagentAssessment: Identifiable, Codable, Equatable {
    enum Judgment: String, CaseIterable, Codable, Identifiable {
        case needsCheck = "Needs further checking"
        case confirmed = "Owner considers relevant"
        case dismissed = "Owner dismissed"
        var id: Self { self }
    }

    struct Key: Codable, Hashable {
        let recordID: UUID
        let resultID: UUID
        let findingID: Int
        let digest: Data
    }

    let id: UUID
    let key: Key
    let judgment: Judgment
    let note: String
    let updated: Date

    static func validNote(_ value: String) -> Bool {
        value.utf8.count <= 2048 && !value.unicodeScalars.contains {
            CharacterSet.controlCharacters.contains($0) && $0 != "\n" && $0 != "\r" && $0 != "\t"
        }
    }
    var valid: Bool {
        key.digest.count == 32 && key.findingID > 0 && Self.validNote(note) &&
            (Date.distantPast...Date.distantFuture).contains(updated)
    }
}

struct ProjectSubagentAssessmentFinding: Identifiable {
    let key: ProjectSubagentAssessment.Key
    let role: String
    let path: String
    let firstLine: Int
    let lastLine: Int
    let claim: ProjectSubagentClaim
    var id: String { key.resultID.uuidString + ":" + String(key.findingID) }

    static func list(_ record: ProjectSubagentRecord) -> [Self] {
        guard record.reviewFormat == .sourceLocated, record.phase != .working,
              let receipts = record.sourceReceipts else { return [] }
        return record.completedWorkers.flatMap { result -> [Self] in
            guard let evidence = result.evidence, evidence.issue == nil else { return [] }
            return evidence.findings.compactMap { finding in
                guard case .matched(let first, let last) = finding.location,
                      finding.claim.file > 0, receipts.indices.contains(finding.claim.file - 1) else { return nil }
                let receipt = receipts[finding.claim.file - 1]
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys]
                guard let claimBytes = try? encoder.encode(finding) else { return nil }
                var hash = SHA256()
                hash.update(data: Data("chipmunk-owner-finding-v1\0".utf8))
                hash.update(data: receipt.digest)
                hash.update(data: Data(result.id.uuidString.utf8))
                hash.update(data: Data(record.id.uuidString.utf8))
                hash.update(data: Data(SHA256.hash(data: Data(result.text.utf8))))
                hash.update(data: claimBytes)
                return .init(key: .init(recordID: record.id, resultID: result.id, findingID: finding.id,
                                        digest: Data(hash.finalize())),
                             role: result.title, path: receipt.path, firstLine: first, lastLine: last, claim: finding.claim)
            }
        }
    }
}

struct ProjectSubagentAssessmentContext: Identifiable {
    let id = UUID()
    let record: ProjectSubagentRecord
    let scope: ProjectSubagentScope
    let root: ProjectFolderScope
    let indexID: UUID
    let files: [ProjectFile]
    let findings: [ProjectSubagentAssessmentFinding]

    init(record: ProjectSubagentRecord, currentScope: ProjectSubagentScope, index: ProjectIndex) throws {
        guard record.valid, record.phase != .working, record.scope == currentScope,
              currentScope.project == index.root.identity, record.reviewFormat == .sourceLocated,
              let receipts = record.sourceReceipts,
              Set(record.paths.map(CodingExactPath.key)).isSubset(of: Set(index.entries.filter { !$0.missing }.map(\.codingPathKey))) else {
            throw ProjectProblem("Choose a completed source-located report in its exact original project and provider.")
        }
        let files = try record.paths.map { try index.root.read($0) }
        guard files.map(ProjectSubagentSourceReceipt.init) == receipts else {
            throw ProjectProblem("A reviewed source version changed. Repeat the review on latest sources before assessing current findings.")
        }
        // Re-derive each source location from the original raw reply. The
        // persisted claim and coordinates alone are not trusted to mark it.
        for result in record.completedWorkers {
            guard let evidence = result.evidence else { throw ProjectProblem("A structured receipt is unavailable.") }
            let rechecked = ProjectSubagentEvidencePacket.evaluate(result.text, files: files)
            guard rechecked.issue == nil, rechecked.sameObservations(as: evidence) else {
                throw ProjectProblem("A saved finding does not reproduce against its exact reviewed sources.")
            }
        }
        let findings = ProjectSubagentAssessmentFinding.list(record)
        guard !findings.isEmpty else {
            throw ProjectProblem("No exactly located findings are available for assessment. Unmatched claims remain unverified.")
        }
        self.record = record; scope = currentScope; root = index.root
        indexID = index.snapshot; self.files = files; self.findings = findings
    }

    func validate(in index: ProjectIndex, currentScope: ProjectSubagentScope) throws {
        guard index.root == root, index.snapshot == indexID, scope == currentScope else {
            throw ProjectProblem("The original project, indexed sources or provider changed. Reopen the assessment.")
        }
        for file in files {
            guard try root.read(file.id).sameVersion(as: file) else {
                throw ProjectProblem("A reviewed source changed: " + file.id + ". Use a new review before assessing it.")
            }
        }
    }

    func nearbySource(_ finding: ProjectSubagentAssessmentFinding) -> String {
        guard let file = files.first(where: { CodingExactPath.same($0.id, finding.path) }) else { return "" }
        let lines = file.text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        let low = max(1, finding.firstLine - 3), high = min(lines.count, finding.lastLine + 3)
        guard low <= high else { return "" }
        return (low...high).map { line in
            let marker = (finding.firstLine...finding.lastLine).contains(line) ? "›" : " "
            let original = lines[line - 1]
            let display = original.count > 600 ? String(original.prefix(600)) + "… [line excerpt shortened]" : String(original)
            return marker + " " + String(line) + "  " + display
        }.joined(separator: "\n")
    }

    func report(_ assessments: [ProjectSubagentAssessment]) -> String {
        let byKey = Dictionary(assessments.map { ($0.key, $0) }, uniquingKeysWith: { _, newest in newest })
        var parts = ["# Owner finding assessment", "Review receipt: " + record.id.uuidString,
                     "Model-generated claims were located in exact reviewed source versions. Owner judgments are manual notes, not proof of test outcomes or fixes."]
        for finding in findings {
            var item = "## " + finding.claim.priority.label + " · " + finding.claim.title +
                "\n" + finding.role + " · " + finding.path + ":\(finding.firstLine)–\(finding.lastLine)\n" + finding.claim.detail
            if !finding.claim.check.isEmpty { item += "\nSuggested check (not executed): " + finding.claim.check }
            if let assessment = byKey[finding.key] {
                item += "\nOwner assessment: " + assessment.judgment.rawValue
                if !assessment.note.isEmpty { item += "\nOwner note: " + assessment.note }
            } else { item += "\nOwner assessment: Not reviewed" }
            parts.append(item)
        }
        return parts.joined(separator: "\n\n")
    }
}

struct ProjectSubagentAssessmentView: View {
    let context: ProjectSubagentAssessmentContext
    @ObservedObject var history: ProjectSubagentHistory
    @ObservedObject var model: ChatViewModel
    let inspectTests: (() throws -> Void)?
    let openSource: ((ProjectSubagentSourceTarget) throws -> Void)?
    let closeParent: () -> Void
    var openFocusedGuided: ((ProjectSubagentFocusedRepairDraft) throws -> Void)? = nil
    var openFocusedCandidates: ((ProjectSubagentFocusedRepairDraft) throws -> Void)? = nil
    var focusedCandidatesReplaceSetup = false
    @State private var focusedContext: ProjectSubagentFocusedRepairContext?
    @State private var selectedID: String?
    @State private var session: String?
    @State private var judgment = ProjectSubagentAssessment.Judgment.needsCheck
    @State private var note = ""
    @State private var issue: String?
    @State private var eligibilityTask: Task<Void, Never>?
    @State private var saved = false
    @State private var pendingSelection: String?
    @State private var closing = false
    @State private var confirmDiscard = false
    @Environment(\.dismiss) private var dismiss

    private var assessments: [ProjectSubagentAssessment] { history.findingAssessments(for: context.record.id, in: context.scope) }
    private var selected: ProjectSubagentAssessmentFinding? { context.findings.first(where: { $0.id == selectedID }) }
    private var dirty: Bool {
        guard let selected else { return false }
        let stored = assessments.first(where: { $0.key == selected.key })
        return judgment != (stored?.judgment ?? .needsCheck) || note != (stored?.note ?? "")
    }
    private var currentScope: ProjectSubagentScope? {
        model.endpoint.map { ProjectSubagentScope(root: context.root, endpoint: $0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            SheetHeading(icon: "checklist", title: "Assess located findings",
                         detail: "\(assessments.count) of \(context.findings.count) owner-reviewed · exact source receipts")
            Text("Only exact located excerpts appear here. A model's finding may still be wrong. Mark your manual assessment and optionally add what should be checked; this is not a claim that edits or tests were executed.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let issue { Text(issue).font(.caption).foregroundStyle(.orange) }
            if let historyIssue = history.issue { Text(historyIssue).font(.caption).foregroundStyle(.orange) }
            if eligibilityTask != nil { HStack(spacing: 7) { ProgressView().controlSize(.small); Text("Checking current source eligibility…").font(.caption).foregroundStyle(.secondary) } }
            HStack(alignment: .top, spacing: 12) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 7) {
                        ForEach(context.findings) { finding in
                            Button {
                                guard finding.id != selectedID else { return }
                                if dirty {
                                    pendingSelection = finding.id; closing = false; confirmDiscard = true
                                } else { selectedID = finding.id; load(finding) }
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(finding.claim.priority.label.uppercased())
                                        .font(.caption2.weight(.semibold)).foregroundStyle(finding.claim.priority == .blocker ? Color.orange : Color.secondary)
                                    Text(verbatim: finding.claim.title).font(.callout.weight(.medium)).lineLimit(3)
                                    Text(finding.path + ":\(finding.firstLine)").font(.caption2).lineLimit(1).truncationMode(.middle)
                                    if let assessed = assessments.first(where: { $0.key == finding.key }) {
                                        Text(assessed.judgment.rawValue).font(.caption2).foregroundStyle(.secondary)
                                    }
                                }.padding(8).frame(maxWidth: .infinity, alignment: .leading)
                                    .background(selectedID == finding.id ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.045),
                                                in: RoundedRectangle(cornerRadius: 8))
                            }.buttonStyle(.plain)
                        }
                    }
                }.frame(width: 220)
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if let selected {
                            Text(verbatim: selected.claim.title).font(.headline)
                            Text(selected.role + " · " + selected.path + ":\(selected.firstLine)–\(selected.lastLine)")
                                .font(.caption).foregroundStyle(.secondary)
                            Text(verbatim: selected.claim.detail).textSelection(.enabled)
                            Text("Exact model excerpt").font(.caption.weight(.medium))
                            Text(verbatim: selected.claim.quote).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                            if let openSource {
                                Button("Open exact source location…") {
                                    let id = selected.id
                                    withFreshEligibility { _, _ in
                                        guard self.selected?.id == id, !dirty,
                                              let file = context.files.first(where: { CodingExactPath.same($0.id, selected.path) }) else {
                                            throw ProjectProblem("The reviewed finding or source selection changed.")
                                        }
                                        try openSource(.init(root: context.root, snapshot: context.indexID, session: session,
                                                             path: selected.path, line: selected.firstLine,
                                                             version: CodingSourceVersion(file)))
                                        dismiss(); closeParent()
                                    }
                                }.buttonStyle(ActionStyle(.quiet, compact: true)).disabled(dirty || eligibilityTask != nil)
                            }
                            DisclosureGroup("Exact located source excerpt and nearby lines") {
                                Text(verbatim: context.nearbySource(selected))
                                    .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                            }
                            if !selected.claim.check.isEmpty {
                                Text("Suggested check (not executed)").font(.caption.weight(.medium))
                                Text(verbatim: selected.claim.check).font(.callout).textSelection(.enabled)
                            }
                            Divider()
                            Picker("Owner assessment", selection: $judgment) {
                                ForEach(ProjectSubagentAssessment.Judgment.allCases) { item in
                                    Text(item.rawValue).tag(item)
                                }
                            }
                            TextField("Optional local note or observed evidence", text: $note, axis: .vertical)
                                .lineLimit(3...5).workspaceField()
                            if !ProjectSubagentAssessment.validNote(note) {
                                Text("Keep the note within 2 KB.").font(.caption).foregroundStyle(.orange)
                            }
                            HStack {
                                if assessments.contains(where: { $0.key == selected.key }) {
                                    Button("Remove assessment") {
                                        do { try history.removeFindingAssessment(selected.key, in: context.scope); load(selected) }
                                        catch { issue = error.localizedDescription }
                                    }.buttonStyle(ActionStyle(.quiet, compact: true)).disabled(dirty)
                                }
                                if dirty {
                                    Button("Discard draft") { load(selected) }.buttonStyle(ActionStyle(.quiet, compact: true))
                                }
                                Spacer()
                                if saved && !dirty { Label("Saved locally", systemImage: "checkmark.circle").font(.caption) }
                                Button("Save assessment") { save(selected) }
                                    .buttonStyle(ActionStyle(.primary, compact: true))
                                    .disabled(history.issue != nil || !ProjectSubagentAssessment.validNote(note))
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }.frame(maxHeight: .infinity).disabled(eligibilityTask != nil)
            HStack {
                Button("Done") {
                    eligibilityTask?.cancel()
                    if dirty { closing = true; confirmDiscard = true } else { dismiss() }
                }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet))
                if let inspectTests {
                    Button("Open Test Navigator…") {
                        withFreshEligibility { _, _ in
                            guard !dirty else { throw ProjectProblem("Save or discard the current assessment first.") }
                            try inspectTests(); dismiss(); closeParent()
                        }
                    }
                        .buttonStyle(ActionStyle(.quiet)).disabled(eligibilityTask != nil || dirty || model.isGenerating || model.projectActions.busy || model.projectActions.waiting)
                }
                Spacer()
                if openFocusedCandidates != nil {
                    Button("Prepare focused repair…") {
                        withFreshEligibility { index, scope in
                            guard !dirty else { throw ProjectProblem("Save or discard the current assessment first.") }
                            focusedContext = try ProjectSubagentFocusedRepairContext(recordID: context.record.id,
                                history: history, index: index, scope: scope)
                        }
                    }.buttonStyle(ActionStyle(.quiet)).disabled(eligibilityTask != nil || dirty ||
                        !assessments.contains(where: { $0.judgment != .dismissed }) || model.isGenerating || model.projectActions.busy || model.projectActions.waiting)
                }
                Button("Save assessment report") {
                    if model.artifacts.create(title: "Owner finding assessment", body: context.report(assessments),
                                              label: "Owner assessment") == nil {
                        issue = "Couldn’t save assessment report."
                    } else { issue = nil; saved = true }
                }.buttonStyle(ActionStyle(.quiet)).disabled(assessments.isEmpty || dirty)
            }
        }.padding(22).frame(width: 820, height: 620)
            .sheet(item: $focusedContext) { focus in
                if let openFocusedCandidates {
                    ProjectSubagentFocusedRepairView(context: focus, history: history, model: model,
                        openGuided: openFocusedGuided.map { action in { draft in try action(draft); dismiss() } },
                        openCandidates: { draft in try openFocusedCandidates(draft); dismiss() },
                        candidateReplacesSetup: focusedCandidatesReplaceSetup)
                }
            }
            .interactiveDismissDisabled(dirty)
            .confirmationDialog("Discard unsaved owner assessment?", isPresented: $confirmDiscard, titleVisibility: .visible) {
                Button("Discard draft", role: .destructive) {
                    if closing { dismiss() }
                    else if let pendingSelection, let finding = context.findings.first(where: { $0.id == pendingSelection }) {
                        selectedID = finding.id; load(finding)
                    }
                    pendingSelection = nil; closing = false
                }
                Button("Keep editing", role: .cancel) { pendingSelection = nil; closing = false }
            } message: { Text("Only the unsaved note and judgment draft are discarded. Existing saved assessments remain.") }
            .onDisappear { eligibilityTask?.cancel() }
            .onAppear {
                session = model.current?.id
                if let finding = context.findings.first { selectedID = finding.id; load(finding) }
            }
    }

    private func load(_ finding: ProjectSubagentAssessmentFinding) {
        let assessment = assessments.first(where: { $0.key == finding.key })
        judgment = assessment?.judgment ?? .needsCheck
        note = assessment?.note ?? ""
        issue = nil; saved = false
    }

    private func checkedContext() throws -> (ProjectIndex, ProjectSubagentScope) {
        guard model.current?.id == session, let index = model.coding.index, index.root == context.root,
              index.snapshot == context.indexID, let scope = currentScope, scope == context.scope else {
            throw ProjectProblem("Reopen the exact reviewed project, chat and provider before continuing.")
        }
        return (index, scope)
    }

    private func withFreshEligibility(_ operation: @escaping @MainActor (ProjectIndex, ProjectSubagentScope) throws -> Void) {
        guard eligibilityTask == nil else { return }
        do {
            let (index, scope) = try checkedContext()
            let authority = try ProjectSubagentSourceAuthority(index: index, names: Set(context.files.map(\.id)))
            eligibilityTask = Task { @MainActor in
                defer { eligibilityTask = nil }
                do {
                    try await authority.validate()
                    try Task.checkCancellation()
                    let (current, currentScope) = try checkedContext()
                    guard current.snapshot == index.snapshot, currentScope == scope else { throw ProjectProblem("The original reviewed context changed.") }
                    try context.validate(in: current, currentScope: currentScope)
                    try operation(current, currentScope)
                } catch is CancellationError { }
                catch { issue = error.localizedDescription; saved = false }
            }
        } catch { issue = error.localizedDescription; saved = false }
    }

    private func save(_ finding: ProjectSubagentAssessmentFinding) {
        let expectedJudgment = judgment, expectedNote = note
        withFreshEligibility { _, _ in
            guard selected?.id == finding.id, judgment == expectedJudgment, note.utf8.elementsEqual(expectedNote.utf8) else {
                throw ProjectProblem("The current assessment draft changed. Review it again.")
            }
            try history.saveFindingAssessment(finding.key, in: context.scope, judgment: expectedJudgment, note: expectedNote)
            issue = nil; saved = true
        }
    }
}
