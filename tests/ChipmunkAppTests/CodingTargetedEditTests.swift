import Foundation
import Testing
@testable import ChipmunkApp

@MainActor struct CodingTargetedEditTests {
    private func makeDraft(_ disk: ScratchProject, sources: [String: String]) throws -> CodingWorkflowDraft {
        for (name, text) in sources { try disk.write(name, text) }
        let root = try ProjectFolderScope(disk.url)
        let index = ProjectIndex(root: root, entries: sources.keys.sorted().map { ProjectEntry(id: $0) })
        return try CodingWorkflowDraft(goal: "Change only reviewed snippets", names: Set(sources.keys), index: index,
                                       runner: .python, filter: "test_values")
    }

    private func response(_ edits: [(Int, String, String)]) throws -> String {
        let values: [[String: Any]] = edits.map { ["number": $0.0, "old": $0.1, "new": $0.2] }
        return String(decoding: try JSONSerialization.data(withJSONObject: values, options: [.sortedKeys]), as: UTF8.self)
    }

    @Test func targetedEditsUseOriginalByteCoordinatesAndRetainUnmentionedFiles() throws {
        let disk = ScratchProject(); defer { disk.cleanup() }
        let original = "header\nalpha = 1\nkeep exactly\nbeta = 2\nfooter\n"
        let unused = "untouched source\n"
        let draft = try makeDraft(disk, sources: ["first.py": original, "second.py": unused])
        let first = try #require(draft.selection.files.firstIndex { $0.id == "first.py" }) + 1
        // Reversed order, different byte lengths. Applying sequential model
        // offsets would corrupt the later edit; original coordinates do not.
        let text = try response([(first, "beta = 2", "beta = 22"), (first, "alpha = 1\n", "alpha = 1000\nextra = 3\n")])
        let proposal = try draft.decode(text, format: .targeted)
        #expect(proposal["first.py"] == "header\nalpha = 1000\nextra = 3\nkeep exactly\nbeta = 22\nfooter\n")
        #expect(proposal["second.py"] == unused)
        #expect(try draft.edits(proposal).map(\.file.id) == ["first.py"])
        #expect(try draft.selection.root.read("first.py").text == original)
        #expect(try draft.selection.root.read("second.py").text == unused)
        let fence = "```json\r\n" + text + "\r\n```"
        #expect(try draft.decode(fence, format: .targeted) == proposal)
        #expect(throws: ProjectProblem.self) { try draft.decode("Here is code:\n" + fence, format: .targeted) }
        #expect(throws: ProjectProblem.self) { try draft.decode(fence + "\nExplanation", format: .targeted) }
    }

