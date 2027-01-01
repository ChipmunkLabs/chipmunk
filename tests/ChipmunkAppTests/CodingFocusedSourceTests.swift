import Foundation
import Testing
@testable import ChipmunkApp

@MainActor struct CodingFocusedSourceTests {
    private func draft(_ disk: ScratchProject, files: [String: String], protected: [String: String] = [:]) throws -> CodingWorkflowDraft {
        for (name, text) in files { try disk.write(name, text) }
        for (name, text) in protected { try disk.write(name, text) }
        let root = try ProjectFolderScope(disk.url)
        let index = ProjectIndex(root: root, entries: (Array(files.keys) + Array(protected.keys)).sorted().map { ProjectEntry(id: $0) })
        return try CodingWorkflowDraft(goal: "Repair only the visible source", names: Set(files.keys), index: index,
                                       runner: .python, filter: "test_value", protectedNames: Set(protected.keys))
    }

    private func edit(number: Int, old: String, new: String) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: [["number": number, "old": old, "new": new]]), as: UTF8.self)
    }

    @Test func visibleByteRangeIsTheOnlyModelAuthorityAndUndisclosedTextNeverEntersPrompt() throws {
        let disk = ScratchProject(); defer { disk.cleanup() }
        let text = "# unseen-before\nvalue = 1\n# unseen-duplicate value = 1\n# unseen-after\n"
        let reviewed = try draft(disk, files: ["main.py": text, "other.py": "unseen-other-secret = 9\n"])
        let n = try #require(reviewed.selection.files.firstIndex { $0.id == "main.py" }) + 1
        let other = try #require(reviewed.selection.files.firstIndex { $0.id == "other.py" }) + 1
        let focus = try CodingFocusedSourceContext(files: reviewed.selection.files, selections: [.init(number: n, firstLine: 2, lastLine: 2)])
        #expect(focus.matches(files: reviewed.selection.files))
        #expect(focus.segments[0].text == "value = 1\n")
        let evidence = CodingWorkflowEvidence(status: 1, command: reviewed.command.commandLine, output: "Failure output")
        let prompt = try reviewed.prompt(using: evidence, includeProtected: false, focused: focus)
        #expect(prompt.contains("original lines 2–2") && prompt.contains("value = 1"))
        for hidden in ["unseen-before", "unseen-duplicate", "unseen-after", "unseen-other-secret", "other.py"] { #expect(!prompt.contains(hidden)) }
        // The exact anchor also occurs in hidden source. The explicitly
        // reviewed line interval disambiguates it; the hidden copy stays put.
        let proposal = try reviewed.decode(try edit(number: n, old: "value = 1", new: "value = 2"), format: .targeted, focused: focus)
        #expect(proposal["main.py"] == "# unseen-before\nvalue = 2\n# unseen-duplicate value = 1\n# unseen-after\n")
        #expect(proposal["other.py"] == "unseen-other-secret = 9\n")
        #expect(throws: ProjectProblem.self) { try reviewed.decode(try edit(number: n, old: "value = 1", new: "value = 2"), format: .targeted) }
        #expect(throws: ProjectProblem.self) { try reviewed.decode(try edit(number: n, old: "1\n# unseen-duplicate", new: "2"), format: .targeted, focused: focus) }
        #expect(throws: ProjectProblem.self) { try reviewed.decode(try edit(number: other, old: "9", new: "0"), format: .targeted, focused: focus) }
        #expect(throws: ProjectProblem.self) { try reviewed.decode("[{\"number\":1,\"text\":\"changed\"}]", format: .complete, focused: focus) }
        #expect(try reviewed.selection.root.read("main.py").text == text)
    }

    @Test func linesPreserveCRLFUTF8AndRejectInvalidSettingsAndOverbudgetScopes() throws {
        let disk = ScratchProject(); defer { disk.cleanup() }
        let text = "# hidden α\r\nlet café = 1\r\n# hidden β\r\n"
        let reviewed = try draft(disk, files: ["main.py": text])
        #expect(CodingFocusedSourceContext.lineRanges(text).count == 3)
        #expect(CodingFocusedSourceContext.lineRanges("a\rb\nc").count == 3)
        #expect(CodingFocusedSourceContext.lineRanges("").isEmpty)
        let context = try CodingFocusedSourceContext(files: reviewed.selection.files, selections: [.init(number: 1, firstLine: 2, lastLine: 2)])
        #expect(Data(context.segments[0].text.utf8) == Data("let café = 1\r\n".utf8))
        let result = try reviewed.decode(try edit(number: 1, old: "let café = 1\n", new: "let café = 2\n"), format: .targeted, focused: context)
        #expect(Data(try #require(result["main.py"]).utf8) == Data("# hidden α\r\nlet café = 2\r\n# hidden β\r\n".utf8))
        #expect(throws: ProjectProblem.self) { try CodingFocusedSourceContext(files: reviewed.selection.files, selections: [.init(number: 1, firstLine: 0, lastLine: 1)]) }
        #expect(throws: ProjectProblem.self) { try CodingFocusedSourceContext(files: reviewed.selection.files, selections: [.init(number: 1, firstLine: 2, lastLine: 4)]) }
        #expect(throws: ProjectProblem.self) { try CodingFocusedSourceContext(files: reviewed.selection.files, selections: [.init(number: 1, firstLine: 2, lastLine: 1)]) }
        #expect(throws: ProjectProblem.self) { try CodingFocusedSourceContext(files: reviewed.selection.files, selections: [.init(number: 1, firstLine: 1, lastLine: 1), .init(number: 1, firstLine: 2, lastLine: 2)]) }
        var settings = CodingFocusedSourceContext.settings(for: reviewed.selection.files)
        settings[0].first = "1; rm"
        #expect(throws: ProjectProblem.self) { try CodingFocusedSourceContext(files: reviewed.selection.files, settings: settings) }
        settings[0].included = false
        #expect(throws: ProjectProblem.self) { try CodingFocusedSourceContext(files: reviewed.selection.files, settings: settings) }
        let huge = try draft(disk, files: ["long.py": "x" + String(repeating: "a", count: 9_000)])
        #expect(throws: ProjectProblem.self) { try CodingFocusedSourceContext(files: huge.selection.files, selections: [.init(number: 1, firstLine: 1, lastLine: 1)]) }
    }

    @Test func focusedOutputAndProtectedReferenceDisclosureShareExplicitBudget() throws {
        let disk = ScratchProject(); defer { disk.cleanup() }
        let reviewed = try draft(disk, files: ["main.py": "# " + String(repeating: "x", count: 4_000)],
                                 protected: ["fixture.txt": "reference-private\n" + String(repeating: "y", count: 5_000)])
        let context = try CodingFocusedSourceContext(files: reviewed.selection.files, selections: [.init(number: 1, firstLine: 1, lastLine: 1)])
        #expect(reviewed.canDiscloseProtected)
        #expect(!reviewed.canDiscloseProtected(focused: context))
        let evidence = CodingWorkflowEvidence(status: 1, command: reviewed.command.commandLine,
                                              output: "START" + String(repeating: "z", count: 5_000) + "MIDDLE-UNSHOWN" + String(repeating: "z", count: 5_000) + "END")
        let prompt = try reviewed.prompt(using: evidence, includeProtected: false, focused: context)
        #expect(prompt.contains("START") && prompt.contains("END") && !prompt.contains("MIDDLE-UNSHOWN") && !prompt.contains("reference-private"))
        #expect(throws: ProjectProblem.self) { try reviewed.prompt(using: evidence, includeProtected: true, focused: context) }
        let full = try reviewed.prompt(using: evidence, includeProtected: true)
        #expect(full.contains("MIDDLE-UNSHOWN") && full.contains("reference-private"))
    }

    @Test func staleFocusCannotBeReusedForAnotherSnapshot() throws {
        let disk = ScratchProject(); defer { disk.cleanup() }
        let before = try draft(disk, files: ["main.py": "value = 1\nother = 3\n"])
        let focused = try CodingFocusedSourceContext(files: before.selection.files, selections: [.init(number: 1, firstLine: 1, lastLine: 1)])
        let after = try draft(disk, files: ["main.py": "value = 1\nother = 4\n"])
        #expect(!focused.matches(files: after.selection.files))
        #expect(throws: ProjectProblem.self) { try after.decode(try edit(number: 1, old: "1", new: "2"), format: .targeted, focused: focused) }
    }

    @Test func realNamedCheckRepairFromFocusedExcerptPreservesUnshownBytes() async throws {
        let disk = ScratchProject(); let workspace = await WorkspaceModelFixture(persistWorkspace: true)
        defer { disk.cleanup(); workspace.cleanup() }
        let original = "# unshown value = 1\nvalue = 1\n# unshown footer\n"
        try disk.write("main.py", original)
        try disk.write("test_value.py", """
            import unittest
            from main import value
            class Value(unittest.TestCase):
                def test_value(self): self.assertEqual(value, 2)
            """)
        let model = workspace.model, actions = model.projectActions
        model.coding.open(disk.url)
        for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        let index = try #require(model.coding.index), root = index.root
        let reviewed = try CodingWorkflowDraft(goal: "Fix value", names: ["main.py"], index: index, runner: .python, filter: "test_value")
        func run() async throws -> CodingWorkflowEvidence {
            for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
            try #require(!model.coding.reading)
            try actions.request(.check(reviewed.command), root: root, session: nil)
            let request = try #require(actions.pending)
            #expect(await actions.approve(request.id, model: model))
            for _ in 0..<800 where actions.busy || model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
            #expect(!actions.busy && !model.coding.reading)
            return try #require(CodingWorkflowEvidence.capture(request: request.id, command: reviewed.command, events: actions.events,
                status: actions.status, output: actions.output, observation: actions.lastTestObservation, runner: .python))
        }
        let baseline = try await run()
        #expect(baseline.status == 1)
        let focus = try CodingFocusedSourceContext(files: reviewed.selection.files, selections: [.init(number: 1, firstLine: 2, lastLine: 2)])
        let proposal = try reviewed.decode(try edit(number: 1, old: "value = 1", new: "value = 2"), format: .targeted, focused: focus)
        let edit = try #require(try reviewed.edits(proposal).first)
        #expect(try root.read("main.py").text == original)
        for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        try #require(!model.coding.reading)
        try actions.request(.edit(edit), root: root, session: nil)
        let pending = try #require(actions.pending)
        #expect(await actions.approve(pending.id, model: model))
        #expect(try root.read("main.py").text == "# unshown value = 1\nvalue = 2\n# unshown footer\n")
        let verification = try await run()
        #expect(verification.confirmedSuccess && verification.execution == .positive(1))
    }
}
