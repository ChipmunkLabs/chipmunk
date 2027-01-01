import Foundation
import Testing
@testable import ChipmunkApp

@MainActor struct CodingConcreteExamplesTests {
    @Test func inferredEqualityHintsAreBoundedEditableAndExpectedOnlyNeverClaimsObserved() throws {
        let output = """
            Traceback (most recent call last):
              File "test_fixture.py", line 4, in test_value
                self.assertEqual(value(3), 8)
            AssertionError: 7 != 8
            Ran 1 test
            FAILED (failures=1)
            """
        let evidence = CodingWorkflowEvidence(status: 1, command: "reviewed", output: output, execution: .positive(1))
        let suggestions = CodingConcreteExamples.suggestions(from: evidence, runner: .python)
        let suggested = try #require(suggestions.first)
        #expect(suggested.suggested && suggested.condition.contains("self.assertEqual"))
        #expect(suggested.observed == "7" && suggested.expected == "8")
        #expect(CodingConcreteExamples.suggestions(from: evidence, runner: .cargo).isEmpty)
        #expect(CodingConcreteExamples.suggestions(from: .init(status: 0, command: "", output: output), runner: .python).isEmpty)
        let plan = try CodingConcreteExamples(rows: [suggested, .init(condition: "Another condition", expected: "9")])
        #expect(plan.examples[1].observed == nil && plan.examples[1].expected == "9")
        #expect(throws: ProjectProblem.self) { try CodingConcreteExamples(rows: [.init(condition: "x", observed: "a", expected: "")]) }
        #expect(throws: ProjectProblem.self) { try CodingConcreteExamples(rows: [.init(condition: "x\nhidden", expected: "y")]) }
        #expect(throws: ProjectProblem.self) { try CodingConcreteExamples(rows: Array(repeating: suggested, count: 4)) }
    }

