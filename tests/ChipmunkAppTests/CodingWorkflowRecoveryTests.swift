import Foundation
import Testing
@testable import ChipmunkApp

@MainActor struct CodingWorkflowRecoveryTests {
    private func draft(in fixture: ScratchProject) throws -> (CodingWorkflowDraft, ProjectIndex) {
        try fixture.write("main.py", "private_source_marker = 1\n")
        try fixture.write("test_main.py", "assert True\n")
        let root = try ProjectFolderScope(fixture.url)
        let index = ProjectIndex(root: root, entries: [ProjectEntry(id: "main.py"), ProjectEntry(id: "test_main.py")])
        return (try CodingWorkflowDraft(goal: "Fix private failure", names: ["main.py"], index: index,
                                        runner: .python, filter: "test_main"), index)
    }

    @Test func interruptedDispatchReopensAsEvidenceOnlyAndFreshSetupRestarts() throws {
        let project = ScratchProject()
        let storage = ScratchProject()
        defer { project.cleanup(); storage.cleanup() }
        let (original, index) = try draft(in: project)
        let root = index.root
        let record = CodingWorkflowRecoveryRecord(draft: original, runner: .python, filter: "test_main")
        do {
            let recovery = CodingWorkflowRecovery(directory: storage.url)
            try recovery.begin(record)
            try recovery.checkpoint(record.id, root: root, step: .baselineStarted)
            #expect(recovery.records.first?.phase == .active)
        }

        // Model a crash after recording that an approved check may have
        // launched but before a terminal exit receipt.
        try project.write("main.py", "private_source_marker = 2\n")
        let recovery = CodingWorkflowRecovery(directory: storage.url)
        let saved = try #require(recovery.reports(in: root).first)
        #expect(saved.phase == .interrupted)
        #expect(saved.events.last?.step == .baselineStarted && saved.events.last?.status == nil)
        let inspection = try saved.inspect(index: index)
        #expect(inspection.sources.first?.1 == .changed && inspection.hasChanges)
        #expect(inspection.runnerStatus.contains("matches"))
        #expect(throws: ProjectProblem.self) { try recovery.checkpoint(saved.id, root: root, step: .baselineObserved, status: 0) }

        let fresh = try CodingWorkflowDraft(goal: saved.goal, names: Set(saved.paths), index: index,
                                            runner: try #require(saved.runner), filter: saved.filter)
        let restarted = CodingWorkflowRecoveryRecord(draft: fresh, runner: .python, filter: "test_main", resumedFrom: saved.id)
        try recovery.begin(restarted)
        #expect(restarted.events.map(\.step) == [.prepared])
        #expect(restarted.latest != saved.latest)
        #expect(recovery.records.first?.id == restarted.id)
        #expect(throws: ProjectProblem.self) { try recovery.checkpoint(restarted.id, root: root, step: .verificationStarted) }
        #expect(try root.read("main.py").text == "private_source_marker = 2\n")
    }

    @Test func completeRoundBindsExactLatestVersionsAndIsolatesProjects() throws {
        let project = ScratchProject()
        let other = ScratchProject()
        let storage = ScratchProject()
        defer { project.cleanup(); other.cleanup(); storage.cleanup() }
        let (draft, index) = try draft(in: project)
        let root = index.root
        try other.write("main.py", "unrelated project\n")
        let root2 = try ProjectFolderScope(other.url)
        let record = CodingWorkflowRecoveryRecord(draft: draft, runner: .python, filter: "test_main")
        let recovery = CodingWorkflowRecovery(directory: storage.url)
        try recovery.begin(record)
        #expect(recovery.reports(in: root2).isEmpty)
        #expect(throws: ProjectProblem.self) { try recovery.checkpoint(record.id, root: root2, step: .baselineStarted) }
        try recovery.checkpoint(record.id, root: root, step: .baselineStarted)
        #expect(throws: ProjectProblem.self) { try recovery.checkpoint(record.id, root: root, step: .baselineObserved) }
        try recovery.checkpoint(record.id, root: root, step: .baselineObserved, status: 1)
        try recovery.checkpoint(record.id, root: root, step: .suggestionStarted)
        try recovery.checkpoint(record.id, root: root, step: .suggestionReturned)
        try recovery.checkpoint(record.id, root: root, step: .editStarted)
        let replacement = try #require(try draft.edits(["main.py": "private_source_marker = 3\n"]).first)
        let written = try root.replace(replacement)
        #expect(throws: ProjectProblem.self) {
            try recovery.checkpoint(record.id, root: root, step: .editObserved, sources: draft.selection.files)
        }
        try recovery.checkpoint(record.id, root: root, step: .editObserved, sources: [written])
        try recovery.checkpoint(record.id, root: root, step: .verificationStarted)
        try recovery.checkpoint(record.id, root: root, step: .verificationObserved, status: 0, execution: .positive(1))
        try recovery.close(record.id, root: root, completed: true)
        let saved = try #require(recovery.reports(in: root).first)
        #expect(saved.phase == .completed && saved.events.last?.status == 0)
        #expect(saved.original != saved.latest)
        #expect(try saved.inspect(index: index).sources.first?.1 == .unchanged)
        #expect(throws: ProjectProblem.self) { try saved.inspect(index: ProjectIndex(root: root2, entries: [])) }
        #expect(throws: ProjectProblem.self) { try recovery.delete(record.id, root: root2) }

        let archive = try String(contentsOf: storage.url.appendingPathComponent("coding-workflows.json"), encoding: .utf8)
        #expect(!archive.contains("private_source_marker"))
        #expect(!archive.contains(root.url.path))
        #expect(!archive.contains(draft.command.commandLine))
        #expect(archive.contains("main.py"))
        try recovery.delete(record.id, root: root)
        #expect(recovery.records.isEmpty)
    }

