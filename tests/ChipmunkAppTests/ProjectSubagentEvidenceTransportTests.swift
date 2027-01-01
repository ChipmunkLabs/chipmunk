import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

/// Synthetic OpenAI-compatible URLSession transport. This exercises the
/// real client's request isolation, streaming parsing and usage receipts,
/// without contacting a real model server or using credentials.
private final class EvidenceTransportRecorder: @unchecked Sendable {
    struct Call {
        let system: String
        let prompt: String
    }
    private let lock = NSLock()
    private var saved: [Call] = []
    private var testerCount = 0
    let lateBlockerFixture: Bool
    init(lateBlockerFixture: Bool = false) { self.lateBlockerFixture = lateBlockerFixture }
    var calls: [Call] { lock.lock(); defer { lock.unlock() }; return saved }

    func response(system: String, prompt: String) -> String {
        lock.lock(); defer { lock.unlock() }
        saved.append(.init(system: system, prompt: prompt))
        if system.contains("Synthesize") { return "SYNTHESIS_COMPLETE" }
        if lateBlockerFixture {
            let reviewer = system.contains("independent Code reviewer")
            let role = reviewer ? "REVIEWER" : "TESTER"
            let findings: [[String: Any]] = (1...5).map { index in
                let blocker = index == 5
                return ["file": 1, "quote": "let marker\(index) = \(index)",
                        "priority": blocker ? "blocker" : "suggestion",
                        "title": blocker ? "LATE_\(role)_BLOCKER" : "LOW_\(role)_\(index)",
                        "detail": blocker ? "Critical boundary behavior must be checked before any proposed repair." : String(repeating: "low priority context ", count: 48),
                        "check": blocker ? "Run an actual named boundary check." : "Optional review"]
            }
            return String(decoding: try! JSONSerialization.data(withJSONObject: ["summary": "Only synthesize selected evidence.", "findings": findings]), as: UTF8.self)
        }
        if system.contains("independent Test strategist") {
            testerCount += 1
            if testerCount == 1 { return "MALFORMED_DO_NOT_REPLAY" }
        }
        let role = system.contains("independent Code reviewer") ? "reviewer" : "tester"
        let object: [String: Any] = ["summary": "\(role) report", "findings": [[
            "file": 1, "quote": "let visibleConstant = 7", "priority": "concern", "title": "\(role) finding",
            "detail": "Inspect the constant", "check": "Add a focused regression test"
        ]]]
        return String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)
    }
}

