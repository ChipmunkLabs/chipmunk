import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

@MainActor
struct ProjectTaskBoardTests {
    private func index(_ f: ScratchProject) throws -> ProjectIndex {
        try f.write("a.py", "PRIVATE_SOURCE_MARKER = 1\n")
        try f.write("b.py", "PRIVATE_SOURCE_MARKER = 2\n")
        return ProjectIndex(root: try ProjectFolderScope(f.url), entries: [ProjectEntry(id: "a.py"), ProjectEntry(id: "b.py")])
    }
    private func workflow(_ index: ProjectIndex, goal: String) throws -> CodingWorkflowRecoveryRecord {
        let draft = try CodingWorkflowDraft(goal: goal, names: ["a.py"], index: index, runner: .python, filter: "test_a")
        return CodingWorkflowRecoveryRecord(draft: draft, runner: .python, filter: "test_a")
    }
    private func finishWorkflow(_ record: inout CodingWorkflowRecoveryRecord, success: Bool) {
        let t = record.created
        record.events += [.init(.baselineStarted, time: t), .init(.baselineObserved, status: 1, time: t),
                          .init(.editStarted, time: t), .init(.editObserved, time: t), .init(.verificationStarted, time: t),
                          .init(.verificationObserved, status: success ? 0 : 1, execution: .positive(2), time: t)]
        record.phase = .completed
    }
    private func subagent(_ scope: ProjectSubagentScope, title: String, finished: Bool) -> ProjectSubagentRecord {
        var first = ProjectSubagentResult(role: .investigator), second = ProjectSubagentResult(role: .tester)
        first.state = .complete; first.text = "PRIVATE_AGENT_OUTPUT"
        second.state = finished ? .complete : .interrupted; second.text = finished ? "PRIVATE_AGENT_OUTPUT" : ""
        let d = Date()
        return ProjectSubagentRecord(id: UUID(), scope: scope, created: d, updated: d, title: title, modelName: "Fixture",
                                     brief: "PRIVATE_BRIEF", paths: ["a.py"], results: [first, second], phase: finished ? .finished : .interrupted)
    }
    private func batch(_ index: ProjectIndex, state: ProjectBatchRecord.State) throws -> ProjectBatchRecord {
        let selection = try ProjectBatchSelection(names: ["a.py", "b.py"], index: index)
        let plan = try ProjectBatchPlan(selection: selection, replacements: ["a.py": "PRIVATE_REPLACEMENT_A", "b.py": "PRIVATE_REPLACEMENT_B"], session: nil)
        var record = ProjectBatchRecord(plan)
        if state == .applied {
            // A successful fixture includes actual exact read-back versions,
            // not a synthetic Applied label without write evidence.
            let outcome = plan.apply(checkpoint: { file, restored in
                guard !restored, let i = record.entries.firstIndex(where: { $0.id == file.id }) else {
                    throw ProjectProblem("Unexpected fixture checkpoint.")
                }
                record.entries[i].written = .init(file)
            })
            guard case .applied = outcome else { throw ProjectProblem(outcome.message) }
        }
        record.state = state
        return record
    }

