import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

private final class CodeParallelRecorder: @unchecked Sendable {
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
    var calls: [Call] { lock.lock(); defer { lock.unlock() }; return _calls }
    var peak: Int { lock.lock(); defer { lock.unlock() }; return _peak }
    var active: Int { lock.lock(); defer { lock.unlock() }; return _active.count }
    let failureRole: String?
    let delay: TimeInterval
    private let holdInitialWave: Bool
    private var initialWaveReleased = false
    private var pendingCompletions: [UUID: @Sendable () -> Void] = [:]
    init(failureRole: String? = nil, delay: TimeInterval = 0.14, holdInitialWave: Bool = false) {
        self.failureRole = failureRole; self.delay = delay; self.holdInitialWave = holdInitialWave
    }
    func begin(system: String, prompt: String) -> UUID {
        lock.lock(); defer { lock.unlock() }
        let id = UUID()
        _active.insert(id); _peak = max(_peak, _active.count)
        _calls.append(Call(id: id, system: system, prompt: prompt, activeWhenStarted: _active.count))
        return id
    }
    func end(_ id: UUID) {
        lock.lock(); defer { lock.unlock() }
        _active.remove(id); pendingCompletions[id] = nil
    }
    /// The overlap test needs to inspect actual in-flight requests while a
    /// heavily concurrent test runner may park its MainActor. Hold only the
    /// first three fixture completions behind an explicit observation gate.
    /// A serial or incomplete wave still cannot satisfy the active-count
    /// assertion and times out; no production dispatch behavior is altered.
    func afterInitialObservation(_ id: UUID, _ complete: @escaping @Sendable () -> Void) {
        lock.lock()
        if holdInitialWave, !initialWaveReleased,
           _active.contains(id), _calls.prefix(3).contains(where: { $0.id == id }) {
            pendingCompletions[id] = complete
            lock.unlock(); return
        }
        lock.unlock(); complete()
    }
    func releaseInitialWave() {
        lock.lock()
        initialWaveReleased = true
        let completions = Array(pendingCompletions.values)
        pendingCompletions.removeAll()
        lock.unlock()
        for complete in completions { complete() }
    }
}

private final class CodeParallelFixtureProtocol: URLProtocol {
    private static let registrationLock = NSLock()
    private static var recorders: [Int: CodeParallelRecorder] = [:]
    static func register(_ recorder: CodeParallelRecorder, port: Int) {
        registrationLock.lock(); defer { registrationLock.unlock() }; recorders[port] = recorder
    }
    static func deregister(_ port: Int) {
        registrationLock.lock(); defer { registrationLock.unlock() }; recorders.removeValue(forKey: port)
    }
    private static func recorder(_ port: Int) -> CodeParallelRecorder? {
        registrationLock.lock(); defer { registrationLock.unlock() }; return recorders[port]
    }

    private let stateLock = NSLock()
    private var cancelled = false
    private var claim: (CodeParallelRecorder, UUID)?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, let port = url.port, let recorder = Self.recorder(port),
              request.value(forHTTPHeaderField: "Authorization") == nil else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        if request.httpMethod == "GET", url.path == "/v1/models" {
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(#"{"data":[{"id":"code-fixture"}]}"#.utf8))
            client?.urlProtocolDidFinishLoading(self); return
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
        if cancelled { stateLock.unlock(); recorder.end(id); return }
        claim = (recorder, id)
        stateLock.unlock()
        let name = ProjectSubagentRole.allCases.first { system.contains("independent " + $0.rawValue) }?.rawValue ?? "Synthesis"
        let failure = name == recorder.failureRole
        let marker = "R-" + name
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.delta(marker))
        DispatchQueue.global().asyncAfter(deadline: .now() + recorder.delay) { [weak self] in
            recorder.afterInitialObservation(id) { [weak self] in
                guard let self else { recorder.end(id); return }
                self.stateLock.lock()
                if self.cancelled || self.claim == nil { self.stateLock.unlock(); return }
                self.claim = nil
                self.stateLock.unlock()
                recorder.end(id)
                let suffix = failure ? "" : "data: {\"choices\":[{\"delta\":{},\"finish_reason\":\"stop\"}]}\n\n"
                self.client?.urlProtocol(self, didLoad: Self.delta("-done") + Data((suffix + "data: [DONE]\n\n").utf8))
                self.client?.urlProtocolDidFinishLoading(self)
            }
        }
    }

