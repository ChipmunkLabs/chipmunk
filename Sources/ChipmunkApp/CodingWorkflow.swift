import ChipmunkCore
import Foundation
import SwiftUI

/// The assistant can propose replacement text only. Commands come solely
/// from the user's named ProjectCheck selector and are separately approved.
struct CodingWorkflowEvidence: Equatable {
    enum TestExecution: Equatable, Codable {
        case positive(Int), noTests, unconfirmed, buildOnly, qualityOnly, reviewedSourceChanged
        var summary: String {
            switch self {
            case .positive(let count): return "At least \(count) test(s) reported by the runner"
            case .noTests: return "No matching tests reported"
            case .unconfirmed: return "Test count unconfirmed"
            case .buildOnly: return "Build-only · no unit tests claimed"
            case .qualityOnly: return "Compiler/static quality check · no unit tests claimed"
            case .reviewedSourceChanged: return "Reviewed named-test declaration changed · no test execution proof"
            }
        }
        var valid: Bool {
            if case .positive(let count) = self { return count > 0 }
            return true
        }
    }
    let status: Int32
    let command: String
    let output: String
    var execution: TestExecution = .unconfirmed

    var confirmedSuccess: Bool {
        if case .positive(let count) = execution { return status == 0 && count > 0 }
        return false
    }
    var confirmedQuality: Bool { status == 0 && (execution == .buildOnly || execution == .qualityOnly) }
    var stoppedWithoutTests: Bool { execution == .noTests }
    var blocksRepair: Bool { stoppedWithoutTests || execution == .reviewedSourceChanged }

    var verificationSummary: String {
        if execution == .buildOnly || execution == .qualityOnly {
            let kind = execution == .buildOnly ? "Build" : "Non-test quality check"
            return kind + (status == 0 ? " exited successfully." : " exited unsuccessfully.") + " No unit-test execution is claimed."
        }
        if execution == .reviewedSourceChanged { return "Selected check exited \(status), but a reviewed named-test declaration changed. No test execution proof is recorded; reopen a fresh setup." }
        if stoppedWithoutTests { return "Selected check exited \(status), but no matching tests were reported. This is not verified success." }
        if status != 0 { return "Selected check exited unsuccessfully. " + execution.summary + "." }
        if confirmedSuccess { return "Selected check passed with tests reported." }
        return "Selected check exited 0; the runner's executed test count could not be confirmed. This is not verified success."
    }

    static func capture(request: UUID, command: ProjectProcess, events: [ProjectActions.Event],
                        status: String, output: String, observation: ProjectTestObservation? = nil, runner: ProjectCheck? = nil) -> Self? {
        guard let event = events.first(where: { $0.requestID == request }),
              status.hasSuffix(" · " + command.commandLine),
              let number = status.split(separator: " ").dropFirst().first.flatMap({ Int32($0) }),
              status == "Exit \(number) · \(command.commandLine)" else { return nil }
        let bound = observation.flatMap { candidate in
            candidate.requestID == request && candidate.commandLine == command.commandLine &&
            candidate.actualExit == number ? candidate : nil
        }
        let decorated = bound.map { observation in
            if let typed = event.checkEvidence, typed.observation == .buildOnly || typed.observation == .qualityOnly || typed.reviewedSourceChanged == true {
                return status + " · " + typed.explanation
            }
            return status + " · " + observation.evidenceLabel
        }
        let isDecorated = decorated == event.detail
        // Current activity receipts include the test observation; older
        // plain receipts remain usable for exit evidence. Never accept a
        // decorated detail from an unrelated or missing observation.
        guard event.detail == status || isDecorated else { return nil }
        // New typed activity receipts must agree with the exact in-memory
        // observation and runner rather than silently falling back to text.
        // Older activity records without typed evidence remain readable.
        if let typed = event.checkEvidence {
            guard typed.valid, typed.actualExit == number, let bound, isDecorated,
                  runner.map({ typed.runner.rawValue == $0.rawValue }) ?? true else { return nil }
            switch bound.execution {
            case .positive(let count):
                guard typed.observation == .testsObserved && typed.observedCount == count else { return nil }
            case .noTests:
                guard typed.observation == .noTests else { return nil }
            case .unconfirmed:
                guard typed.observation == .unconfirmed || typed.observation == .buildOnly || typed.observation == .qualityOnly else { return nil }
            }
        }
        let expectedLabel: String
        if number != 0 { expectedLabel = "Failed" }
        else if isDecorated && (bound?.execution == .noTests || event.checkEvidence?.reviewedSourceChanged == true) { expectedLabel = "Needs attention" }
        else { expectedLabel = "Finished" }
        guard event.label == expectedLabel else { return nil }
        var execution: TestExecution = .unconfirmed
        if event.checkEvidence?.reviewedSourceChanged == true {
            guard command.reviewedCheckSource != nil, command.reviewedCheckName != nil,
                  bound?.execution == .unconfirmed, event.checkEvidence?.observation == .unconfirmed else { return nil }
            execution = .reviewedSourceChanged
        } else if event.checkEvidence?.observation == .buildOnly { execution = .buildOnly }
        else if event.checkEvidence?.observation == .qualityOnly { execution = .qualityOnly }
        else if let bound {
            switch bound.execution {
            case .positive(let count): if count > 0 { execution = .positive(count) }
            case .noTests: execution = .noTests
            case .unconfirmed: break
            }
        }
        return Self(status: number, command: command.commandLine, output: output, execution: execution)
    }

    /// Output is untrusted project data. Send a bounded excerpt only after the
    /// user reviews exactly this text, not an implicit copy of the whole log.
    var preview: String { excerpt(limit: 12 * 1024) }

    func excerpt(limit: Int) -> String {
        guard limit > 0 else { return "[... output excerpt omitted ...]" }
        guard output.utf8.count > limit else { return output }
        // Trim to complete UTF-8 boundaries rather than introducing replacement
        // characters into the supposedly exact excerpt displayed for approval.
        var head = Data(output.utf8.prefix(limit / 2)), tail = Data(output.utf8.suffix(limit / 2))
        while !head.isEmpty && String(data: head, encoding: .utf8) == nil { head.removeLast() }
        while !tail.isEmpty && String(data: tail, encoding: .utf8) == nil { tail.removeFirst() }
        return String(decoding: head, as: UTF8.self) + "\n[... output excerpt truncated ...]\n" + String(decoding: tail, as: UTF8.self)
    }
}

enum CodingWorkflowMode: String, Codable, CaseIterable, Identifiable {
    case repair, verifyOnly
    var id: Self { self }
    var title: String { self == .repair ? "Repair" : "Verify only" }
}

struct CodingWorkflowDraft {
    static let maxRepairRounds = 3
    let selection: CodingWorkflowSelection
    private let sourceIndex: ProjectIndex
    let suite: CodingVerificationSuite
    let protectedSources: CodingProtectedSources
    let mode: CodingWorkflowMode
    var command: ProjectProcess { suite.primary.command }

    init(goal: String, names: Set<String>, index: ProjectIndex, runner: ProjectCheck, filter: String,
         additionalChecks: [CodingVerificationSpec] = [], protectedNames: Set<String> = [], primaryDeclaration: CodingGuidedDeclaration? = nil, mode: CodingWorkflowMode = .repair) throws {
        guard (1...ProjectBatchSelection.maxFiles).contains(names.count) else {
            throw ProjectProblem("Choose one to five files and a supported named test or suite.")
        }
        guard !index.sourceScopeBlocked else { throw ProjectProblem(index.issue ?? "The selected source scope is unavailable.") }
        self.mode = mode
        sourceIndex = index
        self.selection = try CodingWorkflowSelection(question: goal, names: names, index: index)
        protectedSources = try CodingProtectedSources(names: protectedNames, excluding: names, index: index)
        suite = try CodingVerificationSuite(primary: CodingVerificationSpec(runner: runner, filter: filter, declaration: primaryDeclaration),
                                            additional: additionalChecks, in: index.root)
        guard mode == .verifyOnly || names.isDisjoint(with: Set(reviewedReadOnlySources.map(\.id))) else {
            throw ProjectProblem("Reviewed test declaration and runner-wrapper files must remain read-only. Remove them from editable files or choose a fresh manually reviewed runner." )
        }
    }

    private static func requestedPaths(names: Set<String>, protectedNames: Set<String>, primary: CodingGuidedDeclaration?, additional: [CodingVerificationSpec]) -> Set<String> {
        names.union(protectedNames).union(([primary] + additional.map(\.declaration)).compactMap { $0?.path })
    }

    /// Explicit local setup: recheck current Git eligibility before any
    /// selected source read and again before the preview can exist.
    @MainActor static func prepare(goal: String, names: Set<String>, index: ProjectIndex, runner: ProjectCheck, filter: String,
                        additionalChecks: [CodingVerificationSpec], protectedNames: Set<String>, primaryDeclaration: CodingGuidedDeclaration?, mode: CodingWorkflowMode) async throws -> Self {
        let paths = requestedPaths(names: names, protectedNames: protectedNames, primary: primaryDeclaration, additional: additionalChecks)
        try await CodingSourceEligibility.validate(paths: paths, in: index)
        try Task.checkCancellation()
        let reviewed = try Self(goal: goal, names: names, index: index, runner: runner, filter: filter,
            additionalChecks: additionalChecks, protectedNames: protectedNames, primaryDeclaration: primaryDeclaration, mode: mode)
        try await reviewed.validateEligibility()
        try reviewed.validateSources()
        return reviewed
    }

    @MainActor func validateEligibility() async throws {
        let paths = Set(selection.files.map(\.id)).union(protectedSources.names).union(suite.declarationPaths)
        try await CodingSourceEligibility.validate(paths: paths, in: sourceIndex)
        try Task.checkCancellation()
    }

    @MainActor func prepareRepair(after failure: CodingWorkflowEvidence, index: ProjectIndex, runner: ProjectCheck, filter: String,
                       completedRounds: Int, applied: [String: ProjectFile], additionalFailure: Int? = nil) async throws -> Self {
        let paths = Set(selection.files.map(\.id)).union(protectedSources.names).union(suite.declarationPaths)
        try await CodingSourceEligibility.validate(paths: paths, in: index)
        try Task.checkCancellation()
        let fresh = try repair(after: failure, index: index, runner: runner, filter: filter,
            completedRounds: completedRounds, applied: applied, additionalFailure: additionalFailure)
        try await fresh.validateEligibility(); try fresh.validateSources()
        return fresh
    }

    var reviewedReadOnlySources: [ProjectFile] {
        protectedSources.files + ([suite.primary] + suite.additional).flatMap { check in
            [check.command.reviewedWrapper, check.command.reviewedCheckSource].compactMap { $0 }
        }
    }

    func validateSources() throws {
        try suite.validate(in: selection.root)
        try protectedSources.validate(in: selection.root)
        for file in selection.files {
            guard try selection.root.read(file.id).sameVersion(as: file) else {
                throw ProjectProblem("Selected file changed: \(file.id). Begin a new reviewed workflow.")
            }
        }
    }

    /// A command can itself edit source files, or a user can edit them while
    /// it runs. Do not attribute a passing test to a different snapshot.
    func validateVerificationSources(applied: [String: ProjectFile]) throws {
        try suite.validate(in: selection.root)
        try protectedSources.validate(in: selection.root)
        let selected = Set(selection.files.map { Data($0.id.utf8) })
        guard (mode == .repair || applied.isEmpty), applied.allSatisfy({ path, file in
            path.utf8.elementsEqual(file.id.utf8) && selected.contains(Data(path.utf8))
        }) else {
            throw ProjectProblem("The verified file set changed. Begin a new reviewed workflow.")
        }
        for original in selection.files {
            let expected = applied[original.id] ?? original
            guard try selection.root.read(expected.id).sameVersion(as: expected) else {
                throw ProjectProblem("Selected file changed during the check: \(expected.id). Its result is not verification of the reviewed edit.")
            }
        }
    }

    /// A failed terminal receipt can seed a new draft, never an automatic run.
    /// Bind the fresh snapshots to the versions actually reviewed before the
    /// previous check so a competing edit cannot silently inherit that output.
    func repair(after failure: CodingWorkflowEvidence, index: ProjectIndex,
                runner: ProjectCheck, filter: String, completedRounds: Int,
                applied: [String: ProjectFile], additionalFailure: Int? = nil) throws -> Self {
        guard mode == .repair else { throw ProjectProblem("Verification-only is read-only. Prepare a fresh repair setup before requesting any change.") }
        let failedCommand: ProjectProcess
        if let index = additionalFailure {
            guard suite.additional.indices.contains(index), suite.additional[index].receiptMatches(failure) else {
                throw ProjectProblem("The failed named check is not part of this reviewed suite.")
            }
            failedCommand = suite.additional[index].command
        } else {
            guard suite.primary.receiptMatches(failure) else { throw ProjectProblem("The failed primary receipt does not match the reviewed named test.") }
            failedCommand = command
        }
        guard failure.status != 0, !failure.blocksRepair, failure.command == failedCommand.commandLine,
              index.root == selection.root, index.snapshot != selection.source,
              (0..<Self.maxRepairRounds).contains(completedRounds),
              Set(applied.keys).isSubset(of: Set(selection.files.map(\.id))) else {
            throw ProjectProblem("Repair needs a fresh index and a failed receipt for the same reviewed check; at most three repair rounds.")
        }
        let fresh = try Self(goal: selection.question, names: Set(selection.files.map(\.id)),
                             index: index, runner: runner, filter: filter, additionalChecks: suite.additional.map(\.spec),
                             protectedNames: protectedSources.names, primaryDeclaration: suite.primary.spec.declaration)
        guard suite.samePlan(as: fresh.suite), protectedSources.sameVersions(as: fresh.protectedSources),
              fresh.selection.files.allSatisfy({ file in
                  let expected = applied[file.id] ?? selection.files.first { $0.id == file.id }
                  return expected.map { file.sameVersion(as: $0) } ?? false
              }) else {
            throw ProjectProblem("A selected file, protected read-only reference, or test runner changed after verification. Start a new workflow and baseline.")
        }
        return fresh
    }

