import Foundation
import Testing
@testable import ChipmunkApp

@MainActor
struct CodingFocusedBOMTests {
    @Test func focusedOriginalAndManualEditPreserveUTF8BOMBytesInsideAndOutsideExcerpt() throws {
        let disk = ScratchProject(); defer { disk.cleanup() }
        let original = "\u{FEFF}value = 1\r\n\u{FEFF}other = 7\r\n# footer\r\n"
        try FileManager.default.createDirectory(at: disk.url, withIntermediateDirectories: true)
        try Data(original.utf8).write(to: disk.url.appendingPathComponent("bom.py"))
        let root = try ProjectFolderScope(disk.url), index = ProjectIndex(root: root, entries: [ProjectEntry(id: "bom.py")])
        let draft = try CodingWorkflowDraft(goal: "Change first selected value", names: ["bom.py"], index: index, runner: .python, filter: "test_value")
        let file = try #require(draft.selection.files.first)
        #expect(file.text.utf8.elementsEqual(original.utf8))
        #expect(Array(file.text.utf8.prefix(3)) == [239,187,191])
        let first = try CodingFocusedSourceContext(files: [file], selections: [.init(number: 1, firstLine: 1, lastLine: 1)])
        let firstText = "\u{FEFF}value = 1\r\n"
        #expect(first.segments.first?.text.utf8.elementsEqual(firstText.utf8) == true)
        #expect(first.matches(files: [file]))
        #expect(first.editableExcerpt(file: file, replacement: original)?.utf8.elementsEqual(firstText.utf8) == true)
        let expected = "\u{FEFF}value = 2\r\n\u{FEFF}other = 7\r\n# footer\r\n"
        let manual = try first.replacingExcerpt(file: file, with: "\u{FEFF}value = 2\r\n")
        #expect(manual.utf8.elementsEqual(expected.utf8))
        let decoded = try draft.decode(#"[{"number":1,"old":"value = 1","new":"value = 2"}]"#, format: .targeted, focused: first)
        #expect(decoded["bom.py"]?.utf8.elementsEqual(expected.utf8) == true)
        let second = try CodingFocusedSourceContext(files: [file], selections: [.init(number: 1, firstLine: 2, lastLine: 2)])
        #expect(second.segments.first?.text.utf8.elementsEqual("\u{FEFF}other = 7\r\n".utf8) == true)
        let tamperedOutside = String(original.dropFirst())
        #expect(throws: ProjectProblem.self) { try second.validateReplacements(["bom.py":tamperedOutside], files: [file]) }
        #expect(try root.read("bom.py").text.utf8.elementsEqual(original.utf8))
    }

    @Test func actualNamedPythonFocusedBOMEditAndJournalUndoRestoreEveryRawByte() async throws {
        let disk = ScratchProject(), workspace = await WorkspaceModelFixture(persistWorkspace: true)
        defer { disk.cleanup(); workspace.cleanup() }
        let original = "\u{FEFF}value = 1\r\n# protected exterior\r\n"
        let expected = "\u{FEFF}value = 2\r\n# protected exterior\r\n"
        let fixture = "import unittest\nfrom main import value\nclass Values(unittest.TestCase):\n    def test_bom(self): self.assertEqual(value, 2)\n"
        try disk.write("test_bom.py", fixture)
        let fileURL = disk.url.appendingPathComponent("main.py")
        try Data(original.utf8).write(to: fileURL)
        let model = workspace.model, actions = model.projectActions
        model.coding.open(disk.url)
        for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        let index = try #require(model.coding.index), root = index.root
        let draft = try CodingWorkflowDraft(goal: "Change value without removing the BOM", names: ["main.py"], index: index,
            runner: .python, filter: "test_bom", protectedNames: ["test_bom.py"])
        let focused = try CodingFocusedSourceContext(files: draft.selection.files,
            selections: [.init(number: 1, firstLine: 1, lastLine: 1)])
        func run() async throws -> CodingWorkflowEvidence {
            for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
            try #require(!model.coding.reading)
            try actions.request(.check(draft.command), root: root, session: nil)
            let id = try #require(actions.pending?.id)
            try #require(await actions.approve(id, model: model))
            for _ in 0..<800 where actions.busy || model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
            try #require(!actions.busy && !model.coding.reading)
            return try #require(CodingWorkflowEvidence.capture(request: id, command: draft.command, events: actions.events,
                status: actions.status, output: actions.output, observation: actions.lastTestObservation, runner: .python))
        }
        let baseline = try await run()
        try #require(baseline.status == 1 && baseline.execution == .positive(1))
        let replacements = try draft.decode(#"[{"number":1,"old":"value = 1","new":"value = 2"}]"#, format: .targeted, focused: focused)
        #expect(replacements["main.py"]?.utf8.elementsEqual(expected.utf8) == true)
        for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        let fresh = try #require(model.coding.index)
        let plan = try draft.reviewedTransaction(replacements, index: fresh, session: nil, focused: focused)
        try #require(try await actions.applyBatch(plan, reviewed: ["main.py"], model: model) == .applied(["main.py"]))
        #expect(try Data(contentsOf: fileURL) == Data(expected.utf8))
        let record = try #require(actions.batchRecords.first(where: { $0.id == plan.id }))
        #expect(record.valid && record.state == .applied && record.entries.first?.original.text.utf8.elementsEqual(original.utf8) == true)
        struct SavedArchive: Decodable { let records: [ProjectBatchRecord] }
        let archiveURL = workspace.directory.appendingPathComponent("workspace/batch-recovery.json")
        let persisted = try JSONDecoder().decode(SavedArchive.self, from: Data(contentsOf: archiveURL))
        let durable = try #require(persisted.records.first(where: { $0.id == plan.id }))
        #expect(durable.valid && durable.entries.first?.original.text.utf8.elementsEqual(original.utf8) == true)
        #expect(durable.entries.first?.written?.text.utf8.elementsEqual(expected.utf8) == true)
        let verified = try await run()
        try #require(verified.confirmedSuccess && verified.execution == .positive(1))
        for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        let undo = try actions.prepareBatchUndo(plan.id, model: model)
        try #require(try await actions.applyBatch(undo, reviewed: ["main.py"], model: model) == .applied(["main.py"]))
        #expect(try Data(contentsOf: fileURL) == Data(original.utf8))
        #expect(try root.read("test_bom.py").text == fixture)
    }

}
