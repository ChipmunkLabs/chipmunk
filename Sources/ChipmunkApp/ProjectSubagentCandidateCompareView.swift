import SwiftUI
import ChipmunkCore

/// Explicit owner comparison of independent candidates, never a hidden merge.
/// Single file uses the normal Pending Edit confirmation. Multi-file uses
/// the existing per-diff reviewed batch journal and exact fresh file checks.
struct ProjectSubagentCandidateCompareView: View {
    let context: ProjectSubagentCandidateContext
    @ObservedObject var model: ChatViewModel
    @ObservedObject var history: ProjectSubagentHistory
    let onStaged: () -> Void
    @State private var selectedID: UUID
    @State private var selectedFile = ""
    @State private var reviewed: Set<String> = []
    @State private var edits: [ProjectEdit] = []
    @State private var batchPlan: ProjectBatchPlan?
    @State private var session: String?
    @State private var issue: String?
    @State private var outcome: ProjectBatchPlan.Outcome?
    @State private var comparing = false
    @State private var comparisonID: UUID?
    @State private var comparisonPath = ""
    @State private var comparisonEdits: [ProjectEdit] = []
    @State private var comparedEdits: [ProjectEdit] = []
    @State private var eligibilityTask: Task<Void, Never>?
    @State private var eligibilityID: UUID?
    @State private var qualifying = false
    @State private var qualifyingMatrix = false
    @State private var inspectedMatrix: ProjectSubagentQualificationMatrixReceipt?
    @State private var applying = false
    @State private var inspectedQualification: ProjectSubagentQualificationReceipt?
    @Environment(\.dismiss) private var dismiss

    init(context: ProjectSubagentCandidateContext, model: ChatViewModel, history: ProjectSubagentHistory, initialCandidateID: UUID? = nil, initialComparisonID: UUID? = nil, onStaged: @escaping () -> Void) {
        self.context = context; self.model = model; self.history = history; self.onStaged = onStaged
        let selected = context.candidates.first(where: { $0.id == initialCandidateID })?.id ?? context.candidates[0].id
        _selectedID = State(initialValue: selected)
        let alternative = context.candidates.first(where: { $0.id == initialComparisonID && $0.id != selected })?.id
        _comparisonID = State(initialValue: alternative)
        _comparing = State(initialValue: alternative != nil)
        _session = State(initialValue: model.current?.id)
    }

    private var selected: ProjectSubagentCandidateContext.Candidate? {
        context.candidates.first { $0.id == selectedID }
    }
    private var currentScope: ProjectSubagentScope? {
        model.endpoint.map { ProjectSubagentScope(root: context.root, endpoint: $0) }
    }
    private var exactContextCurrent: Bool {
        model.current?.id == session && model.coding.index?.snapshot == context.indexID &&
            model.coding.root == context.root && currentScope == context.scope &&
            !model.resetting && !model.isGenerating
    }
    private var current: Bool { exactContextCurrent && !model.projectActions.busy && !model.projectActions.waiting }
    private var linkAvailable: Bool {
        history.issue == nil && history.candidateDecisions.count < ProjectSubagentHistory.candidateDecisionCapacity &&
            history.report(context.reviewID, in: context.scope)?.results.contains(where: {
                $0.id == selectedID && $0.state == .complete && $0.candidate?.accepted == true
            }) == true
    }
    private var allDiffsReviewed: Bool {
        !comparing && linkAvailable && current && !edits.isEmpty && reviewed == Set(edits.map(\.file.id)) &&
            (edits.count == 1 || batchPlan != nil)
    }
    private var ready: Bool { eligibilityTask == nil && !applying && allDiffsReviewed }

    private var qualificationReady: Bool {
        eligibilityTask == nil && !comparing && current && history.issue == nil &&
            history.qualifications.count < ProjectSubagentHistory.qualificationCapacity &&
            !edits.isEmpty && reviewed == Set(edits.map(\.file.id)) &&
            edits.allSatisfy { ($0.file.id as NSString).pathExtension.lowercased() == "py" } &&
            context.files.allSatisfy { ProjectSubagentQualificationFixture.supportsFixturePath($0.id) }
    }