    private static func delta(_ content: String) -> Data {
        let json = try! JSONSerialization.data(withJSONObject: ["choices": [["delta": ["content": content]]]])
        return Data("data: ".utf8) + json + Data("\n\n".utf8)
    }
    override func stopLoading() {
        stateLock.lock(); cancelled = true; let current = claim; claim = nil; stateLock.unlock()
        if let (recorder, id) = current { recorder.end(id) }
    }
}

@MainActor
private final class CodeParallelFixture {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let recorder: CodeParallelRecorder
    let session: URLSession
    let model: ChatViewModel
    let port: Int
    var endpoint: LocalAPIEndpoint { LocalAPIEndpoint("http://127.0.0.1:\(port)/v1")! }
    init(failureRole: String? = nil, delay: TimeInterval = 0.14, holdInitialWave: Bool = false) async {
        recorder = CodeParallelRecorder(failureRole: failureRole, delay: delay, holdInitialWave: holdInitialWave)
        port = Int.random(in: 20000...64000)
        CodeParallelFixtureProtocol.register(recorder, port: port)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CodeParallelFixtureProtocol.self]
        session = URLSession(configuration: configuration)
        model = ChatViewModel(store: SessionStore(directory: directory.appendingPathComponent("sessions")),
                              miniChipsDirectory: directory.appendingPathComponent("team"),
                              workspaceDirectory: directory.appendingPathComponent("workspace"), autoLoad: false)
        await model.applyEndpoint(endpoint, session: session)
    }
    func finish() async throws {
        for _ in 0..<800 where model.isGenerating { try await Task.sleep(nanoseconds: 5_000_000) }
        try #require(!model.isGenerating)
    }
    func cleanup() {
        session.invalidateAndCancel(); CodeParallelFixtureProtocol.deregister(port)
        try? FileManager.default.removeItem(at: directory)
    }
    func launch(_ review: ProjectSubagentReview) {
        #expect(model.runWorkspaceTask(for: .code) { client in
            await review.run(stillCurrent: { true }, send: { instructions, prompt, receive in
                try await WorkspaceReply.stream(client: client, model: self.model.selectedModel, instructions: instructions,
                    messages: [ChatMessage(position: 1, role: .user, content: prompt, state: .complete)], receive: receive)
            }, cancelActive: { self.model.stopWorkspaceTask(for: .code) })
        })
    }
}

@Suite(.serialized) @MainActor
struct ProjectSubagentParallelTests {
    private func request(_ project: ScratchProject) throws -> ProjectQuestion {
        try project.write("Source.swift", "let CODE_PLAN_SNAPSHOT = true")
        let root = try ProjectFolderScope(project.url)
        let index = ProjectIndex(root: root, entries: [ProjectEntry(id: "Source.swift")])
        return try ProjectQuestion(question: "Inspect source", names: ["Source.swift"], index: index)
    }

    @Test func actualThreeRequestsOverlapWithDurableRoleReceiptsAndSynthesisLast() async throws {
        let project = ScratchProject(), fixture = await CodeParallelFixture(holdInitialWave: true)
        defer { fixture.recorder.releaseInitialWave(); project.cleanup(); fixture.cleanup() }
        let source = try request(project)
        let plan = try ProjectSubagentPlan(request: source, workers: [.investigator, .reviewer, .tester, .security, .maintainer],
                                          synthesizes: true, execution: .three)
        let scope = ProjectSubagentScope(root: source.root, endpoint: fixture.endpoint)
        let history = fixture.model.subagentHistory
        let review = ProjectSubagentReview(plan: plan, modelName: fixture.model.selectedModel, history: history, scope: scope)
        fixture.launch(review)
        for _ in 0..<1000 where fixture.recorder.active < 3 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(fixture.recorder.active == 3)
        let claimed = try #require(history.reports(in: scope).first)
        #expect(claimed.phase == .working && claimed.execution == .three)
        #expect(claimed.results.filter { $0.state == .running }.count == 3)
        fixture.recorder.releaseInitialWave()
        try await fixture.finish()
        #expect(fixture.recorder.peak == 3 && fixture.recorder.calls.count == 6)
        let calls = fixture.recorder.calls
        #expect(calls.dropLast().allSatisfy { $0.prompt.contains("CODE_PLAN_SNAPSHOT") && !$0.prompt.contains("R-Investigator") })
        #expect(calls.last?.activeWhenStarted == 1 && calls.last?.prompt.contains("R-Investigator-done") == true)
        #expect(calls.last?.prompt.contains("R-Maintainer-done") == true)
        #expect(review.results.map(\.text) == ["R-Investigator-done","R-Code reviewer-done","R-Test strategist-done","R-Security reviewer-done","R-Maintainer-done","R-Synthesis-done"])
        #expect(review.completedCount == 6 && review.historySaved)
        #expect(fixture.model.usage.snapshot().day.requests == 6)
        let saved = try #require(history.report(review.id, in: scope))
        #expect(saved.phase == .finished && saved.report == review.report && saved.parallelLimit == 3)
        #expect(saved.results.allSatisfy { $0.state == .complete })
        #expect(try source.root.read("Source.swift").sameVersion(as: source.files[0]))
    }

