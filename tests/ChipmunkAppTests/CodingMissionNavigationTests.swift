import Foundation
import Testing
@testable import ChipmunkApp

@MainActor
struct CodingMissionNavigationTests {
    @Test func freshGuidedAndCandidateSetupRequireExactSourcesAndOriginalMissionScope() async throws {
        let f = ScratchProject(), fixture = await WorkspaceModelFixture(persistWorkspace: true)
        defer { f.cleanup(); fixture.cleanup() }
        try f.write("main.py", "value = 1\n")
        let model = fixture.model, work = model.coding
        await model.newSession()
        work.open(f.url)
        for _ in 0..<300 where work.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        let index = try #require(work.index), presentation = try #require(CodingMissionPresentation(model: model))
        let file = try index.root.read("main.py")
        let handoff = ProjectCodePlanHandoff(goal: "Improve fixture", root: index.root, indexID: index.snapshot,
                                             sources: [.init(id: 1, file: file)])
        let guided = try CodingMissionNavigationRequest(presentation: presentation, destination: .guided(handoff), model: model)
        let candidate = try CodingMissionNavigationRequest(presentation: presentation, destination: .candidate(handoff), model: model)
        let before = model.usage.snapshot().day.requests
        try guided.validate(model: model); try candidate.validate(model: model)
        #expect(model.projectActions.pending == nil && !model.isGenerating)
        try f.write("main.py", "value = 2\n")
        #expect(throws: ProjectProblem.self) { try guided.validate(model: model) }
        #expect(throws: ProjectProblem.self) { try candidate.validate(model: model) }
        work.refresh()
        for _ in 0..<300 where work.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(throws: ProjectProblem.self) { try presentation.validate(model: model) }
        let after = try #require(CodingMissionPresentation(model: model))
        model.selectedModel = "different-route-model"
        #expect(throws: ProjectProblem.self) { try after.validate(model: model) }
        #expect(model.usage.snapshot().day.requests == before && model.projectActions.pending == nil)
    }

    @Test func linkedRecoveryAndCandidateHistoryRejectMissingOrUnacceptedResult() async throws {
        let f = ScratchProject(), fixture = await WorkspaceModelFixture(persistWorkspace: true)
        defer { f.cleanup(); fixture.cleanup() }
        try f.write("main.py", "value = 1\n")
        let model = fixture.model, work = model.coding
        work.open(f.url)
        for _ in 0..<300 where work.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        let index = try #require(work.index), presentation = try #require(CodingMissionPresentation(model: model))
        let draft = try CodingWorkflowDraft(goal: "Inspect current value", names: ["main.py"], index: index, runner: .python, filter: "test_main")
        let workflow = CodingWorkflowRecoveryRecord(draft: draft, runner: .python, filter: "test_main")
        try model.workflowRecovery.begin(workflow)
        try model.workflowRecovery.close(workflow.id, root: index.root, completed: false)
        let recovery = try CodingMissionNavigationRequest.recovery(workflow.id, presentation: presentation, model: model)
        try recovery.validate(model: model)
        #expect(throws: ProjectProblem.self) {
            _ = try CodingMissionNavigationRequest.recovery(UUID(), presentation: presentation, model: model)
        }
        let endpoint = try #require(model.endpoint), scope = ProjectSubagentScope(root: index.root, endpoint: endpoint), now = Date()
        var report = ProjectSubagentRecord(id: UUID(), scope: scope, created: now, updated: now, title: "Narrative review",
                                          modelName: "Fixture", brief: "Review value", paths: ["main.py"],
                                          results: [.init(role: .investigator), .init(role: .tester)], phase: .working)
        try model.subagentHistory.begin(report)
        for i in report.results.indices {
            report.results[i].state = .complete; report.results[i].text = "Narrative finding, not an accepted patch."
        }
        report.phase = .finished; report.updated = Date()
        try model.subagentHistory.checkpoint(report)
        #expect(throws: ProjectProblem.self) {
            _ = try CodingMissionNavigationRequest.candidateHistory(report.id, resultID: report.results[0].id,
                                                                   presentation: presentation, model: model)
        }
        try model.workflowRecovery.delete(workflow.id, root: index.root)
        #expect(throws: ProjectProblem.self) { try recovery.validate(model: model) }
        #expect(model.projectActions.pending == nil && !model.isGenerating)
    }
}