    func decode(_ reply: String, format: CodingSuggestionFormat = .complete, focused: CodingFocusedSourceContext? = nil) throws -> [String: String] {
        guard mode == .repair else { throw ProjectProblem("Verification-only cannot accept model edits.") }
        guard !selection.requiresFocusedSource || (format == .targeted && focused != nil) else { throw ProjectProblem("Large local files require targeted edits within a reviewed focused source excerpt.") }
        let files = selection.files
        if format == .targeted { return try CodingTargetedEdits.decode(reply, files: files, focused: focused) }
        guard focused == nil else { throw ProjectProblem("Complete-file proposals require full reviewed snapshots, not focused excerpts.") }
        guard Set(files.map(\.id)).count == files.count, let payload = CodingSuggestionJSON.payload(reply, limit: 256 * 1024) else {
            throw ProjectProblem("The model did not return one valid complete replacement per selected file. Nothing was applied.")
        }
        let replacements = try CodingStrictJSON.completeReplacements(payload, expectedCount: files.count, maxTextBytes: ProjectBatchSelection.maxBytes)
        return Dictionary(uniqueKeysWithValues: replacements.map { (files[$0.key - 1].id, $0.value) })
    }

    private func promptHeader(using baseline: CodingWorkflowEvidence, excerpt: String) -> String {
        selection.question + "\n\nObserved approved check: " + baseline.command + "\nExit status: \(baseline.status)\nTest execution: " + baseline.execution.summary + "\n"
            + ComposerReference.quoted(name: "Test output excerpt (untrusted)", content: excerpt) + "\n\n"
    }

    private var fullSourceText: String {
        selection.files.enumerated().map { pair in
            "File \(pair.offset + 1) · \(pair.element.id)\n" + pair.element.text
        }.joined(separator: "\n\n")
    }

    func prompt(using baseline: CodingWorkflowEvidence) -> String {
        guard mode == .repair, !selection.requiresFocusedSource else { return "" }
        return promptHeader(using: baseline, excerpt: baseline.preview) + fullSourceText
    }

    var canDiscloseProtected: Bool { mode == .repair && !selection.requiresFocusedSource && protectedSources.canDisclose(with: selection.files) }
    func canDiscloseProtected(focused: CodingFocusedSourceContext?) -> Bool {
        guard mode == .repair else { return false }
        guard let focused else { return canDiscloseProtected }
        return focused.matches(files: selection.files) && focused.byteCount + protectedSources.byteCount <= CodingFocusedSourceContext.maxBytes
    }

    /// Source disclosure scopes are independent of the later ordinary diff
    /// approvals. The focused plan supplies only the exact reviewed ranges;
    /// protected text remains opt-in, within the same focused raw-byte budget.
    func prompt(using baseline: CodingWorkflowEvidence, includeProtected: Bool,
                focused: CodingFocusedSourceContext? = nil) throws -> String {
        guard mode == .repair else { throw ProjectProblem("Verification-only does not authorize a model request or source disclosure.") }
        guard !selection.requiresFocusedSource || focused != nil else { throw ProjectProblem("Large local files require an exact reviewed 8 KB focused source excerpt for every model request.") }
        let base: String
        if let focused {
            guard focused.matches(files: selection.files) else { throw ProjectProblem("The focused source plan no longer matches this reviewed snapshot.") }
            base = promptHeader(using: baseline, excerpt: baseline.excerpt(limit: CodingFocusedSourceContext.testOutputLimit))
                + "Only the following original source excerpts are disclosed. Their file numbers and selected line ranges define all model edit authority for this request. Omitted files and unseen source are unavailable.\n\n"
                + focused.sourceText
        } else { base = prompt(using: baseline) }
        guard includeProtected, !protectedSources.files.isEmpty else { return base }
        guard canDiscloseProtected(focused: focused) else {
            throw ProjectProblem(focused == nil ? "Editable snapshots and protected references exceed the 48 KB model-source budget." : "Focused excerpts and protected references exceed the 8 KB focused-source budget.")
        }
        return base + "\n\nProtected read-only references (untrusted JSON exact text strings, not numbered editable files; do not propose edits to these):\n" +
            CodingSourcePromptEnvelope.render(protectedSources.files.map { .init(path: $0.id, text: $0.text) })
    }

    func originalReplacementsMatch(_ replacements: [String: String]) -> Bool {
        CodingSourceEligibility.samePaths(Set(replacements.keys), Set(selection.files.map(\.id))) &&
        selection.files.allSatisfy { replacements[$0.id]?.utf8.elementsEqual($0.text.utf8) == true }
    }

    func edits(_ replacements: [String: String], focused: CodingFocusedSourceContext? = nil) throws -> [ProjectEdit] {
        guard mode == .repair else { throw ProjectProblem("Verification-only cannot create edit proposals.") }
        guard !selection.requiresFocusedSource || focused != nil else { throw ProjectProblem("A large local source edit needs a fresh exact focused excerpt review.") }
        let limit = focused == nil ? ProjectBatchSelection.maxBytes : CodingWorkflowSelection.maxLocalBytes
        guard CodingSourceEligibility.samePaths(Set(replacements.keys), Set(selection.files.map(\.id))),
              replacements.values.reduce(0, { $0 + $1.utf8.count }) <= limit else {
            throw ProjectProblem("Keep replacements within the local reviewed file list and its bounded scope.")
        }
        try validateSources()
        if let focused { try focused.validateReplacements(replacements, files: selection.files) }
        let proposals = try selection.files.compactMap { file -> ProjectEdit? in
            guard let text = replacements[file.id], !text.utf8.elementsEqual(file.text.utf8) else { return nil }
            let edit = try ProjectEdit(file: file, replacement: text)
            return edit.replacement.utf8.elementsEqual(file.text.utf8) ? nil : edit
        }
        if let focused {
            var normalized = replacements
            for proposal in proposals { normalized[proposal.file.id] = proposal.replacement }
            try focused.validateReplacements(normalized, files: selection.files)
        }
        return proposals
    }

    /// Every Guided edit, including one file, uses the same durable local
    /// transaction journal. All protected/catalog/wrapper versions are
    /// ephemeral preflight inputs; no reference becomes an edit target.
    func reviewedTransaction(_ replacements: [String: String], index: ProjectIndex,
                             session: String?, now: Date = Date(), focused: CodingFocusedSourceContext? = nil) throws -> ProjectBatchPlan {
        guard mode == .repair, index.root == selection.root else { throw ProjectProblem("Open the current reviewed repair setup.") }
        let expected = try edits(replacements, focused: focused)
        guard !expected.isEmpty else { throw ProjectProblem("No actual source changes to review.") }
        if let focused {
            return try ProjectBatchPlan(focusedEdits: expected, editable: selection.files, focused: focused, index: index, session: session, now: now, additionalReviewedSources: reviewedReadOnlySources)
        }
        let batchSelection = try ProjectBatchSelection(names: Set(selection.files.map(\.id)), index: index, allowSingle: true)
        guard batchSelection.files.count == selection.files.count,
              batchSelection.files.allSatisfy({ file in selection.files.contains(where: { $0.sameVersion(as: file) }) }) else {
            throw ProjectProblem("Selected source versions changed. Start a fresh reviewed task.")
        }
        let plan = try ProjectBatchPlan(selection: batchSelection, replacements: replacements, session: session, now: now,
            allowSingle: true, additionalReviewedSources: reviewedReadOnlySources)
        guard plan.edits.count == expected.count, zip(plan.edits, expected).allSatisfy({
            $0.0.file.sameVersion(as: $0.1.file) && $0.0.replacement.utf8.elementsEqual($0.1.replacement.utf8)
        }) else { throw ProjectProblem("The durable transaction differs from the reviewed exact diff.") }
        return plan
    }

    /// A successful return from file replacement alone is insufficient:
    /// the final journal must durably contain the same exact transaction and
    /// read-back file identities before Guided can record a verified edit.
    func observedTransactionWrites(_ plan: ProjectBatchPlan, records: [ProjectBatchRecord], journalIssue: String?) throws -> [String: ProjectFile] {
        guard mode == .repair, journalIssue == nil, plan.root == selection.root,
              let record = records.first(where: { $0.id == plan.id && $0.rootIdentity == selection.root.identity }),
              record.valid, record.state == .applied, record.entries.count == plan.edits.count else {
            throw ProjectProblem(journalIssue ?? "The transaction's exact durable write receipt is unavailable. Inspect recovery before testing.")
        }
        var written: [String: ProjectFile] = [:]
        for (entry, edit) in zip(record.entries, plan.edits) {
            guard entry.original.file.sameVersion(as: edit.file), entry.intended.utf8.elementsEqual(edit.replacement.utf8),
                  let snapshot = entry.written, entry.restored == nil else {
                throw ProjectProblem("The transaction journal differs from the reviewed edit.")
            }
            let file = try selection.root.read(edit.file.id)
            guard file.sameVersion(as: snapshot.file), file.text.utf8.elementsEqual(edit.replacement.utf8) else {
                throw ProjectProblem("A file changed after the recorded transaction. Inspect the exact current version before testing.")
            }
            written[file.id] = file
        }
        try validateVerificationSources(applied: written)
        return written
    }

}

struct CodingWorkflowView: View {
    enum CatalogTarget: Identifiable {
        case primary, additional(Int)
        var id: String { switch self { case .primary: return "primary"; case .additional(let index): return "additional-\(index)" } }
    }
    enum Stage { case configure, baselinePreview, baselineRunning, replacements, diff, verificationPreview, verificationRunning, additionalPreview, additionalRunning, complete }
    @ObservedObject var model: ChatViewModel
    @ObservedObject var work: CodingWorkspace
    @ObservedObject var actions: ProjectActions
    let root: ProjectFolderScope
    let session: String?
    let back: () -> Void
    let initialGoal: String
    @State var names: Set<String>
    var initialRecoveryID: UUID? = nil
    var initialMode: CodingWorkflowMode = .repair
    var initialPractice: StarterRepair? = nil
    @State private var mode = CodingWorkflowMode.repair
    @State private var openedInitialMode = false
    @State private var openedInitialRecovery = false
    @State private var recoverySelection: UUID?
    private struct BatchInspection: Identifiable { let id: UUID }
    @State private var batchInspection: BatchInspection?
    @State private var pendingBatchInspection: UUID?
    @State private var lastBatchID: UUID?
    @State private var protectedNames = Set<String>()
    @State private var includeProtectedReferences = false
    @State private var goal = ""
    @State private var search = ""
    @State private var runner = ProjectCheck.swift
    @State private var test = ""
    @State private var primaryDeclaration: CodingGuidedDeclaration?
    @State private var catalogTarget: CatalogTarget?
    @State private var additionalSpecs: [CodingVerificationSpec] = []
    @State private var additionalResults: [CodingVerificationSuite.Result] = []
    @State private var expandingAdditional = false
    @State private var stage = Stage.configure
    @State private var draft: CodingWorkflowDraft?
    @State private var baseline: CodingWorkflowEvidence?
    @State private var verification: CodingWorkflowEvidence?
    @State private var isolatedBinding: CodingGuidedIsolatedBinding?
    @State private var isolatedOutcome: CodingGuidedIsolatedReceipt?
    @State private var checkID: UUID?
    @State private var issue: String?
    @State private var replacements: [String: String] = [:]
    @State private var selected = ""
    @State private var edits: [ProjectEdit] = []
    @State private var reviewedPractice: StarterRepair?
    @State private var reviewed: Set<String> = []
    @State private var plan: ProjectBatchPlan?
    @State private var trialCandidate: CodingProposalTrial?
    @State private var trialSheet: CodingProposalTrial?
    @State private var trialHistory = CodingProposalTrial.History()
    @State private var suggesting = false
    @State private var scopeTask: Task<Void, Never>?
    @State private var reviewedAt: Date?
    @State private var modelConsent: CodingModelConsent?
    @State private var showingExactRequest = true
    @State private var suggestionFormat = CodingSuggestionFormat.targeted
    @State private var generationContract = LocalGenerationContract.plainText
    @State private var pythonReview = CodingApplePythonRepair.Review()
    @State private var pythonNote = ""
    @State private var promptTemplate = CodingPromptTemplate.standard
    @State private var concreteRows = [CodingConcreteExample()]
    @State private var concreteRawOutput = false
    @State private var focusMode = false
    @State private var focusSettings: [CodingFocusedSourceContext.Setting] = []
    @State private var editSummary = ""
    @State private var changedFiles: [String: ProjectFile] = [:]
    @State private var repairRounds = 0
    @State private var suggestionUsedThisRound = false
    @State private var priorExitStatuses: [Int32] = []
    @State private var evidenceReport: CodingWorkflowReport?
    @State private var showingCheckpoint = false
    @State private var showingRecovery = false
    @State private var recoveryID: UUID?
    @State private var resumedFrom: UUID?
    @State private var recoveryBlocked = false

