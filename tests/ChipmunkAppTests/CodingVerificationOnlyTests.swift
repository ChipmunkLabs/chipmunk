import Foundation
import Testing
@testable import ChipmunkApp

@MainActor struct CodingVerificationOnlyTests {
    private func fixture(_ disk: ScratchProject) throws -> ProjectIndex {
        try disk.write("main.py", "value = 2\n")
        try disk.write("test_values.py", """
            import unittest
            from main import value
            class Values(unittest.TestCase):
                def test_primary_check(self): self.assertEqual(value, 2)
                def test_guard_check(self): self.assertIsInstance(value, int)
                def test_unrelated(self): self.fail('not selected')
            """)
        let root = try ProjectFolderScope(disk.url)
        return ProjectIndex(root: root, entries: ["main.py","test_values.py"].map { ProjectEntry(id: $0) })
    }

    @Test func verifyOnlyDraftAndDurableRecordRejectAllEditModelAndRepairTransitions() throws {
        let disk = ScratchProject(), storage = ScratchProject()
        defer { disk.cleanup(); storage.cleanup() }
        let index = try fixture(disk), root = index.root
        let draft = try CodingWorkflowDraft(goal: "Verify current code", names: ["main.py"], index: index,
            runner: .python, filter: "test_primary_check", mode: .verifyOnly)
        let evidence = CodingWorkflowEvidence(status: 1, command: draft.command.commandLine, output: "Synthetic failure", execution: .positive(1))
        #expect(draft.mode == .verifyOnly && draft.prompt(using: evidence).isEmpty && !draft.canDiscloseProtected)
        #expect(throws: ProjectProblem.self) { try draft.prompt(using: evidence, includeProtected: false) }
        #expect(throws: ProjectProblem.self) { try draft.decode(#"[{"number":1,"text":"value=3"}]"#) }
        #expect(throws: ProjectProblem.self) { try draft.edits(["main.py":"value = 3\n"]) }
        let record = CodingWorkflowRecoveryRecord(draft: draft, runner: .python, filter: "test_primary_check", bindPrimaryChecks: true)
        let history = CodingWorkflowRecovery(directory: storage.url)
        try history.begin(record)
        #expect(record.verificationOnly && record.valid)
        for step in [CodingWorkflowRecoveryRecord.Step.baselineStarted, .suggestionStarted, .editStarted, .repairPrepared] {
            #expect(throws: ProjectProblem.self) {
                try history.checkpoint(record.id, root: root, step: step, requestID: step == .baselineStarted ? UUID() : nil)
            }
        }
        let id = UUID()
        try history.checkpoint(record.id, root: root, step: .verificationStarted, requestID: id)
        #expect(throws: ProjectProblem.self) {
            try history.checkpoint(record.id, root: root, step: .verificationObserved, status: 1, execution: .positive(1), requestID: UUID())
        }
        try history.checkpoint(record.id, root: root, step: .verificationObserved, status: 1, execution: .positive(1), requestID: id)
        #expect(throws: ProjectProblem.self) { try history.checkpoint(record.id, root: root, step: .repairPrepared, sources: draft.selection.files) }
        #expect(throws: ProjectProblem.self) {
            try draft.repair(after: evidence, index: ProjectIndex(root: root, entries: index.entries), runner: .python,
                             filter: "test_primary_check", completedRounds: 0, applied: [:])
        }
        try history.close(record.id, root: root, completed: true)
        let saved = try #require(history.records.first)
        #expect(saved.phase == .completed && saved.terminalKnown && saved.verificationOnly && saved.valid)
        let fresh = try CodingWorkflowDraft(goal: "Verify current code", names: ["main.py"], index: index, runner: .python, filter: "test_primary_check")
        let repair = CodingWorkflowRecoveryRecord(draft: fresh, runner: .python, filter: "test_primary_check", resumedFrom: saved.id, bindPrimaryChecks: true)
        try history.begin(repair)
        #expect(!repair.verificationOnly && repair.events.map(\.step) == [.prepared])
        #expect(throws: ProjectProblem.self) { try history.checkpoint(repair.id, root: root, step: .verificationStarted, requestID: UUID()) }
        #expect(try root.read("main.py").text == "value = 2\n")
    }

    @Test func verificationOnlyMaySelectCatalogDeclarationFileWithoutGivingEditAccess() throws {
        let disk = ScratchProject(); defer { disk.cleanup() }
        let index = try fixture(disk), root = index.root
        let catalog = try ProjectTestCatalog.load(index: index)
        let candidate = try #require(catalog.entries.first(where: { $0.name == "test_primary_check" }))
        let selected = try catalog.selection(candidate, index: index)
        let binding = try CodingGuidedDeclaration(selection: selected, catalog: catalog)
        #expect(throws: ProjectProblem.self) {
            try CodingWorkflowDraft(goal: "Repair test", names: ["test_values.py"], index: index, runner: .python,
                                    filter: candidate.name, primaryDeclaration: binding)
        }
        let draft = try CodingWorkflowDraft(goal: "Verify test file unchanged", names: ["test_values.py"], index: index, runner: .python,
            filter: candidate.name, primaryDeclaration: binding, mode: .verifyOnly)
        try draft.validateSources()
        try draft.validateVerificationSources(applied: [:])
        #expect(draft.command.reviewedCheckSource?.id == "test_values.py")
        #expect(throws: ProjectProblem.self) { try draft.edits(["test_values.py":"changed"]) }
        let record = CodingWorkflowRecoveryRecord(draft: draft, runner: .python, filter: candidate.name, bindPrimaryChecks: true)
        #expect(record.valid && record.verificationOnly && record.matchesReviewedCommands(in: root))
        let decoded = try JSONDecoder().decode(CodingWorkflowRecoveryRecord.self, from: JSONEncoder().encode(record))
        #expect(decoded.mode == .verifyOnly && decoded == record)
    }

    @Test func actualVerifyOnlyPrimaryAndAdditionalConfirmWithoutModelOrEdits() async throws {
        let disk = ScratchProject(), storage = ScratchProject(), workspace = await WorkspaceModelFixture(persistWorkspace: true)
        defer { disk.cleanup(); storage.cleanup(); workspace.cleanup() }
        _ = try fixture(disk)
        let model = workspace.model, actions = model.projectActions
        model.coding.open(disk.url)
        for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        let index = try #require(model.coding.index), root = index.root
        let draft = try CodingWorkflowDraft(goal: "Verify existing value and type", names: ["main.py"], index: index,
            runner: .python, filter: "test_primary_check", additionalChecks: [.init(runner: .python, filter: "test_guard_check")],
            protectedNames: ["test_values.py"], mode: .verifyOnly)
        let history = CodingWorkflowRecovery(directory: storage.url)
        let record = CodingWorkflowRecoveryRecord(draft: draft, runner: .python, filter: "test_primary_check", bindPrimaryChecks: true)
        try history.begin(record)
        var report = CodingWorkflowReport(draft: draft)
        let modelCalls = model.usage.snapshot().day.requests
        func run(_ check: CodingVerificationCheck, additional: Int? = nil) async throws -> CodingWorkflowEvidence {
            try draft.validateVerificationSources(applied: [:])
            for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
            try #require(!model.coding.reading)
            try actions.request(.check(check.command), root: root, session: nil)
            let pending = try #require(actions.pending)
            try history.checkpoint(record.id, root: root, step: additional == nil ? .verificationStarted : .additionalStarted,
                additionalIndex: additional, requestID: pending.id)
            #expect(actions.checking == nil)
            try #require(await actions.approve(pending.id, model: model))
            for _ in 0..<600 where actions.busy || model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
            try #require(!actions.busy && !model.coding.reading)
            let evidence = try #require(CodingWorkflowEvidence.capture(request: pending.id, command: check.command,
                events: actions.events, status: actions.status, output: actions.output, observation: actions.lastTestObservation, runner: .python))
            try draft.validateVerificationSources(applied: [:])
            try history.checkpoint(record.id, root: root, step: additional == nil ? .verificationObserved : .additionalObserved,
                status: evidence.status, execution: evidence.execution, additionalIndex: additional, requestID: pending.id)
            return evidence
        }
        let primary = try await run(draft.suite.primary)
        try #require(primary.confirmedSuccess && primary.execution == .positive(1))
        report.recordVerification(primary, reason: "")
        #expect(!report.suiteConfirmed(report.rounds[0]))
        let next = try #require(draft.suite.nextIndex(primary: primary, after: []))
        let extra = try await run(draft.suite.additional[next], additional: next)
        let result = CodingVerificationSuite.Result(evidence: extra, reason: "")
        report.recordAdditional(index: next, result: result)
        #expect(report.suiteConfirmed(report.rounds[0]))
        #expect(model.usage.snapshot().day.requests == modelCalls)
        #expect(try root.read("main.py").sameVersion(as: draft.selection.files[0]))
        #expect(actions.events.filter { $0.label == "Applied" }.isEmpty)
        try history.close(record.id, root: root, completed: true)
        let saved = try #require(history.records.first)
        #expect(saved.phase == .completed && saved.terminalKnown && saved.verificationOnly)
        #expect(saved.events.map(\.step) == [.prepared,.verificationStarted,.verificationObserved,.additionalStarted,.additionalObserved])
        let minimal = CodingPortableReceipt(report: report)
        #expect(CodingPortableReceipt.read(try minimal.json()) == minimal)
        #expect(minimal.verificationOnly && minimal.editableFileCount == 0 && minimal.selectedSourceCount == 1)
        #expect(minimal.rounds.first?.editObserved == false && minimal.rounds.first?.suiteConfirmed == true)
        #expect(report.render(includeOutput: false).contains("Verification-only; no workflow edits"))
    }
}
