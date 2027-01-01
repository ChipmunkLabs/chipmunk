import Foundation
import Testing
@testable import ChipmunkApp

@MainActor
struct CodingLargeFocusedSourceTests {
    @Test func actualLargeLocalSnapshotFocusedEditKeepsEveryUndisclosedByteAndVerifies() async throws {
        let disk = ScratchProject(), workspace = await WorkspaceModelFixture(persistWorkspace: true)
        defer { disk.cleanup(); workspace.cleanup() }
        let filler = String(repeating: "# This is disposable local synthetic padding; not sent to a model.\n", count: 1050)
        let prefix = "# UNSEEN_HEADER_SENTINEL\n" + filler + "# unseen duplicate: value = 1\n"
        let excerpt = "def sample():\n    value = 1\n    return value\n"
        let suffix = "# UNSEEN_FOOTER_SENTINEL\n" + filler
        let original = prefix + excerpt + suffix
        let expected = prefix + "def sample():\n    value = 2\n    return value\n" + suffix
        try #require(original.utf8.count > 100 * 1024 && original.utf8.count < 200 * 1024)
        try disk.write("main.py", original)
        try disk.write("omitted.txt", "UNSEEN_OMITTED_FILE_SENTINEL\n")
        let fixture = "import unittest\nfrom main import sample\nclass Values(unittest.TestCase):\n    def test_large_focus(self): self.assertEqual(sample(), 2)\n"
        try disk.write("test_fixture.py", fixture)
        let model = workspace.model, actions = model.projectActions
        model.coding.open(disk.url)
        for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        let index = try #require(model.coding.index), root = index.root
        let draft = try CodingWorkflowDraft(goal: "Correct one value in a large local source", names: ["main.py", "omitted.txt"], index: index,
            runner: .python, filter: "test_large_focus", protectedNames: ["test_fixture.py"])
        #expect(draft.selection.requiresFocusedSource)
        #expect(throws: ProjectProblem.self) { try ProjectQuestion(question: "Summarize", names: ["main.py"], index: index) }
        let fileNumber = try #require(draft.selection.files.firstIndex(where: { $0.id == "main.py" })) + 1
        let firstLine = CodingFocusedSourceContext.lineRanges(prefix).count + 1
        let context = try CodingFocusedSourceContext(files: draft.selection.files,
            selections: [.init(number: fileNumber, firstLine: firstLine, lastLine: firstLine + 2)])
        #expect(context.byteCount < 256 && context.segments.first?.text == excerpt)
        let history = model.workflowRecovery
        let record = CodingWorkflowRecoveryRecord(draft: draft, runner: .python, filter: "test_large_focus", bindPrimaryChecks: true, bindEdits: true)
        try history.begin(record)
        func run(_ start: CodingWorkflowRecoveryRecord.Step, _ end: CodingWorkflowRecoveryRecord.Step) async throws -> CodingWorkflowEvidence {
            for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
            try #require(!model.coding.reading)
            try actions.request(.check(draft.command), root: root, session: nil)
            let id = try #require(actions.pending?.id)
            try history.checkpoint(record.id, root: root, step: start, requestID: id)
            try #require(await actions.approve(id, model: model))
            for _ in 0..<800 where actions.busy || model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
            try #require(!actions.busy && !model.coding.reading)
            let result = try #require(CodingWorkflowEvidence.capture(request: id, command: draft.command,
                events: actions.events, status: actions.status, output: actions.output, observation: actions.lastTestObservation, runner: .python))
            try history.checkpoint(record.id, root: root, step: end, status: result.status, execution: result.execution, requestID: id)
            return result
        }
        let baseline = try await run(.baselineStarted, .baselineObserved)
        #expect(baseline.status == 1 && baseline.execution == .positive(1))
        #expect(draft.prompt(using: baseline).isEmpty)
        #expect(throws: ProjectProblem.self) { try draft.prompt(using: baseline, includeProtected: false) }
        let examples = try CodingConcreteExamples(rows: [.init(condition: "sample()", observed: "1", expected: "2")])
        #expect(throws: ProjectProblem.self) { try examples.prompt(draft: draft, baseline: baseline, focused: nil, includeProtected: false, includeRawOutput: false) }
        let prompt = try draft.prompt(using: baseline, includeProtected: false, focused: context)
        #expect(prompt.contains(excerpt) && prompt.utf8.count < 8 * 1024)
        for marker in ["UNSEEN_HEADER_SENTINEL", "UNSEEN_FOOTER_SENTINEL", "UNSEEN_OMITTED_FILE_SENTINEL", "unseen duplicate", "disposable local synthetic padding"] {
            #expect(!prompt.contains(marker))
        }
        let response = "[{\"number\":\(fileNumber),\"old\":\"value = 1\",\"new\":\"value = 2\"}]"
        #expect(throws: ProjectProblem.self) { try draft.decode(response, format: .targeted) }
        #expect(throws: ProjectProblem.self) { try draft.decode(response, format: .complete, focused: context) }
        let replacements = try draft.decode(response, format: .targeted, focused: context)
        #expect(replacements["main.py"]?.utf8.elementsEqual(expected.utf8) == true)
        #expect(replacements["omitted.txt"] == "UNSEEN_OMITTED_FILE_SENTINEL\n")
        #expect(throws: ProjectProblem.self) { try draft.edits(replacements) }
        var tampered = replacements; tampered["main.py"] = expected.replacingOccurrences(of: "UNSEEN_FOOTER_SENTINEL", with: "TAMPERED_SENTINEL")
        #expect(throws: ProjectProblem.self) { try draft.edits(tampered, focused: context) }
        tampered = replacements; tampered["omitted.txt"] = "changed"
        #expect(throws: ProjectProblem.self) { try draft.edits(tampered, focused: context) }
        for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        let newIndex = try #require(model.coding.index)
        let plan = try draft.reviewedTransaction(replacements, index: newIndex, session: nil, focused: context)
        #expect(plan.focusedFileRecovery && plan.edits.count == 1)
        try history.checkpoint(record.id, root: root, step: .editStarted, batchRecordID: plan.id)
        await #expect(throws: ProjectProblem.self) { try await actions.applyBatch(plan, reviewed: [], model: model) }
        #expect(try root.read("main.py").text.utf8.elementsEqual(original.utf8))
        try #require(try await actions.applyBatch(plan, reviewed: ["main.py"], model: model) == .applied(["main.py"]))
        let applied = try draft.observedTransactionWrites(plan, records: actions.batchRecords, journalIssue: actions.batchJournalIssue)
        let written = try #require(applied["main.py"]), receipt = try #require(actions.batchRecords.first(where: { $0.id == plan.id }))
        #expect(receipt.focusedFileRecovery == true && receipt.valid && receipt.state == .applied)
        #expect(written.text.utf8.elementsEqual(expected.utf8))
        let allCurrent = draft.selection.files.map { applied[$0.id] ?? $0 }
        let omitted = try #require(allCurrent.first(where: { $0.id == "omitted.txt" }))
        #expect(try root.read("omitted.txt").sameVersion(as: omitted))
        try history.checkpoint(record.id, root: root, step: .editObserved, sources: allCurrent, batchRecordID: plan.id, batchReceipt: receipt)
        let verified = try await run(.verificationStarted, .verificationObserved)
        try #require(verified.confirmedSuccess && verified.execution == .positive(1))
        try draft.validateVerificationSources(applied: applied)
        try history.close(record.id, root: root, completed: true)
        #expect(try root.read("test_fixture.py").text == fixture)
        #expect(try root.read("omitted.txt").text == "UNSEEN_OMITTED_FILE_SENTINEL\n")
        for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        let undo = try actions.prepareBatchUndo(plan.id, model: model)
        #expect(undo.focusedFileRecovery && undo.edits.count == 1)
        try #require(try await actions.applyBatch(undo, reviewed: ["main.py"], model: model) == .applied(["main.py"]))
        #expect(try root.read("main.py").text.utf8.elementsEqual(original.utf8))
        #expect(actions.batchRecords.first(where: { $0.id == plan.id })?.state == .undone)
    }

    @Test func unicodeAndCRLFExteriorRemainByteExactAndAggregateLocalCapIsSeparate() throws {
        let disk = ScratchProject(); defer { disk.cleanup() }
        let head = "# cafe\u{301}\r\n" + String(repeating: "# synthetic padding outside scope\r\n", count: 2500)
        let selected = "value = 1\r\n"
        let tail = "# final cafe\u{301}\r\n" + String(repeating: "# synthetic tail outside scope\r\n", count: 2500)
        let original = head + selected + tail
        try disk.write("main.py", original)
        try disk.write("other.py", original)
        let root = try ProjectFolderScope(disk.url)
        let index = ProjectIndex(root: root, entries: [ProjectEntry(id: "main.py"), ProjectEntry(id: "other.py")])
        #expect(throws: ProjectProblem.self) { try CodingWorkflowSelection(question: "Both", names: ["main.py", "other.py"], index: index) }
        let draft = try CodingWorkflowDraft(goal: "Correct selected CRLF line", names: ["main.py"], index: index, runner: .python, filter: "test_value")
        let file = try #require(draft.selection.files.first)
        #expect(draft.selection.requiresFocusedSource)
        let firstLine = CodingFocusedSourceContext.lineRanges(head).count + 1
        let focus = try CodingFocusedSourceContext(files: [file], selections: [.init(number: 1, firstLine: firstLine, lastLine: firstLine)])
        let manual = try focus.replacingExcerpt(file: file, with: "value = 2\n")
        let expected = head + "value = 2\r\n" + tail
        let proposal = try #require(draft.edits(["main.py": manual], focused: focus).first)
        #expect(proposal.replacement.utf8.elementsEqual(expected.utf8))
        let canonicalEquivalent = expected.replacingOccurrences(of: "cafe\u{301}", with: "café", options: .literal)
        #expect(canonicalEquivalent == expected && !canonicalEquivalent.utf8.elementsEqual(expected.utf8))
        #expect(throws: ProjectProblem.self) { try draft.edits(["main.py": canonicalEquivalent], focused: focus) }
        #expect(throws: ProjectProblem.self) { try focus.replacingExcerpt(file: file, with: String(repeating: "x", count: 25 * 1024)) }
    }

}
