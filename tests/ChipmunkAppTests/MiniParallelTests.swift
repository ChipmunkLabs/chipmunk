import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

/// A delayed synthetic HTTP fixture ensures two actual URLSession requests
/// overlap. It records only the invented prompt and model from this test.
private final class ParallelRecorder: @unchecked Sendable {
    struct Call {
        let id: UUID
        let system: String
        let prompt: String
        let activeWhenStarted: Int
    }
    private let lock = NSLock()
    private var _calls: [Call] = []
    private var _active = Set<UUID>()
    private var _peak = 0
    private var _failSage = false

    func begin(system: String, prompt: String) -> UUID {
        lock.lock(); defer { lock.unlock() }
        let id = UUID()
        _active.insert(id); _peak = max(_peak, _active.count)
        _calls.append(.init(id: id, system: system, prompt: prompt, activeWhenStarted: _active.count))
        return id
    }
    func end(_ id: UUID) {
        lock.lock(); defer { lock.unlock() }
        _active.remove(id)
    }
    var calls: [Call] { lock.lock(); defer { lock.unlock() }; return _calls }
    var peak: Int { lock.lock(); defer { lock.unlock() }; return _peak }
    var failSage: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _failSage }
        set { lock.lock(); defer { lock.unlock() }; _failSage = newValue }
    }
}

private final class ParallelFixtureProtocol: URLProtocol {
    private static let registrationLock = NSLock()
    private static var recorders: [Int: ParallelRecorder] = [:]
    static func register(_ recorder: ParallelRecorder, at port: Int) {
        registrationLock.lock(); defer { registrationLock.unlock() }; recorders[port] = recorder
    }
    static func deregister(_ port: Int) {
        registrationLock.lock(); defer { registrationLock.unlock() }; recorders.removeValue(forKey: port)
    }
    private static func recorder(for port: Int) -> ParallelRecorder? {
        registrationLock.lock(); defer { registrationLock.unlock() }; return recorders[port]
    }
    private let stateLock = NSLock()
    private var canceled = false
    private var claim: (ParallelRecorder, UUID)?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let port = url.port, let recorder = Self.recorder(for: port),
              request.value(forHTTPHeaderField: "Authorization") == nil else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return
        }
        if request.httpMethod == "GET", url.path == "/v1/models" {
            respond(#"{"data":[{"id":"fixture-one"},{"id":"fixture-two"}]}"#, url: url)
            return
        }
        guard request.httpMethod == "POST", url.path == "/v1/chat/completions",
              let stream = request.httpBody.map(InputStream.init(data:)) ?? request.httpBodyStream else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return
        }
        stream.open()
        let object = (try? JSONSerialization.jsonObject(with: stream)) as? [String: Any]
        stream.close()
        let messages = object?["messages"] as? [[String: String]] ?? []
        let system = messages.first?["content"] ?? ""
        let prompt = messages.last?["content"] ?? ""
        let id = recorder.begin(system: system, prompt: prompt)
        stateLock.lock()
        if canceled { stateLock.unlock(); recorder.end(id); return }
        claim = (recorder, id); stateLock.unlock()
        let scout = system.contains("You are Scout")
        let sage = system.contains("You are Sage")
        let answer: String = scout ? "scout-answer" : sage ? "sage-answer" :
            (prompt.contains("scout-answer") && prompt.contains("sage-answer") ? "synthesis-both" : "synthesis-missing")
        let failure = sage && recorder.failSage
        DispatchQueue.global().asyncAfter(deadline: .now() + (scout ? 0.15 : 0.10)) { [weak self] in
            guard let self else { recorder.end(id); return }
            self.stateLock.lock()
            if self.canceled || self.claim == nil { self.stateLock.unlock(); return }
            self.claim = nil
            self.stateLock.unlock()
            recorder.end(id)
            let finish = failure ? "" : #"data: {"choices":[{"delta":{},"finish_reason":"stop"}]}"#
            self.respond("""
                data: {"choices":[{"delta":{"content":"\(answer)"}}]}

                \(finish)

                data: [DONE]

                """, url: url)
        }
    }

    private func respond(_ text: String, url: URL) {
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(text.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {
        stateLock.lock(); canceled = true; let current = claim; claim = nil; stateLock.unlock()
        if let (recorder, id) = current { recorder.end(id) }
    }
}

@MainActor
private final class ParallelMiniFixture {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let recorder = ParallelRecorder()
    let session: URLSession
    let model: ChatViewModel
    let port: Int
    var endpoint: LocalAPIEndpoint { LocalAPIEndpoint("http://127.0.0.1:\(port)/v1")! }

    init() async {
        port = Int.random(in: 20000...64000)
        ParallelFixtureProtocol.register(recorder, at: port)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ParallelFixtureProtocol.self]
        session = URLSession(configuration: configuration)
        model = ChatViewModel(store: SessionStore(directory: directory.appendingPathComponent("sessions")),
                              miniChipsDirectory: directory.appendingPathComponent("team"),
                              workspaceDirectory: directory.appendingPathComponent("workspace"),
                              autoLoad: false)
        await model.applyEndpoint(endpoint, session: session)
    }

    func finish() async throws {
        for _ in 0..<800 where model.isGenerating { try await Task.sleep(for: .milliseconds(5)) }
        try #require(!model.isGenerating)
    }
    func cleanup() {
        session.invalidateAndCancel()
        ParallelFixtureProtocol.deregister(port)
        try? FileManager.default.removeItem(at: directory)
    }
    func plan() throws -> MiniTaskPlan {
        let team = model.miniChips
        let relay = MiniChip(name: "Relay", role: "Synthesis", modelID: "fixture-two")
        try team.save(relay)
        return MiniTaskPlan(contributors: team.members.prefix(2).map(\.id), synthesizer: relay.id, execution: .two)
    }
}