    @Test func corruptedArchiveAndSecondWriterNeverOverwriteSavedData() throws {
        let storage = ScratchProject()
        let project = ScratchProject()
        defer { storage.cleanup(); project.cleanup() }
        let (draft, _) = try draft(in: project)
        let record = CodingWorkflowRecoveryRecord(draft: draft, runner: .python, filter: "test_main")
        let archive = storage.url.appendingPathComponent("coding-workflows.json")
        do {
            let first = CodingWorkflowRecovery(directory: storage.url)
            try first.begin(record)
            let bytes = try Data(contentsOf: archive)
            let competing = CodingWorkflowRecovery(directory: storage.url)
            #expect(competing.issue != nil)
            #expect(throws: ProjectProblem.self) { try competing.begin(record) }
            #expect(try Data(contentsOf: archive) == bytes)
        }
        let corrupt = Data("malformed checkpoint".utf8)
        try corrupt.write(to: archive)
        let blocked = CodingWorkflowRecovery(directory: storage.url)
        #expect(blocked.issue != nil && blocked.records.isEmpty)
        #expect(throws: ProjectProblem.self) { try blocked.begin(record) }
        #expect(try Data(contentsOf: archive) == corrupt)
        try blocked.reset()
        #expect(blocked.issue == nil && blocked.records.isEmpty)
    }

    @Test func writerLeaseClosesDeterministicallyAndReopensWithoutOverwritingHistory() throws {
        let project = ScratchProject(), storage = ScratchProject()
        defer { project.cleanup(); storage.cleanup() }
        let (draft, index) = try draft(in: project)
        let record = CodingWorkflowRecoveryRecord(draft: draft, runner: .python, filter: "test_main")
        do {
            let first = CodingWorkflowRecovery(directory: storage.url)
            try first.begin(record)
            try first.close(record.id, root: index.root, completed: false)
            let competing = CodingWorkflowRecovery(directory: storage.url)
            #expect(competing.issue != nil)
            withExtendedLifetime(first) {}
        }
        let archive = storage.url.appendingPathComponent("coding-workflows.json")
        let original = try Data(contentsOf: archive)
        for _ in 0..<5 {
            let same = CodingWorkflowRecovery(directory: storage.url)
            #expect(same.issue == nil)
            #expect(same.reports(in: index.root).first?.id == record.id)
            #expect(try Data(contentsOf: archive) == original)
        }
    }

    @Test func missingIndexedSourceIsReportedAndDoesNotRestoreOldContents() throws {
        let fixture = ScratchProject()
        defer { fixture.cleanup() }
        let (draft, index) = try draft(in: fixture)
        let record = CodingWorkflowRecoveryRecord(draft: draft, runner: .python, filter: "test_main")
        try FileManager.default.removeItem(at: fixture.url.appendingPathComponent("main.py"))
        let inspection = try record.inspect(index: index)
        #expect(inspection.sources.first?.1 == .unavailable)
        #expect(inspection.hasChanges)
        #expect(throws: ProjectProblem.self) {
            try CodingWorkflowDraft(goal: record.goal, names: Set(record.paths), index: index, runner: .python, filter: record.filter)
        }
        #expect(index.root.missing("main.py"))
    }
}
