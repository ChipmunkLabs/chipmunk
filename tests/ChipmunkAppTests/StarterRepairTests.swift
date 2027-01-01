import Foundation
import Testing
@testable import ChipmunkApp

@MainActor struct StarterRepairTests {
    private func reviewed(_ repair: StarterRepair, _ index: ProjectIndex) async throws -> CodingWorkflowDraft {
        try await CodingWorkflowDraft.prepare(goal: repair.goal, names: [repair.source], index: index,
            runner: .python, filter: repair.filter, additionalChecks: [], protectedNames: [repair.tests],
            primaryDeclaration: nil, mode: .repair)
    }

    @Test(arguments: StarterRepair.allCases)
    func opensExactlyTheReviewedProjectThenChecksItsThreeCases(_ repair: StarterRepair) async throws {
        let disk = ScratchProject(), fixture = await WorkspaceModelFixture(persistWorkspace: true)
        defer { disk.cleanup(); fixture.cleanup() }
        try disk.write("parent-marker.txt", "Untouched")
        let plan = try StarterCodingProject(parent: disk.url, repair: repair)
        let root = try plan.create(), model = fixture.model, workspace = model.coding
        let before = model.usage.snapshot().day.requests
        try workspace.openStarterProject(root, repair: repair)
        for _ in 0..<300 where workspace.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        let index = try #require(workspace.index)
        #expect(workspace.file?.id == repair.source)
        let draft = try await reviewed(repair, index)
        try repair.validate(draft, in: index)
        #expect(draft.protectedSources.files.map(\.id) == [repair.tests])
        #expect(draft.selection.files.map(\.id) == [repair.source])
        #expect(model.projectActions.events.isEmpty && model.projectActions.pending == nil)
        #expect(!model.isGenerating && model.usage.snapshot().day.requests == before)
        #expect(model.workflowRecovery.reports(in: root).isEmpty)

        let command = draft.command
        let failure = try await command.run()
        #expect(failure.status != 0 && failure.text.contains("Ran 3 tests"))
        let source = try #require(draft.selection.files.first)
        let repaired: String
        switch repair {
        case .bounds: repaired = "def clamp(value, low, high):\n    return min(high, max(low, value))\n"
        case .pages: repaired = """
            def page_count(records, capacity):
                if records < 0 or capacity <= 0:
                    raise ValueError("invalid size")
                return (records + capacity - 1) // capacity

            """
        }
        let edit = try #require(try draft.edits([source.id: repaired]).first)
        let applied = try root.replace(edit)
        try draft.validateVerificationSources(applied: [source.id: applied])
        let verification = try await command.run()
        #expect(verification.status == 0 && verification.text.contains("Ran 3 tests"))
        try draft.validateVerificationSources(applied: [source.id: applied])
        let changedDraft = try await reviewed(repair, index)
        #expect(throws: ProjectProblem.self) { try repair.validate(changedDraft, in: index) }
        #expect(throws: ProjectProblem.self) { try repair.validate(draft, in: index) }
        #expect(try root.read(repair.tests).sameVersion(as: draft.protectedSources.files[0]))
    }

    @Test func changedTestsForeignSourceAndDifferentRunnerCannotInheritPracticeSetup() async throws {
        let disk = ScratchProject(); defer { disk.cleanup() }
        try disk.write("parent-marker.txt", "fixture")
        let repair = StarterRepair.pages
        let root = try StarterCodingProject(parent: disk.url, repair: repair).create()
        let entries = repair.files.map { ProjectEntry(id: $0.id) }
        let index = ProjectIndex(root: root, entries: entries)
        let draft = try await reviewed(repair, index)
        try repair.validate(draft, in: index)
        let expanded = ProjectIndex(root: root, entries: entries + [ProjectEntry(id: "test_other.py")])
        #expect(throws: ProjectProblem.self) { try repair.validate(draft, in: expanded) }
        let other = try CodingWorkflowDraft(goal: repair.goal, names: [repair.source], index: index, runner: .python,
            filter: "test_exact", protectedNames: [repair.tests])
        #expect(throws: ProjectProblem.self) { try repair.validate(other, in: index) }
        let tests = try root.read(repair.tests)
        _ = try root.replace(ProjectEdit(file: tests, replacement: tests.text + "# modified\n"))
        let changed = try await reviewed(repair, index)
        #expect(throws: ProjectProblem.self) { try repair.validate(draft, in: index) }
        #expect(throws: ProjectProblem.self) { try repair.validate(changed, in: index) }
    }
}
