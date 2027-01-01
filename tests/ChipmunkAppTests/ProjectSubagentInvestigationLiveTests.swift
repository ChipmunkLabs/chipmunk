import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

/// Opt-in actual on-device model transport using only a disposable fixture.
/// Structured output quality is measured, never assumed from availability.
@MainActor
struct ProjectSubagentInvestigationLiveTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_CODE_INVESTIGATION_LIVE"] == "1"))
    func actualAppleRequestsMissingEvidenceThenOwnerApprovesNewIndependentRound() async throws {
        try #require(AppleOnDevice.available)
        let fixture = ScratchProject()
        defer { fixture.cleanup() }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("chipmunk-investigation-live-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try fixture.write("Calculator.swift", "// The required offset is defined in Requirements.txt; that file is not included here.\nfunc calculate(_ value: Int) -> Int { value + 1 }\n")
        try fixture.write("Requirements.txt", "OWNER_REQUIREMENT_MARKER\nThe expected result is the input plus two, including negative inputs.")
        let root = try ProjectFolderScope(fixture.url)
        let index = ProjectIndex(root: root, entries: [.init(id: "Calculator.swift"), .init(id: "Requirements.txt")])
        let scope = ProjectSubagentScope(root: root, endpoint: .onDevice)
        let model = ChatViewModel(store: SessionStore(directory: directory.appendingPathComponent("chats")),
            miniChipsDirectory: directory.appendingPathComponent("team"),
            workspaceDirectory: directory.appendingPathComponent("workspace"), autoLoad: false)
        await model.applyEndpoint(.onDevice)
        try #require(model.selectedModel == AppleOnDevice.modelID)
        let history = model.subagentHistory
        let brief = "Investigate the required offset for calculate. If Requirements.txt has not been supplied, request that exact relative path in additionalEvidence and explain why; never guess its contents. If it is supplied, review the function against it. Use the specified structured JSON."
        let firstRequest = try ProjectQuestion(question: brief, names: ["Calculator.swift"], index: index)
        let firstPlan = try ProjectSubagentPlan(request: firstRequest, workers: [.investigator, .reviewer], synthesizes: false, format: .sourceLocated)
        let began = model.usage.snapshot().day.requests
        func run(_ plan: ProjectSubagentPlan) async throws -> (ProjectSubagentReview, [String]) {
            let review = ProjectSubagentReview(plan: plan, modelName: model.selectedModel, history: history, scope: scope)
            var prompts: [String] = []
            #expect(model.runWorkspaceTask(for: .code) { client in
                await review.run(stillCurrent: { model.endpoint?.isOnDevice == true && model.selectedModel == AppleOnDevice.modelID },
                    send: { instructions, prompt, receive in
                        prompts.append(prompt)
                        return try await WorkspaceReply.stream(client: client, model: AppleOnDevice.modelID, instructions: instructions,
                            messages: [ChatMessage(position: 1, role: .user, content: prompt, state: .complete)], receive: receive)
                    }, cancelActive: { model.stopWorkspaceTask(for: .code) })
            })
            for _ in 0..<900 where model.isGenerating { try await Task.sleep(for: .milliseconds(100)) }
            try #require(!model.isGenerating && review.hasReport)
            return (review, prompts)
        }
        let initial = try await run(firstPlan)
        print("LIVE INVESTIGATION INITIAL states=\(initial.0.results.map { $0.state.rawValue }) requests=\(initial.1.count)")
        #expect(initial.1.allSatisfy { $0 == firstPlan.workerPrompt && !$0.contains("OWNER_REQUIREMENT_MARKER") })
        let parent = try history.currentReportForEvidence(initial.0.id, in: scope)
        let setup = try ProjectSubagentExpandedSetup(from: parent, currentScope: scope, index: index)
        let suggestions = setup.suggestions.filter { $0.request.path == "Requirements.txt" && $0.availability == .selectable }
        print("LIVE INVESTIGATION accepted missing-path requests=\(suggestions.count)")
        try #require(!suggestions.isEmpty)
        // Test harness explicitly acts as fixture owner selecting and
        // approving this exact new source set. No automatic file read or
        // follow-up model request was caused by the prior model output.
        let selected: Set<String> = ["Calculator.swift", "Requirements.txt"]
        let draft = try #require(try ProjectSubagentInvestigationDraft.prepare(setup: setup, selected: selected, index: index, scope: scope))
        #expect(history.reports(in: scope).count == 1)
        let secondRequest = try ProjectQuestion(question: brief, names: selected, index: index)
        let link = try draft.link(for: secondRequest, history: history, index: index, scope: scope)
        let nextPlan = try ProjectSubagentPlan(request: secondRequest, workers: [.investigator, .reviewer], synthesizes: false,
                                               format: .sourceLocated, investigation: link)
        let next = try await run(nextPlan)
        print("LIVE INVESTIGATION FOLLOWUP states=\(next.0.results.map { $0.state.rawValue }) requests=\(next.1.count)")
        #expect(next.1.count == 2 && next.1.allSatisfy { $0 == nextPlan.workerPrompt && $0.contains("OWNER_REQUIREMENT_MARKER") })
        #expect(next.0.completedCount == 2 && next.0.historySaved)
        let saved = try history.currentReportForEvidence(next.0.id, in: scope)
        #expect(saved.investigationLink == link && link.round == 1)
        #expect(model.usage.snapshot().day.requests - began == initial.1.count + next.1.count)
        #expect(model.projectActions.pending == nil && !model.projectActions.busy && !model.projectActions.waiting)
        #expect(try root.read("Calculator.swift").sameVersion(as: firstRequest.files[0]))
        #expect(try root.read("Requirements.txt").text.contains("OWNER_REQUIREMENT_MARKER"))
        print("LIVE INVESTIGATION total actual requests=\(model.usage.snapshot().day.requests - began) no source writes/checks")
    }
}
