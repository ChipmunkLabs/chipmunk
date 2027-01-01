import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

@MainActor
struct ProjectSubagentsTests {
    private func makePlan(_ f: ScratchProject, synthesizes: Bool = true) throws -> ProjectSubagentPlan {
        try f.write("Calculator.java", "final class Calculator { int add(int a, int b) { return a + b; } }")
        let root = try ProjectFolderScope(f.url)
        let index = ProjectIndex(root: root, entries: [ProjectEntry(id: "Calculator.java")])
        let request = try ProjectQuestion(question: "Review addition for edge cases.", names: ["Calculator.java"], index: index)
        return try ProjectSubagentPlan(request: request, workers: [.investigator, .tester], synthesizes: synthesizes)
    }

    @Test func independentWorkersReceiveIdenticalReviewedSnapshotsAndOnlySynthesisSeesTheirReports() async throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        let plan = try makePlan(f)
        #expect(plan.callCount == 3)
        #expect(throws: ProjectProblem.self) {
            try ProjectSubagentPlan(request: plan.request, workers: [.tester, .tester], synthesizes: true)
        }
        let review = ProjectSubagentReview(plan: plan, modelName: "Fixture")
        var prompts: [String] = [], instructions: [String] = []
        await review.run(stillCurrent: { true }, send: { system, prompt, receive in
            instructions.append(system)
            prompts.append(prompt)
            let answer = "Distinct report \(prompts.count)"
            receive(answer)
            return answer
        })
        #expect(review.results.count == 3 && review.completedCount == 3)
        #expect(prompts[0] == prompts[1] && prompts[0].contains("Calculator.java"))
        #expect(!prompts[1].contains("Distinct report 1"))
        #expect(prompts[2].contains("Distinct report 1") && prompts[2].contains("Distinct report 2"))
        #expect(!prompts[2].contains("final class Calculator"))
        #expect(instructions[0].contains("Investigator") && instructions[1].contains("Test strategist"))
        #expect(review.report.contains("Completed:** 3 of 3") && review.hasReport)
        await review.run(stillCurrent: { true }, send: { _, _, _ in
            Issue.record("A consumed review cannot run twice.")
            return "not run"
        })
        #expect(prompts.count == 3)
    }

    @Test func failedReportsAreNotUsedInSynthesisAndSourcesMustNotChangeMidRun() async throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        let plan = try makePlan(f)
        let review = ProjectSubagentReview(plan: plan, modelName: "Fixture")
        var calls = 0
        await review.run(stillCurrent: { true }, send: { _, prompt, receive in
            calls += 1
            if calls == 1 {
                receive("INCOMPLETE_SECRET_TEST_MARKER")
                throw ProjectProblem("Fixture output failure")
            }
            if calls == 3 {
                #expect(!prompt.contains("INCOMPLETE_SECRET_TEST_MARKER"))
                #expect(prompt.contains("Completed workers: 1 of 2"))
                #expect(prompt.contains("VERIFIED_COMPLETE_MARKER"))
            }
            return "VERIFIED_COMPLETE_MARKER"
        })
        #expect(review.results.map(\.state) == [.failed, .complete, .complete])
        #expect(review.report.contains("Partial, unverified output"))

        let changed = ProjectSubagentReview(plan: plan, modelName: "Fixture")
        var changedCalls = 0
        await changed.run(stillCurrent: { true }, send: { _, _, _ in
            changedCalls += 1
            try f.write("Calculator.java", "External editor changed the source")
            return "Unreliable report"
        })
        #expect(changedCalls == 1)
        #expect(changed.results.map(\.state) == [.failed, .stopped, .stopped])
        #expect(changed.completedCount == 0)
    }

    @Test func actualWorkspaceTaskUsesThreeMeteredCallsAndCanSaveReport() async throws {
        let f = ScratchProject()
        let local = await WorkspaceModelFixture(persistWorkspace: true)
        defer { f.cleanup(); local.cleanup() }
        let plan = try makePlan(f)
        let model = local.model
        let review = ProjectSubagentReview(plan: plan, modelName: model.selectedModel)
        let starting = model.usage.snapshot().day.requests
        #expect(model.runWorkspaceTask(for: .code) { client in
            await review.run(stillCurrent: { !model.resetting }, send: { instructions, prompt, receive in
                try await WorkspaceReply.stream(client: client, model: model.selectedModel, instructions: instructions,
                    messages: [ChatMessage(position: 1, role: .user, content: prompt, state: .complete)], receive: receive)
            })
        })
        try await local.finish()
        #expect(review.completedCount == 3)
        #expect(model.usage.snapshot().day.requests - starting == 3)
        let id = try #require(model.artifacts.create(title: "Code subagent review", body: review.report))
        #expect(model.artifacts.selected?.id == id && model.artifacts.selected?.body == review.report)
        #expect(try plan.request.root.read("Calculator.java").sameVersion(as: plan.request.files[0]))
    }
}
