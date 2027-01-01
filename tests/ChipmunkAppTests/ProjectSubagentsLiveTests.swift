import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

@MainActor
struct ProjectSubagentsLiveTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_CODE_AGENTS_LIVE"] == "1"))
    func independentAppleCodeReviewAndSynthesis() async throws {
        try #require(AppleOnDevice.available)
        let fixture = ScratchProject()
        defer { fixture.cleanup() }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("chipmunk-code-agents-live-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }

        try fixture.write("Collection.swift", "func firstValue(_ values: [Int]) -> Int {\n    values[0]\n}\n")
        let project = try ProjectFolderScope(fixture.url)
        let index = ProjectIndex(root: project, entries: [ProjectEntry(id: "Collection.swift")])
        let request = try ProjectQuestion(
            question: "Review this function for empty-array input. Find the concrete issue and propose a regression test in at most two sentences. Do not run tests.",
            names: ["Collection.swift"], index: index)
        let plan = try ProjectSubagentPlan(request: request, workers: [.investigator, .tester], synthesizes: true)
        #expect(plan.workerPrompt.contains("Collection.swift") && plan.workerPrompt.contains("values[0]"))

        let model = ChatViewModel(store: SessionStore(directory: root.appendingPathComponent("chats")),
                                  miniChipsDirectory: root.appendingPathComponent("team"),
                                  workspaceDirectory: root.appendingPathComponent("workspace"), autoLoad: false)
        await model.applyEndpoint(.onDevice)
        try #require(model.selectedModel == AppleOnDevice.modelID)
        let review = ProjectSubagentReview(plan: plan, modelName: model.selectedModel)
        let began = model.usage.snapshot().day.requests
        var sentPrompts: [String] = []
        #expect(model.runWorkspaceTask(for: .code) { client in
            await review.run(stillCurrent: { !model.resetting && model.selectedModel == AppleOnDevice.modelID },
                send: { instructions, prompt, receive in
                    sentPrompts.append(prompt)
                    return try await WorkspaceReply.stream(client: client, model: AppleOnDevice.modelID, instructions: instructions,
                        messages: [ChatMessage(position: 1, role: .user, content: prompt, state: .complete)], receive: receive)
                })
        })
        for _ in 0..<600 where model.isGenerating { try await Task.sleep(for: .milliseconds(100)) }
        try #require(!model.isGenerating)
        try #require(review.hasReport && review.results.count == 3)
        #expect(review.results.allSatisfy { $0.state == .complete && !$0.text.isEmpty })
        try #require(sentPrompts.count == 3)
        #expect(sentPrompts[0] == plan.workerPrompt && sentPrompts[1] == plan.workerPrompt)
        // Synthesis receives bounded completed reports, not a second
        // implicit transfer of source snapshots. A report may quote a line.
        let completedReports = review.results.prefix(2).map { result in
            let text = result.text.utf8.count > ProjectSubagentReview.synthesisExcerptLimit
                ? String(decoding: result.text.utf8.prefix(ProjectSubagentReview.synthesisExcerptLimit), as: UTF8.self) + "\n[Report excerpt truncated]"
                : result.text
            return ComposerReference.quoted(name: result.title, content: text)
        }
        let expectedSynthesis = request.question + "\n\nCompleted workers: 2 of 2. All planned workers completed.\n\n" + completedReports.joined(separator: "\n\n")
        #expect(sentPrompts[2] == expectedSynthesis)
        #expect(model.usage.snapshot().day.requests - began == 3)
        #expect(try project.read("Collection.swift").sameVersion(as: request.files[0]))
        let artifact = try #require(model.artifacts.create(title: "Collection review", body: review.report))
        #expect(model.artifacts.selected?.id == artifact && model.artifacts.selected?.body == review.report)
        print("LIVE CODE SUBAGENTS REPORT\n\(review.report)\nEND LIVE CODE SUBAGENTS REPORT")
    }
}
