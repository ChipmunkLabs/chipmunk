import Foundation
import Testing
@testable import ChipmunkApp

@MainActor
struct ProjectBatchTests {
    private func fixture(_ disk: ScratchProject, session: String? = nil) throws -> (ProjectFolderScope, ProjectBatchSelection, ProjectBatchPlan) {
        try disk.write("a.txt", "old a\n")
        try disk.write("b.txt", "old b\r\n")
        try disk.write("untouched.txt", "context")
        let root = try ProjectFolderScope(disk.url)
        let index = ProjectIndex(root: root, entries: ["a.txt", "b.txt", "untouched.txt"].map { ProjectEntry(id: $0) })
        let selection = try ProjectBatchSelection(names: ["a.txt", "b.txt", "untouched.txt"], index: index)
        let plan = try ProjectBatchPlan(selection: selection, replacements: ["a.txt": "new a\n", "b.txt": "new b\n", "untouched.txt": "context"], session: session)
        return (root, selection, plan)
    }

    @Test func selectedManifestAndExactBothFilesApply() throws {
        let disk = ScratchProject()
        defer { disk.cleanup() }
        let (root, selection, plan) = try fixture(disk)
        #expect(plan.edits.count == 2)
        #expect(plan.edits[1].replacement == "new b\r\n")
        #expect(plan.apply() == .applied(["a.txt", "b.txt"]))
        #expect(try root.read("a.txt").text == "new a\n")
        #expect(try root.read("b.txt").text == "new b\r\n")
        #expect(try root.read("untouched.txt").text == "context")
        let valid = "[{\"number\":1,\"text\":\"a\"},{\"number\":2,\"text\":\"b\"},{\"number\":3,\"text\":\"c\"}]"
        let fence = String(repeating: Character(UnicodeScalar(96)!), count: 3)
        #expect(try selection.decode(fence + "json\n" + valid + "\n" + fence)["a.txt"] == "a")
        #expect(throws: ProjectProblem.self) { try selection.decode("Explanation " + valid) }
        #expect(throws: ProjectProblem.self) { try selection.decode(valid.replacingOccurrences(of: "\"number\":1", with: "\"path\":\"other\",\"number\":1")) }
        #expect(throws: ProjectProblem.self) { try selection.decode("[{\"number\":5,\"text\":\"outside\"}]") }
        #expect(throws: ProjectProblem.self) { try selection.decode("[{\"number\":1,\"text\":\"a\"},{\"number\":1,\"text\":\"x\"},{\"number\":3,\"text\":\"c\"}]") }
        #expect(throws: ProjectProblem.self) { try ProjectBatchPlan(selection: selection, replacements: ["a.txt":"changed", "b.txt":"changed", "other":"incorrect"], session: nil) }
    }

    @Test func laterOrContextFileChangesBeforeFirstWrite() throws {
        for path in ["b.txt", "untouched.txt"] {
            let disk = ScratchProject()
            defer { disk.cleanup() }
            let (root, _, plan) = try fixture(disk)
            try disk.write(path, "external")
            guard case .notApplied = plan.apply() else { Issue.record("Stale input should reject whole batch"); continue }
            #expect(try root.read("a.txt").text == "old a\n")
            #expect(try root.read(path).text == "external")
        }
    }

    @Test func injectedFailureRollsBackAndVerifiesOriginalContents() throws {
        let disk = ScratchProject()
        defer { disk.cleanup() }
        let (root, _, plan) = try fixture(disk)
        let result = plan.apply(beforeSwap: { i in if i == 1 { throw ProjectProblem("Synthetic stop") } })
        guard case .rolledBack = result else { Issue.record("Expected verified rollback"); return }
        #expect(try root.read("a.txt").text == "old a\n")
        #expect(try root.read("b.txt").text == "old b\r\n")
    }

    @Test func competingChangeIsPreservedAndPartialRecoveryIsReported() throws {
        let disk = ScratchProject()
        defer { disk.cleanup() }
        let (root, _, plan) = try fixture(disk)
        let result = plan.apply(beforeSwap: { i in
            if i == 1 {
                try disk.write("a.txt", "newer external edit")
                throw ProjectProblem("Concurrent editor")
            }
        })
        guard case .needsRecovery(_, let paths) = result else { Issue.record("Expected report of unresolved competing edit"); return }
        #expect(paths == ["a.txt"])
        #expect(try root.read("a.txt").text == "newer external edit")
        #expect(try root.read("b.txt").text == "old b\r\n")
    }