    @Test func concretePromptSendsOnlyReviewedRowsAndExactFocusedSourceUnlessOwnerIncludesRawOutput() throws {
        let disk = ScratchProject(); defer { disk.cleanup() }
        let original = "# UNSEEN_PRIVATE_HEAD\nvalue = 1\n# UNSEEN_PRIVATE_TAIL\n"
        try disk.write("main.py", original)
        try disk.write("protected.py", "PROTECTED_PRIVATE_REFERENCE\n")
        let root = try ProjectFolderScope(disk.url)
        let index = ProjectIndex(root: root, entries: ["main.py","protected.py"].map { ProjectEntry(id: $0) })
        let draft = try CodingWorkflowDraft(goal: "Correct value", names: ["main.py"], index: index, runner: .python,
            filter: "test_value", protectedNames: ["protected.py"])
        let focus = try CodingFocusedSourceContext(files: draft.selection.files, selections: [.init(number: 1, firstLine: 2, lastLine: 2)])
        let evidence = CodingWorkflowEvidence(status: 1, command: draft.command.commandLine, output: "PRIVATE_TRACEBACK_PATH", execution: .positive(1))
        let plan = try CodingConcreteExamples(rows: [.init(condition: "value", observed: "1", expected: "2"),
                                                      .init(condition: "other condition", expected: "3")])
        let prompt = try plan.prompt(draft: draft, baseline: evidence, focused: focus, includeProtected: false, includeRawOutput: false)
        #expect(prompt.contains("Observed actual: 1") && prompt.contains("Expected: 2"))
        #expect(prompt.contains("Not provided; expected behavior only") && prompt.contains("value = 1"))
        #expect(!prompt.contains("PRIVATE_TRACEBACK_PATH") && !prompt.contains("PROTECTED_PRIVATE_REFERENCE"))
        #expect(!prompt.contains("UNSEEN_PRIVATE_HEAD") && !prompt.contains("UNSEEN_PRIVATE_TAIL"))
        let disclosed = try plan.prompt(draft: draft, baseline: evidence, focused: focus, includeProtected: true, includeRawOutput: true)
        #expect(disclosed.contains("PRIVATE_TRACEBACK_PATH") && disclosed.contains("PROTECTED_PRIVATE_REFERENCE"))
        #expect(!disclosed.contains("UNSEEN_PRIVATE_HEAD"))
        let valid = try draft.decode(#"[{"number":1,"old":"value = 1","new":"value = 2"}]"#, format: .targeted, focused: focus)
        #expect(valid["main.py"] == original.replacingOccurrences(of: "value = 1", with: "value = 2"))
        #expect(throws: ProjectProblem.self) {
            try draft.decode(#"[{"number":1,"old":"UNSEEN_PRIVATE_HEAD","new":"REPLACED"}]"#, format: .targeted, focused: focus)
        }
    }

    /// Exact prior real local Apple proposal, replayed deterministically
    /// through the current app parser, ordinary owner-approved journal and
    /// actual Python named test. This test makes no model request.
    @Test func observedConcreteModelProposalReplaysThroughDurableFocusedEditAndRealNamedVerification() async throws {
        let disk = ScratchProject(), storage = ScratchProject(), workspace = await WorkspaceModelFixture(persistWorkspace: true)
        defer { disk.cleanup(); storage.cleanup(); workspace.cleanup() }
        let original = "# unseen reference: return min(low, max(high, value))\ndef clamp(value, low, high):\n    return min(low, max(high, value))\n# unseen footer\n"
        let expected = "# unseen reference: return min(low, max(high, value))\ndef clamp(value, low, high):\n    return max(low, min(high, value))\n# unseen footer\n"
        let tests = """
            import unittest
            from main import clamp
            class Bounds(unittest.TestCase):
                def test_clamp(self):
                    self.assertEqual(clamp(-5, 0, 10), 0)
                    self.assertEqual(clamp(5, 0, 10), 5)
                    self.assertEqual(clamp(15, 0, 10), 10)
            """
        try disk.write("main.py", original)
        try disk.write("test_bounds.py", tests)
        let model = workspace.model, actions = model.projectActions
        model.coding.open(disk.url)
        for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        let index = try #require(model.coding.index), root = index.root
        let draft = try CodingWorkflowDraft(goal: "Fix ordered clamp behavior", names: ["main.py"], index: index,
            runner: .python, filter: "test_clamp", protectedNames: ["test_bounds.py"])
        let history = CodingWorkflowRecovery(directory: storage.url)
        let record = CodingWorkflowRecoveryRecord(draft: draft, runner: .python, filter: "test_clamp", bindPrimaryChecks: true, bindEdits: true)
        try history.begin(record)
        let modelRequests = model.usage.snapshot().day.requests
        func run(start: CodingWorkflowRecoveryRecord.Step, end: CodingWorkflowRecoveryRecord.Step) async throws -> CodingWorkflowEvidence {
            for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
            try #require(!model.coding.reading)
            try actions.request(.check(draft.command), root: root, session: nil)
            let request = try #require(actions.pending)
            try history.checkpoint(record.id, root: root, step: start, requestID: request.id)
            try #require(await actions.approve(request.id, model: model))
            for _ in 0..<600 where actions.busy || model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
            try #require(!actions.busy && !model.coding.reading)
            let result = try #require(CodingWorkflowEvidence.capture(request: request.id, command: draft.command,
                events: actions.events, status: actions.status, output: actions.output, observation: actions.lastTestObservation, runner: .python))
            try history.checkpoint(record.id, root: root, step: end, status: result.status, execution: result.execution, requestID: request.id)
            return result
        }
        let baseline = try await run(start: .baselineStarted, end: .baselineObserved)
        try #require(baseline.status == 1 && baseline.execution == .positive(1) && baseline.output.contains("0 != 5"))
        let inferred = try #require(CodingConcreteExamples.suggestions(from: baseline, runner: .python).first)
        #expect(inferred.observed == "0" && inferred.expected == "5")
        let examples = try CodingConcreteExamples(rows: [inferred, .init(condition: "clamp(-5, 0, 10)", expected: "0"),
                                                         .init(condition: "clamp(15, 0, 10)", expected: "10")])
        let focus = try CodingFocusedSourceContext(files: draft.selection.files, selections: [.init(number: 1, firstLine: 2, lastLine: 3)])
        let prompt = try examples.prompt(draft: draft, baseline: baseline, focused: focus, includeProtected: false, includeRawOutput: false)
        #expect(!prompt.contains("unseen reference") && !prompt.contains("unseen footer") && !prompt.contains("Traceback") && !prompt.contains("from main import clamp"))
        // The expression-only anchor was emitted by an actual earlier Apple
        // request. Exact reviewed pure output only; nothing arbitrary runs.
        let response = #"[{"number":1,"old":"min(low, max(high, value))","new":"max(low, min(high, value))"}]"#
        let replacements = try draft.decode(response, format: .targeted, focused: focus)
        try #require(replacements["main.py"]?.utf8.elementsEqual(expected.utf8) == true)
        for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        let currentIndex = try #require(model.coding.index)
        let plan = try draft.reviewedTransaction(replacements, index: currentIndex, session: nil, focused: focus)
        #expect(plan.edits.count == 1 && plan.edits.first?.patch.files.first?.additions == 1)
        try history.checkpoint(record.id, root: root, step: .editStarted, batchRecordID: plan.id)
        await #expect(throws: ProjectProblem.self) { try await actions.applyBatch(plan, reviewed: [], model: model) }
        #expect(try root.read("main.py").text == original)
        let outcome = try await actions.applyBatch(plan, reviewed: ["main.py"], model: model)
        try #require(outcome == .applied(["main.py"]))
        let applied = try draft.observedTransactionWrites(plan, records: actions.batchRecords, journalIssue: actions.batchJournalIssue)
        let written = try #require(applied["main.py"]), receipt = try #require(actions.batchRecords.first(where: { $0.id == plan.id }))
        try history.checkpoint(record.id, root: root, step: .editObserved, sources: [written], batchRecordID: plan.id, batchReceipt: receipt)
        try #require(written.text == expected)
        let verified = try await run(start: .verificationStarted, end: .verificationObserved)
        try #require(verified.confirmedSuccess && verified.execution == .positive(1))
        try draft.validateVerificationSources(applied: applied)
        #expect(try root.read("test_bounds.py").text == tests)
        #expect(model.usage.snapshot().day.requests == modelRequests)
        try history.close(record.id, root: root, completed: true)
        #expect(history.records.first?.phase == .completed)
        print("CONCRETE_REPLAY_APP exact prior Apple proposal, strict focus decode, durable one-file journal, named test exit 1→0, one observed test; no new model call.")
    }

}