    @Test func failedParallelWaveStopsAdditionalRolesAndSynthesis() async throws {
        let project = ScratchProject(), fixture = await CodeParallelFixture(failureRole: "Test strategist")
        defer { project.cleanup(); fixture.cleanup() }
        let source = try request(project)
        let plan = try ProjectSubagentPlan(request: source, workers: [.investigator, .tester, .security, .reviewer],
                                          synthesizes: true, execution: .two)
        let scope = ProjectSubagentScope(root: source.root, endpoint: fixture.endpoint)
        let review = ProjectSubagentReview(plan: plan, modelName: fixture.model.selectedModel, history: fixture.model.subagentHistory, scope: scope)
        fixture.launch(review)
        try await fixture.finish()
        #expect(fixture.recorder.peak == 2 && fixture.recorder.calls.count == 2)
        #expect(review.results.map(\.state) == [.complete, .failed, .stopped, .stopped, .skipped])
        #expect(review.results[0].text == "R-Investigator-done")
        #expect(review.results.last?.issue?.contains("not dispatched") == true)
        #expect(review.historySaved)
    }

    @Test func stopCancelsActiveLocalWaveWithoutDispatchingRemainingRoles() async throws {
        let project = ScratchProject(), fixture = await CodeParallelFixture(delay: 0.6)
        defer { project.cleanup(); fixture.cleanup() }
        let source = try request(project)
        let plan = try ProjectSubagentPlan(request: source, workers: [.investigator, .tester, .security],
                                          synthesizes: true, execution: .two)
        let scope = ProjectSubagentScope(root: source.root, endpoint: fixture.endpoint)
        let review = ProjectSubagentReview(plan: plan, modelName: fixture.model.selectedModel, history: fixture.model.subagentHistory, scope: scope)
        fixture.launch(review)
        for _ in 0..<200 where fixture.recorder.active < 2 { try await Task.sleep(nanoseconds: 2_000_000) }
        try #require(fixture.recorder.active == 2)
        fixture.model.stopWorkspaceTask(for: .code)
        try await fixture.finish()
        #expect(fixture.recorder.calls.count == 2)
        #expect(review.results.map(\.state) == [.stopped, .stopped, .stopped, .skipped])
        #expect(review.historySaved)
    }

    @Test func AppleParallelIsRejectedAndArchiveRejectsOverCapClaims() async throws {
        let project = ScratchProject()
        defer { project.cleanup() }
        let source = try request(project)
        #expect(throws: ProjectProblem.self) {
            try ProjectSubagentPlan(request: source, workers: [.investigator, .tester], synthesizes: true, execution: .three)
        }
        let plan = try ProjectSubagentPlan(request: source, workers: [.investigator, .tester, .security], synthesizes: true, execution: .two)
        let apple = ProjectSubagentScope(root: source.root, endpoint: .onDevice)
        let blocked = ProjectSubagentReview(plan: plan, modelName: "Apple fixture", scope: apple)
        await blocked.run(stillCurrent: { true }, send: { _, _, _ in
            Issue.record("Apple route cannot dispatch parallel review"); return ""
        })
        #expect(blocked.completedCount == 0 && blocked.issue?.contains("Apple Intelligence") == true)
        let local = ProjectSubagentScope(root: source.root, endpoint: try #require(LocalAPIEndpoint("http://127.0.0.1:1234/v1")))
        let history = ProjectSubagentHistory(directory: nil)
        let created = Date()
        var record = ProjectSubagentRecord(id: UUID(), scope: local, created: created, updated: created, title: "Bounded",
            modelName: "Fixture", brief: source.question, paths: ["Source.swift"],
            results: [.init(role: .investigator), .init(role: .tester), .init(role: .security), .init(role: nil)],
            phase: .working, execution: .two)
        try history.begin(record)
        for index in 0..<3 { record.results[index].state = .running }
        record.updated = Date()
        #expect(throws: ProjectProblem.self) { try history.checkpoint(record) }
        record.results[2].state = .queued
        record.results[0].text = "first partial"; record.results[1].text = "second partial"
        try history.checkpoint(record)
        #expect(history.records.first?.results.prefix(2).map(\.text) == ["first partial", "second partial"])
    }