    @Test func interruptedJournalDoesNotReplayAndCanPreviewExactKnownUndo() throws {
        let disk = ScratchProject()
        defer { disk.cleanup() }
        let (root, selection, plan) = try fixture(disk)
        let directory = disk.parent.appendingPathComponent("journal")
        do {
            let journal = ProjectBatchJournal(directory: directory)
            try journal.begin(plan)
            let updated = try root.replace(plan.edits[0])
            try journal.checkpoint(plan.id, file: updated, restored: false)
            let competing = ProjectBatchJournal(directory: directory)
            #expect(competing.issue != nil && competing.records.isEmpty)
            withExtendedLifetime(journal) {}
        }
        do {
            let restarted = ProjectBatchJournal(directory: directory)
            let record = try #require(restarted.records.first)
            #expect(record.state == .interrupted)
            #expect(try root.read("a.txt").text == "new a\n")
            #expect(try root.read("b.txt").text == "old b\r\n")
            #expect(throws: ProjectProblem.self) {
                try restarted.begin(ProjectBatchPlan(selection: selection, replacements: ["a.txt":"newer", "b.txt":"newer", "untouched.txt":"context"], session: nil))
            }
            let index = ProjectIndex(root: root, entries: ["a.txt", "b.txt"].map { ProjectEntry(id: $0) })
            let undo = try ProjectBatchPlan(recovery: record, index: index, session: nil)
            #expect(undo.edits.count == 1)
            try restarted.begin(undo)
            let outcome = undo.apply(checkpoint: { try restarted.checkpoint(undo.id, file: $0, restored: $1) })
            try restarted.finish(undo.id, outcome: outcome)
            #expect(outcome == .applied(["a.txt"]))
            #expect(try root.read("a.txt").text == "old a\n")
        }
        let reloaded = ProjectBatchJournal(directory: directory)
        #expect(reloaded.records.first(where: { $0.id == plan.id })?.state == .undone)
    }

    @Test func crashBetweenSwapAndCheckpointAndCompetingVersionBlockRecovery() throws {
        for checkpoint in [false, true] {
            let disk = ScratchProject()
            defer { disk.cleanup() }
            let (root, _, plan) = try fixture(disk)
            let directory = disk.parent.appendingPathComponent("journal")
            let updated: ProjectFile
            do {
                let journal = ProjectBatchJournal(directory: directory)
                try journal.begin(plan)
                updated = try root.replace(plan.edits[0])
                if checkpoint {
                    try journal.checkpoint(plan.id, file: updated, restored: false)
                    // Equal content but a different inode is not the verified version.
                    try disk.write("a.txt", updated.text)
                }
            }
            let reopened = ProjectBatchJournal(directory: directory)
            let record = try #require(reopened.records.first)
            #expect(record.state == .interrupted)
            #expect(throws: ProjectProblem.self) { try record.undoEdits(in: root) }
            #expect(try root.read("a.txt").text == updated.text)
            try reopened.acknowledge(record.id, root: root)
            #expect(reopened.records.first?.state == .acknowledged)
            #expect(try root.read("a.txt").text == updated.text)
        }
    }

    @Test func fullBatchJournalUndoSurvivesReopenAndCorruptionFailsClosed() throws {
        let disk = ScratchProject()
        defer { disk.cleanup() }
        let (root, _, plan) = try fixture(disk)
        let directory = disk.parent.appendingPathComponent("journal")
        do {
            let journal = ProjectBatchJournal(directory: directory)
            try journal.begin(plan)
            let outcome = plan.apply(checkpoint: { try journal.checkpoint(plan.id, file: $0, restored: $1) })
            try journal.finish(plan.id, outcome: outcome)
            #expect(outcome == .applied(["a.txt", "b.txt"]))
        }
        do {
            let reopened = ProjectBatchJournal(directory: directory)
            let original = try #require(reopened.records.first)
            #expect(original.state == .applied)
            let index = ProjectIndex(root: root, entries: ["a.txt", "b.txt"].map { ProjectEntry(id: $0) })
            let undo = try ProjectBatchPlan(recovery: original, index: index, session: nil)
            try reopened.begin(undo)
            let reversed = undo.apply(checkpoint: { try reopened.checkpoint(undo.id, file: $0, restored: $1) })
            try reopened.finish(undo.id, outcome: reversed)
            #expect(reversed == .applied(["a.txt", "b.txt"]))
            #expect(try root.read("a.txt").text == "old a\n")
            #expect(try root.read("b.txt").text == "old b\r\n")
        }
        let file = directory.appendingPathComponent("batch-recovery.json")
        try Data("corrupt".utf8).write(to: file)
        let corrupted = ProjectBatchJournal(directory: directory)
        #expect(corrupted.issue != nil)
        #expect(throws: ProjectProblem.self) { try corrupted.begin(plan) }
        #expect(try Data(contentsOf: file) == Data("corrupt".utf8))
    }

    @Test func localApprovalRequiresEveryDiffAndCannotReplay() async throws {
        let disk = ScratchProject(), workspace = await WorkspaceModelFixture()
        defer { disk.cleanup(); workspace.cleanup() }
        let (root, _, _) = try fixture(disk)
        let model = workspace.model
        model.coding.open(disk.url)
        for _ in 0..<100 where model.coding.root == nil { try await Task.sleep(for: .milliseconds(10)) }
        try #require(model.coding.root == root)
        let index = try #require(model.coding.index)
        let selected = try ProjectBatchSelection(names: ["a.txt", "b.txt"], index: index)
        let plan = try ProjectBatchPlan(selection: selected, replacements: ["a.txt":"new a", "b.txt":"new b"], session: model.current?.id)
        let actions = model.projectActions
        await #expect(throws: ProjectProblem.self) { try await actions.applyBatch(plan, reviewed: ["a.txt"], model: model) }
        #expect(try root.read("a.txt").text == "old a\n")
        await #expect(throws: ProjectProblem.self) { try await actions.applyBatch(plan, reviewed: ["a.txt", "b.txt"], model: model, now: plan.expires) }
        #expect(try await actions.applyBatch(plan, reviewed: ["a.txt", "b.txt"], model: model) == .applied(["a.txt", "b.txt"]))
        await #expect(throws: ProjectProblem.self) { try await actions.applyBatch(plan, reviewed: ["a.txt", "b.txt"], model: model) }
        #expect(actions.events.filter { $0.label == "Applied" }.count == 1)
    }
}