private final class EvidenceTransportProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var fixtures: [Int: EvidenceTransportRecorder] = [:]
    static func register(_ recorder: EvidenceTransportRecorder, at port: Int) {
        lock.lock(); defer { lock.unlock() }; fixtures[port] = recorder
    }
    static func remove(_ port: Int) {
        lock.lock(); defer { lock.unlock() }; fixtures.removeValue(forKey: port)
    }
    private static func fixture(at port: Int) -> EvidenceTransportRecorder? {
        lock.lock(); defer { lock.unlock() }; return fixtures[port]
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, url.host == "127.0.0.1", let port = url.port,
              let recorder = Self.fixture(at: port), request.value(forHTTPHeaderField: "Authorization") == nil else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        if request.httpMethod == "GET", url.path == "/v1/models" {
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(#"{"data":[{"id":"evidence-fixture"}]}"#.utf8))
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        guard request.httpMethod == "POST", url.path == "/v1/chat/completions",
              let stream = request.httpBody.map(InputStream.init(data:)) ?? request.httpBodyStream else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return
        }
        stream.open(); defer { stream.close() }
        let object = (try? JSONSerialization.jsonObject(with: stream)) as? [String: Any]
        let messages = object?["messages"] as? [[String: String]] ?? []
        let reply = recorder.response(system: messages.first?["content"] ?? "", prompt: messages.last?["content"] ?? "")
        let midpoint = reply.index(reply.startIndex, offsetBy: reply.count / 2)
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        for chunk in [String(reply[..<midpoint]), String(reply[midpoint...])] {
            let data = try! JSONSerialization.data(withJSONObject: ["choices": [["delta": ["content": chunk]]]])
            client?.urlProtocol(self, didLoad: Data("data: ".utf8) + data + Data("\n\n".utf8))
        }
        client?.urlProtocol(self, didLoad: Data("data: {\"choices\":[{\"delta\":{},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor
struct ProjectSubagentEvidenceTransportTests {
    @Test func actualClientContinuationMetersOnlyNewRequestsAndFreshGuidedHandoffIsLocal() async throws {
        let project = ScratchProject()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { project.cleanup(); try? FileManager.default.removeItem(at: directory) }
        try project.write("Source.swift", "let visibleConstant = 7\nlet PRIVATE_ONLY_MARKER = 8\n")
        let root = try ProjectFolderScope(project.url)
        let index = ProjectIndex(root: root, entries: [ProjectEntry(id: "Source.swift")])
        let request = try ProjectQuestion(question: "Review the visible constant.", names: ["Source.swift"], index: index)
        let plan = try ProjectSubagentPlan(request: request, workers: [.reviewer, .tester], synthesizes: true, format: .sourceLocated)
        let port = Int.random(in: 24000...64000)
        let recorder = EvidenceTransportRecorder()
        EvidenceTransportProtocol.register(recorder, at: port)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [EvidenceTransportProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel(); EvidenceTransportProtocol.remove(port) }
        let model = ChatViewModel(store: SessionStore(directory: directory.appendingPathComponent("chats")),
            miniChipsDirectory: directory.appendingPathComponent("team"),
            workspaceDirectory: directory.appendingPathComponent("workspace"), autoLoad: false)
        let endpoint = try #require(LocalAPIEndpoint("http://127.0.0.1:\(port)/v1"))
        await model.applyEndpoint(endpoint, session: session)
        try #require(model.selectedModel == "evidence-fixture")
        let scope = ProjectSubagentScope(root: root, endpoint: endpoint)
        let history = model.subagentHistory
        let started = model.usage.snapshot().day.requests
        func run(_ review: ProjectSubagentReview) async throws {
            #expect(model.runWorkspaceTask(for: .code) { client in
                await review.run(stillCurrent: { model.endpoint == endpoint && model.selectedModel == "evidence-fixture" },
                    send: { instructions, prompt, receive in
                        try await WorkspaceReply.stream(client: client, model: model.selectedModel, instructions: instructions,
                            messages: [ChatMessage(position: 1, role: .user, content: prompt, state: .complete)], receive: receive)
                    }, cancelActive: { model.stopWorkspaceTask(for: .code) })
            })
            for _ in 0..<500 where model.isGenerating { try await Task.sleep(for: .milliseconds(10)) }
            try #require(!model.isGenerating)
        }
        let initial = ProjectSubagentReview(plan: plan, modelName: model.selectedModel, history: history, scope: scope)
        try await run(initial)
        #expect(initial.results.map(\.state) == [.complete, .failed, .skipped])
        #expect(recorder.calls.count == 2 && model.usage.snapshot().day.requests - started == 2)
        let prior = try #require(history.report(initial.id, in: scope))
        let continued = try ProjectSubagentPlan(continuing: prior, currentScope: scope, modelName: model.selectedModel, index: index)
        let next = ProjectSubagentReview(plan: continued, modelName: model.selectedModel, history: history, scope: scope)
        try await run(next)
        #expect(next.completedCount == 3 && next.historySaved)
        #expect(recorder.calls.count == 4 && model.usage.snapshot().day.requests - started == 4)
        #expect(recorder.calls[2].system.contains("independent Test strategist"))
        #expect(recorder.calls[3].system.contains("Synthesize"))
        #expect(recorder.calls[3].prompt.contains("reviewer finding") && recorder.calls[3].prompt.contains("tester finding"))
        #expect(!recorder.calls[3].prompt.contains("MALFORMED_DO_NOT_REPLAY") && !recorder.calls[3].prompt.contains("PRIVATE_ONLY_MARKER"))
        let child = try #require(history.report(next.id, in: scope))
        let context = try ProjectSubagentHandoffContext(record: child, scope: scope, index: index)
        #expect(context.findings.count == 2)
        let selected = Set([try #require(context.findings.first?.id)])
        let handoff = try context.handoff(goal: "Owner-edited objective", names: ["Source.swift"], selected: selected, index: index)
        #expect(handoff.goal == "Owner-edited objective" && handoff.names == ["Source.swift"])
        try handoff.validate(in: index)
        #expect(model.usage.snapshot().day.requests - started == 4)
        #expect(!model.projectActions.waiting && !model.projectActions.busy && !model.isGenerating)
        #expect(try root.read("Source.swift").sameVersion(as: request.files[0]))
    }

    @Test func actualTransportPrioritizesLateBlockersAndRecordsExplicitBoundedCoverage() async throws {
        let project = ScratchProject()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { project.cleanup(); try? FileManager.default.removeItem(at: directory) }
        try project.write("Source.swift", (1...5).map { "let marker\($0) = \($0)" }.joined(separator: "\n"))
        let root = try ProjectFolderScope(project.url)
        let index = ProjectIndex(root: root, entries: [ProjectEntry(id: "Source.swift")])
        let request = try ProjectQuestion(question: "Review boundary risks before optional cleanup.", names: ["Source.swift"], index: index)
        let plan = try ProjectSubagentPlan(request: request, workers: [.reviewer, .tester], synthesizes: true, format: .sourceLocated)
        let port = Int.random(in: 24000...64000)
        let recorder = EvidenceTransportRecorder(lateBlockerFixture: true)
        EvidenceTransportProtocol.register(recorder, at: port)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [EvidenceTransportProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel(); EvidenceTransportProtocol.remove(port) }
        let model = ChatViewModel(store: SessionStore(directory: directory.appendingPathComponent("chats")),
            miniChipsDirectory: directory.appendingPathComponent("team"),
            workspaceDirectory: directory.appendingPathComponent("workspace"), autoLoad: false)
        let endpoint = try #require(LocalAPIEndpoint("http://127.0.0.1:\(port)/v1"))
        await model.applyEndpoint(endpoint, session: session)
        try #require(model.selectedModel == "evidence-fixture")
        let scope = ProjectSubagentScope(root: root, endpoint: endpoint)
        let history = model.subagentHistory
        let review = ProjectSubagentReview(plan: plan, modelName: model.selectedModel, history: history, scope: scope)
        let started = model.usage.snapshot().day.requests
        #expect(model.runWorkspaceTask(for: .code) { client in
            await review.run(stillCurrent: { model.endpoint == endpoint && model.selectedModel == "evidence-fixture" },
                send: { instructions, prompt, receive in
                    try await WorkspaceReply.stream(client: client, model: model.selectedModel, instructions: instructions,
                        messages: [ChatMessage(position: 1, role: .user, content: prompt, state: .complete)], receive: receive)
                }, cancelActive: { model.stopWorkspaceTask(for: .code) })
        })
        for _ in 0..<800 where model.isGenerating { try await Task.sleep(for: .milliseconds(10)) }
        try #require(!model.isGenerating && review.completedCount == 3 && review.historySaved)
        #expect(recorder.calls.count == 3 && model.usage.snapshot().day.requests - started == 3)
        #expect(review.results[0].text.utf8.count > 2500 && review.results[1].text.utf8.count > 2500)
        let requestPrompt = try #require(recorder.calls.last?.prompt)
        let reviewerBlockerID = ProjectSubagentSynthesisEvidence.findingID(resultID: review.results[0].id, findingID: 5)
        let testerBlockerID = ProjectSubagentSynthesisEvidence.findingID(resultID: review.results[1].id, findingID: 5)
        #expect(requestPrompt.contains(reviewerBlockerID) && requestPrompt.contains(testerBlockerID))
        #expect(requestPrompt.contains("LATE_REVIEWER_BLOCKER") && requestPrompt.contains("LATE_TESTER_BLOCKER"))
        if let low = requestPrompt.range(of: "LOW_") {
            #expect(try #require(requestPrompt.range(of: "LATE_REVIEWER_BLOCKER")).lowerBound < low.lowerBound)
            #expect(try #require(requestPrompt.range(of: "LATE_TESTER_BLOCKER")).lowerBound < low.lowerBound)
        }
        let receipt = try #require(review.results.last?.synthesisReceipt)
        let blockers = try #require(receipt.coverage.first(where: { $0.priority == .blocker }))
        let suggestions = try #require(receipt.coverage.first(where: { $0.priority == .suggestion }))
        #expect(blockers.total == 2 && blockers.included == 2 && blockers.omitted == 0)
        #expect(suggestions.total == 8 && suggestions.omitted > 0)
        #expect(requestPrompt.contains(receipt.summary))
        let prepared = try ProjectSubagentSynthesisEvidence.prepare(completed: Array(review.results.dropLast()), paths: ["Source.swift"])
        #expect(requestPrompt.contains(prepared.quotedEvidence) && prepared.quotedEvidence.utf8.count <= 4096)
        #expect(receipt == prepared.receipt)
        let saved = try #require(history.report(review.id, in: scope))
        #expect(saved.valid && saved.report.contains(receipt.summary) && saved.report.contains(reviewerBlockerID))
        let reopened = ProjectSubagentHistory(directory: directory.appendingPathComponent("workspace"))
        #expect(reopened.report(saved.id, in: scope)?.results.last?.synthesisReceipt == receipt)
        var forged = saved
        forged.results[forged.results.count - 1].synthesisReceipt = .init(version: receipt.version, byteBudget: receipt.byteBudget,
            included: receipt.included, coverage: receipt.coverage, includedSummaries: receipt.includedSummaries,
            totalSummaries: receipt.totalSummaries, evidenceDigest: Data(repeating: 0, count: 32))
        #expect(!forged.valid)
        #expect(!model.projectActions.busy && !model.projectActions.waiting)
        #expect(try root.read("Source.swift").sameVersion(as: request.files[0]))
    }

}
