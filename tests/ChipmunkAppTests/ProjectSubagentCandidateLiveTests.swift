import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

/// Opt-in real Apple Foundation Models qualification, not a deterministic
/// release gate. Only a disposable source snapshot is disclosed to the
/// explicitly chosen on-device route. Generated edits are decoded and
/// inspected, never applied or executed by this test.
@MainActor
struct ProjectSubagentCandidateLiveTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_CODE_CANDIDATES_LIVE"] == "1"))
    func independentAppleCandidatesUseExactAnchorsWithoutApplying() async throws {
        try #require(AppleOnDevice.available)
        let fixture = ScratchProject()
        defer { fixture.cleanup() }
        let workspace = fixture.parent.appendingPathComponent("apple-candidate-live")
        try fixture.write("Arithmetic.swift", """
            func doubled(_ value: Int) -> Int {
                return value + value + 1
            }
            """)
        let project = try ProjectFolderScope(fixture.url)
        let index = ProjectIndex(root: project, entries: [.init(id: "Arithmetic.swift")])
        let request = try ProjectQuestion(question: """
            For small non-overflowing integer inputs, fix doubled so it returns exactly value + value.
            Keep its existing signature. Make the smallest targeted replacement of the unique incorrect
            line; return the exact numbered JSON operation, not commentary. Do not run tests.
            """, names: ["Arithmetic.swift"], index: index)
        let plan = try ProjectSubagentPlan(request: request, workers: [.reviewer, .tester], synthesizes: false,
                                           execution: .serial, format: .patchCandidates)
        let model = ChatViewModel(store: SessionStore(directory: workspace.appendingPathComponent("chats")),
                                  miniChipsDirectory: workspace.appendingPathComponent("team"),
                                  workspaceDirectory: workspace.appendingPathComponent("workspace"), autoLoad: false)
        await model.applyEndpoint(.onDevice)
        try #require(model.selectedModel == AppleOnDevice.modelID)
        let scope = ProjectSubagentScope(root: project, endpoint: .onDevice)
        let history = ProjectSubagentHistory(directory: workspace.appendingPathComponent("candidate-history"))
        let review = ProjectSubagentReview(plan: plan, modelName: model.selectedModel, history: history, scope: scope)
        let before = model.usage.snapshot().day.requests
        var prompts: [String] = []
        #expect(model.runWorkspaceTask(for: .code) { client in
            await review.run(stillCurrent: { !model.resetting && model.endpoint == .onDevice },
                send: { instructions, prompt, receive in
                    prompts.append(prompt)
                    return try await WorkspaceReply.stream(client: client, model: AppleOnDevice.modelID, instructions: instructions,
                        messages: [ChatMessage(position: 1, role: .user, content: prompt, state: .complete)], receive: receive)
                })
        })
        for _ in 0..<1200 where model.isGenerating { try await Task.sleep(for: .milliseconds(100)) }
        if model.isGenerating {
            model.stopWorkspaceTask(for: .code)
            for _ in 0..<100 where model.isGenerating { try await Task.sleep(for: .milliseconds(100)) }
        }
        try #require(!model.isGenerating)
        #expect(review.hasReport && review.results.count == 2)
        #expect(review.historySaved)
        #expect(prompts.allSatisfy { $0 == plan.workerPrompt })
        #expect(try project.read("Arithmetic.swift").sameVersion(as: request.files[0]))
        let accepted = review.results.filter { $0.candidate?.accepted == true }
        print("LIVE APPLE PATCH CANDIDATES · provider calls \(model.usage.snapshot().day.requests - before) · accepted \(accepted.count)/2")
        print(review.report)
        print("END LIVE APPLE PATCH CANDIDATES · no generated edit applied, no tests executed")
        #expect(model.usage.snapshot().day.requests - before == 2)
        try #require(!accepted.isEmpty, "Apple emitted no candidate accepted by exact anchor validation")
        let record = try #require(history.reports(in: scope).first)
        let comparison = try ProjectSubagentCandidateContext(record: record, scope: scope, index: index)
        #expect(comparison.candidates.count == accepted.count)
        // This checks the intended simple fix shape only, not semantics.
        // The raw alternatives remain distinct and no source writes occur.
        for candidate in comparison.candidates {
            #expect(candidate.edits.count == 1 && candidate.edits[0].file.id == "Arithmetic.swift")
            #expect(candidate.edits[0].replacement.contains("func doubled(_ value: Int) -> Int"))
        }
        #expect(try project.read("Arithmetic.swift").sameVersion(as: request.files[0]))
    }
}
