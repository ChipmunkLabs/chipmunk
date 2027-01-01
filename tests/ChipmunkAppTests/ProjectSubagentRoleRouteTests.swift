import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

@MainActor
struct ProjectSubagentRoleRouteTests {
    private func fixture(_ f: ScratchProject, execution: MiniTaskPlan.Execution = .serial) throws -> (ProjectSubagentPlan, ProjectIndex, [ProjectSubagentWorkerSetup]) {
        try f.write("Fixture.swift", "let sourceSentinel = true")
        let root = try ProjectFolderScope(f.url)
        let index = ProjectIndex(root: root, entries: [ProjectEntry(id: "Fixture.swift")])
        let request = try ProjectQuestion(question: "Review the fixture", names: ["Fixture.swift"], index: index)
        let lineup: [ProjectSubagentWorkerSetup] = [
            .init(role: .investigator, modelID: "first", focus: "fixture-note-sentinel"),
            .init(role: .tester, modelID: "second", focus: "project-brief-fixture-alpha"),
            .init(role: nil, modelID: "second", focus: "Summarize without applying changes.")
        ]
        return (try ProjectSubagentPlan(request: request, workers: [.investigator, .tester], synthesizes: true,
                                       execution: execution, workerSetups: lineup), index, lineup)
    }

    @Test func missingRoleModelStopsDispatchAndContinuationUsesOriginalExactLineupThroughRealClient() async throws {
        let f = ScratchProject(), transport = await WorkspaceModelFixture()
        defer { f.cleanup(); transport.cleanup() }
        let (plan, index, lineup) = try fixture(f)
        let m = transport.model
        let endpoint = try #require(m.endpoint)
        let scope = ProjectSubagentScope(root: plan.request.root, endpoint: endpoint)
        let history = ProjectSubagentHistory(directory: f.parent.appendingPathComponent("history"))
        let initial = ProjectSubagentReview(plan: plan, modelName: "first", history: history, scope: scope)
        var allowed = ["first", "second"]
        var modelsSent: [String] = []
        let start = m.usage.snapshot().day.requests
        #expect(m.runWorkspaceTask(for: .code) { client in
            await initial.run(stillCurrent: { true }, modelsAvailable: { ids in
                ids.allSatisfy { ProjectSubagentWorkerSetup.available($0, in: allowed) }
            }, routedSend: { modelID, system, prompt, receive in
                modelsSent.append(modelID)
                let response = try await WorkspaceReply.stream(client: client, model: modelID, instructions: system,
                    messages: [ChatMessage(position: 1, role: .user, content: prompt, state: .complete)], receive: receive)
                allowed = ["first"]
                return response
            })
        })
        try await transport.finish()
        #expect(modelsSent == ["first"])
        #expect(initial.results.map(\.state) == [.complete, .stopped, .stopped])
        #expect(initial.results[0].text == "first saw-notes")
        #expect(m.usage.snapshot().day.requests == start + 1)
        let origin = try #require(history.reports(in: scope).first)
        #expect(origin.workerSetups == lineup)
        #expect(origin.canContinue)
        let continued = try ProjectSubagentPlan(continuing: origin, currentScope: scope, modelName: "first", index: index)
        #expect(continued.workerSetups == lineup)
        #expect(continued.requiredModels(fallback: "first") == ["second", "second"])
        #expect(!continued.allRequiredModelsAvailable(fallback: "first", available: ["first"]))
        #expect(continued.allRequiredModelsAvailable(fallback: "first", available: ["second"]))
        let denied = ProjectSubagentReview(plan: continued, modelName: "first", history: history, scope: scope)
        await denied.run(stillCurrent: { true }, modelsAvailable: { _ in false }, routedSend: { _, _, _, _ in
            Issue.record("Unavailable original role model must not dispatch"); return "unexpected"
        })
        #expect(denied.results[0].sameReceipt(as: origin.results[0]))
        #expect(history.reports(in: scope).count == 1)
        allowed = ["second"]
        let resumed = ProjectSubagentReview(plan: continued, modelName: "first", history: history, scope: scope)
        let resumedStarted = m.runWorkspaceTask(for: .code) { client in
            await resumed.run(stillCurrent: { true }, modelsAvailable: { ids in
                ids.allSatisfy { ProjectSubagentWorkerSetup.available($0, in: allowed) }
            }, routedSend: { modelID, system, prompt, receive in
                modelsSent.append(modelID)
                if system.contains("independent Test strategist") {
                    #expect(!system.contains("fixture-note-sentinel"))
                    #expect(!prompt.contains("first saw-notes"))
                } else {
                    #expect(prompt.contains("first saw-notes") && prompt.contains("second saw-brief-a"))
                }
                return try await WorkspaceReply.stream(client: client, model: modelID, instructions: system,
                    messages: [ChatMessage(position: 1, role: .user, content: prompt, state: .complete)], receive: receive)
            })
        }
        #expect(resumedStarted)
        try await transport.finish()
        #expect(modelsSent == ["first", "second", "second"])
        #expect(m.usage.snapshot().day.requests == start + 3)
        let saved = try #require(history.reports(in: scope).first)
        #expect(saved.matchesContinuation(of: origin))
        #expect(saved.results[0].sameReceipt(as: origin.results[0]))
        #expect(saved.results.map(\.state) == [.complete, .complete, .complete])
        #expect(saved.report.contains("**Reviewed model:** second"))
        #expect(saved.report.contains("**Owner-reviewed focus:** project-brief-fixture-alpha"))
        var forged = saved
        forged.workerSetups = lineup.map { .init(role: $0.role, modelID: "first", focus: $0.focus) }
        #expect(!forged.matchesContinuation(of: origin))
    }

    @Test func parallelLineupRoutesDifferentModelsAndLegacySenderCannotSilentlyFallback() async throws {
        let f = ScratchProject(), transport = await WorkspaceModelFixture()
        defer { f.cleanup(); transport.cleanup() }
        let (plan, _, _) = try fixture(f, execution: .two)
        let m = transport.model
        let scope = ProjectSubagentScope(root: plan.request.root, endpoint: try #require(m.endpoint))
        let legacy = ProjectSubagentReview(plan: plan, modelName: "first", scope: scope)
        await legacy.run(stillCurrent: { true }, send: { _, _, _ in
            Issue.record("A single-model sender must not run a mixed-lineup task."); return "unexpected"
        })
        #expect(legacy.results.allSatisfy { $0.state == .stopped })
        let review = ProjectSubagentReview(plan: plan, modelName: "first", scope: scope)
        let start = m.usage.snapshot().day.requests
        #expect(m.runWorkspaceTask(for: .code) { client in
            await review.run(stillCurrent: { true }, modelsAvailable: { ids in
                ids.allSatisfy { ProjectSubagentWorkerSetup.available($0, in: m.models.map(\.name)) }
            }, routedSend: { modelID, instructions, prompt, receive in
                try await WorkspaceReply.stream(client: client, model: modelID, instructions: instructions,
                    messages: [ChatMessage(position: 1, role: .user, content: prompt, state: .complete)], receive: receive)
            })
        })
        try await transport.finish()
        #expect(review.results.map(\.state) == [.complete, .complete, .complete])
        #expect(review.results.map(\.text) == ["first saw-notes", "second saw-brief-a", "second"])
        #expect(m.usage.snapshot().day.requests == start + 3)
    }
}
