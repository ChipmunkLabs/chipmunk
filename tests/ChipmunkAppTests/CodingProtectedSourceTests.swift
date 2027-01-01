import Foundation
import Testing
@testable import ChipmunkApp

@MainActor struct CodingProtectedSourceTests {
    private func makeDraft(_ disk: ScratchProject, editable: String = "value = 1\n", protected: String = "protected fixture marker\n") throws -> (CodingWorkflowDraft, ProjectIndex) {
        try disk.write("main.py", editable)
        try disk.write("fixture.txt", protected)
        let root = try ProjectFolderScope(disk.url)
        let index = ProjectIndex(root: root, entries: [ProjectEntry(id: "main.py"), ProjectEntry(id: "fixture.txt")])
        return (try CodingWorkflowDraft(goal: "Fix the implementation without changing the protected fixture", names: ["main.py"],
                                        index: index, runner: .python, filter: "test_value", protectedNames: ["fixture.txt"]), index)
    }

    @Test func protectedSourcesAreDisjointNeverEditableAndOnlyDisclosedWhenExplicitlySelected() throws {
        let disk = ScratchProject(); defer { disk.cleanup() }
        let (draft, index) = try makeDraft(disk)
        #expect(draft.selection.files.map(\.id) == ["main.py"])
        #expect(draft.protectedSources.names == ["fixture.txt"])
        let evidence = CodingWorkflowEvidence(status: 1, command: draft.command.commandLine, output: "Fixture failed")
        #expect(!draft.prompt(using: evidence).contains("protected fixture marker"))
        #expect(!((try draft.prompt(using: evidence, includeProtected: false)).contains("protected fixture marker")))
        let disclosed = try draft.prompt(using: evidence, includeProtected: true)
        #expect(disclosed.contains("Protected read-only references") && disclosed.contains("protected fixture marker"))
        #expect(!disclosed.contains("File 2 · fixture.txt"))
        #expect(throws: ProjectProblem.self) {
            try CodingWorkflowDraft(goal: "Invalid overlap", names: ["main.py", "fixture.txt"], index: index,
                                    runner: .python, filter: "test_value", protectedNames: ["fixture.txt"])
        }
        #expect(throws: ProjectProblem.self) { try draft.edits(["main.py": "value = 2\n", "fixture.txt": "weakened fixture\n"]) }
        #expect(throws: ProjectProblem.self) { try draft.decode("[{\"number\":2,\"old\":\"fixture\",\"new\":\"weakened\"}]", format: .targeted) }
        #expect(try draft.selection.root.read("fixture.txt").text == "protected fixture marker\n")
        let record = CodingWorkflowRecoveryRecord(draft: draft, runner: .python, filter: "test_value")
        #expect(record.valid && record.paths == ["main.py"] && record.protected.map(\.id) == ["fixture.txt"])
        let data = try JSONEncoder().encode(record)
        #expect(!String(decoding: data, as: UTF8.self).contains("protected fixture marker"))
        #expect(try JSONDecoder().decode(CodingWorkflowRecoveryRecord.self, from: data) == record)
        let report = CodingWorkflowReport(draft: draft).render(includeOutput: false)
        #expect(report.contains("Protected read-only project-relative files") && report.contains("fixture.txt"))
        #expect(!report.contains("protected fixture marker"))
    }

    @Test func protectedDisclosureHasIndependentBoundAndDoesNotRemoveProtection() throws {
        let disk = ScratchProject(); defer { disk.cleanup() }
        let (draft, _) = try makeDraft(disk, editable: "# " + String(repeating: "x", count: 35_000), protected: "reference-marker\n" + String(repeating: "y", count: 20_000))
        #expect(!draft.canDiscloseProtected)
        let evidence = CodingWorkflowEvidence(status: 1, command: draft.command.commandLine, output: "Failure")
        #expect(!draft.prompt(using: evidence).contains("reference-marker"))
        #expect(throws: ProjectProblem.self) { try draft.prompt(using: evidence, includeProtected: true) }
        try draft.validateSources()
        try disk.write("fixture.txt", "changed even though never sent")
        #expect(throws: ProjectProblem.self) { try draft.validateSources() }
    }

    @Test func protectedVersionDriftBlocksRepairAndRecoveryObservationEvenWithSameBytes() throws {
        let disk = ScratchProject(), storage = ScratchProject()
        defer { disk.cleanup(); storage.cleanup() }
        let (draft, index) = try makeDraft(disk), root = index.root
        let failure = CodingWorkflowEvidence(status: 1, command: draft.command.commandLine, output: "Previous failure")
        let recoveredIndex = ProjectIndex(root: root, entries: index.entries)
        let repair = try draft.repair(after: failure, index: recoveredIndex, runner: .python, filter: "test_value", completedRounds: 0, applied: [:])
        #expect(repair.protectedSources.sameVersions(as: draft.protectedSources))
        let history = CodingWorkflowRecovery(directory: storage.url)
        let record = CodingWorkflowRecoveryRecord(draft: draft, runner: .python, filter: "test_value")
        try history.begin(record)
        try history.checkpoint(record.id, root: root, step: .baselineStarted)
        // A same-text rewrite via a new inode is still a different version.
        let previous = try root.read("fixture.txt")
        try disk.write("fixture.txt", previous.text)
        let current = try root.read("fixture.txt")
        #expect(previous.text == current.text && !previous.sameVersion(as: current))
        #expect(throws: ProjectProblem.self) { try draft.validateSources() }
        #expect(throws: ProjectProblem.self) { try draft.validateVerificationSources(applied: [:]) }
        #expect(throws: ProjectProblem.self) {
            try draft.repair(after: failure, index: ProjectIndex(root: root, entries: index.entries), runner: .python, filter: "test_value", completedRounds: 0, applied: [:])
        }
        #expect(throws: ProjectProblem.self) {
            try history.checkpoint(record.id, root: root, step: .baselineObserved, status: 0, execution: .positive(1))
        }
        try history.checkpoint(record.id, root: root, step: .baselineUnconfirmed)
        try history.close(record.id, root: root, completed: true)
        let saved = try #require(history.records.first)
        #expect(saved.phase == .paused && saved.events.last?.status == nil)
        let inspection = try saved.inspect(index: index)
        #expect(inspection.sources.first?.1 == .unchanged && inspection.protectedSources.first?.1 == .changed && inspection.hasChanges)
    }

    @Test func realRunnerExitZeroCannotVerifyWhenItChangesProtectedFixture() async throws {
        let disk = ScratchProject(), storage = ScratchProject()
        let workspace = await WorkspaceModelFixture(persistWorkspace: true)
        defer { disk.cleanup(); storage.cleanup(); workspace.cleanup() }
        try disk.write("main.py", "value = 1\n")
        try disk.write("fixture.txt", "expected fixture\n")
        try disk.write("test_guard.py", """
            import unittest
            from pathlib import Path
            from main import value
            class Guard(unittest.TestCase):
                def test_value(self):
                    if value == 2:
                        Path('fixture.txt').write_text('unexpected change from test process\\n')
                    self.assertEqual(value, 2)
            """)
        let model = workspace.model, actions = model.projectActions
        model.coding.open(disk.url)
        for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        let index = try #require(model.coding.index), root = index.root
        let draft = try CodingWorkflowDraft(goal: "Protect exact fixture contents", names: ["main.py"], index: index,
                                            runner: .python, filter: "test_value", protectedNames: ["fixture.txt"])
        let history = CodingWorkflowRecovery(directory: storage.url)
        let record = CodingWorkflowRecoveryRecord(draft: draft, runner: .python, filter: "test_value")
        try history.begin(record)
        func check(_ baseline: Bool) async throws -> CodingWorkflowEvidence {
            try history.checkpoint(record.id, root: root, step: baseline ? .baselineStarted : .verificationStarted)
            for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
            try #require(!model.coding.reading)
            try actions.request(.check(draft.command), root: root, session: nil)
            let request = try #require(actions.pending)
            #expect(await actions.approve(request.id, model: model))
            for _ in 0..<800 where actions.busy || model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
            #expect(!actions.busy && !model.coding.reading)
            return try #require(CodingWorkflowEvidence.capture(request: request.id, command: draft.command, events: actions.events,
                status: actions.status, output: actions.output, observation: actions.lastTestObservation, runner: .python))
        }
        let baseline = try await check(true)
        #expect(baseline.status == 1)
        try draft.validateSources()
        try history.checkpoint(record.id, root: root, step: .baselineObserved, status: baseline.status, execution: baseline.execution)
        try history.checkpoint(record.id, root: root, step: .editStarted)
        let edit = try #require(try draft.edits(["main.py": "value = 2\n"]).first)
        for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        try #require(!model.coding.reading)
        try actions.request(.edit(edit), root: root, session: nil)
        let request = try #require(actions.pending)
        #expect(await actions.approve(request.id, model: model))
        let written = try root.read("main.py")
        try history.checkpoint(record.id, root: root, step: .editObserved, sources: [written])
        try draft.validateVerificationSources(applied: [written.id: written])
        let verification = try await check(false)
        #expect(verification.status == 0 && verification.execution == .positive(1))
        #expect(try root.read("fixture.txt").text == "unexpected change from test process\n")
        #expect(throws: ProjectProblem.self) { try draft.validateVerificationSources(applied: [written.id: written]) }
        #expect(throws: ProjectProblem.self) {
            try history.checkpoint(record.id, root: root, step: .verificationObserved, status: verification.status, execution: verification.execution)
        }
        try history.checkpoint(record.id, root: root, step: .verificationUnconfirmed)
        try history.close(record.id, root: root, completed: true)
        #expect(history.records.first?.phase == .paused && history.records.first?.events.last?.status == nil)
        #expect(try root.read("main.py").text == "value = 2\n")
    }
}