    @Test func strictJSONRejectsDuplicateUnknownKeysAndUnauthorizedFileNumbers() throws {
        let disk = ScratchProject(); defer { disk.cleanup() }
        let draft = try makeDraft(disk, sources: ["file.py": "value = 1\n"])
        let rejected = [
            "[]", "{}", "[{\"number\":1,\"number\":1,\"old\":\"1\",\"new\":\"2\"}]",
            "[{\"number\":1,\"old\":\"1\",\"new\":\"2\",\"command\":\"run\"}]",
            "[{\"number\":true,\"old\":\"1\",\"new\":\"2\"}]",
            "[{\"number\":1.0,\"old\":\"1\",\"new\":\"2\"}]",
            "[{\"number\":2,\"old\":\"1\",\"new\":\"2\"}]",
            "[{\"number\":0,\"old\":\"1\",\"new\":\"2\"}]",
            "[{\"number\":1,\"old\":\"1\",\"new\":\"2\"},]",
            "[{\"number\":1,\"old\":\"\\q\",\"new\":\"2\"}]",
            "[{\"number\":1,\"old\":\"1\",\"new\":\"2\"}] trailing",
            "[{\"number\":1,\"old\":\"1\",\"new\":\"1\"}]",
            "[{\"number\":1,\"old\":\"\",\"new\":\"2\"}]"
        ]
        for value in rejected { #expect(throws: ProjectProblem.self) { try draft.decode(value, format: .targeted) } }
        #expect(throws: ProjectProblem.self) { try draft.decode(try response(Array(repeating: (1, "1", "2"), count: 13)), format: .targeted) }
        #expect(try draft.selection.root.read("file.py").text == "value = 1\n")
        let valid = try draft.decode("[{\"new\":\"2\",\"old\":\"1\",\"number\":1}]", format: .targeted)
        #expect(valid["file.py"] == "value = 2\n")
        let complete = try draft.decode("```json\n[{\"number\":1,\"text\":\"value = 3\\n\"}]\n```", format: .complete)
        #expect(complete["file.py"] == "value = 3\n")
    }

    @Test func requiresExactUniqueNonoverlappingUnicodeAnchorsAndRetainsUniformCRLF() throws {
        let disk = ScratchProject(); defer { disk.cleanup() }
        let source = "banana\nabcdef\ncafé\n"
        let draft = try makeDraft(disk, sources: ["file.py": source])
        #expect(throws: ProjectProblem.self) { try draft.decode(try response([(1, "ana", "a")]), format: .targeted) }
        #expect(throws: ProjectProblem.self) { try draft.decode(try response([(1, "abc", "x"), (1, "bcd", "y")]), format: .targeted) }
        #expect(throws: ProjectProblem.self) { try draft.decode(try response([(1, "cafe\u{301}", "tea")]), format: .targeted) }
        #expect(throws: ProjectProblem.self) { try draft.decode(try response([(1, "café", "PRIVATE KEY-----")]), format: .targeted) }
        #expect(throws: ProjectProblem.self) { try draft.decode(try response([(1, "café", "\0")]), format: .targeted) }
        let valid = try draft.decode(try response([(1, "café", "茶"), (1, "ef\n", "")]), format: .targeted)
        #expect(valid["file.py"] == "banana\nabcd茶\n")
        try disk.write("windows.py", "a = 1\r\nb = 2\r\n")
        let windows = try makeDraft(disk, sources: ["windows.py": "a = 1\r\nb = 2\r\n"])
        let changed = try windows.decode(try response([(1, "a = 1\n", "a = 3\nnew = 1\n")]), format: .targeted)
        #expect(Data(try #require(changed["windows.py"]).utf8) == Data("a = 3\r\nnew = 1\r\nb = 2\r\n".utf8))
        let edit = try #require(try windows.edits(changed).first)
        #expect(Data(edit.replacement.utf8) == Data("a = 3\r\nnew = 1\r\nb = 2\r\n".utf8))
    }

    @Test func targetedProposalStillCannotApplyAfterSourceVersionChanges() throws {
        let disk = ScratchProject(); defer { disk.cleanup() }
        let draft = try makeDraft(disk, sources: ["file.py": "value = 1\n"])
        let proposal = try draft.decode(try response([(1, "value = 1", "value = 2")]), format: .targeted)
        try disk.write("file.py", "value = 3\n")
        #expect(throws: ProjectProblem.self) { try draft.edits(proposal) }
        #expect(try draft.selection.root.read("file.py").text == "value = 3\n")
    }

    @Test func actualNamedTestRepairFromTargetedTwoFileProposalThroughApprovedBatch() async throws {
        let disk = ScratchProject(); let workspace = await WorkspaceModelFixture(persistWorkspace: true)
        defer { disk.cleanup(); workspace.cleanup() }
        try disk.write("alpha.py", "# retain comment\nVALUE_A = 1\n")
        try disk.write("beta.py", "VALUE_B = 2\n# retain comment\n")
        // unittest -k matches the full qualified test ID by substring,
        // so keep the module name distinct from the selected method.
        try disk.write("test_batch_fixture.py", """
            import unittest
            from alpha import VALUE_A
            from beta import VALUE_B
            class Values(unittest.TestCase):
                def test_values(self):
                    self.assertEqual(VALUE_A, 3)
                    self.assertEqual(VALUE_B, 4)
                def test_not_selected(self): self.fail('never run this')
            """)
        let model = workspace.model, actions = model.projectActions
        model.coding.open(disk.url)
        for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        let index = try #require(model.coding.index)
        let names: Set<String> = ["alpha.py", "beta.py"]
        let draft = try CodingWorkflowDraft(goal: "Correct both constants", names: names, index: index, runner: .python, filter: "test_values")
        let root = index.root
        func run() async throws -> CodingWorkflowEvidence {
            for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
            try #require(!model.coding.reading)
            try actions.request(.check(draft.command), root: root, session: nil)
            let request = try #require(actions.pending)
            #expect(actions.checking == nil)
            #expect(await actions.approve(request.id, model: model))
            for _ in 0..<800 where actions.busy || model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
            #expect(!actions.busy && !model.coding.reading)
            return try #require(CodingWorkflowEvidence.capture(request: request.id, command: draft.command, events: actions.events,
                status: actions.status, output: actions.output, observation: actions.lastTestObservation, runner: .python))
        }
        let baseline = try await run()
        #expect(baseline.status == 1 && baseline.execution == .positive(1))
        let alpha = try #require(draft.selection.files.firstIndex { $0.id == "alpha.py" }) + 1
        let beta = try #require(draft.selection.files.firstIndex { $0.id == "beta.py" }) + 1
        let proposal = try draft.decode(try response([(alpha, "VALUE_A = 1", "VALUE_A = 3"), (beta, "VALUE_B = 2", "VALUE_B = 4")]), format: .targeted)
        for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        let refreshed = try #require(model.coding.index)
        let selection = try ProjectBatchSelection(names: names, index: refreshed)
        let plan = try ProjectBatchPlan(selection: selection, replacements: proposal, session: nil)
        #expect(plan.edits.count == 2)
        #expect(try root.read("alpha.py").text.contains("VALUE_A = 1"))
        await #expect(throws: ProjectProblem.self) { try await actions.applyBatch(plan, reviewed: ["alpha.py"], model: model) }
        let reviewed = Set(plan.edits.map { $0.file.id })
        let applied = try await actions.applyBatch(plan, reviewed: reviewed, model: model)
        guard case .applied = applied else { Issue.record("Approved targeted edits were not applied."); return }
        #expect(try root.read("alpha.py").text == "# retain comment\nVALUE_A = 3\n")
        #expect(try root.read("beta.py").text == "VALUE_B = 4\n# retain comment\n")
        let verified = try await run()
        #expect(verified.confirmedSuccess && verified.execution == .positive(1))
        #expect(!verified.output.contains("never run this"))
    }
}
