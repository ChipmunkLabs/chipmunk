import Foundation
import Testing
@testable import ChipmunkApp

@MainActor struct CodingDurableSingleEditTests {
    private func fixture(_ disk: ScratchProject) throws -> ProjectFolderScope {
        try disk.write("main.py", "value = 1\n# PRIVATE_ORIGINAL\n")
        try disk.write("test_value_fixture.py", """
            import unittest
            from main import value
            class Values(unittest.TestCase):
                def test_single_repair(self): self.assertEqual(value, 2)
            """)
        try disk.write("context.txt", "Private read-only context")
        return try ProjectFolderScope(disk.url)
    }

    @Test func actualGuidedSingleFileUsesJournalAndExactFreshReviewedUndoAfterNamedVerification() async throws {
        let disk = ScratchProject(), storage = ScratchProject(), workspace = await WorkspaceModelFixture(persistWorkspace: true)
        defer { disk.cleanup(); storage.cleanup(); workspace.cleanup() }
        _ = try fixture(disk)
        let model = workspace.model, actions = model.projectActions
        model.coding.open(disk.url)
        for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        let index = try #require(model.coding.index), root = index.root
        let draft = try CodingWorkflowDraft(goal: "Repair and keep recovery", names: ["main.py"], index: index,
            runner: .python, filter: "test_single_repair", protectedNames: ["test_value_fixture.py","context.txt"])
        let history = CodingWorkflowRecovery(directory: storage.url)
        let record = CodingWorkflowRecoveryRecord(draft: draft, runner: .python, filter: "test_single_repair", bindPrimaryChecks: true, bindEdits: true)
        try history.begin(record)
        func run(start: CodingWorkflowRecoveryRecord.Step, end: CodingWorkflowRecoveryRecord.Step) async throws -> CodingWorkflowEvidence {
            for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
            try #require(!model.coding.reading)
            try actions.request(.check(draft.command), root: root, session: nil)
            let pending = try #require(actions.pending)
            try history.checkpoint(record.id, root: root, step: start, requestID: pending.id)
            try #require(await actions.approve(pending.id, model: model))
            for _ in 0..<600 where actions.busy || model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
            try #require(!actions.busy && !model.coding.reading)
            let evidence = try #require(CodingWorkflowEvidence.capture(request: pending.id, command: draft.command,
                events: actions.events, status: actions.status, output: actions.output, observation: actions.lastTestObservation, runner: .python))
            try history.checkpoint(record.id, root: root, step: end, status: evidence.status, execution: evidence.execution, requestID: pending.id)
            return evidence
        }
        let baseline = try await run(start: .baselineStarted, end: .baselineObserved)
        try #require(baseline.status == 1 && baseline.execution == .positive(1))
        for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        let freshIndex = try #require(model.coding.index)
        let replacements = ["main.py": "value = 2\n# PRIVATE_ORIGINAL\n"]
        let plan = try draft.reviewedTransaction(replacements, index: freshIndex, session: nil)
        #expect(plan.edits.count == 1 && Set(plan.sources.map(\.id)) == ["main.py","test_value_fixture.py","context.txt"])
        #expect(throws: ProjectProblem.self) { try history.checkpoint(record.id, root: root, step: .editStarted) }
        try history.checkpoint(record.id, root: root, step: .editStarted, batchRecordID: plan.id)
        await #expect(throws: ProjectProblem.self) { try await actions.applyBatch(plan, reviewed: [], model: model) }
        #expect(try root.read("main.py").text.contains("value = 1"))
        let result = try await actions.applyBatch(plan, reviewed: ["main.py"], model: model)
        #expect(result == .applied(["main.py"]) && actions.batchJournalIssue == nil)
        let written = try draft.observedTransactionWrites(plan, records: actions.batchRecords, journalIssue: actions.batchJournalIssue)
        let selected = try #require(written["main.py"])
        let receipt = try #require(actions.batchRecords.first(where: { $0.id == plan.id }))
        #expect(receipt.state == .applied && receipt.valid && receipt.entries.first?.written?.file.sameVersion(as: selected) == true)
        #expect(throws: ProjectProblem.self) {
            try draft.observedTransactionWrites(plan, records: [], journalIssue: nil)
        }
        #expect(throws: ProjectProblem.self) {
            try history.checkpoint(record.id, root: root, step: .editObserved, sources: [selected], batchRecordID: plan.id)
        }
        #expect(throws: ProjectProblem.self) {
            try history.checkpoint(record.id, root: root, step: .editObserved, sources: [selected], batchRecordID: UUID(), batchReceipt: receipt)
        }
        try history.checkpoint(record.id, root: root, step: .editObserved, sources: [selected], batchRecordID: plan.id, batchReceipt: receipt)
        let verified = try await run(start: .verificationStarted, end: .verificationObserved)
        try #require(verified.confirmedSuccess && verified.execution == .positive(1))
        try history.close(record.id, root: root, completed: true)
        let saved = try #require(history.records.first)
        #expect(saved.valid && saved.bindsEdits && saved.phase == .completed)
        #expect(saved.events.compactMap(\.batchRecordID) == [plan.id, plan.id])
        let archive = try String(contentsOf: storage.url.appendingPathComponent("coding-workflows.json"), encoding: .utf8)
        #expect(!archive.contains("PRIVATE_ORIGINAL") && archive.contains(plan.id.uuidString))

        // Undo is a new local exact reverse preview and approval, not an
        // automatic action on a failed/successful historical test.
        for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        let undo = try actions.prepareBatchUndo(plan.id, model: model)
        #expect(undo.reversing == plan.id && undo.edits.count == 1)
        #expect(try root.read("main.py").text.contains("value = 2"))
        await #expect(throws: ProjectProblem.self) { try await actions.applyBatch(undo, reviewed: [], model: model) }
        let reversed = try await actions.applyBatch(undo, reviewed: ["main.py"], model: model)
        #expect(reversed == .applied(["main.py"]))
        #expect(try root.read("main.py").text.contains("value = 1"))
        #expect(try root.read("context.txt").text == "Private read-only context")
        #expect(actions.batchRecords.first(where: { $0.id == plan.id })?.state == .undone)
        #expect(throws: ProjectProblem.self) { try draft.validateVerificationSources(applied: written) }
        #expect(actions.checking == nil && history.records.first?.phase == .completed)
    }

    @Test func oneFileRecoveryJournalReopensWithExactWrittenVersionAndRefusesDuplicateCheckpoint() throws {
        let disk = ScratchProject(), storage = ScratchProject()
        defer { disk.cleanup(); storage.cleanup() }
        let root = try fixture(disk)
        let index = ProjectIndex(root: root, entries: ["main.py","context.txt"].map { ProjectEntry(id: $0) })
        #expect(throws: ProjectProblem.self) { try ProjectBatchSelection(names: ["main.py"], index: index) }
        let selection = try ProjectBatchSelection(names: ["main.py"], index: index, allowSingle: true)
        #expect(throws: ProjectProblem.self) { try ProjectBatchPlan(selection: selection, replacements: ["main.py":"value = 2\n"], session: nil) }
        let plan = try ProjectBatchPlan(selection: selection, replacements: ["main.py":"value = 2\n"], session: nil,
            allowSingle: true, additionalReviewedSources: [try root.read("context.txt")])
        do {
            let journal = ProjectBatchJournal(directory: storage.url)
            try journal.begin(plan)
            #expect(throws: ProjectProblem.self) { try journal.finish(plan.id, outcome: .applied(["main.py"])) }
            let outcome = plan.apply(checkpoint: { file, restored in
                try journal.checkpoint(plan.id, file: file, restored: restored)
                if !restored { #expect(throws: ProjectProblem.self) { try journal.checkpoint(plan.id, file: file, restored: false) } }
            })
            try journal.finish(plan.id, outcome: outcome)
            #expect(outcome == .applied(["main.py"]))
            #expect(throws: ProjectProblem.self) { try journal.finish(plan.id, outcome: outcome) }
            let competing = ProjectBatchJournal(directory: storage.url)
            #expect(competing.issue != nil)
            #expect(throws: Error.self) { try competing.reset() }
            withExtendedLifetime(journal) {}
        }
        let reopened = ProjectBatchJournal(directory: storage.url)
        let receipt = try #require(reopened.records.first)
        #expect(receipt.id == plan.id && receipt.state == .applied && receipt.valid)
        let undo = try ProjectBatchPlan(recovery: receipt, index: index, session: nil)
        try reopened.begin(undo)
        let outcome = undo.apply(checkpoint: { try reopened.checkpoint(undo.id, file: $0, restored: $1) })
        try reopened.finish(undo.id, outcome: outcome)
        #expect(outcome == .applied(["main.py"]) && reopened.records.first(where: { $0.id == plan.id })?.state == .undone)
        #expect(try root.read("main.py").text == "value = 1\n# PRIVATE_ORIGINAL\n")
    }

    @Test func protectedReferenceDriftDuringSingleTransactionRollsBackOnlyOwnedFile() throws {
        let disk = ScratchProject(); defer { disk.cleanup() }
        let root = try fixture(disk)
        let index = ProjectIndex(root: root, entries: ["main.py","context.txt"].map { ProjectEntry(id: $0) })
        let selection = try ProjectBatchSelection(names: ["main.py"], index: index, allowSingle: true)
        let source = try root.read("context.txt")
        let plan = try ProjectBatchPlan(selection: selection, replacements: ["main.py":"value = 2\n"], session: nil,
            allowSingle: true, additionalReviewedSources: [source])
        let outcome = plan.apply(checkpoint: { _, restored in
            if !restored { try disk.write("context.txt", "Competing read-only context edit") }
        })
        guard case .rolledBack = outcome else { throw ProjectProblem("Expected safe rollback after reference drift: " + outcome.message) }
        #expect(try root.read("main.py").text == "value = 1\n# PRIVATE_ORIGINAL\n")
        #expect(try root.read("context.txt").text == "Competing read-only context edit")
    }

    @Test func journalExactByteStampPreventsExternalArchiveReplacementFromBeingOverwritten() throws {
        let disk = ScratchProject(), storage = ScratchProject()
        defer { disk.cleanup(); storage.cleanup() }
        let root = try fixture(disk)
        let index = ProjectIndex(root: root, entries: [ProjectEntry(id: "main.py")])
        let selection = try ProjectBatchSelection(names: ["main.py"], index: index, allowSingle: true)
        let plan = try ProjectBatchPlan(selection: selection, replacements: ["main.py":"value = 2\n"], session: nil, allowSingle: true)
        let journal = ProjectBatchJournal(directory: storage.url)
        try journal.begin(plan)
        let url = storage.url.appendingPathComponent("batch-recovery.json")
        let external = Data("externally replaced archive".utf8)
        try external.write(to: url, options: .atomic)
        #expect(throws: ProjectProblem.self) { try journal.finish(plan.id, outcome: .notApplied("Synthetic cancellation")) }
        #expect(journal.issue != nil)
        #expect(try Data(contentsOf: url) == external)
        #expect(try root.read("main.py").text == "value = 1\n# PRIVATE_ORIGINAL\n")
        try journal.reset()
        #expect(journal.issue == nil && journal.records.isEmpty)
    }
}
