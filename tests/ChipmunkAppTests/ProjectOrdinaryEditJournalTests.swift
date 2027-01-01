import Foundation
import Testing
@testable import ChipmunkApp

@MainActor
struct ProjectOrdinaryEditJournalTests {
    private func opened(_ project: ScratchProject, _ model: ChatViewModel) async throws -> ProjectFolderScope {
        model.coding.open(project.url)
        for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        let root = try #require(model.coding.root)
        _ = try #require(model.coding.index)
        return root
    }

    @Test func ordinaryApprovalCreatesExactDurableReceiptAndFreshExplicitUndo() async throws {
        let project = ScratchProject(), local = await WorkspaceModelFixture(persistWorkspace: true)
        defer { project.cleanup(); local.cleanup() }
        let original = "VALUE = 1\n"
        try project.write("subject.py", original)
        try project.write("test_subject.py", "import unittest\nfrom subject import VALUE\nclass TestSubject(unittest.TestCase):\n    def test_correct(self): self.assertEqual(VALUE, 2)\n")
        let model = local.model, actions = model.projectActions
        let root = try await opened(project, model)
        let before = try root.read("subject.py")
        let edit = try ProjectEdit(file: before, replacement: "VALUE = 2\n")
        for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        try #require(!model.coding.reading)
        try actions.request(.edit(edit), root: root, session: nil)
        let id = try #require(actions.pending?.id)
        #expect(actions.batchRecords.isEmpty)
        #expect(try root.read("subject.py").sameVersion(as: before))
        #expect(await actions.approve(id, model: model))
        #expect(!(await actions.approve(id, model: model)))
        let receipt = try #require(actions.batchRecords.first(where: { $0.id == id }))
        #expect(receipt.state == .applied && receipt.singleFileRecovery == true)
        #expect(receipt.entries.first?.original.file.sameVersion(as: before) == true)
        #expect(try receipt.entries.first?.written?.file.sameVersion(as: root.read("subject.py")) == true)
        #expect(actions.events.filter { $0.requestID == id }.map(\.label) == ["Applied", "Started", "Review requested"])
        #expect(actions.events.filter { $0.requestID == id && $0.transactionRecordID == id }.count == 2)
        let check = try #require(ProjectCheck.python.process(in: root, filter: "test_correct"))
        for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        try #require(!model.coding.reading)
        try actions.request(.check(check), root: root, session: nil)
        let checkID = try #require(actions.pending?.id)
        #expect(await actions.approve(checkID, model: model))
        for _ in 0..<800 where actions.busy || model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        try #require(!actions.busy && !model.coding.reading)
        #expect(actions.status.hasPrefix("Exit 0"))
        #expect(actions.output.contains("Ran 1 test"))
        #expect(actions.events.filter { $0.requestID == checkID }.allSatisfy { $0.transactionRecordID == nil })
        let undo = try #require(actions.lastUndo)
        #expect(undo.recordID == id)
        let reverse = try ProjectEdit(file: undo.file, replacement: undo.original)
        #expect(throws: (any Error).self) { try actions.request(.edit(reverse), root: root, session: nil, reversingBatchID: UUID()) }
        for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        try #require(!model.coding.reading)
        try actions.request(.edit(reverse), root: root, session: nil, reversingBatchID: id)
        let reverseID = try #require(actions.pending?.id)
        #expect(reverseID != id)
        #expect(try root.read("subject.py").text == "VALUE = 2\n")
        #expect(await actions.approve(reverseID, model: model))
        #expect(try root.read("subject.py").text == original)
        #expect(actions.batchRecords.first(where: { $0.id == id })?.state == .undone)
        #expect(actions.batchRecords.first(where: { $0.id == reverseID })?.reversing == id)
        #expect(actions.events.filter { $0.requestID == reverseID && $0.label == "Applied" && $0.transactionRecordID == reverseID }.count == 1)
    }

    @Test func archiveReplacementAfterWriteSuppressesAppliedAndUndoClaims() async throws {
        let project = ScratchProject(), local = await WorkspaceModelFixture(persistWorkspace: true)
        defer { project.cleanup(); local.cleanup() }
        try project.write("a.txt", "old\n")
        let model = local.model, actions = model.projectActions
        let root = try await opened(project, model)
        let archive = local.directory.appendingPathComponent("workspace/batch-recovery.json")
        let external = Data("synthetic competing writer".utf8)
        let edit = try ProjectEdit(file: root.read("a.txt"), replacement: "new\n")
        for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        try #require(!model.coding.reading)
        try actions.request(.edit(edit), root: root, session: nil)
        let id = try #require(actions.pending?.id)
        var sabotageSucceeded = false
        #expect(!(await actions.approve(id, model: model, afterJournalCheckpoint: {
            do { try external.write(to: archive, options: .atomic); sabotageSucceeded = true } catch { }
        })))
        #expect(sabotageSucceeded)
        #expect(try root.read("a.txt").text == "new\n")
        #expect(try Data(contentsOf: archive) == external)
        #expect(actions.status.contains("not durably confirmed"))
        #expect(actions.issue != nil && actions.batchJournalIssue != nil)
        #expect(actions.lastUndo == nil)
        #expect(!actions.events.contains { $0.requestID == id && $0.label == "Applied" })
        #expect(actions.events.contains { $0.requestID == id && $0.label == "Needs attention" && $0.transactionRecordID == id })
        #expect(actions.batchRecords.first(where: { $0.id == id })?.state == .applying)
        let next = try ProjectEdit(file: root.read("a.txt"), replacement: "another\n")
        #expect(throws: (any Error).self) { try actions.request(.edit(next), root: root, session: nil) }
    }

    @Test func ordinaryLargeFileRetainsExistingEditorCapacityAndRecovery() async throws {
        let project = ScratchProject(), local = await WorkspaceModelFixture(persistWorkspace: true)
        defer { project.cleanup(); local.cleanup() }
        let original = String(repeating: "0123456789abcdefghij\n", count: 4_000) + "old\n"
        let replacement = original.replacingOccurrences(of: "old\n", with: "new\n")
        #expect(original.utf8.count > ProjectBatchSelection.maxBytes)
        try project.write("large.txt", original)
        let model = local.model, actions = model.projectActions
        let root = try await opened(project, model)
        for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        try #require(!model.coding.reading)
        try actions.request(.edit(ProjectEdit(file: root.read("large.txt"), replacement: replacement)), root: root, session: nil)
        let id = try #require(actions.pending?.id)
        #expect(await actions.approve(id, model: model))
        let record = try #require(actions.batchRecords.first(where: { $0.id == id }))
        #expect(record.valid && record.singleFileRecovery == true && record.state == .applied)
        let undo = try #require(record.undoEdits(in: root).first)
        for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        try #require(!model.coding.reading)
        try actions.request(.edit(undo), root: root, session: nil, reversingBatchID: id)
        #expect(await actions.approve(try #require(actions.pending?.id), model: model))
        #expect(try root.read("large.txt").text == original)
    }
}
