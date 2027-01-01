import ChipmunkCore
import Foundation
import Testing
@testable import ChipmunkApp

private final class PlanningProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, request.value(forHTTPHeaderField: "Authorization") == nil else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return
        }
        let body: String
        if request.httpMethod == "GET", url.path == "/v1/models" {
            body = #"{"data":[{"id":"planner"}]}"#
        } else if request.httpMethod == "POST", url.path == "/v1/chat/completions" {
            let stream = request.httpBody.map(InputStream.init(data:)) ?? request.httpBodyStream
            stream?.open()
            defer { stream?.close() }
            let object = stream.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let messages = object?["messages"] as? [[String: String]] ?? []
            let prompt = messages.last?["content"] ?? ""
            let reply: String
            if prompt.contains("Call 1 of 3"), prompt.contains("INITIAL_SOURCE"), !prompt.contains("ADDITIONAL_SOURCE") {
                reply = #"{"kind":"read","files":[2],"reason":"Inspect the implementation"}"#
            } else if prompt.contains("Call 2 of 3"), prompt.contains("INITIAL_SOURCE"), prompt.contains("ADDITIONAL_SOURCE") {
                reply = #"{"kind":"plan","summary":"Change the implementation","steps":[{"title":"Implement","description":"Review both sources","evidence":[1,2]}],"checks":["Run focused test"],"risks":["Other files not inspected"]}"#
            } else {
                client?.urlProtocol(self, didFailWithError: URLError(.cannotDecodeContentData)); return
            }
            let payload: [String: Any] = ["choices": [["delta": ["content": reply]]]]
            guard let data = try? JSONSerialization.data(withJSONObject: payload), let json = String(data: data, encoding: .utf8) else {
                client?.urlProtocol(self, didFailWithError: URLError(.cannotDecodeContentData)); return
            }
            body = "data: " + json + "\n\ndata: {\"choices\":[{\"delta\":{},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n"
        } else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL)); return
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor struct ProjectCodePlanTests {
    private func setup(_ fixture: ScratchProject) throws -> (ProjectCodePlanRequest, ProjectIndex) {
        try fixture.write("a.py", "INITIAL_SOURCE\n")
        try fixture.write("b.py", "ADDITIONAL_SOURCE\n")
        try fixture.write("c.py", "DECLINED_SOURCE\n")
        let root = try ProjectFolderScope(fixture.url)
        let index = ProjectIndex(root: root, entries: ["a.py", "b.py", "c.py"].map { ProjectEntry(id: $0) })
        let request = try ProjectCodePlanRequest(goal: "Plan a bounded fix", candidates: ["a.py","b.py","c.py"], initial: ["a.py"], index: index)
        return (request, index)
    }

    @Test func readsOnlyAfterExplicitPreviewAndRejectsDeclinedRepeat() async throws {
        let fixture = ScratchProject()
        defer { fixture.cleanup() }
        let (request, index) = try setup(fixture)
        let session = ProjectCodePlanningSession(request: request, modelName: "planner")
        var calls = 0
        await session.submit(stillCurrent: { true }) { _, prompt in
            calls += 1
            #expect(prompt.contains("b.py [path only]"))
            #expect(!prompt.contains("ADDITIONAL_SOURCE"))
            return #"{"kind":"read","files":[2],"reason":"More evidence"}"#
        }
        #expect(session.phase == .needsRead && session.pending.isEmpty && session.supplied.count == 1)
        // This changed source is visible only after an explicit local preview.
        try fixture.write("b.py", "UPDATED_ADDITIONAL_SOURCE\n")
        session.prepareRequested(index: index)
        #expect(session.phase == .reviewRead && session.pending.first?.file.text == "UPDATED_ADDITIONAL_SOURCE\n")
        #expect(calls == 1)
        session.declineRequested()
        #expect(session.phase == .ready && session.pending.isEmpty && session.denied == [2])
        await session.submit(stillCurrent: { true }) { _, prompt in
            calls += 1
            #expect(prompt.contains("b.py [read declined]") && !prompt.contains("UPDATED_ADDITIONAL_SOURCE"))
            return #"{"kind":"read","files":[2],"reason":"Try again"}"#
        }
        #expect(session.phase == .stopped && calls == 2 && session.finalPlan == nil)
    }

    @Test func strictSchemaAndEvidenceScopeRejectUnknownPathsCommandsAndOutOfRangeIDs() throws {
        let fixture = ScratchProject()
        defer { fixture.cleanup() }
        let (request, index) = try setup(fixture)
        for invalid in [
            #"{"kind":"read","files":[0],"reason":"invalid"}"#,
            #"{"kind":"read","files":[-9223372036854775808],"reason":"invalid"}"#,
            #"{"kind":"read","files":[4],"reason":"invalid"}"#,
            #"{"kind":"read","files":[2,2],"reason":"invalid"}"#,
            #"{"kind":"read","files":["b.py"],"reason":"invalid"}"#,
            #"{"kind":"read","files":[2],"reason":"invalid","command":"ls"}"#,
            #"{"kind":"plan","summary":"claim","steps":[{"title":"Step","description":"bad","evidence":[2]}],"checks":["test"],"risks":[]}"#,
            #"{"kind":"plan","summary":"claim","steps":[{"title":"Step","description":"bad","evidence":[1],"write":true}],"checks":["test"],"risks":[]}"#
        ] {
            #expect(throws: ProjectProblem.self) {
                try ProjectCodePlanReply.decode(invalid, request: request, supplied: [1], denied: [], allowRead: true)
            }
        }
        #expect(throws: ProjectProblem.self) {
            try request.readRequested([Int.min], existing: request.initial, index: index)
        }
        #expect(throws: ProjectProblem.self) {
            try ProjectCodePlanReply.decode(#"{"kind":"read","files":[2],"reason":"invalid"}"#,
                                            request: request, supplied: [1], denied: [], allowRead: false)
        }
    }

    @Test func staleSourcesStopBeforeDispatchAndDuringReplyWithoutFurtherReads() async throws {
        let fixture = ScratchProject()
        defer { fixture.cleanup() }
        let (request, _) = try setup(fixture)
        let stale = ProjectCodePlanningSession(request: request, modelName: "planner")
        try fixture.write("a.py", "CHANGED\n")
        await stale.submit(stillCurrent: { true }) { _, _ in
            Issue.record("A stale source must not be disclosed")
            return ""
        }
        #expect(stale.calls == 0 && stale.phase == .stopped)
        let (fresh, _) = try setup(fixture)
        let running = ProjectCodePlanningSession(request: fresh, modelName: "planner")
        await running.submit(stillCurrent: { true }) { _, _ in
            try fixture.write("a.py", "CHANGED_DURING_CALL\n")
            return #"{"kind":"read","files":[2],"reason":"More evidence"}"#
        }
        #expect(running.calls == 1 && running.phase == .stopped && running.pending.isEmpty && running.read == nil)
    }

    @Test func actualModelRouteMetersEachExplicitApprovalAndSavesCitedPlan() async throws {
        let fixture = ScratchProject()
        let storage = ScratchProject()
        defer { fixture.cleanup(); storage.cleanup() }
        let (request, index) = try setup(fixture)
        try storage.write("fixture.txt", "")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PlanningProtocol.self]
        let transport = URLSession(configuration: config)
        defer { transport.invalidateAndCancel() }
        let model = ChatViewModel(store: SessionStore(directory: storage.url.appendingPathComponent("sessions")),
                                  workspaceDirectory: storage.url.appendingPathComponent("workspace"), autoLoad: false)
        await model.applyEndpoint(LocalAPIEndpoint("http://localhost:1234/v1"), session: transport)
        let session = ProjectCodePlanningSession(request: request, modelName: model.selectedModel)
        let starting = model.usage.snapshot().day.requests
        func approveCall() async throws {
            #expect(model.runWorkspaceTask(for: .code) { client in
                await session.submit(stillCurrent: { true }) { instructions, prompt in
                    try await WorkspaceReply.stream(client: client, model: model.selectedModel, instructions: instructions,
                        messages: [ChatMessage(position: 1, role: .user, content: prompt, state: .complete)]) { _ in }
                }
            })
            for _ in 0..<500 where model.isGenerating { try await Task.sleep(nanoseconds: 5_000_000) }
            try #require(!model.isGenerating)
        }
        try await approveCall()
        #expect(session.phase == .needsRead)
        #expect(model.usage.snapshot().day.requests - starting == 1)
        session.prepareRequested(index: index)
        #expect(session.phase == .reviewRead)
        #expect(model.usage.snapshot().day.requests - starting == 1)
        try await approveCall()
        #expect(session.phase == .complete)
        #expect(model.usage.snapshot().day.requests - starting == 2)
        let plan = try #require(session.report())
        #expect(plan.contains("File 1: a.py") && plan.contains("File 2: b.py"))
        #expect(!plan.contains("DECLINED_SOURCE") && plan.contains("not executed"))
        #expect(model.artifacts.create(title: "Implementation plan", body: plan) != nil)
        #expect(!model.artifacts.unsaved)
        #expect(try request.root.read("a.py").text == "INITIAL_SOURCE\n")
    }

    @Test func handoffRequiresCompletedPlanCurrentExactEvidenceAndFreshGuidedSetup() async throws {
        let fixture = ScratchProject()
        defer { fixture.cleanup() }
        let (request, index) = try setup(fixture)
        let session = ProjectCodePlanningSession(request: request, modelName: "planner")
        #expect(throws: ProjectProblem.self) {
            try session.handoff(goal: "Fix", files: [1], index: index)
        }
        await session.submit(stillCurrent: { true }) { _, _ in
            #"{"kind":"plan","summary":"Change source","steps":[{"title":"Implement","description":"Update initial source","evidence":[1]}],"checks":["Run focused test"],"risks":[]}"#
        }
        #expect(session.phase == .complete && session.suggestedImplementationGoal.contains("Update initial source"))
        #expect(throws: ProjectProblem.self) {
            try session.handoff(goal: "Fix", files: [2], index: index)
        }
        let handoff = try session.handoff(goal: "Owner-reviewed goal", files: [1], index: index)
        #expect(handoff.goal == "Owner-reviewed goal" && handoff.names == ["a.py"])
        try handoff.validate(in: index)
        let next = try CodingWorkflowDraft(goal: handoff.goal, names: handoff.names, index: index, runner: .python, filter: "test_main")
        #expect(next.selection.question == handoff.goal && next.selection.files.map(\.id) == ["a.py"])
        #expect(try request.root.read("a.py").text == "INITIAL_SOURCE\n")
        try fixture.write("a.py", "changed after plan")
        #expect(throws: ProjectProblem.self) { try handoff.validate(in: index) }
        #expect(throws: ProjectProblem.self) {
            try session.handoff(goal: "Fix", files: [1], index: index)
        }
    }

}
