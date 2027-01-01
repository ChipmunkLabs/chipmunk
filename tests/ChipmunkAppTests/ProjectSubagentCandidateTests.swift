import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

/// Synthetic transport emits known, independent patch alternatives. No
/// credentials or real endpoint are contacted. The selected fixture repair
/// is subsequently approved and actually executed by the app's batch tool.
private final class CandidateFixtureProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url = request.url, request.value(forHTTPHeaderField: "Authorization") == nil else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        if request.httpMethod == "GET", url.path == "/v1/models" {
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(#"{"data":[{"id":"candidate-fixture"}]}"#.utf8))
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        guard request.httpMethod == "POST", url.path == "/v1/chat/completions",
              let stream = request.httpBody.map(InputStream.init(data:)) ?? request.httpBodyStream else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL)); return
        }
        stream.open(); defer { stream.close() }
        let object = (try? JSONSerialization.jsonObject(with: stream)) as? [String: Any]
        let messages = object?["messages"] as? [[String: String]] ?? []
        let system = messages.first?["content"] ?? ""
        let candidate: String
        if system.contains("independent Security reviewer") {
            candidate = #"[{"number":1,"old":"INVALID_UNSEEN_ANCHOR","new":"not allowed"}]"#
        } else if system.contains("independent Investigator") {
            candidate = #"[{"number":1,"old":"return x + x + 1","new":"return x + x"},{"number":2,"old":"return x + y + 1","new":"return x + y"}]"#
        } else {
            candidate = #"[{"number":1,"old":"return x + x + 1","new":"return x * 2"}]"#
        }
        let data = try! JSONSerialization.data(withJSONObject: ["choices": [["delta": ["content": candidate]]]])
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("data: ".utf8) + data + Data("\n\ndata: {\"choices\":[{\"delta\":{},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor
struct ProjectSubagentCandidateTests {
    private func fixture(_ f: ScratchProject) throws {
        try f.write("a.py", "def double(x):\n    return x + x + 1\n")
        try f.write("b.py", "def add(x, y):\n    return x + y + 1\n")
        try f.write("context.txt", "Arithmetic requirements")
        try f.write("test_math.py", """
            import unittest
            from a import double
            from b import add
            class MathTests(unittest.TestCase):
                def test_double(self):
                    self.assertEqual(double(2), 4)
                def test_add(self):
                    self.assertEqual(add(2, 3), 5)
            """)
    }

    @Test func independentMixedCandidatesNoAutomaticWritesThenExactBatchApprovalPassesRealTests() async throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        try fixture(f)
        let storage = f.parent.appendingPathComponent("workspace")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CandidateFixtureProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let model = ChatViewModel(store: SessionStore(directory: storage.appendingPathComponent("sessions")),
                                  workspaceDirectory: storage, autoLoad: false)
        await model.applyEndpoint(LocalAPIEndpoint("http://127.0.0.1:1234/v1"), session: session)
        model.coding.open(f.url)
        for _ in 0..<100 where model.coding.index == nil { try await Task.sleep(for: .milliseconds(10)) }
        let index = try #require(model.coding.index)
        let root = index.root
        let check = ProjectProcess(executable: "/usr/bin/python3", arguments: ["-m", "unittest", "discover"], directory: root.url, projectScope: root)
        #expect(try await check.run().status != 0)
        let request = try ProjectQuestion(question: "Correct both arithmetic functions.",
                                          names: ["a.py", "b.py", "context.txt"], index: index)
        #expect(request.files.map(\.id) == ["a.py", "b.py", "context.txt"])
        let plan = try ProjectSubagentPlan(request: request, workers: [.security, .investigator, .tester],
                                           synthesizes: false, execution: .two, format: .patchCandidates)
        let scope = ProjectSubagentScope(root: root, endpoint: try #require(model.endpoint))
        let history = ProjectSubagentHistory(directory: storage.appendingPathComponent("candidate-history"))
        let review = ProjectSubagentReview(plan: plan, modelName: model.selectedModel, history: history, scope: scope)
        let count = model.usage.snapshot().day.requests
        #expect(model.runWorkspaceTask(for: .code) { client in
            await review.run(stillCurrent: { true }, send: { instructions, prompt, receive in
                try await WorkspaceReply.stream(client: client, model: model.selectedModel, instructions: instructions,
                    messages: [ChatMessage(position: 1, role: .user, content: prompt, state: .complete)], receive: receive)
            })
        })
        for _ in 0..<500 where model.isGenerating { try await Task.sleep(for: .milliseconds(5)) }
        try #require(!model.isGenerating)
        #expect(model.usage.snapshot().day.requests == count + 3)
        #expect(review.results.map(\.state) == [.failed, .complete, .complete])
        #expect(review.results[0].candidate?.accepted == false)
        #expect(review.results[1].candidate?.changes.count == 2 && review.results[2].candidate?.changes.count == 1)
        #expect(review.historySaved)
        #expect(try root.read("a.py").text.contains("x + x + 1"))
        #expect(try root.read("b.py").text.contains("x + y + 1"))
        let record = try #require(history.reports(in: scope).first)
        #expect(record.report.contains("Rejected candidate") && record.report.contains("no edits were applied"))
        let context = try ProjectSubagentCandidateContext(record: record, scope: scope, index: index)
        #expect(context.candidates.count == 2)
        let alternative = try #require(context.candidates.first(where: { $0.title == "Test strategist" }))
        let selected = try #require(context.candidates.first(where: { $0.title == "Investigator" }))
        #expect(alternative.edits[0].replacement.contains("x * 2"))
        #expect(selected.edits[0].replacement.contains("x + x\n"))
        let batch = try context.batch(selected.id, in: index, currentScope: scope, session: model.current?.id)
        #expect(Set(batch.sources.map(\.id)) == ["a.py", "b.py", "context.txt"])
        await #expect(throws: ProjectProblem.self) { try await model.projectActions.applyBatch(batch, reviewed: ["a.py"], model: model) }
        #expect(try root.read("a.py").text.contains("x + x + 1"))
        let outcome = try await model.projectActions.applyBatch(batch, reviewed: ["a.py", "b.py"], model: model)
        #expect(outcome == .applied(["a.py", "b.py"]))
        #expect(try root.read("a.py").text.contains("x + x\n"))
        #expect(try root.read("b.py").text.contains("x + y\n"))
        #expect(try root.read("context.txt").text == "Arithmetic requirements")
        let passed = try await check.run()
        #expect(passed.status == 0 && passed.text.contains("Ran 2 tests"))
        await #expect(throws: ProjectProblem.self) { try await model.projectActions.applyBatch(batch, reviewed: ["a.py", "b.py"], model: model) }
        #expect(throws: ProjectProblem.self) { _ = try context.recheck(selected.id, in: index, currentScope: scope) }
    }

    @Test func candidateReceiptRejectsForgedAnchorsAndStaleUnchangedReference() async throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        try fixture(f)
        let root = try ProjectFolderScope(f.url)
        let index = ProjectIndex(root: root, entries: ["a.py", "b.py", "context.txt"].map { .init(id: $0) })
        let request = try ProjectQuestion(question: "Fix arithmetic", names: ["a.py", "b.py", "context.txt"], index: index)
        let valid = #"[{"number":1,"old":"return x + x + 1","new":"return x + x"},{"number":2,"old":"return x + y + 1","new":"return x + y"}]"#
        let packet = ProjectSubagentCandidatePacket.evaluate(valid, files: request.files)
        #expect(packet.accepted)
        for invalid in [
            #"[{"number":99,"old":"return x + x + 1","new":"bad"}]"#,
            #"[{"number":1,"old":"return x","new":"bad"},{"number":1,"old":"return x + x + 1","new":"overlap"}]"#,
            #"[{"number":1,"old":"return x + x + 1","new":"return x + x + 1"}]"#
        ] {
            #expect(!ProjectSubagentCandidatePacket.evaluate(invalid, files: request.files).accepted)
            #expect(throws: ProjectProblem.self) { _ = try packet.recheckedEdits(raw: invalid, files: request.files) }
        }
        #expect(throws: ProjectProblem.self) {
            _ = try ProjectSubagentPlan(request: request, workers: [.reviewer, .maintainer], synthesizes: true, format: .patchCandidates)
        }
        let plan = try ProjectSubagentPlan(request: request, workers: [.reviewer, .maintainer], synthesizes: false, format: .patchCandidates)
        let scope = ProjectSubagentScope(root: root, endpoint: .onDevice)
        let history = ProjectSubagentHistory(directory: f.parent.appendingPathComponent("history"))
        let review = ProjectSubagentReview(plan: plan, modelName: "Fixture", history: history, scope: scope)
        await review.run(stillCurrent: { true }, send: { _, _, receive in receive(valid); return valid })
        let record = try #require(history.reports(in: scope).first)
        let context = try ProjectSubagentCandidateContext(record: record, scope: scope, index: index)
        let selected = try #require(context.candidates.first)
        let batch = try context.batch(selected.id, in: index, currentScope: scope, session: nil)
        try f.write("context.txt", "Updated requirement")
        #expect(throws: ProjectProblem.self) { _ = try context.recheck(selected.id, in: index, currentScope: scope) }
        #expect(throws: ProjectProblem.self) { _ = try ProjectSubagentCandidateContext(record: record, scope: scope, index: index) }
        guard case .notApplied = batch.apply() else {
            Issue.record("Changed original reference must block the reviewed batch"); return
        }
        #expect(try root.read("a.py").text.contains("x + x + 1"))
        #expect(try root.read("b.py").text.contains("x + y + 1"))
        #expect(try root.read("context.txt").text == "Updated requirement")
    }
}