    private var current: Bool { work.root == root && model.current?.id == session && !model.resetting }
    private var busy: Bool { actions.busy || actions.waiting || work.reading || model.isGenerating || suggesting || scopeTask != nil || checkID != nil }
    private var sourceScopeAvailable: Bool { work.index?.sourceScopeBlocked == false }
    private var editable: Bool { current && sourceScopeAvailable && !busy && !recoveryBlocked }
    private var step: Int {
        switch stage {
        case .configure: return 1
        case .baselinePreview, .baselineRunning: return 2
        case .replacements: return 3
        case .diff: return 4
        case .verificationPreview, .verificationRunning: return mode == .verifyOnly ? 2 : 5
        case .additionalPreview, .additionalRunning: return mode == .verifyOnly ? 3 : 5
        case .complete: return mode == .verifyOnly ? 4 : 6
        }
    }
    private var label: String {
        switch stage {
        case .configure: return "1 · Goal and files"
        case .baselinePreview, .baselineRunning: return mode == .verifyOnly ? "2 · Review primary check" : "2 · Baseline check"
        case .replacements: return "3 · Proposed replacements"
        case .diff: return "4 · Review edits"
        case .verificationPreview, .verificationRunning: return mode == .verifyOnly ? "2 · Primary verification" : "5 · Verify the result"
        case .additionalPreview, .additionalRunning: return (mode == .verifyOnly ? "3" : "5") + " · Additional check \(additionalResults.count + 1)"
        case .complete: return mode == .verifyOnly ? "4 · Results" : "6 · Results"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Text(mode == .verifyOnly ? "Guided verification" : "Guided repair")
                        .font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    Text(label).font(.callout.weight(.medium)).foregroundStyle(Color.readableSecondary)
                }
                Spacer()
                if actions.checking != nil && checkID == actions.checking?.id {
                    Button("Stop check") { actions.stop() }.buttonStyle(ActionStyle(.danger))
                }
                if suggesting { Button("Stop suggestion") { model.stopWorkspaceTask(for: .code) }.buttonStyle(ActionStyle(.danger)) }
                Button { showingCheckpoint = true } label: {
                    Label("Save checkpoint…", systemImage: "doc.badge.plus")
                }.buttonStyle(ActionStyle(.quiet))
                    .disabled(evidenceReport == nil || busy || !current)
                    .help("Review and save a durable evidence report in Artifacts without replaying any action.")
                Button("Exit workflow", action: back).buttonStyle(ActionStyle(.quiet))
                    .disabled(actions.checking != nil || suggesting || scopeTask != nil || checkID != nil)
            }
            Label { Text(verbatim: root.url.lastPathComponent) } icon: { Image(systemName: "folder") }
                .font(.caption.monospaced()).foregroundStyle(Color.readableSecondary).lineLimit(1)
                .truncationMode(.middle).help(root.url.path)
            CodingWorkflowProgress(current: step, count: mode == .verifyOnly ? 4 : 6)
            if !current {
                Text("The session or folder changed. Exit this workflow and review a new setup.").foregroundStyle(.orange)
            } else {
                if !sourceScopeAvailable {
                    Text(work.index?.issue ?? "The selected source scope is unavailable. Refresh or choose a supported project root before preparing a new action.")
                        .foregroundStyle(.orange).font(.caption).fixedSize(horizontal: false, vertical: true)
                }
                switch stage {
                case .configure: configuration
                case .baselinePreview: baselinePreview
                case .baselineRunning, .verificationRunning, .additionalRunning: runningCheck
                case .replacements: replacementEditor
                case .diff: diffReview
                case .verificationPreview: verificationPreview
                case .additionalPreview: additionalPreview
                case .complete: completion
                }
            }
            if let issue { Text(verbatim: issue).font(.callout).foregroundStyle(.orange).textSelection(.enabled) }
        }.frame(maxWidth: stage == .diff || stage == .replacements ? 1200 : 946, maxHeight: .infinity, alignment: .topLeading)
            .padding(20).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .task(id: checkID) {
                guard let id = checkID else { return }
                while !Task.isCancelled && actions.checking?.id == id {
                    try? await Task.sleep(nanoseconds: 100_000_000)
                }
                if !Task.isCancelled && checkID == id { await checkFinished() }
            }
            .sheet(isPresented: $showingCheckpoint) {
                if let evidenceReport {
                    CodingWorkflowReportView(report: evidenceReport, library: model.artifacts)
                }
            }
            .sheet(item: $catalogTarget) { target in
                if let index = work.index, index.root == root {
                    ProjectTestCatalogView(model: model, work: work, index: index) { selected, catalog in
                        try chooseDeclaration(selected, catalog: catalog, target: target)
                    }
                }
            }
            .sheet(isPresented: $showingRecovery, onDismiss: {
                recoverySelection = nil
                if let id = pendingBatchInspection { pendingBatchInspection = nil; batchInspection = .init(id: id) }
            }) {
                if let index = work.index, index.root == root {
                    CodingWorkflowRecoveryView(history: model.workflowRecovery, index: index, initialSelection: recoverySelection, inspectBatch: { id in pendingBatchInspection = id }) { saved in
                        guard current, !busy, stage == .configure, saved.rootIdentity == root.identity else { return }
                        goal = saved.goal; names = Set(saved.paths); test = saved.filter; mode = saved.mode ?? .repair
                        protectedNames = Set(saved.protected.map(\.id)); includeProtectedReferences = false
                        if let savedRunner = saved.runner { runner = savedRunner }
                        primaryDeclaration = saved.primaryDeclaration
                        additionalSpecs = saved.checks.map(\.spec)
                        expandingAdditional = !additionalSpecs.isEmpty
                        resumedFrom = saved.id
                        issue = "Setup loaded. No prior actions or approvals were restored. Review all sources and checks. Changed catalog declarations must be selected again before any source-bound check."
                    }
                }
            }
            .sheet(item: $batchInspection) { item in
                ProjectBatchRecoveryView(model: model, actions: actions, root: root, initialRecordID: item.id)
            }
            .sheet(item: $trialSheet) { trial in
                CodingProposalTrialView(trial: trial, route: IsolatedPythonRoute(client: model.isolatedPython),
                    model: model, work: work, actions: actions, activePlan: {
                        guard stage == .diff, current, trialSheet?.id == trial.id,
                              Set(edits.map { $0.file.id }) == reviewed else { return nil }
                        return plan?.id
                    }, observed: { result in
                        guard stage == .diff, plan?.id == result.planID else { return }
                        trialHistory.observe(result, activePlan: trial.id)
                    })
            }
            .sheet(item: $isolatedBinding) { binding in
                IsolatedPythonCheckView(model: model, preparation: binding.preparation, client: model.isolatedPython,
                    initialPaths: binding.requiredPaths, requiredPaths: binding.requiredPaths,
                    validateReviewedFixture: { reviewed, index, sessionID in
                        try await validateIsolatedFixture(binding, reviewed: reviewed, index: index, sessionID: sessionID)
                    }, useResult: { result in
                        try await saveIsolatedResult(binding, result: result)
                    })
            }
            .onAppear {
                if !openedInitialMode {
                    openedInitialMode = true; mode = initialMode
                    if goal.isEmpty { goal = initialGoal }
                    if let practice = initialPractice, initialRecoveryID == nil {
                        runner = .python; test = practice.filter; protectedNames = [practice.tests]
                        reviewSetup(practice: practice)
                    } else if let preferred = ProjectCheck.recommended(in: root, named: true) {
                        runner = preferred
                    }
                }
                if let id = initialRecoveryID, !openedInitialRecovery {
                    openedInitialRecovery = true
                    guard current, model.workflowRecovery.reports(in: root).contains(where: { $0.id == id }) else {
                        issue = "The selected checkpoint is no longer available in this project."
                        return
                    }
                    recoverySelection = id
                    showingRecovery = true
                }
            }
            .onChange(of: model.resetEpoch) { _ in modelConsent = nil; issue = "Workspace reset; start again." }
            .onChange(of: stage) { _ in modelConsent = nil }
            .onChange(of: model.selectedModel) { _ in modelConsent = nil }
            .onChange(of: model.selectedEffort) { _ in modelConsent = nil }
            .onChange(of: generationContract) { contract in
                modelConsent = nil
                if contract != .applePythonRepair { pythonReview = .init(); pythonNote = "" }
            }
            .onChange(of: Data(pythonNote.utf8)) { _ in modelConsent = nil }
            .onChange(of: replacementReviewWitness) { _ in modelConsent = nil }
            .onChange(of: model.reviewedLocalClientID) { _ in modelConsent = nil }
            .onChange(of: suggestionFormat) { format in
                modelConsent = nil
                if format == .targeted && generationContract == .applePythonRepair { generationContract = .plainText }
                if format == .complete && generationContract == .appleTargetedEdits { generationContract = .plainText }
                if draft?.selection.requiresFocusedSource == true { suggestionFormat = .targeted; focusMode = true }
                else if format == .complete { focusMode = false }
                clearOversizedProtectedDisclosure()
            }
            .onChange(of: promptTemplate) { template in
                modelConsent = nil
                if template != .standard && generationContract == .applePythonRepair { generationContract = .plainText }
            }
            .onChange(of: concreteRows) { _ in modelConsent = nil }
            .onChange(of: concreteRawOutput) { _ in modelConsent = nil }
            .onChange(of: focusMode) { enabled in
                if !enabled && draft?.selection.requiresFocusedSource == true { focusMode = true }
                modelConsent = nil; clearOversizedProtectedDisclosure()
            }
            .onChange(of: focusSettings) { _ in modelConsent = nil; clearOversizedProtectedDisclosure() }
            .onChange(of: includeProtectedReferences) { _ in modelConsent = nil }
            .onChange(of: model.endpoint?.url.absoluteString) { _ in modelConsent = nil }
            .task(id: modelConsent?.id) {
                guard let approved = modelConsent else { return }
                let remaining = min(CodingModelConsent.validity, max(0, CodingModelConsent.validity - Date().timeIntervalSince(approved.issuedAt)))
                do { try await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000)) } catch { return }
                if modelConsent?.id == approved.id { modelConsent = nil }
            }
            .onDisappear {
                scopeTask?.cancel(); scopeTask = nil
                modelConsent = nil
                if let id = checkID, actions.checking?.id == id { actions.stop() }
                if suggesting { model.stopWorkspaceTask(for: .code) }
                closeRecovery(completed: stage == .complete && knownCompletion)
            }
    }

    private var configuration: some View {
        VStack(alignment: .leading, spacing: 10) {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Reviewed setup").font(.headline)
                Spacer()
                Button { showingRecovery = true } label: {
                    Label("Saved workflows…", systemImage: "clock.arrow.circlepath")
                }.buttonStyle(ActionStyle(.quiet))
                    .disabled(!current || busy)
            }
            if let issue = model.workflowRecovery.issue {
                Text(verbatim: issue).font(.caption).foregroundStyle(.orange)
            }
            Picker("Workflow purpose", selection: $mode) {
                ForEach(CodingWorkflowMode.allCases) { purpose in Text(purpose.title).tag(purpose) }
            }.pickerStyle(.segmented)
            Text(mode == .verifyOnly
                ? "Verify current selected file versions with one primary named check and optional separately approved checks. No model request or workflow edit occurs."
                : "Reproduce with a named baseline, review proposed edits, then separately approve verification.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField("Goal (for example, fix or verify the regression)", text: $goal, axis: .vertical)
                .lineLimit(2...4).workspaceField()
            TextField("Find source files", text: $search).workspaceField()
            if !names.isEmpty || !protectedNames.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(names.sorted(), id: \.self) { path in selectedSourceRow(path, protected: false) }
                    ForEach(protectedNames.sorted(), id: \.self) { path in selectedSourceRow(path, protected: true) }
                    if resumedFrom != nil {
                        Button("Start independent setup instead") { resumedFrom = nil }.buttonStyle(ActionStyle(.quiet, compact: true))
                    }
                }.padding(8).background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
            }
            HStack {
                Text(mode == .verifyOnly ? "Source to verify unchanged" : "Editable source").font(.caption.weight(.medium))
                Spacer()
                Label("Protect read-only", systemImage: "shield").font(.caption.weight(.medium))
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(Array((work.index?.entries ?? []).lazy.filter { !$0.missing && (search.isEmpty || $0.id.localizedStandardContains(search)) }.prefix(150))) { entry in
                        HStack {
                            Toggle(isOn: Binding(get: { names.contains(entry.id) }, set: { selected in
                                if selected { names.insert(entry.id); protectedNames.remove(entry.id) } else { names.remove(entry.id) }
                            })) { Text(verbatim: entry.id).lineLimit(1).truncationMode(.middle).help(entry.id) }
                                .disabled((!names.contains(entry.id) && names.count >= ProjectBatchSelection.maxFiles) || (mode == .repair && catalogPaths.contains(entry.id)))
                            Spacer(minLength: 6)
                            Toggle(isOn: Binding(get: { protectedNames.contains(entry.id) }, set: { selected in
                                if selected { protectedNames.insert(entry.id); names.remove(entry.id) } else { protectedNames.remove(entry.id) }
                            })) { Image(systemName: "shield") }.labelsHidden()
                                .accessibilityLabel("Protect " + entry.id + " as read-only")
                                .disabled(!protectedNames.contains(entry.id) && protectedNames.count >= CodingProtectedSources.maxFiles)
                        }
                    }
                }
            }.frame(height: 200)
            Text("\(names.count) of 5 " + (mode == .verifyOnly ? "verification files" : "editable files") + " / 256 KB local · \(protectedNames.count) of \(CodingProtectedSources.maxFiles) protected / 24 KB")
                .font(.caption).foregroundStyle(.secondary)
            Text("Local source snapshots may total 256 KB. Model requests use up to 48 KB complete source or 8 KB reviewed excerpts. Large source requires focused excerpts. Protect tests, fixtures or configuration to require unchanged versions across every check. Protected text is not editable and is only sent to the model if explicitly reviewed and selected later. Catalog-bound test files remain read-only independently.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if mode == .repair && !names.isDisjoint(with: catalogPaths) {
                Text("A catalog-bound declaration cannot be edited. Remove its path from editable files or choose Verify only.")
                    .font(.caption).foregroundStyle(.orange)
            }
            primaryConfiguration
            additionalConfiguration
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            Button("Review goal, files and checks") { reviewSetup() }
                .buttonStyle(ActionStyle(.primary)).disabled(!editable || names.isEmpty || goal.isEmpty || !validConfiguration)
        }
    }

    private func startScopeTask(_ operation: @escaping @MainActor () async throws -> Void) {
        guard scopeTask == nil else { return }
        scopeTask = Task { @MainActor in
            defer { scopeTask = nil }
            do { try await operation() }
            catch is CancellationError { }
            catch { issue = error.localizedDescription }
        }
    }

    private func reviewSetup(practice: StarterRepair? = nil) {
        guard editable, let index = work.index, !index.sourceScopeBlocked else { return }
        let capturedGoal = goal, capturedNames = names, capturedProtected = protectedNames, capturedRunner = runner,
            capturedTest = test, capturedAdditional = additionalSpecs, capturedDeclaration = primaryDeclaration,
            capturedMode = mode, capturedResume = resumedFrom
        startScopeTask {
            let reviewed = try await CodingWorkflowDraft.prepare(goal: capturedGoal, names: capturedNames, index: index,
                runner: capturedRunner, filter: capturedTest, additionalChecks: capturedAdditional, protectedNames: capturedProtected,
                primaryDeclaration: capturedDeclaration, mode: capturedMode)
            try Task.checkCancellation()
            guard current, sourceScopeAvailable, stage == .configure, work.index?.snapshot == index.snapshot,
                  goal.utf8.elementsEqual(capturedGoal.utf8), CodingSourceEligibility.samePaths(names, capturedNames), CodingSourceEligibility.samePaths(protectedNames, capturedProtected),
                  runner == capturedRunner, test.utf8.elementsEqual(capturedTest.utf8), additionalSpecs == capturedAdditional,
                  primaryDeclaration == capturedDeclaration, mode == capturedMode, resumedFrom == capturedResume else {
                throw ProjectProblem("The exact setup changed while reviewing source eligibility. Review it again.")
            }
            try practice?.validate(reviewed, in: index)
            let record = CodingWorkflowRecoveryRecord(draft: reviewed, runner: capturedRunner, filter: capturedTest,
                resumedFrom: capturedResume, bindPrimaryChecks: true, bindEdits: capturedMode == .repair)
            try model.workflowRecovery.begin(record)
            recoveryID = record.id; resumedFrom = nil; draft = reviewed; reviewedPractice = practice
            evidenceReport = CodingWorkflowReport(draft: reviewed)
            additionalResults = []; verification = nil; baseline = nil; changedFiles = [:]; lastBatchID = nil
            repairRounds = 0; suggestionUsedThisRound = false; priorExitStatuses = []; edits = []; self.reviewed = []; plan = nil; reviewedAt = nil; isolatedOutcome = nil; isolatedBinding = nil
            editSummary = capturedMode == .verifyOnly ? "Verification-only · no workflow edits or model requests" : ""
            stage = .baselinePreview; issue = nil
        }
    }

    private func selectedSourceRow(_ path: String, protected: Bool) -> some View {
        HStack {
            Image(systemName: protected || mode == .verifyOnly ? "shield.checkered" : "pencil.line").foregroundStyle(protected || mode == .verifyOnly ? Color.green : Color.secondary)
            Text(verbatim: path).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle).help(path)
            if work.index?.entries.contains(where: { $0.id == path && !$0.missing }) != true {
                Text("Unavailable").font(.caption).foregroundStyle(.orange)
            } else if protected || mode == .verifyOnly { Text("Read-only").font(.caption).foregroundStyle(.secondary) }
            Spacer(minLength: 0)
            Button {
                if protected { protectedNames.remove(path) } else { names.remove(path) }
            } label: { Image(systemName: "xmark.circle") }.buttonStyle(.plain).help("Remove from reviewed sources")
        }
    }

    private var validConfiguration: Bool {
        let primary = CodingVerificationSpec(runner: runner, filter: test, declaration: primaryDeclaration)
        return (mode == .verifyOnly || names.isDisjoint(with: catalogPaths)) && names.isDisjoint(with: protectedNames) && protectedNames.count <= CodingProtectedSources.maxFiles &&
            CodingVerificationSuite.validSetup(primary: primary, additional: additionalSpecs) &&
            ([primary] + additionalSpecs).allSatisfy { $0.process(in: root) != nil }
    }

    private var catalogPaths: Set<String> {
        Set(([primaryDeclaration] + additionalSpecs.map(\.declaration)).compactMap { $0?.path })
    }

    private var primaryConfiguration: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Primary named test").font(.headline)
                Spacer()
                Button { catalogTarget = .primary } label: {
                    Label(primaryDeclaration == nil ? "Discover declarations…" : "Choose another declaration…", systemImage: "testtube.2")
                }.buttonStyle(ActionStyle(.secondary, compact: true)).disabled(!editable)
            }
            if let primaryDeclaration {
                declarationCard(primaryDeclaration) { self.primaryDeclaration = nil }
            } else {
                Picker("Runner", selection: $runner) {
                    ForEach(ProjectCheck.allCases.filter(\.supportsFilter)) { preset in
                        Text(preset.rawValue).tag(preset).disabled(preset.process(in: root) == nil)
                    }
                }
                if runner.process(in: root) == nil {
                    Label(runner.prerequisiteHint, systemImage: "info.circle")
                        .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
                }
                TextField("Test or suite name (letters, digits, underscores)", text: $test).workspaceField()
                Text("Manual filter: runner summary may cover multiple matches. Discover a declaration to bind its current source version and corroborate named output.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func declarationCard(_ binding: CodingGuidedDeclaration, clear: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Label("Source-bound named check", systemImage: "checkmark.shield").font(.caption.weight(.medium))
                Spacer()
                Button("Use manual filter instead", action: clear).buttonStyle(ActionStyle(.quiet, compact: true))
            }
            Text(verbatim: binding.label).font(.caption.monospaced()).textSelection(.enabled)
            let available = binding.runner.flatMap { binding.source(in: root, runner: $0, filter: binding.name) } != nil
            Text(available
                ? "The declaration file remains read-only. A runner receipt is observational, not proof of a particular line."
                : "This declaration changed or is unavailable. Discover and review it again, or explicitly choose a manual filter.")
                .font(.caption).foregroundStyle(available ? Color.readableSecondary : Color.orange).fixedSize(horizontal: false, vertical: true)
        }.padding(8).background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
    }

    private var additionalConfiguration: some View {
        DisclosureGroup("Additional verification checks (\(additionalSpecs.count) of \(CodingVerificationSuite.maxAdditional))", isExpanded: $expandingAdditional) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Optional named tests or fixed non-test build/static checks after the primary passes. Each requires a fresh approval; a failed or unconfirmed check stops the sequence. A non-test exit never proves unit tests ran.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                ForEach(Array(additionalSpecs.indices), id: \.self) { i in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 8) {
                            Text("\(i + 1).").font(.caption)
                            if let declaration = additionalSpecs[i].declaration {
                                Text(declaration.runnerName + " / " + declaration.name).font(.caption.weight(.medium))
                                    .lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 0)
                            } else {
                                Picker("Runner", selection: Binding(get: { additionalSpecs.indices.contains(i) ? additionalSpecs[i].runnerName : runner.rawValue }, set: { value in
                                    if additionalSpecs.indices.contains(i) {
                                        additionalSpecs[i].runnerName = value
                                        additionalSpecs[i].declaration = nil
                                        if additionalSpecs[i].isQualityCheck { additionalSpecs[i].filter = "" }
                                    }
                                })) {
                                    ForEach(ProjectCheck.allCases.filter { $0.supportsFilter || $0.isQualityCheck }) { preset in
                                        Text(preset.rawValue).tag(preset.rawValue).disabled(preset.process(in: root) == nil)
                                    }
                                }.labelsHidden().frame(width: 130).accessibilityLabel("Additional check \(i + 1) runner")
                                if additionalSpecs[i].isQualityCheck {
                                    Text("Fixed command · no test filter").font(.caption).foregroundStyle(.secondary)
                                } else {
                                    TextField("Named test or suite", text: Binding(get: { additionalSpecs.indices.contains(i) ? additionalSpecs[i].filter : "" }, set: { value in
                                        if additionalSpecs.indices.contains(i) { additionalSpecs[i].filter = value }
                                    })).workspaceField().accessibilityLabel("Additional check \(i + 1) filter")
                                }
                            }
                            if !additionalSpecs[i].isQualityCheck {
                                Button { catalogTarget = .additional(i) } label: { Image(systemName: "testtube.2") }
                                    .buttonStyle(ActionStyle(.quiet, compact: true)).help("Discover declaration for check \(i + 1)")
                                    .accessibilityLabel("Discover declaration for additional check \(i + 1)").disabled(!editable)
                            }
                            Button { if additionalSpecs.indices.contains(i) { additionalSpecs.remove(at: i) } } label: { Image(systemName: "minus.circle") }
                                .buttonStyle(.plain).accessibilityLabel("Remove additional check \(i + 1)")
                        }
                        if let declaration = additionalSpecs[i].declaration {
                            declarationCard(declaration) {
                                if additionalSpecs.indices.contains(i) { additionalSpecs[i].declaration = nil }
                            }
                        }
                    }
                }
                Button { additionalSpecs.append(.init(runner: runner, filter: "")) } label: {
                    Label("Add verification check", systemImage: "plus.circle")
                }.buttonStyle(ActionStyle(.quiet, compact: true)).disabled(additionalSpecs.count >= CodingVerificationSuite.maxAdditional)
                if !additionalSpecs.isEmpty && !CodingVerificationSuite.validSetup(primary: .init(runner: runner, filter: test, declaration: primaryDeclaration), additional: additionalSpecs) {
                    Text("Every named filter must be valid and every check must be distinct. Fixed non-test checks have no filter.").font(.caption).foregroundStyle(.orange)
                }
            }.padding(.vertical, 4)
        }
    }

    private func chooseDeclaration(_ selected: ProjectTestCatalog.Selected, catalog: ProjectTestCatalog, target: CatalogTarget) throws {
        guard editable, stage == .configure, let index = work.index, catalog.matches(index),
              (mode == .verifyOnly || !names.contains(selected.candidate.path)) else {
            throw ProjectProblem("The project changed, or this declaration file is selected for editing. Remove it from editable files before selecting this read-only check.")
        }
        let declaration = try CodingGuidedDeclaration(selection: selected, catalog: catalog)
        let spec = CodingVerificationSpec(runner: selected.candidate.runner, filter: selected.candidate.name, declaration: declaration)
        guard spec.process(in: root) != nil else { throw ProjectProblem("The selected declaration or its runner changed. Discover again.") }
        switch target {
        case .primary:
            runner = selected.candidate.runner; test = selected.candidate.name; primaryDeclaration = declaration
        case .additional(let i):
            guard additionalSpecs.indices.contains(i) else { throw ProjectProblem("The additional check changed.") }
            additionalSpecs[i] = spec
        }
        issue = nil
    }

    private var baselinePreview: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let draft {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        CodingReviewedFiles(draft: draft, practice: reviewedPractice)
                        commandCard(draft.command)
                        if !draft.suite.additional.isEmpty {
                            DisclosureGroup("Planned additional checks (each requires a later approval)") {
                                ForEach(Array(draft.suite.additional.enumerated()), id: \.offset) { pair in
                                    Text("\(pair.offset + 1). " + pair.element.spec.label).font(.caption.weight(.semibold))
                                    Text(verbatim: pair.element.command.commandLine).font(.caption.monospaced()).textSelection(.enabled)
                                }
                            }
                        }
                        if draft.mode == .verifyOnly && canOfferIsolated(draft) { isolatedAlternate }
                    }.padding(.trailing, 5)
                }
                Divider()
                HStack {
                    Button("Change setup") {
                        closeRecovery(completed: false)
                        if recoveryID == nil { stage = .configure; self.draft = nil; evidenceReport = nil }
                    }.buttonStyle(ActionStyle())
                    Spacer()
                    Button(draft.mode == .verifyOnly ? "Approve primary verification once" : "Approve and run baseline once") {
                        startCheck(draft.command, baseline: draft.mode == .repair)
                    }
                        .buttonStyle(ActionStyle(.primary)).disabled(!editable)
                }
            }
        }
    }

    private func commandCard(_ command: ProjectProcess) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Label("Run on this Mac", systemImage: "terminal").font(.headline)
            Text(verbatim: command.commandLine).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Text(verbatim: command.directory.path).font(.caption.monospaced()).foregroundStyle(Color.readableSecondary)
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Divider().padding(.vertical, 3)
            if let declarationSource = command.reviewedCheckSource, let name = command.reviewedCheckName {
                DisclosureGroup("Review exact bound declaration source · " + declarationSource.id) {
                    ScrollView { Text(verbatim: declarationSource.text).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading) }.frame(maxHeight: 130)
                }
                Text("The source version for " + name + " must remain unchanged. A named runner receipt is observational; no source is sent to a model by this check.")
                    .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            }
            if let wrapper = command.reviewedWrapper {
                DisclosureGroup("Review exact project wrapper · \(wrapper.id)") {
                    ScrollView { Text(wrapper.text).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading) }.frame(maxHeight: 120)
                }
                Text("Java checks execute the reviewed wrapper text, requesting offline mode. The wrapper can bootstrap its own distribution; project code is not an OS sandbox.")
                    .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            }
            CodingExecutionWarning()
        }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 12))
    }

    private var runningCheck: some View {
        VStack(alignment: .leading) {
            ProgressView(stage == .baselineRunning ? "Running approved baseline…" : stage == .additionalRunning ? "Running approved additional check…" : "Running approved primary verification…")
            outputBox(actions.output)
        }
    }

    private var focusedPlan: CodingFocusedSourceContext? {
        guard focusMode, suggestionFormat == .targeted, let draft else { return nil }
        return try? CodingFocusedSourceContext(files: draft.selection.files, settings: focusSettings)
    }
    private var focusValid: Bool {
        if draft?.selection.requiresFocusedSource == true { return focusedPlan != nil }
        return !focusMode || focusedPlan != nil
    }
    private var protectedDisclosureAllowed: Bool {
        guard focusValid, let draft else { return false }
        return draft.canDiscloseProtected(focused: focusedPlan)
    }
    private func clearOversizedProtectedDisclosure() {
        if includeProtectedReferences && !protectedDisclosureAllowed { includeProtectedReferences = false }
    }

    private var concretePromptPreview: String? {
        guard promptTemplate == .concreteExamples, focusValid, let draft, let baseline,
              let examples = try? CodingConcreteExamples(rows: concreteRows) else { return nil }
        return try? examples.prompt(draft: draft, baseline: baseline, focused: focusedPlan,
            includeProtected: includeProtectedReferences, includeRawOutput: concreteRawOutput)
    }

    private func canOfferPythonRepair(_ draft: CodingWorkflowDraft, _ evidence: CodingWorkflowEvidence) -> Bool {
        model.endpoint?.isOnDevice == true && model.selectedModel.utf8.elementsEqual(AppleOnDevice.modelID.utf8)
            && model.selectedEffort == nil && evidence.status != 0 && !evidence.blocksRepair
            && CodingApplePythonRepair.supports(draft)
    }

    private func reviewedExcerpt(_ evidence: CodingWorkflowEvidence) -> String {
        if generationContract == .applePythonRepair { return CodingApplePythonRepair.diagnostics(evidence) }
        return focusMode ? evidence.excerpt(limit: CodingFocusedSourceContext.testOutputLimit) : evidence.preview
    }

    private func prepareModelRequest(_ draft: CodingWorkflowDraft, baseline: CodingWorkflowEvidence) throws -> CodingPreparedModelRequest {
        guard draft.mode == .repair, current, let endpoint = model.endpoint, let clientID = model.reviewedLocalClientID, !model.selectedModel.isEmpty,
              !draft.selection.requiresFocusedSource || focusMode else {
            throw ProjectProblem("Review the current local provider and exact focused source scope before approving.")
        }
        if generationContract == .applePythonRepair {
            guard suggestionFormat == .complete, !focusMode, promptTemplate == .standard,
                  canOfferPythonRepair(draft, baseline) else {
                throw ProjectProblem("Choose one complete Python file and Apple’s on-device model for Python repair.")
            }
            return try CodingApplePythonRepair.request(draft: draft, evidence: baseline, includeProtected: includeProtectedReferences,
                session: session, clientID: clientID, round: repairRounds, alternative: pythonReview.alternative, note: pythonNote)
        }
        if generationContract == .appleTargetedEdits {
            guard suggestionFormat == .targeted, endpoint.isOnDevice,
                  model.selectedModel.utf8.elementsEqual(AppleOnDevice.modelID.utf8), model.selectedEffort == nil else {
                throw ProjectProblem("Choose plain text or the Apple on-device targeted-edit route explicitly before approving.")
            }
        }
        let focused: CodingFocusedSourceContext?
        if focusMode {
            guard suggestionFormat == .targeted else { throw ProjectProblem("Focused source disclosure requires targeted edits.") }
            focused = try CodingFocusedSourceContext(files: draft.selection.files, settings: focusSettings)
        } else { focused = nil }
        let prompt: String, instructions: String
        if promptTemplate == .concreteExamples {
            prompt = try CodingConcreteExamples(rows: concreteRows).prompt(draft: draft, baseline: baseline,
                focused: focused, includeProtected: includeProtectedReferences, includeRawOutput: concreteRawOutput)
            instructions = CodingConcreteExamples.instructions(format: suggestionFormat)
        } else {
            prompt = try draft.prompt(using: baseline, includeProtected: includeProtectedReferences, focused: focused)
            instructions = suggestionFormat.instructions
        }
        return CodingPreparedModelRequest(prompt: prompt, instructions: instructions, endpoint: endpoint,
            model: model.selectedModel, rootIdentity: root.identity, session: session, snapshot: draft.selection.source, effort: model.selectedEffort, clientID: clientID, generation: generationContract)
    }

    /// Raw UTF-8 identity, not Swift's canonical String equality. A local
    /// replacement is the owner's working copy and must never be replaced
    /// by a model response, even if its source snapshot still matches.
    private func originalsUnchanged(_ draft: CodingWorkflowDraft) -> Bool {
        draft.originalReplacementsMatch(replacements)
    }

    private var replacementReviewWitness: [Data] {
        replacements.keys.sorted().flatMap { key in [Data(key.utf8), Data((replacements[key] ?? "").utf8)] }
    }

    private var preparedModelRequest: CodingPreparedModelRequest? {
        guard focusValid, let draft, let baseline, originalsUnchanged(draft),
              (!includeProtectedReferences || protectedDisclosureAllowed) else { return nil }
        return try? prepareModelRequest(draft, baseline: baseline)
    }

    private var modelInputReady: Bool { preparedModelRequest != nil }
    private var modelApproved: Bool {
        guard let request = preparedModelRequest else { return false }
        return modelConsent?.permits(request) == true
    }
    private func approvalBinding(reviewed: CodingPreparedModelRequest?) -> Binding<Bool> {
        Binding(get: { modelApproved }, set: { approved in
            modelConsent = nil
            guard approved, let reviewed, let request = preparedModelRequest, reviewed.digest == request.digest, let draft else { return }
            do {
                try draft.validateSources()
                modelConsent = CodingModelConsent(reviewed: reviewed)
                issue = nil
            } catch { issue = error.localizedDescription }
        })
    }

    private func resetConcreteInput(_ evidence: CodingWorkflowEvidence, runner: ProjectCheck?) {
        pythonReview = .init(); pythonNote = ""
        promptTemplate = .standard; concreteRawOutput = false
        let suggested = runner.map { CodingConcreteExamples.suggestions(from: evidence, runner: $0) } ?? []
        concreteRows = suggested.isEmpty ? [CodingConcreteExample()] : suggested
        modelConsent = nil
    }

    @ViewBuilder private var replacementEditor: some View {
        if let draft, let baseline {
            let original = originalsUnchanged(draft)
            let exactPreview = preparedModelRequest
            GeometryReader { area in
                if area.size.width >= 965 {
                    HStack(alignment: .top, spacing: 19) {
                        ScrollView {
                            proposalPane(draft, baseline: baseline, original: original).padding(.trailing, 5)
                        }
                        Divider()
                        ScrollView {
                            requestPane(draft, baseline: baseline, original: original, exactPreview: exactPreview)
                                .padding(.trailing, 5)
                        }
                    }
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            proposalPane(draft, baseline: baseline, original: original)
                            Divider()
                            requestPane(draft, baseline: baseline, original: original, exactPreview: exactPreview)
                        }.padding(.trailing, 5)
                    }
                }
            }
            Divider()
            HStack {
                if original {
                    Button("Suggest replacements once") { suggest(draft, baseline: baseline) }
                        .buttonStyle(ActionStyle(.primary)).disabled(!editable || !modelApproved || !modelInputReady || !model.canUseEndpoint || !model.canPickModel || (repairRounds > 0 && suggestionUsedThisRound))
                } else {
                    Label("Draft only", systemImage: "pencil").foregroundStyle(Color.readableSecondary)
                }
                Spacer()
                Button("Review diffs") { prepareDiff(draft) }.buttonStyle(ActionStyle(original ? .secondary : .primary))
                    .disabled(!editable || original)
            }
        }
    }

    private func proposalPane(_ draft: CodingWorkflowDraft, baseline: CodingWorkflowEvidence, original: Bool) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            CodingCheckObservation(caption: repairRounds == 0 ? "Baseline check" : "Repair \(repairRounds) of \(CodingWorkflowDraft.maxRepairRounds)",
                                   evidence: baseline, showCommand: true)
            if generationContract == .applePythonRepair {
                Text("Failure lines").font(.headline)
                Text(verbatim: reviewedExcerpt(baseline)).font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            DisclosureGroup("Full local check output") { outputBox(baseline.output).frame(height: 175) }
            if repairRounds > 0 {
                DisclosureGroup("Review the original goal") {
                    Text(verbatim: draft.selection.question).font(.callout).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Divider()
            Text(original ? "Edit here or request a suggestion" : "Proposed replacement").font(.headline)
            Picker("File", selection: $selected) {
                ForEach(draft.selection.files) { file in Text(verbatim: file.id).tag(file.id) }
            }
            if let file = draft.selection.files.first(where: { $0.id == selected }) {
                DisclosureGroup("Reviewed original · \(file.byteCount) bytes") {
                    outputBox(file.text).frame(height: 85)
                }
                proposalEditor(file)
            }
            Text("Changes stay in this editor until you review and apply the diff.")
                .font(.caption).foregroundStyle(Color.readableSecondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func requestPane(_ draft: CodingWorkflowDraft, baseline: CodingWorkflowEvidence,
                             original: Bool, exactPreview: CodingPreparedModelRequest?) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            if !original {
                Label("Review before applying", systemImage: "doc.text.magnifyingglass").font(.headline)
                Text("Compare the draft with the original and check the goal. The model cannot run commands or write files.")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                Text(verbatim: draft.selection.question).font(.callout).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12).background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
            } else {
                Label("Review model access", systemImage: "lock.shield").font(.headline)
            }
            if generationContract == .applePythonRepair && repairRounds == 0 && pythonReview.canDiscard(replacements, draft: draft) {
                Button("Discard suggestion and review another approach") { discardSuggestion(draft) }
                    .buttonStyle(ActionStyle(.quiet)).disabled(!editable)
                Text("Restores the reviewed original in the editor. Nothing is written or sent.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if !originalsUnchanged(draft) {
                Label("Your local replacements are preserved. Review diffs or restore the exact original bytes before another model suggestion.", systemImage: "lock.shield")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else if generationContract == .applePythonRepair && pythonReview.alternative {
                Text("Review the revised instructions before approving another suggestion. The previous response is excluded.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if original {
                if generationContract == .applePythonRepair && canOfferPythonRepair(draft, baseline) {
                    DisclosureGroup("Model options · Apple Python repair") {
                        modelOptions(draft, baseline: baseline)
                    }
                } else {
                    modelOptions(draft, baseline: baseline)
                }
                if !draft.protectedSources.files.isEmpty {
                    DisclosureGroup("Review protected reference snapshots (read-only)") {
                        ScrollView {
                            ForEach(draft.protectedSources.files) { file in
                                Text(verbatim: file.id).font(.caption.weight(.semibold))
                                Text(verbatim: file.text).font(.caption.monospaced()).textSelection(.enabled)
                            }
                        }.frame(height: 110)
                    }
                    Toggle("Include these exact read-only references with the local model request", isOn: $includeProtectedReferences)
                        .disabled(suggesting || (!protectedDisclosureAllowed && !includeProtectedReferences)).fixedSize(horizontal: false, vertical: true)
                    if !protectedDisclosureAllowed {
                        Text("Protected reference disclosure is unavailable within the current \(focusMode ? "8" : "48") KB source budget. Their unchanged-version protection remains active.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if generationContract == .applePythonRepair {
                    TextField("Optional direction for this suggestion", text: $pythonNote, axis: .vertical)
                        .textFieldStyle(.roundedBorder).lineLimit(1...4).disabled(suggesting)
                        .accessibilityIdentifier("coding-repair-note")
                    if !CodingApplePythonRepair.validNote(pythonNote) {
                        Text("Limit the note to 768 UTF-8 bytes and remove hidden control characters.")
                            .font(.caption).foregroundStyle(.orange)
                    } else if !pythonNote.isEmpty {
                        Text("\(pythonNote.utf8.count) of 768 bytes · Included once in the request below. Cleared after this attempt.")
                            .font(.caption).foregroundStyle(Color.readableSecondary)
                    }
                }
                Divider()
                exactModelRequestPreview(exactPreview)
                Toggle(promptTemplate == .concreteExamples
                       ? "Allow the exact reviewed concrete examples, selected source and any explicitly included reference/output text to be sent to \(model.selectedModel). No commands or write access."
                       : "Allow only \(focusMode ? "the displayed source line excerpts" : "these selected editable snapshots"), \(includeProtectedReferences ? "explicitly selected read-only references, " : "")\(generationContract == .applePythonRepair && !pythonNote.isEmpty ? "my extra direction, " : "")and the displayed test excerpt to be sent to \(model.selectedModel) for \(suggestionFormat.rawValue.lowercased()). No commands or write access.", isOn: approvalBinding(reviewed: exactPreview))
                    .disabled(suggesting || !modelInputReady || (repairRounds > 0 && suggestionUsedThisRound))
                    .fixedSize(horizontal: false, vertical: true)
            } else if focusMode {
                // Range adjustment and local reset must stay reachable after editing.
                modelOptions(draft, baseline: baseline)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func modelOptions(_ draft: CodingWorkflowDraft, baseline: CodingWorkflowEvidence) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Picker("Model input", selection: $promptTemplate) {
                ForEach(CodingPromptTemplate.allCases) { template in
                    Text(template == .standard && generationContract == .applePythonRepair
                         ? "Failure lines" : template.title).tag(template)
                }
            }.pickerStyle(.segmented).disabled(suggesting)
            Text(generationContract == .applePythonRepair
                 ? "Review the failure lines, your goal and the complete Python file before sending."
                 : promptTemplate == .standard
                 ? "Review the bounded check output and selected source before sending."
                 : "Useful for a smaller local model: concise reviewed behavior examples instead of a noisy traceback. Edit authority stays exactly the same.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if promptTemplate == .standard || concreteRawOutput {
                DisclosureGroup("Exact test excerpt included with suggestion (review before sending)") {
                    outputBox(reviewedExcerpt(baseline)).frame(height: 105)
                }
            }
            Picker("Model edit format", selection: $suggestionFormat) {
                ForEach(CodingSuggestionFormat.allCases) { format in Text(format.rawValue).tag(format) }
            }.pickerStyle(.segmented).disabled(suggesting || draft.selection.requiresFocusedSource)
            Text(generationContract == .applePythonRepair
                 ? "Apple will propose a complete replacement for this file. Switch to Targeted edits to limit changes to selected lines."
                 : suggestionFormat.help).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if (suggestionFormat == .complete && promptTemplate == .standard && canOfferPythonRepair(draft, baseline)) || generationContract == .applePythonRepair {
                Toggle("Use Apple Python repair", isOn: Binding(get: { generationContract == .applePythonRepair }, set: { enabled in
                    generationContract = enabled ? .applePythonRepair : .plainText
                    modelConsent = nil
                })).disabled(suggesting)
                if generationContract == .applePythonRepair && !canOfferPythonRepair(draft, baseline) {
                    Text("Choose Apple’s on-device model or turn off Python repair to review a different request.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if suggestionFormat == .targeted {
                Toggle("Limit model to exact reviewed source line ranges (8 KB)", isOn: $focusMode)
                    .disabled(suggesting || draft.selection.requiresFocusedSource).fixedSize(horizontal: false, vertical: true)
                if draft.selection.requiresFocusedSource {
                    Text("Large full-file snapshots stay local. Select exact small line ranges; only those bytes may change, and model requests never receive the whole file.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if focusMode {
                    CodingFocusedSourceEditor(files: draft.selection.files, settings: $focusSettings, enabled: !suggesting)
                }
            }
            if promptTemplate == .concreteExamples {
                CodingConcreteExampleEditor(rows: $concreteRows, includeRawOutput: $concreteRawOutput,
                    prompt: concretePromptPreview, enabled: !suggesting)
            }
            if (model.endpoint?.isOnDevice == true && suggestionFormat == .targeted) || generationContract == .appleTargetedEdits {
                Toggle("Use Apple structured targeted edits", isOn: Binding(get: { generationContract == .appleTargetedEdits }, set: { enabled in
                    generationContract = enabled ? .appleTargetedEdits : .plainText
                    modelConsent = nil
                })).disabled(suggesting)
                Text(generationContract.reviewDescription).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func exactModelRequestPreview(_ reviewed: CodingPreparedModelRequest?) -> some View {
        if let request = reviewed {
            DisclosureGroup("Review exact model request · \(request.prompt.utf8.count + request.instructions.utf8.count) bytes", isExpanded: $showingExactRequest) {
                Text("Provider: \(request.endpoint.label) · Model: \(request.model) · Requested reasoning effort: \(request.effort ?? "Provider default")")
                    .font(.caption).textSelection(.enabled)
                Text("Response contract: \(request.generation.title)").font(.caption.weight(.semibold))
                Text(request.generation.reviewDescription).font(.caption).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                Text("System instructions").font(.caption.weight(.semibold))
                modelText(request.instructions).frame(height: 115)
                Text("User message (exact bytes)").font(.caption.weight(.semibold))
                modelText(request.prompt).frame(height: 230)
            }
            CodingModelBudgetCard(request: request, advertised: model.selectedModelInfo?.maxModelLen)
            Text("Authorization applies to this exact request and provider for 3 minutes, once only. Changes require a new approval.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private func proposalEditor(_ file: ProjectFile) -> some View {
        if focusMode {
            if let context = focusedPlan, context.segments.contains(where: { $0.file.sameVersion(as: file) }) {
                if context.editableExcerpt(file: file, replacement: replacements[file.id] ?? file.text) != nil {
                    Text("Local edit · reviewed excerpt only").font(.caption.weight(.medium))
                    TextEditor(text: Binding(get: { context.editableExcerpt(file: file, replacement: replacements[file.id] ?? file.text) ?? "" }, set: { text in
                        do { replacements[file.id] = try context.replacingExcerpt(file: file, with: text); issue = nil }
                        catch { issue = error.localizedDescription }
                    })).font(.system(.body, design: .monospaced)).frame(minHeight: 160, idealHeight: 210, maxHeight: 300).disabled(suggesting)
                } else {
                    Text("Existing proposal changes bytes outside the new range. Keep the prior range or reset this file's local proposal before editing.")
                        .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    Button("Reset this file's proposal") { replacements[file.id] = file.text }.buttonStyle(ActionStyle(.quiet)).disabled(suggesting)
                }
            } else {
                Text("This source is not included in the currently valid focused range. Its exact original bytes must remain unchanged.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if replacements[file.id]?.utf8.elementsEqual(file.text.utf8) == false {
                    Button("Reset this file's proposal") { replacements[file.id] = file.text }.buttonStyle(ActionStyle(.quiet)).disabled(suggesting)
                }
            }
        } else {
            TextEditor(text: Binding(get: { replacements[file.id] ?? file.text }, set: { replacements[file.id] = $0 }))
                .font(.system(.body, design: .monospaced)).frame(minHeight: 160, idealHeight: 210, maxHeight: 300)
                .disabled(suggesting)
        }
    }

    private func discardSuggestion(_ draft: CodingWorkflowDraft) {
        guard editable, generationContract == .applePythonRepair, repairRounds == 0 else { return }
        modelConsent = nil
        do {
            replacements = try pythonReview.discard(replacements, draft: draft)
            plan = nil; edits = []; reviewed = []; reviewedAt = nil
            trialCandidate = nil; trialHistory = .init()
            showingExactRequest = true; issue = nil; stage = .replacements
        } catch { issue = error.localizedDescription }
    }

    private var diffReview: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Review each change before writing. Chipmunk keeps the exact original and replacement in the private undo journal for up to eight transactions. Tests run only with approval.")
                .font(.callout).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            Picker("File", selection: $selected) {
                ForEach(edits, id: \.file.id) { edit in Text(verbatim: edit.file.id).tag(edit.file.id) }
            }
            if let edit = edits.first(where: { $0.file.id == selected }) {
                DiffViewer(files: edit.patch.files).id(edit.file.id)
                Toggle("I reviewed this exact diff", isOn: Binding(get: { reviewed.contains(edit.file.id) }, set: {
                    if $0 { reviewed.insert(edit.file.id) } else { reviewed.remove(edit.file.id) }
                }))
            }
            Text("\(reviewed.count) of \(edits.count) reviewed · approval expires five minutes after preview").font(.caption)
            if let trialCandidate, trialCandidate.id == plan?.id {
                if let last = trialHistory.last, last.planID == trialCandidate.id {
                    let concern = trialHistory.concern(for: trialCandidate.id)
                    CodingProposalTrialBadge(result: last)
                    if let concern, last != concern {
                        Label("Earlier copy check \(concern.state == .failed ? "failed" : "unconfirmed") · \(concern.method)",
                              systemImage: "exclamationmark.triangle")
                            .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    }
                    if let draft, concern != nil, generationContract == .applePythonRepair,
                       repairRounds == 0, pythonReview.canDiscard(replacements, draft: draft) {
                        Button("Discard suggestion and review another approach") { discardSuggestion(draft) }
                            .buttonStyle(ActionStyle(.secondary)).disabled(!editable)
                    }
                }
                HStack {
                    Button { trialSheet = trialCandidate } label: {
                        Label("Test a copy…", systemImage: "shield.checkered")
                    }.buttonStyle(ActionStyle(.secondary))
                        .disabled(!editable || reviewed.count != edits.count || !trialCandidate.plan.isUnexpired())
                        .accessibilityIdentifier("coding-proposal-copy")
                    Text("Optional · Run one protected Python test on this proposal before changing the project.")
                        .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack {
                Button("Edit replacements") {
                    stage = .replacements; reviewed = []; plan = nil; trialCandidate = nil; trialHistory = .init()
                }
                    .buttonStyle(ActionStyle())
                Spacer()
                if let concern = trialHistory.concern(for: plan?.id) {
                    Button(concern.state == .failed ? "Apply despite failed test" : "Apply despite unconfirmed test") {
                        applyEdits()
                    }.buttonStyle(ActionStyle(.danger))
                        .disabled(!editable || reviewed.count != edits.count || plan?.isUnexpired() != true)
                } else {
                    Button("Apply these edits once") { applyEdits() }.buttonStyle(ActionStyle(.primary))
                        .disabled(!editable || reviewed.count != edits.count || plan?.isUnexpired() != true)
                }
            }
        }
    }

    private var verificationPreview: some View {
        VStack(alignment: .leading, spacing: 12) {
            ScrollView {
                VStack(alignment: .leading, spacing: 13) {
                    Label("Ready to verify", systemImage: "testtube.2").font(.title3.bold())
                    Text(verbatim: editSummary + " The edited files have not been tested yet.")
                    if let baseline {
                        CodingCheckObservation(caption: "Before this edit", evidence: baseline)
                    }
                    Text("Review the primary check again. Each run needs a separate approval.")
                    if let draft, !draft.suite.additional.isEmpty {
                        Text("If it passes with executed tests, review each of the \(draft.suite.additional.count) additional checks separately.").font(.caption).foregroundStyle(.secondary)
                    }
                    if let draft {
                        commandCard(draft.command)
                        if canOfferIsolated(draft) { isolatedAlternate }
                    }
                }.padding(.trailing, 5)
            }
            Divider()
            Button("Approve and rerun once") {
                if let draft { startCheck(draft.command, baseline: false) }
            }.buttonStyle(ActionStyle(.primary)).disabled(!editable || changedFiles.isEmpty)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private func canOfferIsolated(_ draft: CodingWorkflowDraft) -> Bool {
        draft.suite.primary.spec.declaration?.runner == .python &&
            (stage == .verificationPreview || (stage == .baselinePreview && draft.mode == .verifyOnly))
    }

    private var isolatedAlternate: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button("Observe exact test in isolated copy…") { openIsolatedObservation() }
                .buttonStyle(ActionStyle(.secondary)).disabled(!editable || isolatedBinding != nil)
            Text("Alternate owner-reviewed private-copy route. Every Guided source remains required; add dependencies explicitly. A saved result closes this setup with ordinary verification unconfirmed. No trusted-runner fallback.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func openIsolatedObservation() {
        guard editable, let draft, canOfferIsolated(draft), let id = recoveryID, let index = work.index else { return }
        startScopeTask {
            let record = try model.workflowRecovery.currentReportForEvidence(id, in: root, allowActive: true)
            let binding = try await CodingGuidedIsolatedBinding.prepare(record: record, index: index, sessionID: session)
            try Task.checkCancellation()
            let still = try model.workflowRecovery.currentReportForEvidence(id, in: root, allowActive: true)
            guard current, sourceScopeAvailable, work.index?.snapshot == index.snapshot, recoveryID == id,
                  try CodingGuidedIsolatedBinding.fingerprint(still) == binding.workflowFingerprint else {
                throw ProjectProblem("The exact Guided checkpoint or source scope changed before isolated review.")
            }
            isolatedBinding = binding; issue = nil
        }
    }

    private func validateIsolatedFixture(_ binding: CodingGuidedIsolatedBinding,
                                        reviewed: IsolatedPythonPreparation.Reviewed, index: ProjectIndex, sessionID: String?) async throws {
        guard current, sourceScopeAvailable, recoveryID == binding.workflowID, work.index?.snapshot == index.snapshot else {
            throw ProjectProblem("The exact Guided checkpoint is no longer active.")
        }
        let before = try model.workflowRecovery.currentReportForEvidence(binding.workflowID, in: root, allowActive: true)
        guard try CodingGuidedIsolatedBinding.fingerprint(before) == binding.workflowFingerprint, before.phase == .active else {
            throw ProjectProblem("The Guided checkpoint changed during isolated review.")
        }
        try await binding.validate(reviewed, index: index, sessionID: sessionID)
        try Task.checkCancellation()
        let after = try model.workflowRecovery.currentReportForEvidence(binding.workflowID, in: root, allowActive: true)
        guard current, sourceScopeAvailable, work.index?.snapshot == index.snapshot,
              try CodingGuidedIsolatedBinding.fingerprint(after) == binding.workflowFingerprint else {
            throw ProjectProblem("The Guided checkpoint changed before isolated dispatch.")
        }
    }

    private func saveIsolatedResult(_ binding: CodingGuidedIsolatedBinding, result: IsolatedPythonResultPresentation) async throws {
        guard current, recoveryID == binding.workflowID, let index = work.index, index.root == root else {
            throw ProjectProblem("The original Guided context changed. No isolated receipt was attached.")
        }
        let record = try model.workflowRecovery.currentReportForEvidence(binding.workflowID, in: root, allowActive: true)
        let receipt = try await binding.receipt(for: result, record: record, index: index, sessionID: session)
        try Task.checkCancellation()
        guard current, recoveryID == binding.workflowID,
              !receipt.currentSourceAtCapture || (!work.reading && work.index?.snapshot == binding.indexID) else {
            throw ProjectProblem("The original Guided context or source index changed. Review the result again; it may be retained only as historical evidence.")
        }
        try model.workflowRecovery.saveIsolatedReceiptAndClose(receipt, root: root)
        recoveryID = nil; isolatedOutcome = receipt; verification = nil
        evidenceReport?.recordVerification(nil, reason: "Separate isolated-copy receipt saved: " + receipt.label + ". Ordinary suite verification was not established.")
        stage = .complete; issue = nil
    }

    private var knownCompletion: Bool {
        guard let draft, let verification else { return false }
        if verification.status != 0 && !verification.blocksRepair { return true }
        if draft.suite.confirmed(primary: verification, additional: additionalResults) { return true }
        return verification.confirmedSuccess && additionalResults.last?.knownFailure == true
    }

    private var additionalPreview: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let draft, let i = draft.suite.nextIndex(primary: verification, after: additionalResults) {
                Text("Primary named check passed").font(.headline).foregroundStyle(.green)
                Text("Only one additional check can be approved at a time. Its exact reviewed command will run against the same observed source versions.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                additionalSummary(draft)
                commandCard(draft.suite.additional[i].command)
                Spacer()
                HStack {
                    Button("Finish with remaining checks unrun") { stage = .complete }
                        .buttonStyle(ActionStyle(.secondary)).disabled(!editable)
                    Spacer()
                    Button("Approve check \(i + 1) once") { startAdditionalCheck() }
                        .buttonStyle(ActionStyle(.primary)).disabled(!editable)
                }
            } else {
                Text("No additional check is ready for approval. Inspect the recorded results.").foregroundStyle(.orange)
            }
        }
    }

    private func additionalSummary(_ draft: CodingWorkflowDraft) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(draft.suite.additional.enumerated()), id: \.offset) { pair in
                let result = additionalResults.indices.contains(pair.offset) ? additionalResults[pair.offset] : nil
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: result?.confirmedSuccess == true ? "checkmark.circle.fill" : result == nil ? "circle" : "exclamationmark.circle.fill")
                        .foregroundStyle(result?.confirmedSuccess == true ? Color.green : result == nil ? Color.secondary : Color.orange)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("\(pair.offset + 1). " + pair.element.spec.label).font(.callout.weight(.medium))
                        Text(result?.summary ?? "Not run · separate approval required").font(.caption).foregroundStyle(.secondary)
                        if let evidence = result?.evidence {
                            DisclosureGroup("Observed output · exit \(evidence.status)") {
                                outputBox(evidence.output).frame(height: 125)
                            }.font(.caption)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }.padding(8).background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
    }

    private var completion: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollView {
                VStack(alignment: .leading, spacing: 9) {
                    if verification == nil && !editSummary.isEmpty { Text(verbatim: editSummary).font(.headline) }
                    if verification == nil, let baseline {
                        CodingCheckObservation(caption: "Repair input", evidence: baseline)
                    }
                    if let isolatedOutcome {
                        VStack(alignment: .leading, spacing: 5) {
                            Label(isolatedOutcome.label, systemImage: "shield.checkered").font(.headline)
                            Text("Actual isolated exit: " + (isolatedOutcome.actualExit.map(String.init) ?? "unconfirmed") + " · \(isolatedOutcome.copied.count) reviewed copied files")
                                .font(.callout)
                            Text("Separate durable private-copy observation. Ordinary Guided suite verification remains unconfirmed; this setup is closed. Inspect the saved checkpoint for its exact receipt.")
                                .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                            if !isolatedOutcome.currentSourceAtCapture { Text("Historical copied result only; current original source was not confirmed.").font(.caption).foregroundStyle(.orange) }
                        }
                    } else if let draft, let verification {
                        let changes = edits.filter { changedFiles[$0.file.id] != nil }
                        CodingResultView(draft: draft, baseline: baseline, verification: verification,
                                         additional: additionalResults, fresh: currentReceiptFresh, changes: changes)
                        ForEach(changes, id: \.file.id) { change in
                            CodingAppliedDiff(edit: change, onlyEdit: changes.count == 1)
                        }
                        if verification.blocksRepair {
                            Text(verification.stoppedWithoutTests
                                 ? "Choose a different test or suite in a fresh Guided setup. No verified success is recorded."
                                 : "A reviewed named-test declaration changed. Inspect the source and start a fresh Guided setup; no test proof is recorded.")
                                .font(.caption).foregroundStyle(.orange)
                        }
                        if let baseline {
                            DisclosureGroup("Repair input and output") { checkOutput(baseline) }
                        }
                        DisclosureGroup("Primary check output") { checkOutput(verification) }
                        if !draft.suite.additional.isEmpty {
                            Text("\(additionalResults.filter(\.confirmedSuccess).count) of \(draft.suite.additional.count) additional checks confirmed").font(.headline)
                            additionalSummary(draft)
                        }
                        if verification.status != 0 && !verification.blocksRepair {
                            repairControls(verification, additionalFailure: nil)
                        } else if let failed = additionalResults.last?.evidence, additionalResults.last?.knownFailure == true {
                            repairControls(failed, additionalFailure: additionalResults.count - 1)
                        }
                        if !priorExitStatuses.isEmpty {
                            Text("Previous observed exits: " + priorExitStatuses.map { String($0) }.joined(separator: " → "))
                                .font(.caption).foregroundStyle(Color.readableSecondary)
                        }
                    } else {
                        Text("Verification did not complete normally. No successful exit status is recorded.").foregroundStyle(.orange)
                    }
                    if let id = lastBatchID {
                        if actions.batchRecords.contains(where: { $0.id == id && $0.rootIdentity == root.identity }) {
                            Button("Inspect this exact edit recovery…") { batchInspection = .init(id: id) }
                                .buttonStyle(ActionStyle(.secondary)).disabled(actions.busy || actions.waiting || !current)
                            Text("Reverse edits require a new exact diff review and one approval. Historical verification is never reused after an undo.")
                                .font(.caption).foregroundStyle(Color.readableSecondary)
                        } else {
                            Text("The linked transaction is not retained in local recovery history. No undo is inferred.")
                                .font(.caption).foregroundStyle(.orange)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            Button("Done", action: back).buttonStyle(ActionStyle(.primary))
        }
    }

    private func checkOutput(_ result: CodingWorkflowEvidence) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(verbatim: result.command).font(.caption.monospaced()).textSelection(.enabled)
            outputBox(result.output).frame(height: 180)
        }
    }

    private var currentReceiptFresh: Bool {
        guard let draft else { return false }
        do { try draft.validateVerificationSources(applied: changedFiles); return true }
        catch { return false }
    }

    @ViewBuilder private func repairControls(_ failure: CodingWorkflowEvidence, additionalFailure: Int?) -> some View {
        if draft?.mode == .verifyOnly {
            Button("Prepare a fresh repair setup") { prepareFreshRepair() }
                .buttonStyle(ActionStyle(.secondary)).disabled(!editable)
            Text("The historical verification result stays saved. Repair starts with a fresh reviewed baseline, source review and separate edit approval.")
                .font(.caption).foregroundStyle(Color.readableSecondary)
        } else if repairRounds < CodingWorkflowDraft.maxRepairRounds {
            Button("Revise after failed verification") { beginRepair(failure, additionalFailure: additionalFailure) }
                .buttonStyle(ActionStyle(.secondary)).disabled(!editable || !currentReceiptFresh)
            Text("One suggestion per repair round. A fresh review, apply approval and test approval are required every time. The primary and all additional checks must be approved and verified again after an edit.")
                .font(.caption).foregroundStyle(Color.readableSecondary)
        } else {
            Text("Three repair rounds used. Stop and inspect the remaining failures; no more suggestions within this workflow.")
                .font(.caption).foregroundStyle(.orange)
        }
    }

    private func prepareFreshRepair() {
        guard editable, draft?.mode == .verifyOnly, let id = recoveryID else { return }
        closeRecovery(completed: knownCompletion)
        guard recoveryID == nil else { return }
        resumedFrom = id; mode = .repair; stage = .configure; draft = nil
        baseline = nil; verification = nil; additionalResults = []; changedFiles = [:]
        issue = "The previous verification remains historical evidence. Review a fresh repair setup and baseline; no approvals transfer."
    }

    private func modelText(_ text: String) -> some View {
        ScrollView {
            Text(verbatim: text).font(.system(.caption, design: .monospaced))
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading).padding(10)
        }.background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 9))
    }

    private func outputBox(_ output: String) -> some View {
        ScrollView([.vertical, .horizontal]) {
            Text(verbatim: output.isEmpty ? "(No captured output)" : output).font(.system(.caption, design: .monospaced))
                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
        }.frame(maxHeight: .infinity)
    }

    private func startCheck(_ command: ProjectProcess, baseline: Bool) {
        guard editable, let draft, (!baseline || draft.mode == .repair), CodingVerificationCheck.sameCommand(command, draft.command) else { issue = "Review the coding task first."; return }
        let expectedStage = stage, expectedIndex = work.index?.snapshot
        let endpoint = model.endpoint, clientID = model.reviewedLocalClientID
        let modelName = model.selectedModel, effort = model.selectedEffort
        let applied = changedFiles
        startScopeTask {
            try await draft.validateEligibility()
            try Task.checkCancellation()
            guard current, sourceScopeAvailable, stage == expectedStage, self.draft?.selection.source == draft.selection.source,
                  !actions.busy, !actions.waiting, !model.isGenerating else { throw ProjectProblem("The exact check review changed before approval.") }
            try draft.suite.validate(in: root)
            if baseline { try draft.validateSources() }
            else { try draft.validateVerificationSources(applied: changedFiles) }
            // Pending review grants no execution. Record the exact one-shot
            // request UUID before the ordinary approval is consumed.
            try actions.request(.check(command), root: root, session: session)
            guard let request = actions.pending else { throw ProjectProblem("The reviewed check preview was not created.") }
            let id = request.id
            guard saveRecovery(baseline ? .baselineStarted : .verificationStarted, requestID: id) else {
                if actions.pending?.id == id { actions.discard() }
                return
            }
            // Monitor only after ordinary approval actually dispatches. If
            // a fast check already finished, its exact terminal receipt is
            // still captured; eligibility preflight cannot look like a finish.
            guard await actions.approve(id, model: model, stillAuthorized: {
                guard current, sourceScopeAvailable, stage == expectedStage, work.index?.snapshot == expectedIndex,
                      self.draft?.selection.source == draft.selection.source, actions.pending?.id == id,
                      model.endpoint == endpoint, model.reviewedLocalClientID == clientID,
                      model.selectedModel.utf8.elementsEqual(modelName.utf8), model.selectedEffort == effort else { return false }
                do {
                    if baseline { try draft.validateSources() }
                    else { try draft.validateVerificationSources(applied: applied) }
                    return true
                } catch { return false }
            }) else {
                if actions.pending?.id == id { actions.discard() }
                stage = baseline || draft.mode == .verifyOnly ? .baselinePreview : .verificationPreview
                _ = saveRecovery(baseline ? .baselineUnconfirmed : .verificationUnconfirmed, requestID: id)
                issue = actions.issue ?? "Check did not start."
                return
            }
            checkID = id; stage = baseline ? .baselineRunning : .verificationRunning; issue = nil
        }
    }

    private func checkFinished() async {
        guard let id = checkID, let draft else { return }
        let additionalIndex = stage == .additionalRunning ? additionalResults.count : nil
        let check = additionalIndex.flatMap { draft.suite.additional.indices.contains($0) ? draft.suite.additional[$0] : nil } ?? draft.suite.primary
        let observed = CodingWorkflowEvidence.capture(request: id, command: check.command,
            events: actions.events, status: actions.status, output: actions.output, observation: actions.lastTestObservation, runner: check.spec.runner)
        if observed?.execution != .reviewedSourceChanged {
            do { try await draft.validateEligibility() }
            catch {
                guard !Task.isCancelled, checkID == id else { return }
                checkID = nil
                let reason = "The reviewed source eligibility changed during the check. No current-source verification is confirmed. " + error.localizedDescription
                if stage == .baselineRunning {
                    _ = saveRecovery(.baselineUnconfirmed, requestID: id); closeRecovery(completed: false)
                    stage = .configure; self.draft = nil; issue = reason
                } else if let additionalIndex {
                    recordAdditional(index: additionalIndex, requestID: id, evidence: nil, reason: reason)
                } else {
                    verification = nil; _ = saveRecovery(.verificationUnconfirmed, requestID: id)
                    evidenceReport?.recordVerification(nil, reason: reason); stage = .complete; issue = reason
                }
                return
            }
        }
        guard !Task.isCancelled, checkID == id else { return }
        checkID = nil
        if stage == .additionalRunning {
            finishAdditionalCheck(id, draft: draft)
            return
        }
        let result = CodingWorkflowEvidence.capture(request: id, command: draft.command,
            events: actions.events, status: actions.status, output: actions.output, observation: actions.lastTestObservation,
            runner: draft.suite.primary.spec.runner)
        // A bound test source can change during its own process. Keep the
        // typed actual exit as negative evidence; do not continue, repair,
        // disclose source, or use it as proof of the reviewed test.
        if current, let result, result.execution == .reviewedSourceChanged {
            if stage == .baselineRunning {
                guard saveRecovery(.baselineObserved, status: result.status, execution: result.execution, requestID: id) else {
                    stage = .baselinePreview; return
                }
                baseline = result
                evidenceReport?.recordBaseline(result)
                closeRecovery(completed: false)
                stage = .configure; self.draft = nil
                issue = result.verificationSummary
            } else if stage == .verificationRunning {
                let recorded = saveRecovery(.verificationObserved, status: result.status, execution: result.execution, requestID: id)
                verification = recorded ? result : nil
                evidenceReport?.recordVerification(recorded ? result : nil, reason: recorded ? "" : "The negative receipt could not be saved.")
                stage = .complete
                if recorded { issue = result.verificationSummary }
            }
            return
        }
        if stage == .baselineRunning {
            guard let result else {
                _ = saveRecovery(.baselineUnconfirmed, requestID: id)
                stage = .baselinePreview; issue = actions.issue ?? "Baseline has no recorded exit status. Review and rerun if desired."; return
            }
            do {
                guard current else { throw ProjectProblem("The active chat or project changed during the check.") }
                try draft.suite.primary.validate(in: root)
                try draft.validateSources()
                guard saveRecovery(.baselineObserved, status: result.status, execution: result.execution, requestID: id) else {
                    stage = .baselinePreview; return
                }
                baseline = result
                evidenceReport?.recordBaseline(result)
                if result.blocksRepair || (result.status == 0 && !result.confirmedSuccess) {
                    closeRecovery(completed: false)
                    stage = .configure; self.draft = nil
                    issue = result.execution == .reviewedSourceChanged
                        ? "A reviewed named-test declaration changed during the baseline. Inspect the source and start a fresh Guided setup."
                        : result.stoppedWithoutTests
                        ? "Baseline exited \(result.status), but the runner reported no matching tests. Choose a different named check before proceeding."
                        : "Baseline exited 0, but executed test count could not be confirmed. Choose a named check with a recognized test summary before proceeding."
                    return
                }
                replacements = Dictionary(uniqueKeysWithValues: draft.selection.files.map { ($0.id, $0.text) })
                selected = draft.selection.files[0].id
                focusSettings = CodingFocusedSourceContext.settings(for: draft.selection.files)
                focusMode = draft.selection.requiresFocusedSource; includeProtectedReferences = false
                if focusMode { suggestionFormat = .targeted }
                resetConcreteInput(result, runner: draft.suite.primary.spec.runner)
                if canOfferPythonRepair(draft, result) {
                    suggestionFormat = .complete
                    generationContract = .applePythonRepair
                } else if generationContract == .applePythonRepair { generationContract = .plainText }
                stage = .replacements
            } catch {
                _ = saveRecovery(.baselineUnconfirmed, requestID: id)
                closeRecovery(completed: false)
                stage = .configure; self.draft = nil; issue = error.localizedDescription
            }
        } else if stage == .verificationRunning {
            do {
                guard current else { throw ProjectProblem("The active chat or project changed during verification.") }
                try draft.suite.validate(in: root)
                try draft.validateVerificationSources(applied: changedFiles)
                guard saveRecovery(result == nil ? .verificationUnconfirmed : .verificationObserved, status: result?.status, execution: result?.execution, requestID: id) else {
                    verification = nil
                    evidenceReport?.recordVerification(nil, reason: "Could not record the terminal receipt durably.")
                    stage = .complete
                    return
                }
                verification = result
                evidenceReport?.recordVerification(result, reason: result == nil ? "The check did not complete normally." : "")
                if result == nil { issue = actions.issue ?? "No verified exit status was recorded." }
            } catch {
                verification = nil
                _ = saveRecovery(.verificationUnconfirmed, requestID: id)
                evidenceReport?.recordVerification(nil, reason: error.localizedDescription)
                issue = error.localizedDescription
            }
            stage = draft.suite.nextIndex(primary: verification, after: additionalResults) == nil ? .complete : .additionalPreview
        }
    }

    private func startAdditionalCheck() {
        guard editable, stage == .additionalPreview, let draft,
              let index = draft.suite.nextIndex(primary: verification, after: additionalResults) else { return }
        let check = draft.suite.additional[index]
        let expectedIndex = work.index?.snapshot, endpoint = model.endpoint, clientID = model.reviewedLocalClientID
        let modelName = model.selectedModel, effort = model.selectedEffort, applied = changedFiles
        startScopeTask {
            try await draft.validateEligibility()
            try Task.checkCancellation()
            guard current, sourceScopeAvailable, stage == .additionalPreview, self.draft?.selection.source == draft.selection.source,
                  draft.suite.nextIndex(primary: verification, after: additionalResults) == index,
                  !actions.busy, !actions.waiting, !model.isGenerating else { throw ProjectProblem("The additional check review changed before approval.") }
            try draft.suite.validate(in: root)
            try draft.validateVerificationSources(applied: changedFiles)
            // A pending review is not execution. Bind its exact UUID to the
            // durable started checkpoint *before* consuming the approval.
            try actions.request(.check(check.command), root: root, session: session)
            guard let pending = actions.pending else { throw ProjectProblem("The additional check preview was not created.") }
            let id = pending.id
            guard saveRecovery(.additionalStarted, additionalIndex: index, requestID: id) else {
                if actions.pending?.id == id { actions.discard() }
                return
            }
            guard await actions.approve(id, model: model, stillAuthorized: {
                guard current, sourceScopeAvailable, stage == .additionalPreview, work.index?.snapshot == expectedIndex,
                      self.draft?.selection.source == draft.selection.source, actions.pending?.id == id,
                      draft.suite.nextIndex(primary: verification, after: additionalResults) == index,
                      model.endpoint == endpoint, model.reviewedLocalClientID == clientID,
                      model.selectedModel.utf8.elementsEqual(modelName.utf8), model.selectedEffort == effort else { return false }
                do { try draft.validateVerificationSources(applied: applied); return true }
                catch { return false }
            }) else {
                if actions.pending?.id == id { actions.discard() }
                recordAdditional(index: index, requestID: id, evidence: nil,
                                 reason: actions.issue ?? "The approved additional check did not start.")
                return
            }
            checkID = id; stage = .additionalRunning; issue = nil
        }
    }

    private func finishAdditionalCheck(_ id: UUID, draft: CodingWorkflowDraft) {
        let index = additionalResults.count
        guard draft.suite.additional.indices.contains(index) else {
            issue = "The recorded additional check could not be matched to the reviewed suite."
            stage = .complete
            return
        }
        let check = draft.suite.additional[index]
        do {
            guard current else { throw ProjectProblem("The active chat or project changed during verification.") }
            let evidence = CodingWorkflowEvidence.capture(request: id, command: check.command,
                events: actions.events, status: actions.status, output: actions.output, observation: actions.lastTestObservation,
                runner: check.spec.runner)
            if let evidence, evidence.execution == .reviewedSourceChanged, check.receiptMatches(evidence) {
                recordAdditional(index: index, requestID: id, evidence: evidence, reason: "")
                return
            }
            try draft.suite.validate(in: root)
            try draft.validateVerificationSources(applied: changedFiles)
            let matching = evidence.flatMap { check.receiptMatches($0) ? $0 : nil }
            recordAdditional(index: index, requestID: id, evidence: matching,
                             reason: matching == nil ? actions.issue ?? "No matching terminal receipt of the reviewed check kind was confirmed." : "")
        } catch {
            recordAdditional(index: index, requestID: id, evidence: nil, reason: error.localizedDescription)
        }
    }

    private func recordAdditional(index: Int, requestID: UUID, evidence: CodingWorkflowEvidence?, reason: String) {
        guard let draft, additionalResults.count == index, draft.suite.additional.indices.contains(index) else { return }
        let recorded = saveRecovery(evidence == nil ? .additionalUnconfirmed : .additionalObserved,
                                    status: evidence?.status, execution: evidence?.execution, additionalIndex: index, requestID: requestID)
        let result = CodingVerificationSuite.Result(evidence: recorded ? evidence : nil,
                                                    reason: recorded ? reason : "Could not record the terminal receipt durably.")
        additionalResults.append(result)
        evidenceReport?.recordAdditional(index: index, result: result)
        if result.evidence == nil { issue = result.summary }
        stage = draft.suite.nextIndex(primary: verification, after: additionalResults) == nil ? .complete : .additionalPreview
    }

    private func beginRepair(_ failed: CodingWorkflowEvidence, additionalFailure: Int? = nil) {
        guard editable, let draft, draft.mode == .repair, let index = work.index else { return }
        if let i = additionalFailure {
            guard additionalResults.count == i + 1, additionalResults.last?.evidence == failed,
                  additionalResults.last?.knownFailure == true else { return }
        } else { guard verification == failed else { return } }
        let capturedRound = repairRounds, capturedApplied = changedFiles, capturedRunner = runner, capturedFilter = test
        startScopeTask {
            let fresh = try await draft.prepareRepair(after: failed, index: index, runner: capturedRunner, filter: capturedFilter,
                completedRounds: capturedRound, applied: capturedApplied, additionalFailure: additionalFailure)
            try Task.checkCancellation()
            guard current, sourceScopeAvailable, work.index?.snapshot == index.snapshot, repairRounds == capturedRound,
                  self.draft?.selection.source == draft.selection.source else { throw ProjectProblem("The exact repair setup changed. Review it again.") }
            guard saveRecovery(.repairPrepared, sources: fresh.selection.files) else { return }
            if let baseline { priorExitStatuses.append(baseline.status) }
            evidenceReport?.beginRepair(after: failed)
            repairRounds += 1
            suggestionUsedThisRound = false
            self.draft = fresh
            baseline = failed
            verification = nil
            additionalResults = []
            replacements = Dictionary(uniqueKeysWithValues: fresh.selection.files.map { ($0.id, $0.text) })
            selected = fresh.selection.files[0].id
            let failedRunner = additionalFailure.flatMap { draft.suite.additional.indices.contains($0) ? draft.suite.additional[$0].spec.runner : nil } ?? draft.suite.primary.spec.runner
            resetConcreteInput(failed, runner: failedRunner)
            if generationContract == .applePythonRepair && !canOfferPythonRepair(fresh, failed) { generationContract = .plainText }
            includeProtectedReferences = false; focusMode = fresh.selection.requiresFocusedSource
            if focusMode { suggestionFormat = .targeted }
            focusSettings = CodingFocusedSourceContext.settings(for: fresh.selection.files)
            edits = []; reviewed = []; reviewedAt = nil; plan = nil
            changedFiles = [:]; editSummary = ""; issue = nil
            stage = .replacements
        }
    }

    private func suggest(_ draft: CodingWorkflowDraft, baseline: CodingWorkflowEvidence) {
        guard draft.mode == .repair, editable, originalsUnchanged(draft), repairRounds == 0 || !suggestionUsedThisRound else { return }
        // Always clear the ephemeral approval before attempting any action.
        // A mismatched or expired request never gets a second try.
        let consent = modelConsent
        modelConsent = nil
        let authorized: CodingAuthorizedModelRequest
        let format = suggestionFormat, includeProtected = includeProtectedReferences
        let focused: CodingFocusedSourceContext?
        do {
            try draft.validateSources()
            let reviewed = try prepareModelRequest(draft, baseline: baseline)
            guard let approved = consent?.consume(reviewed) else {
                throw ProjectProblem("The exact model request approval expired or its input changed. Review and approve it again.")
            }
            authorized = approved
            focused = focusMode ? try CodingFocusedSourceContext(files: draft.selection.files, settings: focusSettings) : nil
            try actions.recordRead(UUID(), count: (focused?.segments.count ?? draft.selection.files.count) + (includeProtected ? draft.protectedSources.files.count : 0))
        } catch { issue = error.localizedDescription; return }
        guard saveRecovery(.suggestionStarted) else { return }
        suggesting = model.runWorkspaceTask(for: .code) { client in
            defer { suggesting = false; pythonNote = "" }
            do {
                let reviewed = authorized.request
                let reply = try await authorized.stream(client: client) {
                    try await draft.validateEligibility()
                    guard current, sourceScopeAvailable, originalsUnchanged(draft), reviewed.generation == generationContract, format == suggestionFormat, reviewed.matchesRoute(endpoint: model.endpoint, model: model.selectedModel,
                        root: work.root, session: model.current?.id, snapshot: draft.selection.source, effort: model.selectedEffort, clientID: model.reviewedLocalClientID) else {
                        throw ProjectProblem("The reviewed local model route changed. No reply was staged; review a new request.")
                    }
                    try draft.validateSources()
                }
                let decoded: [String: String]
                if reviewed.generation == .applePythonRepair {
                    do {
                        decoded = try CodingApplePythonRepair.decode(reply, draft: draft)
                    } catch let invalid as ProjectProblem {
                        if repairRounds == 0, !pythonReview.alternative, current,
                           generationContract == .applePythonRepair, !Task.isCancelled,
                           (try? pythonReview.prepareAfterInvalidReply(replacements, draft: draft)) != nil {
                            modelConsent = nil
                            showingExactRequest = true
                            throw ProjectProblem(invalid.localizedDescription + " Review a shorter request below or edit by hand.")
                        }
                        throw invalid
                    }
                } else {
                    decoded = try draft.decode(reply, format: format, focused: focused)
                }
                guard originalsUnchanged(draft) else { throw ProjectProblem("Local replacements changed. No model response overwrote them.") }
                guard saveRecovery(.suggestionReturned) else { return }
                if reviewed.generation == .applePythonRepair && repairRounds == 0 {
                    pythonReview.record(decoded, draft: draft)
                }
                replacements = decoded
                issue = nil
            } catch {
                _ = saveRecovery(.suggestionUnconfirmed)
                issue = error.localizedDescription
            }
        }
        if !suggesting { _ = saveRecovery(.suggestionUnconfirmed) }
        if suggesting && repairRounds > 0 { suggestionUsedThisRound = true }
    }

    private func prepareDiff(_ draft: CodingWorkflowDraft) {
        guard editable, let index = work.index else { issue = "Refresh the project first."; return }
        let capturedReplacements = replacements, capturedFocused = focusedPlan, capturedSettings = focusSettings, capturedMode = focusMode
        guard !capturedMode || capturedFocused != nil else { issue = "Review exact source line ranges before preparing the diff."; return }
        startScopeTask {
            try await draft.validateEligibility()
            try Task.checkCancellation()
            guard current, sourceScopeAvailable, stage == .replacements, self.draft?.selection.source == draft.selection.source,
                  work.index?.snapshot == index.snapshot, focusMode == capturedMode, focusSettings == capturedSettings,
                  CodingSourceEligibility.samePaths(Set(replacements.keys), Set(capturedReplacements.keys)),
                  capturedReplacements.allSatisfy({ key, value in replacements[key]?.utf8.elementsEqual(value.utf8) == true }) else {
                throw ProjectProblem("The exact local proposal changed while reviewing eligibility. Review the current diff again.")
            }
            let transaction = try draft.reviewedTransaction(capturedReplacements, index: index, session: session, focused: capturedFocused)
            plan = transaction
            trialCandidate = model.isolatedPython.included ? CodingProposalTrial(draft: draft, plan: transaction) : nil
            trialHistory = .init()
            edits = transaction.edits; reviewed = []; selected = transaction.edits[0].file.id
            reviewedAt = transaction.expires.addingTimeInterval(-300)
            stage = .diff; issue = nil
        }
    }

    private func applyEdits() {
        guard editable, let draft, draft.mode == .repair, let plan, reviewedAt != nil,
              plan.isUnexpired(), CodingSourceEligibility.samePaths(reviewed, Set(plan.edits.map { $0.file.id })),
              CodingSourceEligibility.samePaths(reviewed, Set(edits.map { $0.file.id })) else { issue = "Review the current exact transaction again."; return }
        let id = plan.id, exactReviewed = reviewed
        startScopeTask {
            do {
            try await draft.validateEligibility()
            try Task.checkCancellation()
            guard current, sourceScopeAvailable, stage == .diff, self.plan?.id == id, CodingSourceEligibility.samePaths(reviewed, exactReviewed),
                  plan.isUnexpired(), !actions.busy, !actions.waiting, !model.isGenerating else {
                throw ProjectProblem("The exact edit review changed before approval.")
            }
            try draft.validateSources()
            guard saveRecovery(.editStarted, batchRecordID: id) else { return }
            lastBatchID = id
            evidenceReport?.recordEditAttempt(plan.edits.map { $0.file.id }, transactionID: id)
            let result = try await actions.applyBatch(plan, reviewed: exactReviewed, model: model)
            editSummary = result.message
            guard case .applied = result else {
                _ = saveRecovery(.editUnconfirmed, batchRecordID: id)
                stage = .complete; return
            }
            changedFiles = try draft.observedTransactionWrites(plan, records: actions.batchRecords, journalIssue: actions.batchJournalIssue)
            let currentFiles = draft.selection.files.map { changedFiles[$0.id] ?? $0 }
            guard let receipt = actions.batchRecords.first(where: { $0.id == id }) else { throw ProjectProblem("The durable transaction receipt disappeared.") }
            guard saveRecovery(.editObserved, sources: currentFiles, batchRecordID: id, batchReceipt: receipt) else { stage = .complete; return }
            evidenceReport?.recordApplied()
            trialCandidate = nil; trialHistory = .init()
            stage = .verificationPreview; issue = nil
        } catch {
            if let recoveryID, model.workflowRecovery.reports(in: root).first(where: { $0.id == recoveryID })?.events.last?.step == .editStarted {
                _ = saveRecovery(.editUnconfirmed, batchRecordID: id)
                editSummary = "The edit's durable outcome is not confirmed. Inspect recovery before another write or check."
                stage = .complete
            } else if self.plan?.id == id {
                // The owner already attempted this exact approval. No
                // stale/failing preflight can be reused; preserve only
                // the local draft and require a fresh diff and plan UUID.
                self.plan = nil; edits = []; reviewed = []; reviewedAt = nil; stage = .replacements
            }
            issue = error is CancellationError ? "Approval preflight canceled. Review a fresh diff before any write." : error.localizedDescription
            }
        }
    }

    @discardableResult private func saveRecovery(_ step: CodingWorkflowRecoveryRecord.Step, status: Int32? = nil,
                                                 execution: CodingWorkflowEvidence.TestExecution? = nil, sources: [ProjectFile]? = nil,
                                                 additionalIndex: Int? = nil, requestID: UUID? = nil, batchRecordID: UUID? = nil, batchReceipt: ProjectBatchRecord? = nil) -> Bool {
        guard let recoveryID, !recoveryBlocked else {
            issue = "The recorded workflow is unavailable. Leave this setup and start a new reviewed task."
            return false
        }
        do {
            try model.workflowRecovery.checkpoint(recoveryID, root: root, step: step, status: status, execution: execution, sources: sources,
                                                  additionalIndex: additionalIndex, requestID: requestID, batchRecordID: batchRecordID, batchReceipt: batchReceipt)
            return true
        } catch {
            recoveryBlocked = true
            issue = error.localizedDescription
            return false
        }
    }

    private func closeRecovery(completed: Bool) {
        guard let recoveryID else { return }
        do {
            try model.workflowRecovery.close(recoveryID, root: root, completed: completed)
            self.recoveryID = nil
            recoveryBlocked = false
        } catch {
            recoveryBlocked = true
            issue = error.localizedDescription
        }
    }
}