    private var matrixReady: Bool {
        eligibilityTask == nil && current && !applying && history.issue == nil &&
            history.matrices.count < ProjectSubagentHistory.matrixCapacity &&
            context.files.allSatisfy { ProjectSubagentQualificationFixture.supportsFixturePath($0.id) && IsolatedPythonLimits.safePath($0.id) } &&
            context.candidates.filter { candidate in candidate.edits.allSatisfy { ($0.file.id as NSString).pathExtension.lowercased() == "py" } }.count >= 2
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            SheetHeading(icon: "arrow.left.arrow.right.square", title: "Compare independent patch candidates",
                         detail: "\(context.candidates.count) exact-anchor candidate(s) · no automatic merge")
            if let outcome {
                Text(outcome.message).textSelection(.enabled).font(.callout)
                Text("Check Code Activity for the recorded batch outcome and recovery options. Tests have not been run automatically.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                HStack { Spacer(); Button("Done") { dismiss(); onStaged() }.buttonStyle(ActionStyle(.primary)) }
            } else {
                Text("Candidates are generated text, not verified fixes. Each was independently matched against the exact original source. Choose one candidate only, inspect every changed file, and explicitly approve it. No commands or tests ran.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if context.candidates.count >= 2 { matrixControls }
                if eligibilityTask != nil {
                    HStack(spacing: 7) { ProgressView().controlSize(.small); Text(applying ? "Rechecking final write authorization…" : "Checking current candidate source eligibility…").font(.caption).foregroundStyle(.secondary) }
                }
                if !linkAvailable {
                    Text("A saved exact candidate and free local action-link capacity are required before staging or applying. Inspect the diff or saved report; no edits are authorized.")
                        .font(.caption).foregroundStyle(.orange)
                }
                HStack(alignment: .top, spacing: 12) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 7) {
                            ForEach(context.candidates) { candidate in
                                Button {
                                    selectedID = candidate.id
                                    if comparing { prepareComparison() } else { prepare() }
                                } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(candidate.title).font(.callout.weight(.medium))
                                        Text(verbatim: candidate.modelID).font(.caption).lineLimit(2)
                                        Text("\(candidate.edits.count) changed file(s)").font(.caption2)
                                            .foregroundStyle(.secondary)
                                        let reports = history.linkedQualifications(for: context.reviewID, in: context.scope)
                                            .filter { $0.origin.resultID == candidate.id }
                                        if !reports.isEmpty {
                                            Text("Historical private checks: " + String(reports.count)).font(.caption2).foregroundStyle(.secondary)
                                        }
                                        let peers = context.agreement.identicalPeers(for: candidate.id).count
                                        if peers > 0 {
                                            Text("Exact same proposal as \(peers) other role(s)")
                                                .font(.caption2).foregroundStyle(.secondary)
                                        }
                                    }.padding(9).frame(maxWidth: .infinity, alignment: .leading)
                                        .background(selectedID == candidate.id ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.045),
                                                    in: RoundedRectangle(cornerRadius: 8))
                                }.buttonStyle(.plain).disabled(applying)
                            }
                        }
                    }.frame(width: 178)
                    Divider()
                    VStack(alignment: .leading, spacing: 8) {
                        if context.candidates.count > 1 {
                            Toggle("Compare two alternatives", isOn: Binding(get: { comparing }, set: { value in
                                comparing = value
                                if value { prepareComparison() } else { prepare() }
                            })).disabled(applying)
                        }
                        if comparing {
                            comparisonPanel
                        } else if let selected {
                            Text("Changes from " + selected.title).font(.headline)
                            if let receipt = history.linkedQualifications(for: context.reviewID, in: context.scope)
                                .first(where: { $0.origin.resultID == selected.id }) {
                                HStack(alignment: .top, spacing: 5) {
                                    Text("Past private qualification · " + receipt.phase.rawValue)
                                        .font(.caption).foregroundStyle(.secondary)
                                    Spacer()
                                    Button("Inspect receipt…") { inspectedQualification = receipt }
                                        .buttonStyle(ActionStyle(.quiet, compact: true))
                                }
                                Text("Historical only; additional fixture sources can change. This is not current test evidence or an apply approval.")
                                    .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }
                            if let issue { Text(issue).font(.caption).foregroundStyle(.orange) }
                            if !current {
                                Text("The active project, provider or chat changed, or another action is pending.")
                                    .font(.caption).foregroundStyle(.orange)
                            }
                            if !edits.isEmpty {
                                Picker("File", selection: $selectedFile) {
                                    ForEach(edits, id: \.file.id) { edit in Text(verbatim: edit.file.id).tag(edit.file.id) }
                                }
                                if let edit = edits.first(where: { $0.file.id == selectedFile }) {
                                    DiffViewer(files: edit.patch.files).id(selectedID.uuidString + edit.file.id)
                                    Toggle("I reviewed this exact candidate diff", isOn: Binding(get: { reviewed.contains(edit.file.id) }, set: {
                                        if $0 { reviewed.insert(edit.file.id) } else { reviewed.remove(edit.file.id) }
                                    })).disabled(applying)
                                }
                                Text("\(reviewed.count) of \(edits.count) exact changes reviewed" + (edits.count > 1 ? " · batch expires after 5 minutes" : ""))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }.frame(maxHeight: .infinity)
                HStack {
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet))
                    Button("Refresh preview") { if comparing { prepareComparison() } else { prepare() } }.buttonStyle(ActionStyle(.quiet)).disabled(!current || applying)
                    if !comparing && !edits.isEmpty && edits.allSatisfy({ ($0.file.id as NSString).pathExtension.lowercased() == "py" }) {
                        Button("Qualify in private fixtures…") {
                            do {
                                let record = try history.currentReportForEvidence(context.reviewID, in: context.scope)
                                guard qualificationReady, record.results.contains(where: { $0.id == selectedID && $0.candidate?.accepted == true }) else {
                                    throw ProjectProblem("Reopen a saved exact candidate and review its diffs before preparing a separate qualification.")
                                }
                                qualifying = true
                            } catch { issue = error.localizedDescription }
                        }.buttonStyle(ActionStyle(.quiet)).disabled(!qualificationReady)
                    }
                    Spacer()
                    Button(comparing ? "Review one candidate first" : (edits.count == 1 ? "Open edit approval" : "Apply reviewed candidate once")) {
                        perform()
                    }.buttonStyle(ActionStyle(.primary)).disabled(!ready)
                }
            }
        }.padding(22).frame(width: 850, height: 640)
            .onAppear { if comparing { prepareComparison() } else { prepare() } }
            .onDisappear { eligibilityTask?.cancel() }
            .sheet(isPresented: $qualifying, onDismiss: { if current { prepare() } else { reviewed = [] } }) {
                ProjectSubagentQualificationView(context: context, candidateID: selectedID, model: model, history: history, session: session)
            }
            .sheet(isPresented: $qualifyingMatrix, onDismiss: {
                if current { if comparing { prepareComparison() } else { prepare() } } else { reviewed = []; batchPlan = nil }
            }) {
                ProjectSubagentQualificationMatrixView(context: context, model: model, history: history, session: session)
            }
            .sheet(item: $inspectedMatrix) { receipt in
                ProjectSubagentQualificationMatrixReceiptView(receipt: receipt, titleFor: { id in
                    context.candidates.first(where: { $0.id == id })?.title ?? id.uuidString
                }, close: { inspectedMatrix = nil })
            }
            .sheet(item: $inspectedQualification) { receipt in
                ProjectSubagentQualificationReceiptView(receipt: receipt, title: "Historical candidate qualification",
                    detail: "Closed private fixture evidence · no current test assertion", close: { inspectedQualification = nil })
            }
    }

    private var matrixControls: some View {
        HStack(spacing: 8) {
            Button("Compare in private test matrix…") {
                do {
                    _ = try history.currentReportForEvidence(context.reviewID, in: context.scope)
                    guard matrixReady else { throw ProjectProblem("Choose a current retained report with at least two eligible Python alternatives.") }
                    qualifyingMatrix = true
                } catch { issue = error.localizedDescription }
            }.buttonStyle(ActionStyle(.quiet)).disabled(!matrixReady)
            if let matrix = history.linkedMatrices(for: context.reviewID, in: context.scope).first {
                Text("Past matrix · " + matrix.phase.rawValue).font(.caption).foregroundStyle(.secondary)
                Button("Inspect…") { inspectedMatrix = matrix }.buttonStyle(ActionStyle(.quiet, compact: true))
            }
            Spacer()
        }
    }

    private var comparisonPanel: some View {
        VStack(alignment: .leading, spacing: 7) {
            Picker("Compare with", selection: Binding(get: { comparisonID }, set: {
                comparisonID = $0
                prepareComparison()
            })) {
                ForEach(context.candidates.filter { $0.id != selectedID }) { candidate in
                    Text(candidate.title + " · " + candidate.modelID).tag(Optional(candidate.id))
                }
            }
            if let issue { Text(issue).font(.caption).foregroundStyle(.orange) }
            if let comparisonID, let pair = context.agreement.pair(selectedID, comparisonID),
               !comparisonEdits.isEmpty && !comparedEdits.isEmpty {
                Text(pair.label).font(.callout.weight(.medium))
                if !pair.identicalPaths.isEmpty {
                    Text("Same exact replacement: " + pair.identicalPaths.joined(separator: ", "))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if !pair.conflictingPaths.isEmpty {
                    Text("Different replacements: " + pair.conflictingPaths.joined(separator: ", "))
                        .font(.caption).foregroundStyle(.orange)
                }
                if !pair.onlyFirstPaths.isEmpty {
                    Text("Only left: " + pair.onlyFirstPaths.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary)
                }
                if !pair.onlySecondPaths.isEmpty {
                    Text("Only right: " + pair.onlySecondPaths.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary)
                }
                Picker("File", selection: $comparisonPath) {
                    ForEach(pair.paths, id: \.self) { path in Text(verbatim: path).tag(path) }
                }
                HStack(alignment: .top, spacing: 8) {
                    comparisonColumn(title: selected?.title ?? "Left", candidateID: selectedID, edits: comparisonEdits)
                    Divider()
                    comparisonColumn(title: context.candidates.first(where: { $0.id == comparisonID })?.title ?? "Right",
                                     candidateID: comparisonID, edits: comparedEdits)
                }.frame(maxHeight: .infinity)
                Text("Exact byte agreement is not correctness or test evidence. Comparison cannot apply or merge. Turn it off to review one candidate’s exact diffs.")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private func comparisonColumn(title: String, candidateID: UUID, edits: [ProjectEdit]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.caption.weight(.semibold))
            if let edit = edits.first(where: { $0.file.id == comparisonPath }) {
                DiffViewer(files: edit.patch.files).id(candidateID.uuidString + edit.file.id)
            } else {
                Text("No change proposed to this file.").font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func prepareComparison() {
        reviewed = []; edits = []; batchPlan = nil; issue = nil
        comparisonEdits = []; comparedEdits = []
        withFreshEligibility { prepareComparisonAfterEligibility() }
    }

    private func prepareComparisonAfterEligibility() {
        reviewed = []; edits = []; batchPlan = nil; issue = nil
        comparisonEdits = []; comparedEdits = []
        do {
            guard current, let index = model.coding.index, let scope = currentScope else {
                throw ProjectProblem("Reopen the original project, provider and chat to compare exact alternatives.")
            }
            if comparisonID == nil || comparisonID == selectedID || !context.candidates.contains(where: { $0.id == comparisonID }) {
                comparisonID = context.candidates.first(where: { $0.id != selectedID })?.id
            }
            guard let comparisonID, let pair = context.agreement.pair(selectedID, comparisonID) else {
                throw ProjectProblem("Choose two different accepted candidates.")
            }
            let left = try context.recheck(selectedID, in: index, currentScope: scope)
            let right = try context.recheck(comparisonID, in: index, currentScope: scope)
            comparisonEdits = left; comparedEdits = right
            if !pair.paths.contains(comparisonPath) { comparisonPath = pair.paths.first ?? "" }
        } catch { issue = error.localizedDescription }
    }

    private func prepare() {
        reviewed = []; edits = []; batchPlan = nil; issue = nil
        comparisonEdits = []; comparedEdits = []
        withFreshEligibility { prepareAfterEligibility() }
    }

    private func prepareAfterEligibility() {
        reviewed = []; edits = []; batchPlan = nil; issue = nil
        comparisonEdits = []; comparedEdits = []
        do {
            guard current, let index = model.coding.index, let scope = currentScope else {
                throw ProjectProblem("Reopen the original reviewed project, chat and provider.")
            }
            let fresh = try context.recheck(selectedID, in: index, currentScope: scope)
            if fresh.count > 1 {
                batchPlan = try context.batch(selectedID, in: index, currentScope: scope, session: session)
            }
            edits = fresh
            selectedFile = fresh[0].file.id
        } catch { issue = error.localizedDescription }
    }

    private func perform() {
        guard ready else { return }
        withFreshEligibility { await performAfterEligibility() }
    }

    private func withFreshEligibility(_ operation: @escaping @MainActor () async -> Void) {
        eligibilityTask?.cancel()
        let id = UUID(), candidate = selectedID, alternative = comparisonID, mode = comparing
        eligibilityID = id
        do {
            guard current, let index = model.coding.index else { throw ProjectProblem("Reopen the exact current reviewed project.") }
            let authority = try ProjectSubagentSourceAuthority(index: index, names: Set(context.files.map(\.id)))
            eligibilityTask = Task { @MainActor in
                defer { if eligibilityID == id { eligibilityTask = nil; eligibilityID = nil } }
                do {
                    try await authority.validate()
                    try Task.checkCancellation()
                    guard eligibilityID == id, current, selectedID == candidate, comparisonID == alternative, comparing == mode else {
                        throw ProjectProblem("The candidate selection or current context changed. Review it again.")
                    }
                    await operation()
                } catch is CancellationError { }
                catch { if eligibilityID == id { issue = error.localizedDescription } }
            }
        } catch { eligibilityTask = nil; eligibilityID = nil; issue = error.localizedDescription }
    }

    private func performAfterEligibility() async {
        var attemptedBatch = false
        do {
            guard allDiffsReviewed, let index = model.coding.index, let scope = currentScope else {
                throw ProjectProblem("Review every exact diff in the original current context first.")
            }
            let fresh = try context.recheck(selectedID, in: index, currentScope: scope)
            guard fresh.count == edits.count,
                  zip(fresh, edits).allSatisfy({ $0.file.sameVersion(as: $1.file) && $0.replacement.utf8.elementsEqual($1.replacement.utf8) }) else {
                throw ProjectProblem("The candidate preview changed. Refresh and review every diff again.")
            }
            let origin = try context.origin(selectedID, in: index, currentScope: scope)
            guard let record = history.report(context.reviewID, in: context.scope), origin.matches(record) else {
                throw ProjectProblem("The exact accepted candidate is no longer in saved history. No edit was staged.")
            }
            if fresh.count == 1 {
                try model.projectActions.request(.edit(fresh[0]), root: context.root, session: session,
                                                 reviewedSources: context.files, requiredEndpoint: model.endpoint,
                                                 candidateOrigin: origin)
                do {
                    guard let pending = model.projectActions.pending, pending.candidateOrigin == origin else {
                        throw ProjectProblem("The exact pending edit receipt could not be located.")
                    }
                    try history.recordCandidateDecision(requestID: pending.id, origin: origin, kind: .singleEdit)
                } catch {
                    // Pending edit is not an applied edit. Do not expose a
                    // confirm button without the exact persisted provenance.
                    model.projectActions.discard()
                    throw error
                }
                dismiss(); onStaged()
            } else {
                guard let batchPlan,
                      batchPlan.edits.count == fresh.count,
                      fresh.allSatisfy({ edit in
                          batchPlan.edits.contains(where: { $0.file.sameVersion(as: edit.file) &&
                              $0.replacement.utf8.elementsEqual(edit.replacement.utf8) })
                      }) else { throw ProjectProblem("The exact batch preview changed. Refresh it.") }
                attemptedBatch = true
                let candidateID = selectedID, reviewedPaths = reviewed, token = eligibilityID
                try history.recordCandidateDecision(requestID: batchPlan.id, origin: origin, kind: .batch)
                applying = true
                defer { applying = false }
                outcome = try await model.projectActions.applyBatch(batchPlan, reviewed: reviewedPaths, model: model,
                    candidateOrigin: origin, stillAuthorized: {
                        !Task.isCancelled && exactContextCurrent && eligibilityID == token && selectedID == candidateID &&
                            !comparing && reviewed == reviewedPaths && self.batchPlan?.id == batchPlan.id &&
                            history.candidateDecision(batchPlan.id, in: origin.scope)?.origin == origin
                    })
            }
        } catch {
            if attemptedBatch {
                // An async batch claim is one-shot even if preflight
                // stopped. A fresh preview must create a fresh plan ID;
                // never silently reuse old diff checkboxes or approval.
                reviewed = []; batchPlan = nil
                issue = error.localizedDescription + " Inspect Activity/Recovery if an action began. Refresh and review every diff before a new approval."
            } else { issue = error.localizedDescription }
        }
    }
}