    @Test func exactRootAndRouteDashboardRepresentsKnownOutcomesWithoutRawPayloads() throws {
        let f = ScratchProject(), other = ScratchProject()
        defer { f.cleanup(); other.cleanup() }
        let a = try index(f), b = try index(other)
        let scope = ProjectSubagentScope(root: a.root, endpoint: .onDevice)
        let otherScope = ProjectSubagentScope(root: b.root, endpoint: .onDevice)
        let otherRoute = ProjectSubagentScope(root: a.root, endpoint: try #require(LocalAPIEndpoint("http://127.0.0.1:2244/v1")))
        var passed = try workflow(a, goal: "Fix parser tests"), failed = try workflow(a, goal: "Fix network tests")
        finishWorkflow(&passed, success: true); finishWorkflow(&failed, success: false)
        var paused = try workflow(a, goal: "Investigate race")
        paused.phase = .paused
        let outside = try workflow(b, goal: "UNRELATED_PROJECT_GOAL")
        let report = subagent(scope, title: "Review parser", finished: true)
        let partial = subagent(scope, title: "Review race", finished: false)
        let hiddenRoute = subagent(otherRoute, title: "OTHER_ROUTE_REPORT", finished: true)
        let hiddenProject = subagent(otherScope, title: "OTHER_PROJECT_REPORT", finished: true)
        let recovery = try batch(a, state: .needsRecovery), old = try batch(a, state: .applied)
        let foreign = try batch(b, state: .interrupted)
        let validWorkflows = [passed, failed, paused, outside].allSatisfy { $0.valid }
        #expect(validWorkflows)
        let validReports = [report, partial, hiddenRoute, hiddenProject].allSatisfy { $0.valid }
        #expect(validReports)
        let board = ProjectTaskBoardSnapshot(root: a.root, route: scope,
            workflows: [passed, failed, paused, outside],
            subagents: [report, partial, hiddenRoute, hiddenProject], batches: [recovery, old, foreign])
        #expect(board.entries.count == 7)
        #expect(board.rows(query: "", filter: .attention).count == 4)
        #expect(board.rows(query: "", filter: .history).count == 3)
        #expect(board.entries.first?.category == .attention)
        let passRow = try #require(board.entries.first { $0.id.record == passed.id })
        #expect(passRow.completed == 1 && passRow.total == 1 && passRow.status == "Recorded checks passed")
        let failRow = try #require(board.entries.first { $0.id.record == failed.id })
        #expect(failRow.completed == 0 && failRow.category == .attention && failRow.status == "Recorded check failed")
        #expect(board.rows(query: "parser", filter: .all).count == 2)
        #expect(board.rows(query: "a.py race", filter: .all).count == 2)
        #expect(board.rows(query: "", filter: .all, kind: .batch).count == 2)
        for term in ["PRIVATE_SOURCE_MARKER", "PRIVATE_REPLACEMENT", "PRIVATE_AGENT_OUTPUT", "PRIVATE_BRIEF",
                     "UNRELATED_PROJECT_GOAL", "OTHER_ROUTE_REPORT", "OTHER_PROJECT_REPORT", f.url.path] {
            #expect(board.rows(query: term, filter: .all).isEmpty)
        }
        let cross = ProjectTaskBoardSnapshot(root: a.root, route: otherScope, workflows: [outside],
                                            subagents: [hiddenProject], batches: [foreign])
        #expect(cross.route == nil && cross.entries.isEmpty)
    }

    @Test func modelHandoffRequiresExactCurrentRecordRootSnapshotAndSession() async throws {
        let f = ScratchProject(), fixture = await WorkspaceModelFixture(persistWorkspace: true)
        defer { f.cleanup(); fixture.cleanup() }
        let idx = try index(f)
        let model = fixture.model, work = model.coding
        await model.newSession()
        work.open(f.url)
        for _ in 0..<300 where work.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        try #require(work.index != nil)
        let saved = try workflow(idx, goal: "Fix parser")
        try model.workflowRecovery.begin(saved)
        try model.workflowRecovery.close(saved.id, root: idx.root, completed: false)
        let presentation = try #require(ProjectTaskBoardPresentation(model: model))
        let entry = try #require(ProjectTaskBoardSnapshot(model: model, root: idx.root).entries.first)
        let request = try ProjectTaskBoardRequest(entry: entry, presentation: presentation, model: model)
        try request.validate(model: model)
        let requests = model.usage.snapshot().day.requests
        #expect(model.projectActions.pending == nil && !model.isGenerating)
        try model.workflowRecovery.delete(saved.id, root: idx.root)
        #expect(throws: ProjectProblem.self) { try request.validate(model: model) }
        #expect(throws: ProjectProblem.self) {
            _ = try ProjectTaskBoardRequest(entry: entry, presentation: presentation, model: model)
        }
        await model.newSession()
        #expect(throws: ProjectProblem.self) { try presentation.validate(model: model) }
        #expect(model.usage.snapshot().day.requests == requests && model.projectActions.pending == nil)
    }
}