@Suite(.serialized) @MainActor
struct MiniParallelTests {
    @Test func actualTwoRequestsOverlapWithoutCrossContextAndSynthesisWaits() async throws {
        let f = await ParallelMiniFixture()
        defer { f.cleanup() }
        let team = f.model.miniChips
        let plan = try f.plan()
        #expect(plan.parallelLimit == 2)
        try team.configurePlan(plan)
        team.draft = "review synthetic plan"
        try team.send(using: f.model, useStructuredPlan: true, reviewedInitial: team.prepareInitialReview(using: f.model))
        try await f.finish()
        let result = try #require(team.assignments.last)
        #expect(f.recorder.peak == 2)
        #expect(f.recorder.calls.count == 3)
        let scout = try #require(f.recorder.calls.first { $0.system.contains("You are Scout") })
        let sage = try #require(f.recorder.calls.first { $0.system.contains("You are Sage") })
        let synthesis = try #require(f.recorder.calls.last)
        #expect(!scout.prompt.contains("sage-answer") && !sage.prompt.contains("scout-answer"))
        #expect(synthesis.system.contains("You are Relay") && synthesis.activeWhenStarted == 1)
        #expect(synthesis.prompt.contains("scout-answer") && synthesis.prompt.contains("sage-answer"))
        #expect(result.turns.map(\.text) == ["scout-answer", "sage-answer", "synthesis-both"])
        #expect(result.turns.allSatisfy { $0.state == .complete })
        #expect(result.executionRouteDigest == MiniTaskPlan.routeDigest(f.endpoint.url.absoluteString))
        #expect(f.model.usage.snapshot().day.completed == 3)
        let saved = MiniChips(directory: f.directory.appendingPathComponent("team"))
        #expect(saved.assignments.last?.turns.map(\.text) == result.turns.map(\.text))
    }

    @Test func failedContributorStopsSynthesisAndExactRetryKeepsCompletedAnswer() async throws {
        let f = await ParallelMiniFixture()
        defer { f.cleanup() }
        let team = f.model.miniChips
        let plan = try f.plan()
        f.recorder.failSage = true
        try team.configurePlan(plan); team.draft = "review"
        try team.send(using: f.model, useStructuredPlan: true, reviewedInitial: team.prepareInitialReview(using: f.model))
        try await f.finish()
        let stopped = try #require(team.assignments.last)
        #expect(stopped.turns.map(\.state) == [.complete, .failed, .stopped])
        #expect(f.recorder.calls.count == 2)
        let otherPort = f.port == 64000 ? f.port - 1 : f.port + 1
        ParallelFixtureProtocol.register(f.recorder, at: otherPort)
        defer { ParallelFixtureProtocol.deregister(otherPort) }
        await f.model.applyEndpoint(LocalAPIEndpoint("http://127.0.0.1:\(otherPort)/v1"), session: f.session)
        #expect(throws: MiniChipIssue.self) { _ = try team.prepareRetry(using: f.model) }
        #expect(f.recorder.calls.count == 2)
        await f.model.applyEndpoint(f.endpoint, session: f.session)
        f.recorder.failSage = false
        try team.send(using: f.model, retry: true, reviewedRetry: team.prepareRetry(using: f.model))
        try await f.finish()
        let result = try #require(team.assignments.last)
        #expect(result.turns.map(\.state) == [.complete, .complete, .complete])
        #expect(result.turns[0].id == stopped.turns[0].id && result.turns[0].text == stopped.turns[0].text)
        #expect(f.recorder.calls.count == 4)
        #expect(result.turns.last?.text == "synthesis-both")
    }

    @Test func pauseAfterBatchPreservesBothCompletedAnswersWithoutSynthesis() async throws {
        let f = await ParallelMiniFixture()
        defer { f.cleanup() }
        let team = f.model.miniChips
        let plan = try f.plan()
        try team.configurePlan(plan); team.draft = "review"
        try team.send(using: f.model, useStructuredPlan: true, reviewedInitial: team.prepareInitialReview(using: f.model))
        for _ in 0..<100 where team.activeTurns.count != 2 { try await Task.sleep(for: .milliseconds(2)) }
        try #require(team.activeTurns.count == 2)
        team.pauseAfterTurn = true
        try await f.finish()
        let result = try #require(team.assignments.last)
        #expect(result.turns.map(\.state) == [.complete, .complete, .stopped])
        #expect(f.recorder.calls.count == 2)
        try team.send(using: f.model, retry: true, reviewedRetry: team.prepareRetry(using: f.model))
        try await f.finish()
        #expect(team.assignments.last?.turns.last?.text == "synthesis-both")
        #expect(f.recorder.calls.count == 3)
    }
}