    @Test func separateLivePartialsAreDurableAndInterruptedWavesDoNotReplay() async throws {
        let project = ScratchProject()
        defer { project.cleanup() }
        let source = try request(project)
        let plan = try ProjectSubagentPlan(request: source, workers: [.investigator, .tester],
                                          synthesizes: false, execution: .two)
        let local = ProjectSubagentScope(root: source.root, endpoint: try #require(LocalAPIEndpoint("http://localhost:1234/v1")))
        let history = ProjectSubagentHistory(directory: project.parent.appendingPathComponent("live-history"))
        let review = ProjectSubagentReview(plan: plan, modelName: "Fixture", history: history, scope: local)
        let running = Task { @MainActor in
            await review.run(stillCurrent: { true }, send: { instructions, _, receive in
                let label = instructions.contains("independent Investigator") ? "investigator" : "tester"
                receive(label + "-partial")
                try await Task.sleep(nanoseconds: 250_000_000)
                return label + "-complete"
            })
        }
        for _ in 0..<100 where history.records.first?.results.filter({ !$0.text.isEmpty }).count != 2 {
            try await Task.sleep(nanoseconds: 2_000_000)
        }
        let live = try #require(history.report(review.id, in: local))
        #expect(live.results.map(\.state) == [.running, .running])
        #expect(live.results.map(\.text) == ["investigator-partial", "tester-partial"])
        // Read persisted bytes, not merely the observable in-memory record.
        let raw = try String(contentsOf: project.parent.appendingPathComponent("live-history/code-subagents.json"), encoding: .utf8)
        #expect(raw.contains("investigator-partial") && raw.contains("tester-partial"))
        await running.value
        #expect(review.results.map(\.text) == ["investigator-complete", "tester-complete"])

        let crashDirectory = project.parent.appendingPathComponent("interrupted-history")
        let created = Date()
        var interrupted = ProjectSubagentRecord(id: UUID(), scope: local, created: created, updated: created,
            title: "Interrupted parallel", modelName: "Fixture", brief: source.question, paths: ["Source.swift"],
            results: [.init(role: .investigator), .init(role: .tester), .init(role: nil)], phase: .working, execution: .two)
        do {
            let saved = ProjectSubagentHistory(directory: crashDirectory)
            try saved.begin(interrupted)
            for index in 0...1 { interrupted.results[index].state = .running }
            interrupted.results[0].text = "first durable partial"
            interrupted.results[1].text = "second durable partial"
            interrupted.updated = Date()
            try saved.checkpoint(interrupted)
            saved.finishReviewLease(interrupted.id)
        }
        let reopened = ProjectSubagentHistory(directory: crashDirectory)
        let recovered = try #require(reopened.report(interrupted.id, in: local))
        #expect(recovered.phase == .interrupted && recovered.execution == .two)
        #expect(recovered.results.map(\.state) == [.interrupted, .interrupted, .interrupted])
        #expect(recovered.results.map(\.text) == ["first durable partial", "second durable partial", ""])
        #expect(recovered.results.last?.issue == "No request was started.")
    }

    @Test func oversizedParallelReplyFailsWithoutRunningAnotherWaveOrSynthesis() async throws {
        let project = ScratchProject()
        defer { project.cleanup() }
        let source = try request(project)
        let plan = try ProjectSubagentPlan(request: source, workers: [.investigator, .tester, .security],
                                          synthesizes: true, execution: .two)
        let local = ProjectSubagentScope(root: source.root, endpoint: try #require(LocalAPIEndpoint("http://localhost:1234/v1")))
        let history = ProjectSubagentHistory(directory: nil)
        let review = ProjectSubagentReview(plan: plan, modelName: "Fixture", history: history, scope: local)
        var calls = 0, cancellationRequested = false
        await review.run(stillCurrent: { true }, send: { instructions, _, receive in
            calls += 1
            if instructions.contains("independent Test strategist") {
                receive("safe-prefix")
                receive(String(repeating: "x", count: ProjectSubagentReview.resultLimit + 1))
                return "unexpected small final"
            }
            receive("investigator")
            try await Task.sleep(nanoseconds: 150_000_000)
            return "investigator result"
        }, cancelActive: { cancellationRequested = true })
        #expect(calls <= 2 && cancellationRequested)
        #expect(review.results[1].state == .failed)
        #expect(review.results[1].text == "safe-prefix")
        #expect(review.results[1].issue?.contains("12 KB") == true)
        #expect(review.results[2].state == .stopped && review.results[3].state == .skipped)
        #expect(review.historySaved)
    }

}
