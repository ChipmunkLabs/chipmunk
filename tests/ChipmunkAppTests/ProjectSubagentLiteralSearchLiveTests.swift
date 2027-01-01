import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

/// Opt-in actual on-device typed-output usefulness trial. Only a disposable
/// authored source fixture, at most four real model calls, no code execution
/// or source edit. Failure to emit the typed request remains a real failure.
@MainActor
struct ProjectSubagentLiteralSearchLiveTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_CODE_LITERAL_LIVE"] == "1"))
    func actualAppleMissingSymbolRequestFollowedByExplicitOwnerSearchAndFreshRound() async throws {
        try #require(AppleOnDevice.available)
        let fixture = ScratchProject(); defer { fixture.cleanup() }
        let library = FileManager.default.temporaryDirectory.appendingPathComponent("chipmunk-literal-live-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: library) }
        try fixture.write("Calculator.swift", "func estimate(_ hours: Int) -> Int { hours + lateFee }\n")
        try fixture.write("BillingRules.swift", "// OWNER_SELECTED_DEFINITION_MARKER\nlet lateFee = 2\n")
        try fixture.write("Unused.swift", "// UNSELECTED_DEFINITION_MARKER lateFee\n")
        let model = ChatViewModel(store: SessionStore(directory: library.appendingPathComponent("chats")),
            miniChipsDirectory: library.appendingPathComponent("team"), workspaceDirectory: library.appendingPathComponent("workspace"), autoLoad: false)
        await model.applyEndpoint(.onDevice)
        try #require(model.endpoint?.isOnDevice == true && model.selectedModel == AppleOnDevice.modelID)
        let clientID = try #require(model.reviewedLocalClientID)
        model.coding.open(fixture.url)
        for _ in 0..<100 where model.coding.index == nil { try await Task.sleep(for: .milliseconds(20)) }
        let index = try #require(model.coding.index), scope = ProjectSubagentScope(root: index.root, endpoint: .onDevice)
        let session = model.current?.id, history = model.subagentHistory
        let began = model.usage.snapshot().day.requests
        let brief = "Investigate estimate and its lateFee operand. If the definition of lateFee is not among the reviewed sources, include a typed searchRequests object with exact query lateFee and a short reason. Do not guess its value or run a search. If the definition is supplied, review estimate against it. Respond only with the specified bounded JSON."
        let firstNames: Set<String> = ["Calculator.swift"]
        let firstAuthority = try ProjectSubagentSourceAuthority(index: index, names: firstNames)
        try await firstAuthority.validate()
        let firstRequest = try ProjectQuestion(question: brief, names: firstNames, index: index)
        let firstPlan = try ProjectSubagentPlan(request: firstRequest, workers: [.investigator, .reviewer], synthesizes: false,
            format: .sourceLocated, sourceAuthority: firstAuthority)

        func run(_ plan: ProjectSubagentPlan) async throws -> (ProjectSubagentReview, [String]) {
            let review = ProjectSubagentReview(plan: plan, modelName: AppleOnDevice.modelID, history: history, scope: scope)
            var prompts: [String] = []
            let reserved = model.runWorkspaceTask(for: .code) { client in
                await review.run(stillCurrent: {
                    model.endpoint?.isOnDevice == true && model.selectedModel == AppleOnDevice.modelID &&
                        model.reviewedLocalClientID == clientID && client.reviewedClientID == clientID &&
                        model.coding.root == index.root && model.coding.index?.snapshot == index.snapshot && model.current?.id == session
                }, send: { instructions, prompt, receive in
                    prompts.append(prompt)
                    return try await WorkspaceReply.stream(client: client, model: AppleOnDevice.modelID, instructions: instructions,
                        messages: [ChatMessage(position: 1, role: .user, content: prompt, state: .complete)], receive: receive)
                }, cancelActive: { model.stopWorkspaceTask(for: .code) })
            }
            try #require(reserved)
            for _ in 0..<900 where model.isGenerating { try await Task.sleep(for: .milliseconds(100)) }
            try #require(!model.isGenerating && review.hasReport)
            return (review, prompts)
        }
        let first = try await run(firstPlan)
        print("LIVE LITERAL initial states=\(first.0.results.map { $0.state.rawValue }) actual prompts=\(first.1.count)")
        #expect(first.1.count == 2 && first.1.allSatisfy { $0 == firstPlan.workerPrompt && !$0.contains("OWNER_SELECTED_DEFINITION_MARKER") && !$0.contains("UNSELECTED_DEFINITION_MARKER") })
        let parent = try history.currentReportForEvidence(first.0.id, in: scope)
        let setup = try ProjectSubagentExpandedSetup(from: parent, currentScope: scope, index: index)
        let selectedSuggestions = setup.querySuggestions.filter { $0.available && $0.request.query.utf8.elementsEqual("lateFee".utf8) }
        print("LIVE LITERAL exact typed search suggestions=\(selectedSuggestions.count)")
        let query = try #require(selectedSuggestions.first)
        #expect(history.reports(in: scope).count == 1 && model.usage.snapshot().day.requests == began + first.1.count)
        // Harness explicitly performs the same separate owner scope review.
        let search = try ProjectSubagentLiteralSearchPlan(origin: parent, resultID: query.resultID, number: query.requestNumber,
            request: query.request, currentScope: scope, index: index, selected: ["BillingRules.swift"])
        let found = try await ProjectSubagentLiteralSearchReceipt.scan(search)
        #expect(found.hits.map(\.source.path) == ["BillingRules.swift"] && found.scannedCount == 1 && !found.partial)
        #expect(history.reports(in: scope).count == 1 && model.usage.snapshot().day.requests == began + first.1.count)
        let selected = try ProjectSubagentSearchSelection(receipt: found, paths: ["BillingRules.swift"])
        let names = firstNames.union(["BillingRules.swift"])
        let draftValue = try ProjectSubagentInvestigationDraft.prepare(setup: setup, selected: names, index: index, scope: scope, searchSelections: [selected])
        let draft = try #require(draftValue)
        let authority = try ProjectSubagentSourceAuthority(index: index, names: names)
        try await authority.validate()
        let fresh = try ProjectQuestion(question: setup.brief, names: names, index: index)
        let link = try draft.link(for: fresh, history: history, index: index, scope: scope)
        let nextPlan = try ProjectSubagentPlan(request: fresh, workers: [.investigator, .reviewer], synthesizes: false,
            format: .sourceLocated, investigation: link, sourceAuthority: authority)
        let next = try await run(nextPlan)
        print("LIVE LITERAL follow-up states=\(next.0.results.map { $0.state.rawValue }) actual prompts=\(next.1.count)")
        #expect(next.1.count == 2 && next.1.allSatisfy { $0 == nextPlan.workerPrompt && $0.contains("OWNER_SELECTED_DEFINITION_MARKER") && !$0.contains("UNSELECTED_DEFINITION_MARKER") })
        let saved = try history.currentReportForEvidence(next.0.id, in: scope)
        #expect(saved.investigationLink == link && link.searches.count == 1 && link.matches(parent))
        #expect(next.0.completedCount == 2 && next.0.historySaved)
        #expect(model.usage.snapshot().day.requests - began == first.1.count + next.1.count)
        #expect(model.projectActions.pending == nil && !model.projectActions.busy && !model.projectActions.waiting)
        #expect(try index.root.read("Calculator.swift").sameVersion(as: firstRequest.files[0]))
        #expect(try index.root.read("BillingRules.swift").text == "// OWNER_SELECTED_DEFINITION_MARKER\nlet lateFee = 2\n")
        print("LIVE LITERAL total actual requests=\(model.usage.snapshot().day.requests - began) no source writes/checks")
    }
}
