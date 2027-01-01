import AppKit
import Foundation
import SwiftUI
import Testing
@testable import ChipmunkCore
@testable import ChipmunkApp

// MARK: - Scripted HTTP transport

private struct ScriptedResponse: Sendable {
    var status: Int = 200
    var body: String
    var stall: Bool = false
    var transportFailure: Bool = false
}

private struct InjectedStoreError: Error, LocalizedError {
    var errorDescription: String? { "injected store failure" }
}

/// Lock-protected pause/failure gate so test teardown can cancel pending and
/// active gates synchronously, even when an operation has not reached the
/// gate yet or a test failed before its normal release point.
private final class GateControl: @unchecked Sendable {
    private let lock = NSLock()
    private var pauseBefore: String?
    private var pauseBeforeSkip = 0
    private var pauseAfter: String?
    private var failNextOperation: String?
    private var pausedOperation: String?
    private var releaseContinuation: CheckedContinuation<Void, Never>?
    private var terminated = false

    func pauseBeforeNext(_ operation: String, skip: Int) {
        lock.lock(); defer { lock.unlock() }
        pauseBefore = operation
        pauseBeforeSkip = skip
    }

    func pauseAfterNext(_ operation: String) {
        lock.lock(); defer { lock.unlock() }
        pauseAfter = operation
    }

    func failNext(_ operation: String) {
        lock.lock(); defer { lock.unlock() }
        failNextOperation = operation
    }

    var currentPausedOperation: String? {
        lock.lock(); defer { lock.unlock() }
        return pausedOperation
    }

    var hasPendingPause: Bool {
        lock.lock(); defer { lock.unlock() }
        return pauseBefore != nil || pauseAfter != nil || failNextOperation != nil
    }

    func consumeFailure(_ operation: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard failNextOperation == operation else { return false }
        failNextOperation = nil
        return true
    }

    func ensureRunning() throws {
        lock.lock()
        let stopped = terminated
        lock.unlock()
        if stopped { throw CancellationError() }
    }

    /// Clear pending configuration as well as resuming an active pause. If
    /// teardown wins the race before an operation reaches the gate, that later
    /// operation must proceed rather than parking on an orphaned gate.
    func releaseAll() {
        lock.lock()
        pauseBefore = nil
        pauseBeforeSkip = 0
        pauseAfter = nil
        failNextOperation = nil
        pausedOperation = nil
        let continuation = releaseContinuation
        releaseContinuation = nil
        lock.unlock()
        continuation?.resume()
    }

    /// Permanently stop the gate during fixture teardown, releasing any
    /// paused operation and making later store calls fail promptly instead
    /// of touching a directory that has already been removed.
    func terminate() {
        lock.lock()
        terminated = true
        pauseBefore = nil
        pauseBeforeSkip = 0
        pauseAfter = nil
        failNextOperation = nil
        pausedOperation = nil
        let continuation = releaseContinuation
        releaseContinuation = nil
        lock.unlock()
        continuation?.resume()
    }

    private func beginPauseIfNeeded(_ operation: String, after: Bool) -> Bool {
        lock.lock(); defer { lock.unlock() }
        var shouldPause = false
        if after {
            if pauseAfter == operation {
                pauseAfter = nil
                shouldPause = true
            }
        } else if pauseBefore == operation {
            if pauseBeforeSkip > 0 {
                pauseBeforeSkip -= 1
            } else {
                pauseBefore = nil
                pauseBeforeSkip = 0
                shouldPause = true
            }
        }
        if shouldPause {
            pausedOperation = operation
        }
        return shouldPause
    }

    private func installContinuation(
        _ continuation: CheckedContinuation<Void, Never>, for operation: String
    ) {
        lock.lock()
        if pausedOperation == operation {
            releaseContinuation = continuation
            lock.unlock()
        } else {
            // Teardown released the gate between marking it paused and
            // installing the continuation: do not suspend.
            lock.unlock()
            continuation.resume()
        }
    }

    func pauseIfNeeded(_ operation: String, after: Bool) async {
        guard beginPauseIfNeeded(operation, after: after) else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            installContinuation(continuation, for: operation)
        }
    }
}

/// Session store wrapper that can deterministically pause one chosen store
/// operation before or after it executes, fail one chosen operation, and
/// count rejected stale writes, so tests can control setup and refresh timing.
private actor GatedSessionStore: SessionStoring {
    private let base: SessionStore
    private let gate = GateControl()
    private(set) var completedListSessions = 0
    private(set) var finishedAppendUserMessages = 0
    private(set) var finishedAppendMessages = 0
    private(set) var finishedCreates = 0
    private(set) var conflictCount = 0

    init(base: SessionStore) {
        self.base = base
    }

    func pauseBeforeNext(_ operation: String, skip: Int = 0) {
        gate.pauseBeforeNext(operation, skip: skip)
    }

    func pauseAfterNext(_ operation: String) {
        gate.pauseAfterNext(operation)
    }

    func failNext(_ operation: String) {
        gate.failNext(operation)
    }

    var pausedOperation: String? {
        gate.currentPausedOperation
    }

    var hasPendingPause: Bool {
        gate.hasPendingPause
    }

    /// Callable synchronously from teardown so no gate survives a failed test.
    nonisolated func cancelPendingWork() {
        gate.terminate()
    }

    func releasePause() {
        gate.releaseAll()
    }

    private func pauseIfNeeded(_ operation: String, after: Bool) async throws {
        try gate.ensureRunning()
        await gate.pauseIfNeeded(operation, after: after)
        try gate.ensureRunning()
    }

    private func failIfNeeded(_ operation: String) throws {
        try gate.ensureRunning()
        guard gate.consumeFailure(operation) else { return }
        throw InjectedStoreError()
    }

    private func noteIfConflict(_ error: Error) {
        if let storeError = error as? SessionStoreError,
           case .conflict = storeError {
            conflictCount += 1
        }
    }

    func listSessions() async throws -> [SessionSummary] {
        try await pauseIfNeeded("listSessions", after: false)
        let result = try await base.listSessions()
        try await pauseIfNeeded("listSessions", after: true)
        completedListSessions += 1
        return result
    }

    func load(id: String) async throws -> Session {
        try await pauseIfNeeded("load", after: false)
        let result = try await base.load(id: id)
        try await pauseIfNeeded("load", after: true)
        return result
    }

    func create(title: String, model: String?) async throws -> Session {
        try await create(title: title, model: model, lease: nil)
    }

    func create(
        title: String, model: String?, lease: SessionWriteLease?
    ) async throws -> Session {
        defer { finishedCreates += 1 }
        try await pauseIfNeeded("create", after: false)
        let result = try await base.create(title: title, model: model, lease: lease)
        try await pauseIfNeeded("create", after: true)
        return result
    }

    func save(_ session: Session) async throws {
        try await pauseIfNeeded("save", after: false)
        try await base.save(session)
        try await pauseIfNeeded("save", after: true)
    }

    func delete(id: String) async throws {
        try await pauseIfNeeded("delete", after: false)
        try await base.delete(id: id)
        try await pauseIfNeeded("delete", after: true)
    }

    func appendMessage(_ message: ChatMessage, to session: Session) async throws -> Session {
        try await appendMessage(message, to: session, lease: nil)
    }

    func appendMessage(
        _ message: ChatMessage, to session: Session, lease: SessionWriteLease?
    ) async throws -> Session {
        try await appendMessage(message, to: session, selectingModel: nil, lease: lease)
    }

    func appendMessage(
        _ message: ChatMessage, to session: Session, selectingModel: String?, lease: SessionWriteLease?
    ) async throws -> Session {
        defer { finishedAppendMessages += 1 }
        try await pauseIfNeeded("appendMessage", after: false)
        try failIfNeeded("appendMessage")
        do {
            let result = try await base.appendMessage(message, to: session, selectingModel: selectingModel, lease: lease)
            try await pauseIfNeeded("appendMessage", after: true)
            return result
        } catch {
            noteIfConflict(error)
            throw error
        }
    }

    func appendUserMessage(to session: Session, content: String) async throws -> Session {
        try await appendUserMessage(to: session, content: content, lease: nil)
    }

    func appendUserMessage(
        to session: Session, content: String, lease: SessionWriteLease?
    ) async throws -> Session {
        defer { finishedAppendUserMessages += 1 }
        try await pauseIfNeeded("appendUserMessage", after: false)
        try failIfNeeded("appendUserMessage")
        do {
            let result = try await base.appendUserMessage(
                to: session, content: content, lease: lease
            )
            try await pauseIfNeeded("appendUserMessage", after: true)
            return result
        } catch {
            noteIfConflict(error)
            throw error
        }
    }

    func appendAssistantMessage(
        to session: Session, content: String, state: MessageState
    ) async throws -> Session {
        try await appendAssistantMessage(to: session, content: content, state: state, lease: nil)
    }

    func appendAssistantMessage(
        to session: Session, content: String, state: MessageState, lease: SessionWriteLease?
    ) async throws -> Session {
        try await pauseIfNeeded("appendAssistantMessage", after: false)
        try failIfNeeded("appendAssistantMessage")
        do {
            let result = try await base.appendAssistantMessage(
                to: session, content: content, state: state, lease: lease
            )
            try await pauseIfNeeded("appendAssistantMessage", after: true)
            return result
        } catch {
            noteIfConflict(error)
            throw error
        }
    }

    func rename(_ session: Session, title: String) async throws -> Session {
        try await pauseIfNeeded("rename", after: false)
        let result = try await base.rename(session, title: title)
        try await pauseIfNeeded("rename", after: true)
        return result
    }

    func beginStreamingDraft(anchor: StreamingDraftAnchor, messageID: UUID, receipt: InferenceReceipt?) async throws -> StreamingDraftCursor {
        try await pauseIfNeeded("beginStreamingDraft", after: false)
        return try await base.beginStreamingDraft(anchor: anchor, messageID: messageID, receipt: receipt)
    }
    func appendStreamingDraft(anchor: StreamingDraftAnchor, messageID: UUID, cursor: StreamingDraftCursor,
                              delta: String, receipt: InferenceReceipt?) async throws -> StreamingDraftCursor {
        try await base.appendStreamingDraft(anchor: anchor, messageID: messageID, cursor: cursor, delta: delta, receipt: receipt)
    }
    func saveStreamingDraft(
        anchor: StreamingDraftAnchor, messageID: UUID, content: String, receipt: InferenceReceipt?
    ) async throws {
        try await base.saveStreamingDraft(anchor: anchor, messageID: messageID, content: content, receipt: receipt)
    }

    func discardStreamingDraft(sessionID: String, messageID: UUID) async {
        await base.discardStreamingDraft(sessionID: sessionID, messageID: messageID)
    }

    func recoverStreamingDrafts() async -> StreamingDraftRecoveryReport {
        await base.recoverStreamingDrafts()
    }
}

/// Lock-protected queue of scripted responses and recorded request bodies.
private final class ChatStub: @unchecked Sendable {
    private let lock = NSLock()
    private var queued: [ScriptedResponse]
    private var bodies: [Data] = []

    init(responses: [ScriptedResponse]) {
        self.queued = responses
    }

    func nextResponse() -> ScriptedResponse? {
        lock.lock(); defer { lock.unlock() }
        guard !queued.isEmpty else { return nil }
        return queued.removeFirst()
    }

    func record(_ body: Data) {
        lock.lock(); bodies.append(body); lock.unlock()
    }

    var recordedBodies: [Data] {
        lock.lock(); defer { lock.unlock() }
        return bodies
    }

    var requestCount: Int { recordedBodies.count }
}

/// URLProtocol that replays the queued responses for the request's first path
/// component (the stub id embedded in the client's base URL) and records the
/// JSON request bodies. A response marked `stall` delivers its body and holds
/// the stream open until released, so tests can act while generation is still
/// in flight.
private final class ChatStubURLProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var stubs: [String: ChatStub] = [:]
    private static var live: [String: [ChatStubURLProtocol]] = [:]

    static func register(id: String, responses: [ScriptedResponse]) -> ChatStub {
        let stub = ChatStub(responses: responses)
        lock.lock(); stubs[id] = stub; lock.unlock()
        return stub
    }

    static func unregister(id: String) {
        lock.lock()
        stubs[id] = nil
        live[id] = nil
        lock.unlock()
    }

    static func release(id: String) {
        lock.lock()
        let instances = live[id] ?? []
        live[id] = nil
        lock.unlock()
        for instance in instances { instance.finish() }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    private var streamID: String?
    private let finishLock = NSLock()
    private var finished = false

    override func startLoading() {
        let components = request.url?.pathComponents ?? []
        let id = components.count > 1 ? components[1] : ""
        streamID = id
        ChatStubURLProtocol.lock.lock()
        let stub = ChatStubURLProtocol.stubs[id]
        ChatStubURLProtocol.lock.unlock()
        guard let stub else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        stub.record(Self.body(of: request))
        let response = stub.nextResponse() ?? ScriptedResponse(
            status: 500,
            body: "{\"error\":{\"message\":\"unexpected request\"}}"
        )
        if response.transportFailure {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        if response.stall {
            ChatStubURLProtocol.lock.lock()
            ChatStubURLProtocol.live[id, default: []].append(self)
            ChatStubURLProtocol.lock.unlock()
        }
        let http = HTTPURLResponse(
            url: request.url!,
            statusCode: response.status,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "text/event-stream"]
        )!
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(response.body.utf8))
        if response.stall { return }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {
        finishLock.lock()
        let id = streamID
        finished = true
        finishLock.unlock()
        if let id {
            ChatStubURLProtocol.lock.lock()
            ChatStubURLProtocol.live[id]?.removeAll { $0 === self }
            ChatStubURLProtocol.lock.unlock()
        }
    }

    private func finish() {
        finishLock.lock()
        let wasFinished = finished
        finished = true
        finishLock.unlock()
        guard !wasFinished else { return }
        client?.urlProtocolDidFinishLoading(self)
    }

    private static func body(of request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        let bufferSize = 4096
        var buffer = [UInt8](repeating: 0, count: bufferSize)
        while stream.hasBytesAvailable {
            let read = buffer.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return stream.read(base, maxLength: bufferSize)
            }
            if read <= 0 { break }
            data.append(buffer, count: read)
        }
        return data
    }
}

// MARK: - Decoding and SSE helpers

private struct RecordedBody: Decodable {
    struct Message: Decodable {
        let role: String
        let content: String
    }

    let model: String
    let messages: [Message]
}

private func decodedRequests(_ stub: ChatStub) throws -> [RecordedBody] {
    try stub.recordedBodies.map { try JSONDecoder().decode(RecordedBody.self, from: $0) }
}

private func requestLines(_ body: RecordedBody) -> [String] {
    body.messages.map { "\($0.role):\($0.content)" }
}

@MainActor
private func transcript(_ viewModel: ChatViewModel) -> [String] {
    (viewModel.current?.messages ?? []).map {
        "\($0.role.rawValue):\($0.content):\($0.state.rawValue)"
    }
}

private func storedTranscript(_ session: Session) -> [String] {
    session.messages.map {
        "\($0.role.rawValue):\($0.content):\($0.state.rawValue)"
    }
}

private enum SSE {
    private static func chunk(_ object: [String: Any]) -> String {
        let data = try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        return "data: \(String(decoding: data, as: UTF8.self))\n\n"
    }

    static func complete(_ tokens: [String]) -> String {
        let content = tokens.map { token in
            chunk([
                "choices": [[
                    "index": 0,
                    "delta": ["content": token],
                    "finish_reason": NSNull(),
                ]],
            ])
        }.joined()
        let finish = chunk([
            "choices": [[
                "index": 0,
                "delta": [String: Any](),
                "finish_reason": "stop",
            ]],
        ])
        return content + finish
    }

    static func malformedPartial(_ token: String) -> String {
        chunk([
            "choices": [[
                "index": 0,
                "delta": ["content": token],
                "finish_reason": NSNull(),
            ]],
        ])
        + "data: {not valid json\n\n"
        + chunk([
            "choices": [[
                "index": 0,
                "delta": [String: Any](),
                "finish_reason": "stop",
            ]],
        ])
    }

    static func stalledPartial(_ token: String) -> String {
        chunk([
            "choices": [[
                "index": 0,
                "delta": ["content": token],
                "finish_reason": NSNull(),
            ]],
        ])
    }
}

// MARK: - Fixture and waiting

private struct TestTimeoutError: Error, CustomStringConvertible {
    let description: String
}

@MainActor
private final class OrchestrationFixture {
    let id: String
    let directory: URL
    let store: SessionStore
    let gatedStore: GatedSessionStore
    let stub: ChatStub
    let urlSession: URLSession
    let client: OMLXClient
    let viewModel: ChatViewModel

    init(responses: [ScriptedResponse], persistWorkspace: Bool = false) {
        let id = UUID().uuidString
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("chipmunk-orchestration-\(id)", isDirectory: true)
        let stub = ChatStubURLProtocol.register(id: id, responses: responses)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ChatStubURLProtocol.self]
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: config)
        let client = OMLXClient(
            baseURL: URL(string: "http://stub.local/\(id)")!,
            session: session
        )
        let baseStore = SessionStore(directory: dir)
        let gatedStore = GatedSessionStore(base: baseStore)
        let viewModel = ChatViewModel(
            store: gatedStore,
            client: client,
            workspaceDirectory: persistWorkspace ? dir.appendingPathComponent("workspace") : nil,
            autoLoad: false
        )
        viewModel.selectedModel = "stub-model"
        self.id = id
        self.directory = dir
        self.store = baseStore
        self.gatedStore = gatedStore
        self.stub = stub
        self.urlSession = session
        self.client = client
        self.viewModel = viewModel
    }

    /// Build a fresh view model/store pair over the same on-disk directory,
    /// simulating an app relaunch while reusing the scripted transport.
    func relaunchedViewModel() -> ChatViewModel {
        let freshStore = SessionStore(directory: directory)
        return ChatViewModel(store: freshStore, client: client, autoLoad: false)
    }

    func cleanup() {
        viewModel.stop()
        viewModel.stopChip()
        // Synchronous teardown cancels pending and active gates before any
        // fixture state disappears, so a failed test cannot leave a gated
        // operation parked forever.
        gatedStore.cancelPendingWork()
        ChatStubURLProtocol.release(id: id)
        urlSession.invalidateAndCancel()
        ChatStubURLProtocol.unregister(id: id)
        try? FileManager.default.removeItem(at: directory)
    }
}

@MainActor
private func waitUntil(
    _ description: String,
    timeout: Duration = .seconds(5),
    condition: @escaping @MainActor () -> Bool
) async throws {
    let deadline = ContinuousClock.now + timeout
    while true {
        if condition() { return }
        if ContinuousClock.now >= deadline {
            throw TestTimeoutError(description: "timed out waiting for \(description)")
        }
        try await Task.sleep(nanoseconds: 2_000_000)
    }
}

@MainActor
private func waitUntilAsync(
    _ description: String,
    timeout: Duration = .seconds(5),
    condition: @escaping @MainActor () async -> Bool
) async throws {
    let deadline = ContinuousClock.now + timeout
    while true {
        if await condition() { return }
        if ContinuousClock.now >= deadline {
            throw TestTimeoutError(description: "timed out waiting for \(description)")
        }
        try await Task.sleep(nanoseconds: 2_000_000)
    }
}

private final class CompletionFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var completed = false

    func markCompleted() {
        lock.lock(); completed = true; lock.unlock()
    }

    var isCompleted: Bool {
        lock.lock(); defer { lock.unlock() }
        return completed
    }
}

private final class SwitchablePermissionSetter: @unchecked Sendable {
    private let lock = NSLock()
    private var failing = false

    func setFailing(_ value: Bool) {
        lock.lock(); failing = value; lock.unlock()
    }

    func setPermissions(path: String, permissions: Int) throws {
        lock.lock()
        let shouldFail = failing
        lock.unlock()
        if shouldFail {
            throw CocoaError(.fileWriteNoPermission)
        }
        try FileManager.default.setAttributes(
            [.posixPermissions: permissions], ofItemAtPath: path
        )
    }
}

private final class SwitchableDirectoryLister: @unchecked Sendable {
    private let lock = NSLock()
    private var failing = false

    func setFailing(_ value: Bool) {
        lock.lock(); failing = value; lock.unlock()
    }

    func list(_ directory: URL) throws -> [String] {
        lock.lock()
        let shouldFail = failing
        lock.unlock()
        if shouldFail {
            throw CocoaError(.fileReadNoPermission)
        }
        return try FileManager.default.contentsOfDirectory(atPath: directory.path)
    }
}

// MARK: - Tests

@MainActor
struct ChipConversationTests {
    private let catalog = ScriptedResponse(body: #"{"data":[{"id":"regular"},{"id":"companion"}]}"#)

    private func connect(_ fx: OrchestrationFixture) async throws {
        let endpoint = try #require(LocalAPIEndpoint("http://127.0.0.1/\(fx.id)"))
        await fx.viewModel.applyEndpoint(endpoint, session: fx.urlSession)
        try #require(fx.viewModel.canSendToChip)
    }

    private func posts(_ stub: ChatStub) throws -> [RecordedBody] {
        // Model discovery has no request body.
        try stub.recordedBodies.filter { !$0.isEmpty }.map { try JSONDecoder().decode(RecordedBody.self, from: $0) }
    }

    @Test func chipUsesItsOwnModelAndContextWithoutEditingRegularChat() async throws {
        let fx = OrchestrationFixture(responses: [
            catalog, ScriptedResponse(body: SSE.complete(["First", " answer"])),
            ScriptedResponse(body: SSE.complete(["Second answer"])), ScriptedResponse(body: SSE.complete(["Regular answer"]))
        ])
        defer { fx.cleanup() }
        let vm = fx.viewModel
        let saved = try await fx.store.create(title: "Regular chat", model: "regular")
        _ = try await fx.store.appendUserMessage(to: saved, content: "Private regular message")
        vm.chip.draft = "  First question  "
        vm.sendToChip()
        #expect(!vm.isChipStreaming && vm.chip.messages.isEmpty)
        try await connect(fx)
        #expect(vm.chip.draft == "  First question  ")
        #expect(vm.chip.modelID == "regular")
        vm.chip.modelID = "companion"
        await vm.openSession(id: saved.id)
        vm.draftPrompt = "Regular draft"
        vm.sendToChip()
        #expect(vm.isChipStreaming && vm.chip.draft.isEmpty)
        #expect(vm.chip.messages.last?.state == .streaming)
        #expect(!vm.send("No overlapping generation"))
        vm.chip.draft = "Follow-up"
        vm.sendToChip()
        try await waitUntil("first Chip reply") { !vm.isChipStreaming }
        #expect(vm.chip.draft == "Follow-up")
        #expect(vm.chip.messages.map(\.content) == ["First question", "First answer"])
        vm.sendToChip()
        try await waitUntil("second Chip reply") { !vm.isChipStreaming }
        #expect(vm.chip.messages.last?.state == .complete)
        #expect(vm.selectedModel == "regular" && vm.draftPrompt == "Regular draft")
        #expect(vm.current?.id == saved.id)
        #expect(try await fx.store.listSessions().map(\.id) == [saved.id])
        #expect(try await fx.store.load(id: saved.id).messages.map(\.content) == ["Private regular message"])
        #expect(vm.send("Regular follow-up"))
        vm.chip.draft = "Wait for regular chat"
        vm.sendToChip()
        #expect(!vm.isChipStreaming && vm.chip.draft == "Wait for regular chat")
        try await waitUntil("regular reply") { !vm.isStreaming }
        let requests = try posts(fx.stub)
        try #require(requests.count == 3)
        #expect(requests.map(\.model) == ["companion", "companion", "regular"])
        let first = ["system:\(ChipConversation.instructions)", "user:First question"]
        #expect(requestLines(requests[0]) == first)
        #expect(requestLines(requests[1]) == first + ["assistant:First answer", "user:Follow-up"])
        #expect(requestLines(requests[2]) == ["user:Private regular message", "user:Regular follow-up"])
        #expect(fx.relaunchedViewModel().chip.messages.isEmpty)
    }

    @Test func stopPreservesPartialTextAndRetryExcludesIt() async throws {
        let fx = OrchestrationFixture(responses: [
            catalog, ScriptedResponse(body: SSE.stalledPartial("partial"), stall: true),
            ScriptedResponse(body: SSE.complete(["fresh answer"]))
        ])
        defer { fx.cleanup() }
        let vm = fx.viewModel
        try await connect(fx)
        vm.chip.draft = "Question"
        vm.sendToChip()
        try await waitUntil("partial Chip reply") { vm.chip.messages.last?.content == "partial" }
        #expect(!vm.canReset && !vm.canUseEndpoint)
        await vm.applyEndpoint(nil)
        #expect(vm.endpoint != nil)
        vm.stopChip()
        try await waitUntil("Chip stopped") { !vm.isChipStreaming }
        #expect(vm.chip.messages.last?.state == .interrupted)
        #expect(vm.chip.messages.last?.content == "partial")
        #expect(vm.chip.problem != nil)
        vm.chip.draft = "Next draft"
        vm.sendToChip(retry: true)
        vm.sendToChip(retry: true)
        try await waitUntil("Chip retry") { !vm.isChipStreaming }
        #expect(vm.chip.draft == "Next draft" && vm.chip.problem == nil)
        #expect(vm.chip.messages.map(\.content) == ["Question", "partial", "fresh answer"])
        let requests = try posts(fx.stub)
        try #require(requests.count == 2)
        #expect(requestLines(requests[0]) == requestLines(requests[1]))
        #expect(vm.canReset && vm.canUseEndpoint)
    }

    @Test func immediateStopAndClearLeaveTheModelReadyForANewConversation() async throws {
        let fx = OrchestrationFixture(responses: [catalog, ScriptedResponse(body: SSE.complete(["OK"]))])
        defer { fx.cleanup() }
        let vm = fx.viewModel
        try await connect(fx)
        vm.chip.modelID = "companion"
        vm.chip.draft = "Cancel before sending"
        vm.sendToChip()
        vm.stopChip()
        #expect(!vm.canPickModel && !vm.canSendToChip)
        try await waitUntil("immediate Chip cancellation") { !vm.isChipStreaming }
        #expect(vm.chip.messages.last?.state == .interrupted)
        #expect(try posts(fx.stub).isEmpty)
        vm.chip.draft = "An unsent draft"
        vm.chip.clear()
        #expect(vm.chip.messages.isEmpty && vm.chip.draft.isEmpty && vm.chip.problem == nil)
        #expect(vm.chip.modelID == "companion" && vm.canSendToChip)
        vm.sendToChip(retry: true)
        #expect(!vm.isChipStreaming)
        vm.chip.draft = "Fresh"
        vm.sendToChip()
        try await waitUntil("fresh Chip conversation") { !vm.isChipStreaming }
        let requests = try posts(fx.stub)
        try #require(requests.count == 1)
        #expect(requestLines(requests[0]) == ["system:\(ChipConversation.instructions)", "user:Fresh"])
        #expect(try await fx.store.listSessions().isEmpty)
        #expect(fx.relaunchedViewModel().chip.messages.isEmpty)
        await vm.applyEndpoint(nil)
        #expect(vm.chip.messages.isEmpty && vm.chip.modelID.isEmpty && !vm.canSendToChip)
    }

    @Test func fullResetClearsChipMessagesAndDraft() async throws {
        let fx = OrchestrationFixture(responses: [catalog, ScriptedResponse(body: SSE.complete(["Hi"]))])
        defer { fx.cleanup() }
        let vm = fx.relaunchedViewModel()
        let endpoint = try #require(LocalAPIEndpoint("http://127.0.0.1/\(fx.id)"))
        await vm.applyEndpoint(endpoint, session: fx.urlSession)
        vm.chip.draft = "Hello"
        vm.sendToChip()
        try await waitUntil("completed Chip reply") { !vm.isChipStreaming }
        try #require(vm.chip.messages.last?.state == .complete)
        vm.chip.draft = "Draft"
        try await vm.fullReset()
        #expect(vm.chip.messages.isEmpty && vm.chip.draft.isEmpty && vm.chip.modelID.isEmpty)
        #expect(!vm.canSendToChip)
    }

    @Test func chipRejectsBrokenOrEmptyRepliesAndRecovers() async throws {
        let fx = OrchestrationFixture(responses: [
            catalog, ScriptedResponse(body: SSE.stalledPartial("truncated")),
            ScriptedResponse(body: SSE.malformedPartial("malformed")),
            ScriptedResponse(body: SSE.complete([])), ScriptedResponse(status: 401, body: "{}"),
            ScriptedResponse(body: SSE.complete(["OK"]))
        ])
        defer { fx.cleanup() }
        let vm = fx.viewModel
        try await connect(fx)
        vm.chip.draft = "   \n "
        vm.sendToChip()
        #expect(!vm.isChipStreaming && vm.chip.messages.isEmpty)
        vm.chip.draft = "Help"
        let states: [MessageState] = [.interrupted, .failed, .failed, .failed, .complete]
        for (index, state) in states.enumerated() {
            vm.sendToChip(retry: index > 0)
            try await waitUntil("end of Chip attempt") { !vm.isChipStreaming }
            #expect(vm.chip.messages.last?.state == state)
            #expect((vm.chip.problem == nil) == (state == .complete))
            #expect(vm.errorNotice == nil)
        }
        let requests = try posts(fx.stub)
        #expect(requests.count == states.count)
        for request in requests {
            #expect(requestLines(request) == ["system:\(ChipConversation.instructions)", "user:Help"])
        }
    }

    @Test func aMissingChoiceBlocksSendAndSwitchingProvidersClearsChip() async throws {
        let fx = OrchestrationFixture(responses: [
            catalog, ScriptedResponse(body: SSE.complete(["OK"])),
            ScriptedResponse(body: #"{"data":[{"id":"regular"}]}"#), catalog, catalog
        ])
        defer { fx.cleanup() }
        let vm = fx.viewModel
        try await connect(fx)
        vm.chip.modelID = "companion"
        vm.chip.draft = "Hello"
        vm.sendToChip()
        try await waitUntil("reply before refresh") { !vm.isChipStreaming }
        await vm.refreshConnection()
        #expect(!vm.canSendToChip && vm.chip.modelID == "companion")
        vm.chip.draft = "Keep this"
        vm.sendToChip()
        #expect(!vm.isChipStreaming && vm.chip.draft == "Keep this")
        await vm.refreshConnection()
        #expect(vm.canSendToChip && vm.chip.modelID == "companion")
        let other = try #require(LocalAPIEndpoint("http://localhost/\(fx.id)/other"))
        await vm.applyEndpoint(other, session: fx.urlSession)
        #expect(vm.chip.messages.isEmpty && vm.chip.draft.isEmpty)
        #expect(vm.chip.modelID == "regular")
        #expect(try posts(fx.stub).count == 1)
    }
}

@MainActor
struct ChatViewModelOrchestrationTests {
    private static var retainedReplyWindows:[NSWindow]=[]

    private static func captureRetainedReply(model:ChatViewModel,preview:RetainedReplyPreview) async throws {
        let directory=URL(fileURLWithPath:FileManager.default.currentDirectoryPath).appendingPathComponent(".build/out/workspace-review")
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        _=NSApplication.shared
        for (label,scheme,appearance) in [("light",ColorScheme.light,NSAppearance.Name.aqua),("dark",ColorScheme.dark,NSAppearance.Name.darkAqua)] {
            let view=RetainedReplyRecoverySheet(model:model,preview:preview)
                .background(Color(nsColor:.windowBackgroundColor)).environment(\.colorScheme,scheme)
            let host=NSHostingView(rootView:view)
            let size=host.fittingSize
            let window=NSWindow(contentRect:NSRect(origin:NSPoint(x:-12000,y:-12000),size:size),styleMask:[.borderless],backing:.buffered,defer:false)
            window.isReleasedWhenClosed=false;window.appearance=NSAppearance(named:appearance);window.contentView=host;window.orderBack(nil)
            try await Task.sleep(for:.milliseconds(80))
            host.layoutSubtreeIfNeeded()
            let bitmap=try #require(host.bitmapImageRepForCachingDisplay(in:host.bounds))
            host.cacheDisplay(in:host.bounds,to:bitmap)
            let png=try #require(bitmap.representation(using:.png,properties:[:]))
            #expect(png.count>5_000)
            try png.write(to:directory.appendingPathComponent("retained-reply-\(label).png"))
            window.orderOut(nil);retainedReplyWindows.append(window)
        }
    }

    @Test func rapidDuplicateSendStartsOnlyOneGeneration() async throws {
        let fx = OrchestrationFixture(responses: [
            ScriptedResponse(body: SSE.complete(["answer"])),
        ])
        defer { fx.cleanup() }
        let viewModel = fx.viewModel

        // Rapid clicks before the first await: only the first send may start.
        viewModel.send("first prompt")
        viewModel.send("second prompt")
        viewModel.send("third prompt")

        try await waitUntil("single reply saved") {
            !viewModel.isStreaming && viewModel.current?.messages.count == 2
                && viewModel.current?.messages.last?.state == .complete
        }
        #expect(fx.stub.requestCount == 1)
        let requests = try decodedRequests(fx.stub)
        #expect(requests.count == 1)
        #expect(requestLines(requests[0]) == ["user:first prompt"])
        #expect(transcript(viewModel) == [
            "user:first prompt:complete",
            "assistant:answer:complete",
        ])
    }

    @Test func rapidDuplicateRetryStartsOnlyOneGeneration() async throws {
        let fx = OrchestrationFixture(responses: [
            ScriptedResponse(body: SSE.complete(["retry answer"])),
        ])
        defer { fx.cleanup() }
        let session = try await fx.store.create(title: "Retry", model: "stub-model")
        let withUser = try await fx.store.appendUserMessage(to: session, content: "question")
        _ = try await fx.store.appendAssistantMessage(
            to: withUser, content: "partial failed", state: .failed
        )
        let viewModel = fx.viewModel
        await viewModel.openSession(id: session.id)
        #expect(viewModel.canRetryLastReply)

        viewModel.retryLastReply()
        viewModel.retryLastReply()

        try await waitUntil("retry saved") {
            !viewModel.isStreaming && viewModel.current?.messages.count == 3
                && viewModel.current?.messages.last?.state == .complete
        }
        #expect(fx.stub.requestCount == 1)
        let requests = try decodedRequests(fx.stub)
        #expect(requests.count == 1)
        #expect(requestLines(requests[0]) == ["user:question"])
        #expect(transcript(viewModel) == [
            "user:question:complete",
            "assistant:partial failed:failed",
            "assistant:retry answer:complete",
        ])
    }

    @Test func sendDuringInFlightRetryIsRejected() async throws {
        let fx = OrchestrationFixture(responses: [
            ScriptedResponse(body: SSE.complete(["retry answer"])),
        ])
        defer { fx.cleanup() }
        let session = try await fx.store.create(title: "Retry", model: "stub-model")
        let withUser = try await fx.store.appendUserMessage(to: session, content: "question")
        _ = try await fx.store.appendAssistantMessage(
            to: withUser, content: "partial failed", state: .failed
        )
        let viewModel = fx.viewModel
        await viewModel.openSession(id: session.id)

        viewModel.retryLastReply()
        viewModel.send("interrupting prompt")

        try await waitUntil("retry saved") {
            !viewModel.isStreaming && viewModel.current?.messages.count == 3
                && viewModel.current?.messages.last?.state == .complete
        }
        #expect(fx.stub.requestCount == 1)
        let requests = try decodedRequests(fx.stub)
        #expect(requestLines(requests[0]) == ["user:question"])
        #expect(transcript(viewModel) == [
            "user:question:complete",
            "assistant:partial failed:failed",
            "assistant:retry answer:complete",
        ])
    }

    @Test func retryDuringInFlightSendIsRejected() async throws {
        let fx = OrchestrationFixture(responses: [
            ScriptedResponse(body: SSE.complete(["fresh answer"])),
        ])
        defer { fx.cleanup() }
        let session = try await fx.store.create(title: "Send", model: "stub-model")
        let withUser = try await fx.store.appendUserMessage(to: session, content: "question")
        _ = try await fx.store.appendAssistantMessage(
            to: withUser, content: "partial failed", state: .failed
        )
        let viewModel = fx.viewModel
        await viewModel.openSession(id: session.id)
        #expect(viewModel.canRetryLastReply)

        viewModel.send("new prompt")
        viewModel.retryLastReply()

        try await waitUntil("new reply saved") {
            !viewModel.isStreaming && viewModel.current?.messages.count == 4
                && viewModel.current?.messages.last?.state == .complete
        }
        #expect(fx.stub.requestCount == 1)
        let requests = try decodedRequests(fx.stub)
        #expect(requestLines(requests[0]) == [
            "user:question",
            "user:new prompt",
        ])
        #expect(transcript(viewModel) == [
            "user:question:complete",
            "assistant:partial failed:failed",
            "user:new prompt:complete",
            "assistant:fresh answer:complete",
        ])
    }

    /// Failed attempt → successful retry → ordinary subsequent send. The
    /// discarded attempt stays visible in the transcript but is excluded from
    /// the retry context and from the later send's context; the successful
    /// retry is included in the later send's context.
    @Test func failedAttemptRetryAndSubsequentSendUseCleanContext() async throws {
        let fx = OrchestrationFixture(responses: [
            ScriptedResponse(body: SSE.malformedPartial("partial failed")),
            ScriptedResponse(body: SSE.complete(["retry answer"])),
            ScriptedResponse(body: SSE.complete(["second answer"])),
        ])
        defer { fx.cleanup() }
        let viewModel = fx.viewModel

        viewModel.send("first prompt")
        try await waitUntil("failed reply saved") {
            !viewModel.isStreaming && viewModel.current?.messages.count == 2
                && viewModel.current?.messages.last?.state == .failed
        }
        #expect(viewModel.canRetryLastReply)
        #expect(viewModel.errorNotice?.title == "Reply failed")
        #expect(viewModel.errorNotice?.message.contains("incomplete streaming data") == true)
        #expect(viewModel.errorNotice?.detail == "1 malformed stream line.")
        #expect(viewModel.errorNotice?.action == .retryLastReply)
        #expect(viewModel.statusMessage == "stream contained 1 malformed line(s)")
        #expect(transcript(viewModel) == [
            "user:first prompt:complete",
            "assistant:partial failed:failed",
        ])
        let afterFailure = try decodedRequests(fx.stub)
        #expect(afterFailure.count == 1)
        #expect(requestLines(afterFailure[0]) == ["user:first prompt"])

        viewModel.retryLastReply()
        try await waitUntil("retry saved") {
            !viewModel.isStreaming && viewModel.current?.messages.count == 3
                && viewModel.current?.messages.last?.state == .complete
        }
        #expect(transcript(viewModel) == [
            "user:first prompt:complete",
            "assistant:partial failed:failed",
            "assistant:retry answer:complete",
        ])
        #expect(viewModel.errorNotice == nil)
        #expect(viewModel.statusMessage == "done")
        #expect(!viewModel.canRetryLastReply)
        let afterRetry = try decodedRequests(fx.stub)
        #expect(afterRetry.count == 2)
        #expect(requestLines(afterRetry[1]) == ["user:first prompt"])

        viewModel.send("second prompt")
        try await waitUntil("subsequent send saved") {
            !viewModel.isStreaming && viewModel.current?.messages.count == 5
                && viewModel.current?.messages.last?.state == .complete
        }
        #expect(transcript(viewModel) == [
            "user:first prompt:complete",
            "assistant:partial failed:failed",
            "assistant:retry answer:complete",
            "user:second prompt:complete",
            "assistant:second answer:complete",
        ])
        let afterSecondSend = try decodedRequests(fx.stub)
        #expect(afterSecondSend.count == 3)
        #expect(requestLines(afterSecondSend[2]) == [
            "user:first prompt",
            "assistant:retry answer",
            "user:second prompt",
        ])
    }

    /// An ordinary send after a failed attempt (without pressing Retry)
    /// keeps the failed attempt visible but excludes it from model context.
    @Test func ordinarySendAfterFailedAttemptExcludesDiscardedAttempt() async throws {
        let fx = OrchestrationFixture(responses: [
            ScriptedResponse(body: SSE.malformedPartial("failed partial")),
            ScriptedResponse(body: SSE.complete(["second answer"])),
        ])
        defer { fx.cleanup() }
        let viewModel = fx.viewModel

        viewModel.send("first prompt")
        try await waitUntil("failed reply saved") {
            !viewModel.isStreaming && viewModel.current?.messages.count == 2
                && viewModel.current?.messages.last?.state == .failed
        }

        viewModel.send("second prompt")
        try await waitUntil("second send saved") {
            !viewModel.isStreaming && viewModel.current?.messages.count == 4
                && viewModel.current?.messages.last?.state == .complete
        }
        #expect(transcript(viewModel) == [
            "user:first prompt:complete",
            "assistant:failed partial:failed",
            "user:second prompt:complete",
            "assistant:second answer:complete",
        ])
        let requests = try decodedRequests(fx.stub)
        #expect(requests.count == 2)
        #expect(requestLines(requests[1]) == [
            "user:first prompt",
            "user:second prompt",
        ])
    }

    @Test func claimReleasedAfterSetupFailureAllowsNextSend() async throws {
        let fx = OrchestrationFixture(responses: [
            ScriptedResponse(body: SSE.complete(["answer"])),
        ])
        defer { fx.cleanup() }
        let viewModel = fx.viewModel

        // A send that fails before streaming (no model picked) must release
        // the claim, not leave the UI stuck in "streaming" forever.
        viewModel.selectedModel = ""
        viewModel.send("first prompt")
        try await waitUntil("model guard releases claim") {
            !viewModel.isStreaming && viewModel.statusMessage == "Pick a model first."
        }
        #expect(viewModel.errorNotice?.title == "Pick a model first")
        #expect(viewModel.errorNotice?.message.contains("Choose a model") == true)
        #expect(viewModel.errorNotice?.action == nil)
        #expect(fx.stub.requestCount == 0)

        viewModel.dismissError()
        #expect(viewModel.errorNotice == nil)
        #expect(viewModel.statusMessage.isEmpty)

        viewModel.selectedModel = "stub-model"
        viewModel.send("second prompt")
        try await waitUntil("second send saved") {
            !viewModel.isStreaming && viewModel.current?.messages.last?.state == .complete
        }
        #expect(viewModel.errorNotice == nil)
        #expect(fx.stub.requestCount == 1)
        let requests = try decodedRequests(fx.stub)
        #expect(requestLines(requests[0]) == [
            "user:first prompt",
            "user:second prompt",
        ])
        #expect(transcript(viewModel) == [
            "user:first prompt:complete",
            "user:second prompt:complete",
            "assistant:answer:complete",
        ])
    }

    @Test func claimReleasedAfterRetrySetupFailureAllowsRetry() async throws {
        let fx = OrchestrationFixture(responses: [
            ScriptedResponse(body: SSE.complete(["retry answer"])),
        ])
        defer { fx.cleanup() }
        let session = try await fx.store.create(title: "Retry", model: nil)
        let withUser = try await fx.store.appendUserMessage(to: session, content: "question")
        _ = try await fx.store.appendAssistantMessage(
            to: withUser, content: "partial failed", state: .failed
        )
        let viewModel = fx.viewModel
        await viewModel.openSession(id: session.id)

        viewModel.selectedModel = ""
        viewModel.retryLastReply()
        try await waitUntil("model guard releases retry claim") {
            !viewModel.isStreaming && viewModel.statusMessage == "Pick a model first."
        }
        #expect(fx.stub.requestCount == 0)

        viewModel.selectedModel = "stub-model"
        viewModel.retryLastReply()
        try await waitUntil("retry saved") {
            !viewModel.isStreaming && viewModel.current?.messages.count == 3
                && viewModel.current?.messages.last?.state == .complete
        }
        #expect(fx.stub.requestCount == 1)
        #expect(transcript(viewModel) == [
            "user:question:complete",
            "assistant:partial failed:failed",
            "assistant:retry answer:complete",
        ])
    }

    /// Stopping a partial stream saves it as `interrupted`, releases the
    /// claim, and lets Retry recover without restarting the app.
    @Test func stoppedReplyCanBeRetriedWithoutRestart() async throws {
        let fx = OrchestrationFixture(responses: [
            ScriptedResponse(body: SSE.stalledPartial("partial stopped"), stall: true),
            ScriptedResponse(body: SSE.complete(["answer after stop"])),
        ])
        defer { fx.cleanup() }
        let viewModel = fx.viewModel

        viewModel.send("stop prompt")
        try await waitUntil("partial token arrives") {
            viewModel.isStreaming && viewModel.draftReply == "partial stopped"
        }
        viewModel.stop()
        try await waitUntil("stopped reply saved") {
            !viewModel.isStreaming && viewModel.current?.messages.count == 2
                && viewModel.current?.messages.last?.state == .interrupted
        }
        #expect(transcript(viewModel) == [
            "user:stop prompt:complete",
            "assistant:partial stopped:interrupted",
        ])
        #expect(viewModel.canRetryLastReply)

        viewModel.retryLastReply()
        try await waitUntil("retry after stop saved") {
            !viewModel.isStreaming && viewModel.current?.messages.count == 3
                && viewModel.current?.messages.last?.state == .complete
        }
        #expect(transcript(viewModel) == [
            "user:stop prompt:complete",
            "assistant:partial stopped:interrupted",
            "assistant:answer after stop:complete",
        ])
        let requests = try decodedRequests(fx.stub)
        #expect(requests.count == 2)
        #expect(requestLines(requests[1]) == ["user:stop prompt"])
    }

    @Test func stopImmediatelyAfterSendCancelsBeforeSetupStarts() async throws {
        let fx = OrchestrationFixture(responses: [
            ScriptedResponse(body: SSE.complete(["second answer"])),
        ])
        defer { fx.cleanup() }
        let viewModel = fx.viewModel

        // No await between send and stop: the setup task has not run yet,
        // and Stop must prevent it from ever starting a generation.
        viewModel.send("abandoned prompt")
        #expect(viewModel.isStreaming)
        viewModel.stop()
        #expect(!viewModel.isStreaming)
        #expect(viewModel.statusMessage == "stopped")

        viewModel.send("second prompt")
        try await waitUntil("second send saved") {
            !viewModel.isStreaming && viewModel.current?.messages.count == 2
                && viewModel.current?.messages.last?.state == .complete
        }
        #expect(fx.stub.requestCount == 1)
        let requests = try decodedRequests(fx.stub)
        #expect(requestLines(requests[0]) == ["user:second prompt"])
        #expect(transcript(viewModel) == [
            "user:second prompt:complete",
            "assistant:second answer:complete",
        ])
    }

    @Test func stopImmediatelyAfterSendRestoresComposerPrompt() async throws {
        let fx = OrchestrationFixture(responses: [
            ScriptedResponse(body: SSE.complete(["answer"])),
        ])
        defer { fx.cleanup() }
        let viewModel = fx.viewModel

        // Stop before the setup task has run: the prompt never reaches a
        // session, so it must return to the composer instead of vanishing.
        viewModel.draftPrompt = "abandoned prompt"
        viewModel.sendDraft()
        #expect(viewModel.draftPrompt.isEmpty)
        #expect(viewModel.isStreaming)
        viewModel.stop()
        #expect(!viewModel.isStreaming)
        #expect(viewModel.statusMessage == "stopped")
        #expect(viewModel.draftPrompt == "abandoned prompt")

        try await Task.sleep(nanoseconds: 20_000_000)
        #expect(fx.stub.requestCount == 0)
        let sessions = try await fx.store.listSessions()
        #expect(sessions.isEmpty)
    }

    @Test func stopBeforeUserMessageWriteRestoresComposerPrompt() async throws {
        let fx = OrchestrationFixture(responses: [
            ScriptedResponse(body: SSE.complete(["answer after resend"])),
        ])
        defer { fx.cleanup() }
        let session = try await fx.store.create(title: "Send", model: "stub-model")
        let viewModel = fx.viewModel
        await viewModel.openSession(id: session.id)
        await fx.gatedStore.pauseBeforeNext("appendUserMessage")

        viewModel.draftPrompt = "restored prompt"
        viewModel.sendDraft()
        #expect(viewModel.draftPrompt.isEmpty)
        try await waitUntilAsync("setup pauses before user write") {
            await fx.gatedStore.pausedOperation == "appendUserMessage"
        }
        viewModel.stop()
        #expect(!viewModel.isStreaming)
        #expect(viewModel.statusMessage == "stopped")
        #expect(viewModel.draftPrompt == "restored prompt")

        // Resume the abandoned setup: its user-message write is rejected
        // and the prompt remains only in the composer.
        let finishedBefore = await fx.gatedStore.finishedAppendUserMessages
        await fx.gatedStore.releasePause()
        try await waitUntilAsync("stale write returns") {
            await fx.gatedStore.finishedAppendUserMessages > finishedBefore
        }
        try await Task.sleep(nanoseconds: 20_000_000)
        let disk = try await fx.store.load(id: session.id)
        #expect(storedTranscript(disk).isEmpty)
        #expect(transcript(viewModel).isEmpty)
        #expect(viewModel.draftPrompt == "restored prompt")

        // Sending the restored draft persists and streams it once.
        viewModel.sendDraft()
        try await waitUntil("restored prompt sent") {
            !viewModel.isStreaming && viewModel.current?.messages.count == 2
                && viewModel.current?.messages.last?.state == .complete
        }
        #expect(transcript(viewModel) == [
            "user:restored prompt:complete",
            "assistant:answer after resend:complete",
        ])
        #expect(viewModel.draftPrompt.isEmpty)
        let requests = try decodedRequests(fx.stub)
        #expect(requests.count == 1)
        #expect(requestLines(requests[0]) == ["user:restored prompt"])
    }

    @Test func stopAfterUserMessageWriteWithdrawsRestoredComposerPrompt() async throws {
        let fx = OrchestrationFixture(responses: [
            ScriptedResponse(body: SSE.complete(["fresh answer"])),
        ])
        defer { fx.cleanup() }
        let session = try await fx.store.create(title: "Send", model: "stub-model")
        let viewModel = fx.viewModel
        await viewModel.openSession(id: session.id)
        await fx.gatedStore.pauseAfterNext("appendUserMessage")

        viewModel.draftPrompt = "persisted prompt"
        viewModel.sendDraft()
        #expect(viewModel.draftPrompt.isEmpty)
        try await waitUntilAsync("user write pauses after reaching disk") {
            await fx.gatedStore.pausedOperation == "appendUserMessage"
        }
        viewModel.stop()
        #expect(!viewModel.isStreaming)
        #expect(viewModel.statusMessage == "stopped")

        // When the write returns after Stop, the prompt is already on disk:
        // withdraw the provisionally restored draft and reconcile the
        // transcript without duplicating the user message.
        let finishedBefore = await fx.gatedStore.finishedAppendUserMessages
        await fx.gatedStore.releasePause()
        try await waitUntilAsync("stale write returns") {
            await fx.gatedStore.finishedAppendUserMessages > finishedBefore
        }
        try await waitUntilAsync("stopped write reconciled and draft withdrawn") {
            viewModel.draftPrompt.isEmpty
                && viewModel.current?.messages.count == 1
        }
        try await Task.sleep(nanoseconds: 20_000_000)
        let disk = try await fx.store.load(id: session.id)
        #expect(storedTranscript(disk) == ["user:persisted prompt:complete"])
        #expect(transcript(viewModel) == ["user:persisted prompt:complete"])
        #expect(viewModel.draftPrompt.isEmpty)
        #expect(fx.stub.requestCount == 0)

        // A fresh prompt follows the persisted prompt exactly once in the
        // model context; the stopped prompt is neither lost nor duplicated.
        viewModel.draftPrompt = "fresh prompt"
        viewModel.sendDraft()
        try await waitUntil("fresh send saved") {
            !viewModel.isStreaming && viewModel.current?.messages.count == 3
                && viewModel.current?.messages.last?.state == .complete
        }
        #expect(transcript(viewModel) == [
            "user:persisted prompt:complete",
            "user:fresh prompt:complete",
            "assistant:fresh answer:complete",
        ])
        let requests = try decodedRequests(fx.stub)
        #expect(requests.count == 1)
        #expect(requestLines(requests[0]) == [
            "user:persisted prompt",
            "user:fresh prompt",
        ])
    }

    @Test func stopDuringSendSetupCancelsBeforeStreaming() async throws {
        let fx = OrchestrationFixture(responses: [
            ScriptedResponse(body: SSE.complete(["fresh answer"])),
        ])
        defer { fx.cleanup() }
        let session = try await fx.store.create(title: "Send", model: "stub-model")
        let viewModel = fx.viewModel
        await viewModel.openSession(id: session.id)
        await fx.gatedStore.pauseBeforeNext("load")

        viewModel.send("stopped prompt")
        try await waitUntilAsync("send setup pauses on load") {
            await fx.gatedStore.pausedOperation == "load"
        }
        #expect(viewModel.isStreaming)
        viewModel.stop()
        #expect(!viewModel.isStreaming)
        #expect(viewModel.statusMessage == "stopped")
        #expect(fx.stub.requestCount == 0)

        // Let the abandoned setup resume; its token and task are both
        // cancelled, so it must not start a stream or disturb the next send.
        await fx.gatedStore.releasePause()
        viewModel.send("fresh prompt")
        try await waitUntil("fresh send saved") {
            !viewModel.isStreaming && viewModel.current?.messages.count == 2
                && viewModel.current?.messages.last?.state == .complete
        }
        #expect(fx.stub.requestCount == 1)
        let requests = try decodedRequests(fx.stub)
        #expect(requestLines(requests[0]) == ["user:fresh prompt"])
        #expect(transcript(viewModel) == [
            "user:fresh prompt:complete",
            "assistant:fresh answer:complete",
        ])
    }

    @Test func stopImmediatelyAfterRetryCancelsBeforeSetupStarts() async throws {
        let fx = OrchestrationFixture(responses: [
            ScriptedResponse(body: SSE.complete(["retry answer"])),
        ])
        defer { fx.cleanup() }
        let session = try await fx.store.create(title: "Retry", model: "stub-model")
        let withUser = try await fx.store.appendUserMessage(to: session, content: "question")
        _ = try await fx.store.appendAssistantMessage(
            to: withUser, content: "failed partial", state: .failed
        )
        let viewModel = fx.viewModel
        await viewModel.openSession(id: session.id)

        viewModel.retryLastReply()
        #expect(viewModel.isStreaming)
        viewModel.stop()
        #expect(!viewModel.isStreaming)
        #expect(viewModel.statusMessage == "stopped")
        #expect(viewModel.canRetryLastReply)

        viewModel.retryLastReply()
        try await waitUntil("retry saved") {
            !viewModel.isStreaming && viewModel.current?.messages.count == 3
                && viewModel.current?.messages.last?.state == .complete
        }
        #expect(fx.stub.requestCount == 1)
        let requests = try decodedRequests(fx.stub)
        #expect(requestLines(requests[0]) == ["user:question"])
        #expect(transcript(viewModel) == [
            "user:question:complete",
            "assistant:failed partial:failed",
            "assistant:retry answer:complete",
        ])
    }

    @Test func stopDuringRetrySetupCancelsBeforeStreaming() async throws {
        let fx = OrchestrationFixture(responses: [
            ScriptedResponse(body: SSE.complete(["retry answer"])),
        ])
        defer { fx.cleanup() }
        let session = try await fx.store.create(title: "Retry", model: "stub-model")
        let withUser = try await fx.store.appendUserMessage(to: session, content: "question")
        _ = try await fx.store.appendAssistantMessage(
            to: withUser, content: "failed partial", state: .failed
        )
        let viewModel = fx.viewModel
        await viewModel.openSession(id: session.id)
        await fx.gatedStore.pauseBeforeNext("load")

        viewModel.retryLastReply()
        try await waitUntilAsync("retry setup pauses on load") {
            await fx.gatedStore.pausedOperation == "load"
        }
        #expect(viewModel.isStreaming)
        viewModel.stop()
        #expect(!viewModel.isStreaming)
        #expect(viewModel.statusMessage == "stopped")
        #expect(viewModel.canRetryLastReply)
        #expect(fx.stub.requestCount == 0)

        await fx.gatedStore.releasePause()
        viewModel.retryLastReply()
        try await waitUntil("retry after setup stop saved") {
            !viewModel.isStreaming && viewModel.current?.messages.count == 3
                && viewModel.current?.messages.last?.state == .complete
        }
        #expect(fx.stub.requestCount == 1)
        let requests = try decodedRequests(fx.stub)
        #expect(requestLines(requests[0]) == ["user:question"])
        #expect(transcript(viewModel) == [
            "user:question:complete",
            "assistant:failed partial:failed",
            "assistant:retry answer:complete",
        ])
    }

    /// The first generation finishes and releases its claim, then its
    /// sidebar refresh is paused. While that stale refresh is still in
    /// flight, a new session is opened and retried. Releasing the stale
    /// refresh must not replace `current` or the refreshed session list.
    @Test func staleCompletionRefreshCannotReplaceOpenedSessionOrRetry() async throws {
        let fx = OrchestrationFixture(responses: [
            ScriptedResponse(body: SSE.complete(["answer A"]), stall: true),
            ScriptedResponse(body: SSE.complete(["answer B"])),
        ])
        defer { fx.cleanup() }
        let viewModel = fx.viewModel

        viewModel.send("question A")
        try await waitUntil("first answer streams") {
            viewModel.isStreaming && viewModel.draftReply == "answer A"
        }
        await fx.gatedStore.pauseAfterNext("listSessions")

        ChatStubURLProtocol.release(id: fx.id)
        try await waitUntilAsync("completion refresh pauses") {
            await fx.gatedStore.pausedOperation == "listSessions"
        }
        #expect(!viewModel.isStreaming)
        let sessionA = try #require(viewModel.current)
        #expect(sessionA.messages.last?.state == .complete)

        // Create and open another session while the first completion's
        // refresh is still holding a stale snapshot.
        let sessionB = try await fx.store.create(title: "B", model: "stub-model")
        let withUser = try await fx.store.appendUserMessage(to: sessionB, content: "question B")
        _ = try await fx.store.appendAssistantMessage(
            to: withUser, content: "failed B", state: .failed
        )
        await viewModel.openSession(id: sessionB.id)
        #expect(viewModel.current?.id == sessionB.id)
        #expect(viewModel.sessions.count == 2)

        // A subsequent retry on the newly opened session runs while the
        // old completion refresh remains paused.
        viewModel.retryLastReply()
        try await waitUntil("retry on newly opened session saved") {
            !viewModel.isStreaming
                && viewModel.current?.id == sessionB.id
                && viewModel.current?.messages.count == 3
                && viewModel.current?.messages.last?.state == .complete
        }

        // Finishing a generation releases the claim before refreshing the
        // sidebar. Wait for B's new summary so the next completed list can
        // only be the stale A snapshot we are about to release.
        try await waitUntil("retry refresh updates the sidebar") {
            viewModel.sessions.first(where: { $0.id == sessionB.id })?.messageCount == 3
        }
        let listsBeforeRelease = await fx.gatedStore.completedListSessions
        await fx.gatedStore.releasePause()
        try await waitUntilAsync("stale completion refresh returns") {
            await fx.gatedStore.completedListSessions > listsBeforeRelease
        }
        // Give the resumed completion task a chance to process its stale
        // session list before checking that it was ignored.
        try await Task.sleep(nanoseconds: 20_000_000)

        #expect(viewModel.current?.id == sessionB.id)
        #expect(viewModel.sessions.map(\.id).sorted() == [sessionA.id, sessionB.id].sorted())
        #expect(
            viewModel.sessions.first(where: { $0.id == sessionB.id })?.messageCount == 3
        )
        #expect(transcript(viewModel) == [
            "user:question B:complete",
            "assistant:failed B:failed",
            "assistant:answer B:complete",
        ])
        let requests = try decodedRequests(fx.stub)
        #expect(requests.count == 2)
        #expect(requestLines(requests[0]) == ["user:question A"])
        #expect(requestLines(requests[1]) == ["user:question B"])
    }

    /// Stop while the old setup's user-message append is suspended *before*
    /// executing. A newer send completes first; when the old write resumes it
    /// must be rejected instead of adding the abandoned prompt to disk or a
    /// later model context, and display/disk/request context must all agree.
    @Test func stopBeforeUserMessageWriteRejectsStaleWriteWhenNewActionStarts() async throws {
        let fx = OrchestrationFixture(responses: [
            ScriptedResponse(body: SSE.complete(["fresh answer"])),
        ])
        defer { fx.cleanup() }
        let session = try await fx.store.create(title: "Race", model: "stub-model")
        let viewModel = fx.viewModel
        await viewModel.openSession(id: session.id)
        await fx.gatedStore.pauseBeforeNext("appendUserMessage")

        viewModel.send("abandoned prompt")
        try await waitUntilAsync("stale user write pauses before executing") {
            await fx.gatedStore.pausedOperation == "appendUserMessage"
        }
        #expect(viewModel.isStreaming)
        viewModel.stop()
        #expect(!viewModel.isStreaming)
        #expect(viewModel.statusMessage == "stopped")

        // Start and finish a newer action before the stopped operation returns.
        viewModel.send("fresh prompt")
        try await waitUntil("fresh send finishes while stale write is gated") {
            !viewModel.isStreaming && viewModel.current?.messages.count == 2
                && viewModel.current?.messages.last?.state == .complete
        }
        let pausedStill = await fx.gatedStore.pausedOperation
        #expect(pausedStill == "appendUserMessage")
        #expect(fx.stub.requestCount == 1)
        let whilePaused = try await fx.store.load(id: session.id)
        #expect(storedTranscript(whilePaused) == [
            "user:fresh prompt:complete",
            "assistant:fresh answer:complete",
        ])

        let finishedBefore = await fx.gatedStore.finishedAppendUserMessages
        await fx.gatedStore.releasePause()
        try await waitUntilAsync("stale user write returns") {
            await fx.gatedStore.finishedAppendUserMessages > finishedBefore
        }
        try await Task.sleep(nanoseconds: 20_000_000)

        let disk = try await fx.store.load(id: session.id)
        let expected = [
            "user:fresh prompt:complete",
            "assistant:fresh answer:complete",
        ]
        #expect(storedTranscript(disk) == expected)
        #expect(transcript(viewModel) == expected)
        let requests = try decodedRequests(fx.stub)
        #expect(requests.count == 1)
        #expect(requestLines(requests[0]) == ["user:fresh prompt"])
        let conflicts = await fx.gatedStore.conflictCount
        #expect(conflicts == 0)
    }

    /// Stop after the old setup's user-message write already executed on disk.
    /// A newer send completes before the old operation returns; the persisted
    /// prompt must stay reconciled in disk, display, and the new request's
    /// context, and the stale return must not overwrite the newer transcript.
    @Test func stopAfterUserMessageWriteReconcilesWriteWhenNewActionStarts() async throws {
        let fx = OrchestrationFixture(responses: [
            ScriptedResponse(body: SSE.complete(["fresh answer"])),
        ])
        defer { fx.cleanup() }
        let session = try await fx.store.create(title: "Race", model: "stub-model")
        let viewModel = fx.viewModel
        await viewModel.openSession(id: session.id)
        await fx.gatedStore.pauseAfterNext("appendUserMessage")

        viewModel.send("stopped prompt")
        try await waitUntilAsync("user write pauses after executing") {
            await fx.gatedStore.pausedOperation == "appendUserMessage"
        }
        let whilePaused = try await fx.store.load(id: session.id)
        #expect(storedTranscript(whilePaused) == ["user:stopped prompt:complete"])
        viewModel.stop()
        #expect(!viewModel.isStreaming)

        // Start and finish a newer action before the old operation returns.
        viewModel.send("fresh prompt")
        try await waitUntil("fresh send finishes while stale write is gated") {
            !viewModel.isStreaming && viewModel.current?.messages.count == 3
                && viewModel.current?.messages.last?.state == .complete
        }
        let pausedStill = await fx.gatedStore.pausedOperation
        #expect(pausedStill == "appendUserMessage")
        let expected = [
            "user:stopped prompt:complete",
            "user:fresh prompt:complete",
            "assistant:fresh answer:complete",
        ]
        let diskWhilePaused = try await fx.store.load(id: session.id)
        #expect(storedTranscript(diskWhilePaused) == expected)
        #expect(transcript(viewModel) == expected)
        let requests = try decodedRequests(fx.stub)
        #expect(requests.count == 1)
        #expect(requestLines(requests[0]) == [
            "user:stopped prompt",
            "user:fresh prompt",
        ])

        let finishedBefore = await fx.gatedStore.finishedAppendUserMessages
        await fx.gatedStore.releasePause()
        try await waitUntilAsync("stale user write returns") {
            await fx.gatedStore.finishedAppendUserMessages > finishedBefore
        }
        try await Task.sleep(nanoseconds: 20_000_000)

        let finalDisk = try await fx.store.load(id: session.id)
        #expect(storedTranscript(finalDisk) == expected)
        #expect(transcript(viewModel) == expected)
        let finalRequests = try decodedRequests(fx.stub)
        #expect(finalRequests.count == 1)
        #expect(requestLines(finalRequests[0]) == [
            "user:stopped prompt",
            "user:fresh prompt",
        ])
    }

    @Test func sameRetainedMessageIDAtDifferentSavedPositionCannotClearPendingCopy() async throws {
        let fx=OrchestrationFixture(responses:[ScriptedResponse(body:SSE.complete(["retained answer"]))])
        defer{fx.cleanup()}
        let model=fx.viewModel
        await fx.gatedStore.failNext("appendMessage")
        model.send("first prompt")
        try await waitUntil("reply pending in memory"){
            !model.isStreaming && model.current?.messages.last?.content=="retained answer"
        }
        let inMemory=try #require(model.current)
        let pending=try #require(inMemory.messages.last)
        let stored=try await fx.store.load(id:inMemory.id)
        let newer=try await fx.store.appendUserMessage(to:stored,content:"other parent")
        let changed=try await fx.store.appendMessage(pending,to:newer)
        #expect(changed.messages.last?.position != pending.position)
        await model.openSession(id:inMemory.id)
        let preview=try #require(try await model.prepareRetainedReply())
        #expect(!preview.parentMatches && preview.id==pending.id && model.hasRetainedReply)
        model.draftPrompt="must remain unsent"
        model.sendDraft()
        try await waitUntil("wrong-parent duplicate cannot clear pending"){
            !model.isStreaming && model.errorNotice?.title=="Retained reply needs review"
        }
        #expect(fx.stub.requestCount==1 && model.draftPrompt=="must remain unsent")
        #expect(model.retainedReplyIsCurrent(preview))
    }

    @Test func retainedReplyWithChangedSavedParentNeverAttachesOrDispatchesUntilExplicitDetach() async throws {
        let fx=OrchestrationFixture(responses:[
            ScriptedResponse(body:SSE.complete(["retained answer"])),
            ScriptedResponse(body:SSE.complete(["fresh answer"])),
        ], persistWorkspace:true)
        defer{fx.cleanup()}
        let model=fx.viewModel
        let existing=try #require(model.artifacts.create(title:"Existing fixture document",body:"Preserve exact bytes: 한국어"))

        await fx.gatedStore.failNext("appendMessage")
        model.send("first prompt")
        try await waitUntil("reply pending in memory"){
            !model.isStreaming && model.current?.messages.last?.content=="retained answer"
        }
        let id=try #require(model.current?.id)
        let old=try await fx.store.load(id:id)
        _=try await fx.store.appendUserMessage(to:old,content:"new external prompt")
        await model.openSession(id:id)
        #expect(transcript(model)==["user:first prompt:complete","user:new external prompt:complete"])
        #expect(model.errorNotice?.action == .reviewPendingReply)
        let preview=try #require(try await model.prepareRetainedReply())
        #expect(!preview.parentMatches && preview.text=="retained answer" && model.retainedReplyIsCurrent(preview))
        try model.saveRetainedReplyAsArtifact(preview)
        let artifact=try #require(model.artifacts.selected)
        let durable=try model.artifacts.currentItemsForEvidence([existing,artifact.id])
        #expect(durable.count==2 && durable.first(where:{$0.id==artifact.id})?.body=="retained answer")
        #expect(durable.first(where:{$0.id==existing})?.body=="Preserve exact bytes: 한국어")
        #expect(model.hasRetainedReply && model.retainedReplyIsCurrent(preview) && fx.stub.requestCount==1)
        if ProcessInfo.processInfo.environment["CHIPMUNK_CODING_NAV_LAYOUT"]=="1" {
            try await Self.captureRetainedReply(model:model,preview:preview)
        }
        model.draftPrompt="fresh prompt"
        model.sendDraft()
        try await waitUntil("stale retained reply blocks dispatch"){
            !model.isStreaming && model.errorNotice?.title=="Retained reply needs review"
        }
        #expect(fx.stub.requestCount==1 && model.draftPrompt=="fresh prompt")
        let unchanged=try await fx.store.load(id:id)
        #expect(storedTranscript(unchanged)==["user:first prompt:complete","user:new external prompt:complete"])
        try await model.detachRetainedReply(preview)
        #expect(!model.retainedReplyIsCurrent(preview) && !model.hasRetainedReply)
        model.sendDraft()
        try await waitUntil("explicitly detached reply permits fresh request"){
            !model.isStreaming && model.current?.messages.last?.content=="fresh answer"
        }
        let requests=try decodedRequests(fx.stub)
        #expect(requests.count==2)
        #expect(requestLines(requests[1])==["user:first prompt","user:new external prompt","user:fresh prompt"])
        #expect(storedTranscript(try await fx.store.load(id:id))==[
            "user:first prompt:complete","user:new external prompt:complete","user:fresh prompt:complete",
            "assistant:fresh answer:complete"])
    }

    /// A reply whose stream-save failed is kept pending in memory. Stopping
    /// while the next setup is persisting it *before* the store write must
    /// cancel that write; the newer action persists the pending reply once,
    /// and disk, display, and request context stay in agreement.
    @Test func stopBeforePendingReplyWriteOverlapWithNewAction() async throws {
        let fx = OrchestrationFixture(responses: [
            ScriptedResponse(body: SSE.complete(["first answer"])),
            ScriptedResponse(body: SSE.complete(["fresh answer"])),
        ])
        defer { fx.cleanup() }
        let viewModel = fx.viewModel
        await fx.gatedStore.failNext("appendMessage")
        viewModel.send("first prompt")
        try await waitUntil("first reply stays pending in memory") {
            !viewModel.isStreaming && viewModel.current?.messages.count == 2
                && viewModel.current?.messages.last?.content == "first answer"
        }
        #expect(viewModel.errorNotice?.title == "Couldn't save reply")
        #expect(viewModel.errorNotice?.detail == "injected store failure")
        #expect(viewModel.errorNotice?.message.contains("next message") == true)
        #expect(viewModel.statusMessage == "Reply could not be saved: injected store failure")
        let sessionID = try #require(viewModel.current?.id)
        let diskBefore = try await fx.store.load(id: sessionID)
        #expect(storedTranscript(diskBefore) == ["user:first prompt:complete"])
        #expect(transcript(viewModel) == [
            "user:first prompt:complete",
            "assistant:first answer:complete",
        ])

        await fx.gatedStore.pauseBeforeNext("appendMessage")
        viewModel.send("stopped prompt")
        try await waitUntilAsync("pending reply save pauses before writing") {
            await fx.gatedStore.pausedOperation == "appendMessage"
        }
        viewModel.stop()
        #expect(!viewModel.isStreaming)
        #expect(viewModel.statusMessage == "stopped")

        // A newer send runs while the old pending-reply save is still gated.
        viewModel.send("fresh prompt")
        try await waitUntil("fresh action persists pending reply once") {
            !viewModel.isStreaming && viewModel.current?.messages.count == 4
                && viewModel.current?.messages.last?.state == .complete
        }
        let expected = [
            "user:first prompt:complete",
            "assistant:first answer:complete",
            "user:fresh prompt:complete",
            "assistant:fresh answer:complete",
        ]
        let diskWhilePaused = try await fx.store.load(id: sessionID)
        #expect(storedTranscript(diskWhilePaused) == expected)
        #expect(transcript(viewModel) == expected)
        let requests = try decodedRequests(fx.stub)
        #expect(requests.count == 2)
        #expect(requestLines(requests[0]) == ["user:first prompt"])
        #expect(requestLines(requests[1]) == [
            "user:first prompt",
            "assistant:first answer",
            "user:fresh prompt",
        ])

        let finishedBefore = await fx.gatedStore.finishedAppendMessages
        await fx.gatedStore.releasePause()
        try await waitUntilAsync("stale pending save returns") {
            await fx.gatedStore.finishedAppendMessages > finishedBefore
        }
        try await Task.sleep(nanoseconds: 20_000_000)

        let finalDisk = try await fx.store.load(id: sessionID)
        #expect(storedTranscript(finalDisk) == expected)
        #expect(transcript(viewModel) == expected)
    }

    /// Stop after the pending reply was written to disk but before its save
    /// returned. The newer action sees the persisted message ID, does not
    /// append a duplicate, and the stale return cannot overwrite its state.
    @Test func stopAfterPendingReplyWriteOverlapWithNewAction() async throws {
        let fx = OrchestrationFixture(responses: [
            ScriptedResponse(body: SSE.complete(["first answer"])),
            ScriptedResponse(body: SSE.complete(["fresh answer"])),
        ])
        defer { fx.cleanup() }
        let viewModel = fx.viewModel
        await fx.gatedStore.failNext("appendMessage")
        viewModel.send("first prompt")
        try await waitUntil("first reply stays pending in memory") {
            !viewModel.isStreaming && viewModel.current?.messages.count == 2
                && viewModel.current?.messages.last?.content == "first answer"
        }
        let sessionID = try #require(viewModel.current?.id)

        await fx.gatedStore.pauseAfterNext("appendMessage")
        viewModel.send("stopped prompt")
        try await waitUntilAsync("pending reply save pauses after writing") {
            await fx.gatedStore.pausedOperation == "appendMessage"
        }
        let diskWhilePaused = try await fx.store.load(id: sessionID)
        #expect(storedTranscript(diskWhilePaused) == [
            "user:first prompt:complete",
            "assistant:first answer:complete",
        ])
        viewModel.stop()
        #expect(!viewModel.isStreaming)

        viewModel.send("fresh prompt")
        try await waitUntil("fresh action finishes after persisted pending reply") {
            !viewModel.isStreaming && viewModel.current?.messages.count == 4
                && viewModel.current?.messages.last?.state == .complete
        }
        let expected = [
            "user:first prompt:complete",
            "assistant:first answer:complete",
            "user:fresh prompt:complete",
            "assistant:fresh answer:complete",
        ]
        let disk = try await fx.store.load(id: sessionID)
        #expect(storedTranscript(disk) == expected)
        #expect(transcript(viewModel) == expected)
        let requests = try decodedRequests(fx.stub)
        #expect(requests.count == 2)
        #expect(requestLines(requests[1]) == [
            "user:first prompt",
            "assistant:first answer",
            "user:fresh prompt",
        ])

        let finishedBefore = await fx.gatedStore.finishedAppendMessages
        await fx.gatedStore.releasePause()
        try await waitUntilAsync("stale pending save returns") {
            await fx.gatedStore.finishedAppendMessages > finishedBefore
        }
        try await Task.sleep(nanoseconds: 20_000_000)

        let finalDisk = try await fx.store.load(id: sessionID)
        #expect(storedTranscript(finalDisk) == expected)
        #expect(transcript(viewModel) == expected)
    }

    @Test func stopDuringCreateBeforeWriteRejectsCreateWhenNewActionStarts() async throws {
        let fx = OrchestrationFixture(responses: [
            ScriptedResponse(body: SSE.complete(["fresh answer"])),
        ])
        defer { fx.cleanup() }
        let viewModel = fx.viewModel
        await fx.gatedStore.pauseBeforeNext("create")

        viewModel.send("abandoned prompt")
        try await waitUntilAsync("create pauses before writing") {
            await fx.gatedStore.pausedOperation == "create"
        }
        viewModel.stop()
        #expect(!viewModel.isStreaming)

        viewModel.send("fresh prompt")
        try await waitUntil("fresh new-session send completes") {
            !viewModel.isStreaming && viewModel.current?.messages.count == 2
                && viewModel.current?.messages.last?.state == .complete
        }
        let freshID = try #require(viewModel.current?.id)
        let whilePaused = try await fx.store.listSessions()
        #expect(whilePaused.map(\.id) == [freshID])
        let finishedBefore = await fx.gatedStore.finishedCreates
        await fx.gatedStore.releasePause()
        try await waitUntilAsync("stale create returns") {
            await fx.gatedStore.finishedCreates > finishedBefore
        }
        try await Task.sleep(nanoseconds: 20_000_000)

        let sessions = try await fx.store.listSessions()
        #expect(sessions.map(\.id) == [freshID])
        let disk = try await fx.store.load(id: freshID)
        let expected = [
            "user:fresh prompt:complete",
            "assistant:fresh answer:complete",
        ]
        #expect(storedTranscript(disk) == expected)
        #expect(transcript(viewModel) == expected)
        let requests = try decodedRequests(fx.stub)
        #expect(requests.count == 1)
        #expect(requestLines(requests[0]) == ["user:fresh prompt"])
    }

    @Test func stopDuringCreateAfterWriteDiscardsOrphanWhenNewActionStarts() async throws {
        let fx = OrchestrationFixture(responses: [
            ScriptedResponse(body: SSE.complete(["fresh answer"])),
        ])
        defer { fx.cleanup() }
        let viewModel = fx.viewModel
        await fx.gatedStore.pauseAfterNext("create")

        viewModel.send("abandoned prompt")
        try await waitUntilAsync("create pauses after writing") {
            await fx.gatedStore.pausedOperation == "create"
        }
        let orphan = try #require(try await fx.store.listSessions().first)
        viewModel.stop()
        #expect(!viewModel.isStreaming)

        viewModel.send("fresh prompt")
        try await waitUntil("fresh new-session send completes") {
            !viewModel.isStreaming && viewModel.current?.messages.count == 2
                && viewModel.current?.messages.last?.state == .complete
        }
        let freshID = try #require(viewModel.current?.id)
        #expect(freshID != orphan.id)

        let finishedBefore = await fx.gatedStore.finishedCreates
        await fx.gatedStore.releasePause()
        try await waitUntilAsync("stale create returns") {
            await fx.gatedStore.finishedCreates > finishedBefore
        }
        try await waitUntilAsync("orphan create is discarded") {
            let sessions = (try? await fx.store.listSessions()) ?? []
            return sessions.map(\.id) == [freshID]
                && viewModel.sessions.map(\.id) == [freshID]
        }

        let disk = try await fx.store.load(id: freshID)
        let expected = [
            "user:fresh prompt:complete",
            "assistant:fresh answer:complete",
        ]
        #expect(storedTranscript(disk) == expected)
        #expect(transcript(viewModel) == expected)
        let requests = try decodedRequests(fx.stub)
        #expect(requests.count == 1)
        #expect(requestLines(requests[0]) == ["user:fresh prompt"])
    }

    /// A session switch whose load returns while another session's stream is
    /// running must not replace `current`; the active generation still owns
    /// the displayed session.
    @Test func lateOpenSessionLoadDoesNotReplaceActiveStream() async throws {
        let fx = OrchestrationFixture(responses: [
            ScriptedResponse(body: SSE.complete(["answer A"]), stall: true),
        ])
        defer { fx.cleanup() }
        let sessionA = try await fx.store.create(title: "A", model: "stub-model")
        let sessionB = try await fx.store.create(title: "B", model: "stub-model")
        let viewModel = fx.viewModel
        await viewModel.openSession(id: sessionA.id)

        await fx.gatedStore.pauseBeforeNext("load")
        let openB = Task { await viewModel.openSession(id: sessionB.id) }
        try await waitUntilAsync("open B pauses on load") {
            await fx.gatedStore.pausedOperation == "load"
        }
        viewModel.send("prompt A")
        try await waitUntil("answer A streams") {
            viewModel.isStreaming && viewModel.draftReply == "answer A"
        }
        await fx.gatedStore.releasePause()
        await openB.value
        #expect(viewModel.current?.id == sessionA.id)
        #expect(viewModel.isStreaming)

        ChatStubURLProtocol.release(id: fx.id)
        try await waitUntil("answer A saved") {
            !viewModel.isStreaming && viewModel.current?.messages.count == 2
                && viewModel.current?.messages.last?.state == .complete
        }
        #expect(viewModel.current?.id == sessionA.id)
        #expect(transcript(viewModel) == [
            "user:prompt A:complete",
            "assistant:answer A:complete",
        ])
        let requests = try decodedRequests(fx.stub)
        #expect(requests.count == 1)
        #expect(requestLines(requests[0]) == ["user:prompt A"])
    }

    /// A new-session create that finishes while a send is in flight must not
    /// switch away from the sending session or leave an orphan session behind.
    @Test func lateNewSessionCreateDoesNotReplaceCurrentOrLeaveOrphan() async throws {
        let fx = OrchestrationFixture(responses: [
            ScriptedResponse(body: SSE.complete(["answer A"])),
        ])
        defer { fx.cleanup() }
        let sessionA = try await fx.store.create(title: "A", model: "stub-model")
        let viewModel = fx.viewModel
        await viewModel.openSession(id: sessionA.id)

        await fx.gatedStore.pauseBeforeNext("create")
        let createTask = Task { await viewModel.newSession() }
        try await waitUntilAsync("new session pauses on create") {
            await fx.gatedStore.pausedOperation == "create"
        }
        viewModel.send("prompt A")
        try await waitUntil("send finishes while create is paused") {
            !viewModel.isStreaming && viewModel.current?.messages.count == 2
                && viewModel.current?.messages.last?.state == .complete
        }

        await fx.gatedStore.releasePause()
        await createTask.value
        let sessions = try await fx.store.listSessions()
        #expect(sessions.map(\.id) == [sessionA.id])
        #expect(viewModel.sessions.map(\.id) == [sessionA.id])
        #expect(viewModel.current?.id == sessionA.id)
        #expect(transcript(viewModel) == [
            "user:prompt A:complete",
            "assistant:answer A:complete",
        ])
        #expect(fx.stub.requestCount == 1)
    }

    @Test func linkedNewChatReceiptKeepsExactCreatedIDDuringCompetingRefresh() async throws {
        let fx = OrchestrationFixture(responses: [])
        defer { fx.cleanup() }
        let a = try await fx.store.create(title: "A", model: "stub-model")
        let b = try await fx.store.create(title: "B", model: "stub-model")
        let model = fx.viewModel
        await model.openSession(id: a.id)
        let host = model.workspaceHost
        let peer = DeviceLinkPeer(id: UUID(), name: "Fixture", access: .control,
                                  expires: Date().addingTimeInterval(100), lastSeen: Date())
        let command = SyncCommand(action: .newChat)
        let request = SyncRequest(operation: .perform, command: command)
        let bytes = try SyncCodec.encode(request)
        await fx.gatedStore.pauseBeforeNext("listSessions")
        let create = Task { try await host.handle(bytes, from: peer, in: model, authorized: { true }) }
        try await waitUntilAsync("linked create pauses during refresh") {
            await fx.gatedStore.pausedOperation == "listSessions"
        }
        let created = try #require(model.current?.id)
        #expect(created != a.id && created != b.id)
        await model.openSession(id: b.id)
        await fx.gatedStore.releasePause()
        let reply = try SyncCodec.response(try await create.value, for: request)
        let receipt = try #require(reply.receipt)
        #expect(receipt.problem == nil)
        #expect(receipt.target == SyncRef(area: .chats, id: created))
        #expect(model.current?.id == b.id)
        #expect(try await fx.store.listSessions().count == 3)
        #expect(try host.ledger.receipt(command.id, device: peer.id) == receipt)
    }

    @Test func overtakenLinkedNewChatNeverAcknowledgesAnExistingChat() async throws {
        let fx = OrchestrationFixture(responses: [])
        defer { fx.cleanup() }
        let a = try await fx.store.create(title: "A", model: "stub-model")
        let b = try await fx.store.create(title: "B", model: "stub-model")
        let model = fx.viewModel
        await model.openSession(id: a.id)
        let host = model.workspaceHost
        let peer = DeviceLinkPeer(id: UUID(), name: "Fixture", access: .control,
                                  expires: Date().addingTimeInterval(100), lastSeen: Date())
        let command = SyncCommand(action: .newChat)
        let request = SyncRequest(operation: .perform, command: command)
        let bytes = try SyncCodec.encode(request)
        await fx.gatedStore.pauseAfterNext("create")
        let create = Task { try await host.handle(bytes, from: peer, in: model, authorized: { true }) }
        try await waitUntilAsync("linked create pauses before publication") {
            await fx.gatedStore.pausedOperation == "create"
        }
        await model.openSession(id: b.id)
        await fx.gatedStore.releasePause()
        let reply = try SyncCodec.response(try await create.value, for: request)
        let receipt = try #require(reply.receipt)
        #expect(receipt.problem == .stale && receipt.target == nil)
        #expect(model.current?.id == b.id)
        #expect(Set(try await fx.store.listSessions().map(\.id)) == Set([a.id, b.id]))
    }

    @Test func linkedNewChatRevocationAndRemovedProjectRejectBeforePublication() async throws {
        let fx = OrchestrationFixture(responses: [])
        defer { fx.cleanup() }
        let a = try await fx.store.create(title: "A", model: "stub-model")
        let model = fx.viewModel
        await model.openSession(id: a.id)
        let host = model.workspaceHost
        let peer = DeviceLinkPeer(id: UUID(), name: "Fixture", access: .control,
                                  expires: Date().addingTimeInterval(100), lastSeen: Date())
        var authorized = true
        let revoked = SyncCommand(action: .newChat)
        let revokedRequest = SyncRequest(operation: .perform, command: revoked)
        let revokedBytes = try SyncCodec.encode(revokedRequest)
        await fx.gatedStore.pauseAfterNext("create")
        let revoke = Task { try await host.handle(revokedBytes, from: peer, in: model, authorized: { authorized }) }
        try await waitUntilAsync("linked create pauses before revocation") {
            await fx.gatedStore.pausedOperation == "create"
        }
        authorized = false
        await fx.gatedStore.releasePause()
        await #expect(throws: DeviceLinkError.denied) { try await revoke.value }
        let rejected = try host.ledger.receipt(revoked.id, device: peer.id)
        #expect(rejected.problem == .denied && rejected.target == nil)
        #expect(model.current?.id == a.id)
        #expect(try await fx.store.listSessions().map(\.id) == [a.id])

        authorized = true
        let projectID = model.projects.create("Fixture project")
        let project = try #require(projectID)
        let stale = SyncCommand(action: .newChat, projectID: project.uuidString)
        let staleRequest = SyncRequest(operation: .perform, command: stale)
        let staleBytes = try SyncCodec.encode(staleRequest)
        await fx.gatedStore.pauseAfterNext("create")
        let remove = Task { try await host.handle(staleBytes, from: peer, in: model, authorized: { authorized }) }
        try await waitUntilAsync("linked create pauses before project removal") {
            await fx.gatedStore.pausedOperation == "create"
        }
        model.projects.remove(project)
        await fx.gatedStore.releasePause()
        let reply = try SyncCodec.response(try await remove.value, for: staleRequest)
        let receipt = try #require(reply.receipt)
        #expect(receipt.problem == .stale && receipt.target == nil)
        #expect(model.current?.id == a.id)
        #expect(try await fx.store.listSessions().map(\.id) == [a.id])
    }

    /// Rename's post-write reload returning after the user has opened another
    /// session must not switch `current` back to the renamed session.
    @Test func lateRenameReloadDoesNotReplaceNewlyOpenedSession() async throws {
        let fx = OrchestrationFixture(responses: [])
        defer { fx.cleanup() }
        let sessionA = try await fx.store.create(title: "A", model: "stub-model")
        let sessionB = try await fx.store.create(title: "B", model: "stub-model")
        let viewModel = fx.viewModel
        await viewModel.openSession(id: sessionA.id)

        viewModel.requestRename(id: sessionA.id)
        viewModel.renameText = "Renamed A"
        await fx.gatedStore.pauseBeforeNext("load", skip: 1)
        viewModel.confirmRename()
        try await waitUntilAsync("rename reload pauses on load") {
            await fx.gatedStore.pausedOperation == "load"
        }

        await viewModel.openSession(id: sessionB.id)
        #expect(viewModel.current?.id == sessionB.id)
        let listsBeforeRelease = await fx.gatedStore.completedListSessions
        await fx.gatedStore.releasePause()
        try await waitUntilAsync("rename task refreshes sidebar") {
            await fx.gatedStore.completedListSessions > listsBeforeRelease
        }

        #expect(viewModel.current?.id == sessionB.id)
        let renamedA = try await fx.store.load(id: sessionA.id)
        #expect(renamedA.title == "Renamed A")
        #expect(renamedA.messages.isEmpty)
        #expect(try await fx.store.load(id: sessionB.id).title == "B")
    }

    /// An open-session load that started before a delete and returns after it
    /// must not resurrect the deleted session in the UI.
    @Test func lateOpenSessionLoadCannotResurrectDeletedSession() async throws {
        let fx = OrchestrationFixture(responses: [])
        defer { fx.cleanup() }
        let sessionA = try await fx.store.create(title: "A", model: "stub-model")
        let viewModel = fx.viewModel
        await viewModel.openSession(id: sessionA.id)
        #expect(viewModel.current?.id == sessionA.id)
        #expect(viewModel.sessions.map(\.id) == [sessionA.id])

        await fx.gatedStore.pauseAfterNext("load")
        let openA = Task { await viewModel.openSession(id: sessionA.id) }
        try await waitUntilAsync("reopen pauses after loading") {
            await fx.gatedStore.pausedOperation == "load"
        }

        let listsBeforeDelete = await fx.gatedStore.completedListSessions
        viewModel.requestDelete(id: sessionA.id)
        viewModel.confirmDelete()
        try await waitUntilAsync("delete completes while stale load is paused") {
            guard viewModel.current == nil, viewModel.sessions.isEmpty else { return false }
            return await fx.gatedStore.completedListSessions > listsBeforeDelete
        }

        await fx.gatedStore.releasePause()
        await openA.value

        #expect(viewModel.current == nil)
        #expect(viewModel.sessions.isEmpty)
        #expect(try await fx.store.listSessions().isEmpty)
    }

    /// Starting a send while a delete of the current session is in flight
    /// must not write into the session that is about to disappear.
    @Test func deleteInFlightRejectsSendUntilSessionRemoved() async throws {
        let fx = OrchestrationFixture(responses: [
            ScriptedResponse(body: SSE.complete(["after delete answer"])),
        ])
        defer { fx.cleanup() }
        let sessionA = try await fx.store.create(title: "A", model: "stub-model")
        let viewModel = fx.viewModel
        await viewModel.openSession(id: sessionA.id)

        await fx.gatedStore.pauseBeforeNext("delete")
        viewModel.requestDelete(id: sessionA.id)
        viewModel.confirmDelete()
        try await waitUntilAsync("delete pauses before executing") {
            await fx.gatedStore.pausedOperation == "delete"
        }
        viewModel.send("during delete")
        #expect(!viewModel.isStreaming)
        #expect(fx.stub.requestCount == 0)

        await fx.gatedStore.releasePause()
        try await waitUntil("deleted session clears current and sidebar") {
            viewModel.current == nil && viewModel.sessions.isEmpty
        }
        try await Task.sleep(nanoseconds: 20_000_000)
        let remaining = try await fx.store.listSessions()
        #expect(remaining.isEmpty)
        #expect(fx.stub.requestCount == 0)

        viewModel.send("after delete")
        try await waitUntil("send after delete completes") {
            !viewModel.isStreaming && viewModel.current?.messages.count == 2
                && viewModel.current?.messages.last?.state == .complete
        }
        let requests = try decodedRequests(fx.stub)
        #expect(requests.count == 1)
        #expect(requestLines(requests[0]) == ["user:after delete"])
        #expect(transcript(viewModel) == [
            "user:after delete:complete",
            "assistant:after delete answer:complete",
        ])
        let sessions = try await fx.store.listSessions()
        #expect(sessions.count == 1)
        #expect(sessions.first?.id == viewModel.current?.id)
    }

    /// Pending failed-save replies are kept per session: a second failure in
    /// another session must not erase the first session's in-memory reply, and
    /// each is persisted exactly once when its session is used again.
    @Test func failedSaveInAnotherSessionDoesNotDropPendingReply() async throws {
        let fx = OrchestrationFixture(responses: [
            ScriptedResponse(body: SSE.complete(["answer A"])),
            ScriptedResponse(body: SSE.complete(["answer B"])),
            ScriptedResponse(body: SSE.complete(["follow-up A answer"])),
            ScriptedResponse(body: SSE.complete(["follow-up B answer"])),
        ])
        defer { fx.cleanup() }
        let sessionA = try await fx.store.create(title: "A", model: "stub-model")
        let sessionB = try await fx.store.create(title: "B", model: "stub-model")
        let viewModel = fx.viewModel
        await viewModel.openSession(id: sessionA.id)

        await fx.gatedStore.failNext("appendMessage")
        viewModel.send("question A")
        try await waitUntil("failed save A stays visible in memory") {
            !viewModel.isStreaming && viewModel.current?.messages.count == 2
                && viewModel.current?.messages.last?.content == "answer A"
        }
        #expect(storedTranscript(try await fx.store.load(id: sessionA.id)) == [
            "user:question A:complete",
        ])

        await viewModel.openSession(id: sessionB.id)
        #expect(viewModel.statusMessage.isEmpty)
        #expect(viewModel.errorNotice == nil)
        await fx.gatedStore.failNext("appendMessage")
        viewModel.send("question B")
        try await waitUntil("failed save B stays visible in memory") {
            !viewModel.isStreaming && viewModel.current?.messages.count == 2
                && viewModel.current?.messages.last?.content == "answer B"
        }
        #expect(storedTranscript(try await fx.store.load(id: sessionB.id)) == [
            "user:question B:complete",
        ])

        await viewModel.openSession(id: sessionA.id)
        #expect(viewModel.errorNotice?.title == "Couldn't save reply")
        #expect(transcript(viewModel) == [
            "user:question A:complete",
            "assistant:answer A:complete",
        ])
        viewModel.dismissError()
        #expect(viewModel.errorNotice == nil)
        await viewModel.openSession(id: sessionA.id)
        #expect(viewModel.errorNotice?.title == "Couldn't save reply")
        viewModel.send("follow-up A")
        try await waitUntil("follow-up A completes") {
            !viewModel.isStreaming && viewModel.current?.messages.count == 4
                && viewModel.current?.messages.last?.state == .complete
        }
        #expect(transcript(viewModel) == [
            "user:question A:complete",
            "assistant:answer A:complete",
            "user:follow-up A:complete",
            "assistant:follow-up A answer:complete",
        ])

        await viewModel.openSession(id: sessionB.id)
        #expect(viewModel.errorNotice?.title == "Couldn't save reply")
        #expect(transcript(viewModel) == [
            "user:question B:complete",
            "assistant:answer B:complete",
        ])
        viewModel.send("follow-up B")
        try await waitUntil("follow-up B completes") {
            !viewModel.isStreaming && viewModel.current?.messages.count == 4
                && viewModel.current?.messages.last?.state == .complete
        }
        #expect(transcript(viewModel) == [
            "user:question B:complete",
            "assistant:answer B:complete",
            "user:follow-up B:complete",
            "assistant:follow-up B answer:complete",
        ])

        #expect(viewModel.errorNotice == nil)
        await viewModel.openSession(id: sessionA.id)
        #expect(viewModel.errorNotice == nil)

        let requests = try decodedRequests(fx.stub)
        #expect(requests.count == 4)
        #expect(requestLines(requests[2]) == [
            "user:question A",
            "assistant:answer A",
            "user:follow-up A",
        ])
        #expect(requestLines(requests[3]) == [
            "user:question B",
            "assistant:answer B",
            "user:follow-up B",
        ])
        let finalA = try await fx.store.load(id: sessionA.id)
        let finalB = try await fx.store.load(id: sessionB.id)
        #expect(finalA.messages.count == 4)
        #expect(finalB.messages.count == 4)
    }

    @Test func cancelPendingWorkClearsPendingGateAndCancelsLaterOperations() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("chipmunk-gate-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let gated = GatedSessionStore(base: SessionStore(directory: dir))
        await gated.pauseBeforeNext("listSessions")
        gated.cancelPendingWork()
        let pending = await gated.hasPendingPause
        #expect(!pending)
        do {
            _ = try await gated.listSessions()
            Issue.record("expected teardown-cancelled gate to reject later work")
        } catch is CancellationError {
            // expected
        }
    }

    @Test func cancelPendingWorkReleasesActiveGate() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("chipmunk-gate-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let gated = GatedSessionStore(base: SessionStore(directory: dir))
        let finished = CompletionFlag()
        await gated.pauseBeforeNext("listSessions")
        let operation = Task {
            do {
                _ = try await gated.listSessions()
            } catch {
                // Teardown cancellation or cancellation from the gate unwinds.
            }
            finished.markCompleted()
        }
        defer {
            gated.cancelPendingWork()
            operation.cancel()
        }
        try await waitUntilAsync("operation pauses at gate") {
            await gated.pausedOperation == "listSessions"
        }
        gated.cancelPendingWork()
        try await waitUntilAsync("released operation finishes") {
            finished.isCompleted
        }
        #expect(finished.isCompleted)
        let pausedAfterCancel = await gated.pausedOperation
        #expect(pausedAfterCancel == nil)
    }

    @Test func sessionListPermissionFailureKeepsSidebarAndReportsError() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("chipmunk-list-error-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let permissions = SwitchablePermissionSetter()
        let store = SessionStore(directory: dir) { path, value in
            try permissions.setPermissions(path: path, permissions: value)
        }
        let session = try await store.create(title: "Visible", model: "Test")
        let viewModel = ChatViewModel(store: store, autoLoad: false)

        await viewModel.refreshSessions()
        #expect(viewModel.sessions.map(\.id) == [session.id])
        #expect(viewModel.statusMessage.isEmpty)

        permissions.setFailing(true)
        await viewModel.refreshSessions()
        #expect(viewModel.sessions.map(\.id) == [session.id])
        #expect(viewModel.statusMessage.hasPrefix("Could not load sessions:"))
        #expect(viewModel.statusMessage.contains("owner-only permissions"))
        #expect(viewModel.errorNotice?.title == "Couldn't load sessions")
        #expect(viewModel.errorNotice?.action == .reloadSessions)
        #expect(viewModel.errorNotice?.detail?.contains("owner-only permissions") == true)

        permissions.setFailing(false)
        await viewModel.refreshSessions()
        #expect(viewModel.sessions.map(\.id) == [session.id])
        #expect(viewModel.errorNotice == nil)
        #expect(viewModel.statusMessage.isEmpty)
    }

    @Test func sessionListEnumerationFailureKeepsSidebarAndReportsError() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("chipmunk-list-enum-error-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let lister = SwitchableDirectoryLister()
        let store = SessionStore(
            directory: dir,
            directoryLister: { directory in try lister.list(directory) },
            permissionSetter: { path, value in
                try FileManager.default.setAttributes(
                    [.posixPermissions: value], ofItemAtPath: path
                )
            }
        )
        let session = try await store.create(title: "Visible", model: "Test")
        let viewModel = ChatViewModel(store: store, autoLoad: false)

        await viewModel.refreshSessions()
        #expect(viewModel.sessions.map(\.id) == [session.id])
        #expect(viewModel.statusMessage.isEmpty)

        lister.setFailing(true)
        await viewModel.refreshSessions()
        #expect(viewModel.sessions.map(\.id) == [session.id])
        #expect(viewModel.statusMessage.hasPrefix("Could not load sessions:"))

        lister.setFailing(false)
        await viewModel.refreshSessions()
        #expect(viewModel.sessions.map(\.id) == [session.id])
    }

    @Test func createListSelectRenameAndConfirmedDeleteWorkflow() async throws {
        let fx = OrchestrationFixture(responses: [])
        defer { fx.cleanup() }
        let viewModel = fx.viewModel

        #expect(viewModel.composerFocusRequest == 0)
        await viewModel.newSession()
        let first = try #require(viewModel.current)
        #expect(viewModel.sessions.map(\.id) == [first.id])
        #expect(first.model == "stub-model")
        #expect(viewModel.selectedModel == "stub-model")
        #expect(viewModel.composerFocusRequest == 1)

        await viewModel.newSession()
        let second = try #require(viewModel.current)
        #expect(second.id != first.id)
        #expect(Set(viewModel.sessions.map(\.id)) == Set([first.id, second.id]))

        // Select an existing conversation.
        await viewModel.openSession(id: first.id)
        #expect(viewModel.current?.id == first.id)

        // Rename through the alert flow and verify sidebar + disk agree.
        viewModel.requestRename(id: first.id)
        #expect(viewModel.showRenameAlert)
        #expect(viewModel.renameText == "New session")
        viewModel.renameText = "Renamed Alpha"
        viewModel.confirmRename()
        try await waitUntil("rename applies to current session and sidebar") {
            viewModel.current?.id == first.id
                && viewModel.current?.title == "Renamed Alpha"
                && viewModel.sessions.first(where: { $0.id == first.id })?.title == "Renamed Alpha"
        }
        #expect(try await fx.store.load(id: first.id).title == "Renamed Alpha")

        // Requesting delete opens confirmation but must not remove data until
        // the destructive action is confirmed.
        viewModel.requestDelete(id: second.id)
        #expect(viewModel.showDeleteConfirm)
        try await Task.sleep(nanoseconds: 20_000_000)
        #expect(try await fx.store.load(id: second.id).id == second.id)
        #expect(viewModel.sessions.count == 2)

        await viewModel.openSession(id: second.id)
        #expect(viewModel.current?.id == second.id)
        viewModel.requestDelete(id: second.id)
        viewModel.confirmDelete()
        try await waitUntil("confirmed delete removes session and opens remaining") {
            viewModel.sessions.map(\.id) == [first.id]
                && viewModel.current?.id == first.id
        }
        do {
            _ = try await fx.store.load(id: second.id)
            Issue.record("expected deleted session to be gone")
        } catch let error as SessionStoreError {
            guard case .notFound(let id) = error, id == second.id else {
                Issue.record("wrong error: \(error)")
                return
            }
        }
        let remaining = try await fx.store.load(id: first.id)
        #expect(remaining.title == "Renamed Alpha")
        #expect(remaining.model == "stub-model")
    }

    @Test func modelListFailureShowsActionableErrorAndClearsAfterRetry() async throws {
        let fx = OrchestrationFixture(responses: [
            ScriptedResponse(body: "{\"default_model\":\"stub-model\"}"),
            ScriptedResponse(
                status: 401,
                body: "{\"error\":{\"message\":\"Incorrect API key\"}}"
            ),
            ScriptedResponse(body: "{\"default_model\":\"stub-model\"}"),
            ScriptedResponse(body: "{\"data\":[{\"id\":\"stub-model\"}]}"),
        ])
        defer { fx.cleanup() }
        let viewModel = fx.viewModel
        let session = try await fx.store.create(title: "Existing", model: "stub-model")

        await viewModel.refreshConnection()
        #expect(viewModel.connection == .connected(model: "stub-model"))
        #expect(viewModel.models.isEmpty)
        #expect(viewModel.errorNotice?.title == "Couldn't load models")
        #expect(viewModel.errorNotice?.message.contains("API key") == true)
        #expect(viewModel.errorNotice?.detail == "HTTP 401")
        #expect(viewModel.errorNotice?.action == .retryConnection)
        #expect(viewModel.statusMessage.hasPrefix("Could not list models:"))

        // Opening a session during initial load must not hide the model
        // discovery error that the composer still needs to explain.
        await viewModel.openSession(id: session.id)
        #expect(viewModel.current?.id == session.id)
        #expect(viewModel.errorNotice?.action == .retryConnection)

        await viewModel.refreshConnection()
        #expect(viewModel.models.map(\.name) == ["stub-model"])
        #expect(viewModel.errorNotice == nil)
        #expect(viewModel.statusMessage.isEmpty)
    }

    @Test func modelDiscoveryNoticeSurvivesStreamingUntilDismissed() async throws {
        let fx = OrchestrationFixture(responses: [
            ScriptedResponse(body: "{\"default_model\":\"stub-model\"}"),
            ScriptedResponse(
                status: 503,
                body: "{\"error\":{\"message\":\"model list unavailable\"}}"
            ),
            ScriptedResponse(body: SSE.complete(["answer despite stale list"])),
        ])
        defer { fx.cleanup() }
        let viewModel = fx.viewModel

        await viewModel.refreshConnection()
        #expect(viewModel.errorNotice?.action == .retryConnection)
        #expect(viewModel.errorNotice?.detail == "HTTP 503")

        viewModel.send("question")
        try await waitUntil("reply completes while model list error remains") {
            !viewModel.isStreaming
                && viewModel.current?.messages.last?.state == .complete
        }
        #expect(viewModel.errorNotice?.action == .retryConnection)
        #expect(viewModel.statusMessage == "done")

        viewModel.dismissError()
        #expect(viewModel.errorNotice == nil)
        #expect(viewModel.statusMessage.isEmpty)
    }

    @Test func serverAuthErrorShowsActionableNoticeAndRetryClearsIt() async throws {
        let fx = OrchestrationFixture(responses: [
            ScriptedResponse(
                status: 401,
                body: "{\"error\":{\"message\":\"Incorrect API key\"}}"
            ),
            ScriptedResponse(body: SSE.complete(["answer after retry"])),
        ])
        defer { fx.cleanup() }
        let viewModel = fx.viewModel

        viewModel.send("question")
        try await waitUntil("failed reply saved") {
            !viewModel.isStreaming
                && viewModel.current?.messages.last?.state == .failed
        }
        #expect(viewModel.errorNotice?.title == "oMLX rejected the request")
        #expect(viewModel.errorNotice?.message.contains("~/.omlx/settings.json") == true)
        #expect(viewModel.errorNotice?.detail == "HTTP 401: Incorrect API key")
        #expect(viewModel.errorNotice?.action == .retryLastReply)
        #expect(viewModel.statusMessage == "model server returned 401: Incorrect API key")

        viewModel.retryLastReply()
        try await waitUntil("retry completes") {
            !viewModel.isStreaming
                && viewModel.current?.messages.last?.state == .complete
                && viewModel.current?.messages.last?.content == "answer after retry"
        }
        #expect(viewModel.errorNotice == nil)
        #expect(viewModel.statusMessage == "done")
    }

    @Test func successfulRetryUpdatesOfflineConnectionStatus() async throws {
        let fx = OrchestrationFixture(responses: [
            ScriptedResponse(body: "", transportFailure: true),
            ScriptedResponse(body: SSE.complete(["recovered answer"])),
        ])
        defer { fx.cleanup() }
        let viewModel = fx.viewModel
        viewModel.connection = .unavailable

        viewModel.send("question")
        try await waitUntil("failed reply saved") {
            !viewModel.isStreaming && viewModel.current?.messages.last?.state == .failed
        }
        #expect(viewModel.connection == .unavailable)

        viewModel.retryLastReply()
        try await waitUntil("retry completes") {
            !viewModel.isStreaming && viewModel.current?.messages.last?.state == .complete
        }
        #expect(viewModel.connection == .connected(model: "stub-model"))
        #expect(viewModel.current?.messages.last?.content == "recovered answer")
    }

    @Test func olderStreamCompletionDoesNotOverrideNewerDiscoveryFailure() async throws {
        let fx = OrchestrationFixture(responses: [
            ScriptedResponse(body: SSE.complete(["answer"]), stall: true),
            ScriptedResponse(body: "", transportFailure: true),
            ScriptedResponse(status: 503, body: "{}"),
        ])
        defer { fx.cleanup() }
        let viewModel = fx.viewModel
        viewModel.connection = .unavailable
        viewModel.send("question")
        try await waitUntil("stream started") { viewModel.draftReply == "answer" }

        await viewModel.refreshConnection()
        #expect(viewModel.connection == .unavailable)
        #expect(viewModel.errorNotice?.action == .retryConnection)
        ChatStubURLProtocol.release(id: fx.id)
        try await waitUntil("stream completes") {
            !viewModel.isStreaming && viewModel.current?.messages.last?.state == .complete
        }
        #expect(viewModel.connection == .unavailable)
        #expect(viewModel.errorNotice?.action == .retryConnection)
    }

    @Test func modelFailureNoticesMapNotFoundServerAndTransportErrors() async throws {
        let fx = OrchestrationFixture(responses: [
            ScriptedResponse(
                status: 404,
                body: "{\"error\":{\"message\":\"model missing\"}}"
            ),
            ScriptedResponse(
                status: 503,
                body: "{\"error\":{\"message\":\"model is loading\"}}"
            ),
            ScriptedResponse(body: "", transportFailure: true),
        ])
        defer { fx.cleanup() }
        let viewModel = fx.viewModel

        viewModel.send("question")
        try await waitUntil("404 reply failed") {
            !viewModel.isStreaming
                && viewModel.current?.messages.last?.state == .failed
        }
        #expect(viewModel.errorNotice?.title == "Model not found")
        #expect(viewModel.errorNotice?.message.contains("Choose another model") == true)
        #expect(viewModel.errorNotice?.detail == "HTTP 404: model missing")
        #expect(viewModel.errorNotice?.action == .retryLastReply)

        viewModel.retryLastReply()
        try await waitUntil("503 reply failed") {
            !viewModel.isStreaming
                && viewModel.current?.messages.count == 3
                && viewModel.current?.messages.last?.state == .failed
        }
        #expect(viewModel.errorNotice?.title == "oMLX server error")
        #expect(viewModel.errorNotice?.message.contains("Check its logs") == true)
        #expect(viewModel.errorNotice?.detail == "HTTP 503: model is loading")
        #expect(viewModel.errorNotice?.action == .retryLastReply)

        viewModel.retryLastReply()
        try await waitUntil("transport reply failed") {
            !viewModel.isStreaming
                && viewModel.current?.messages.count == 4
                && viewModel.current?.messages.last?.state == .failed
        }
        #expect(viewModel.errorNotice?.title == "Couldn't reach oMLX")
        #expect(viewModel.errorNotice?.message.contains("server is running") == true)
        #expect(viewModel.errorNotice?.detail?.isEmpty == false)
        #expect(viewModel.errorNotice?.action == .retryLastReply)
        #expect(viewModel.statusMessage == viewModel.errorNotice?.detail)
    }

    @Test func incompleteStreamShowsRetryableInterruptedNotice() async throws {
        let fx = OrchestrationFixture(responses: [
            ScriptedResponse(body: SSE.stalledPartial("partial")),
        ])
        defer { fx.cleanup() }
        let viewModel = fx.viewModel

        viewModel.send("question")
        try await waitUntil("interrupted reply saved") {
            !viewModel.isStreaming
                && viewModel.current?.messages.last?.state == .interrupted
        }
        #expect(viewModel.current?.messages.last?.content == "partial")
        #expect(viewModel.errorNotice?.title == "Reply interrupted")
        #expect(viewModel.errorNotice?.message.contains("completion marker") == true)
        #expect(viewModel.errorNotice?.action == .retryLastReply)
        #expect(viewModel.statusMessage == "stream ended without completion record")
    }

    @Test func twoConversationsSurviveRestartIncludingInterruptedPartialReply() async throws {
        let fx = OrchestrationFixture(responses: [
            ScriptedResponse(body: SSE.complete(["answer one"])),
            ScriptedResponse(body: SSE.stalledPartial("partial two"), stall: true),
        ])
        defer { fx.cleanup() }
        let viewModel = fx.viewModel

        viewModel.selectedModel = "model-one"
        #expect(viewModel.send("question one"))
        try await waitUntil("first conversation completes") {
            !viewModel.isStreaming
                && viewModel.current?.messages.count == 2
                && viewModel.current?.messages.last?.content == "answer one"
                && viewModel.current?.messages.last?.state == .complete
        }
        let firstID = try #require(viewModel.current?.id)

        viewModel.selectedModel = "model-two"
        await viewModel.newSession()
        let secondID = try #require(viewModel.current?.id)
        #expect(secondID != firstID)
        #expect(viewModel.current?.model == "model-two")

        #expect(viewModel.send("question two"))
        try await waitUntil("second reply streams") {
            viewModel.isStreaming && viewModel.draftReply == "partial two"
        }
        viewModel.stop()
        try await waitUntil("stopped second reply saved as interrupted") {
            !viewModel.isStreaming
                && viewModel.current?.id == secondID
                && viewModel.current?.messages.count == 2
                && viewModel.current?.messages.last?.content == "partial two"
                && viewModel.current?.messages.last?.state == .interrupted
        }

        // Fresh store + fresh view model simulate restarting the app.
        let reloaded = fx.relaunchedViewModel()
        await reloaded.loadAll()
        #expect(reloaded.sessions.count == 2)
        #expect(Set(reloaded.sessions.map(\.id)) == Set([firstID, secondID]))
        #expect(reloaded.current?.id == secondID)
        #expect(reloaded.selectedModel == "model-two")
        #expect(reloaded.current?.messages.map(\.position) == [1, 2])
        #expect(reloaded.current?.messages.map(\.role) == [.user, .assistant])
        #expect(reloaded.current?.messages.map(\.content) == ["question two", "partial two"])
        #expect(reloaded.current?.messages.map(\.state) == [.complete, .interrupted])

        // Reopening the other conversation restores its own model and
        // transcript without resubmitting anything to the model server.
        let requestsBeforeOpen = fx.stub.requestCount
        await reloaded.openSession(id: firstID)
        #expect(reloaded.current?.id == firstID)
        #expect(reloaded.selectedModel == "model-one")
        #expect(reloaded.current?.messages.map(\.position) == [1, 2])
        #expect(reloaded.current?.messages.map(\.role) == [.user, .assistant])
        #expect(reloaded.current?.messages.map(\.content) == ["question one", "answer one"])
        #expect(reloaded.current?.messages.map(\.state) == [.complete, .complete])
        #expect(fx.stub.requestCount == requestsBeforeOpen)

        // Disk agrees with both in-memory views after the relaunch.
        let reopenedStore = SessionStore(directory: fx.directory)
        let storedFirst = try await reopenedStore.load(id: firstID)
        let storedSecond = try await reopenedStore.load(id: secondID)
        #expect(storedFirst.model == "model-one")
        #expect(storedFirst.messages.map(\.content) == ["question one", "answer one"])
        #expect(storedSecond.model == "model-two")
        #expect(storedSecond.messages.map(\.content) == ["question two", "partial two"])
        #expect(storedSecond.messages.last?.state == .interrupted)
    }

    /// A streaming reply is checkpointed while it is in flight. Simulating an
    /// abrupt exit before the final save: a fresh view model recovers the
    /// partial text as an interrupted assistant message with Retry available,
    /// and retrying generates and saves a new complete reply.
    @Test func checkpointParentConflictBeforeDispatchNeverSendsOrAppendsFailedReply() async throws {
        let fx = OrchestrationFixture(responses: [ScriptedResponse(body: SSE.complete(["must not dispatch"]))])
        defer { fx.cleanup() }
        let vm = fx.viewModel
        await fx.gatedStore.pauseBeforeNext("beginStreamingDraft")
        #expect(vm.send("Original persisted prompt"))
        try await waitUntilAsync("checkpoint starts after saving original user") {
            await fx.gatedStore.pausedOperation == "beginStreamingDraft"
        }
        let original = try #require(vm.current)
        #expect(original.messages.map(\.content) == ["Original persisted prompt"])
        let advanced = try await fx.store.appendUserMessage(to: original, content: "Newer saved prompt")
        await fx.gatedStore.releasePause()
        try await waitUntil("stale parent blocked and exact session reconciled") {
            !vm.isStreaming && vm.current?.nextEvent == advanced.nextEvent
        }
        #expect(fx.stub.requestCount == 0)
        #expect(vm.current?.messages.map(\.role) == [.user, .user])
        #expect(vm.current?.messages.map(\.content) == ["Original persisted prompt", "Newer saved prompt"])
        #expect(vm.errorNotice?.title == "Conversation changed")
        #expect(vm.statusMessage == "No model request was sent.")
        let saved = try await fx.store.load(id: original.id)
        #expect(saved.messages.map(\.id) == advanced.messages.map(\.id))
        let names = (try? FileManager.default.contentsOfDirectory(atPath: fx.directory.appendingPathComponent(".streaming-drafts").path)) ?? []
        #expect(names.isEmpty)
    }

    @Test func actualReportedUsageIsCheckpointedEvenWithoutAnotherTextDelta() async throws {
        let usage = "data: {\"choices\":[],\"usage\":{\"prompt_tokens\":7,\"completion_tokens\":4,\"total_tokens\":11}}\n\n"
        let fx = OrchestrationFixture(responses: [
            ScriptedResponse(body: SSE.stalledPartial("usage before completion") + usage, stall: true)
        ])
        defer { fx.cleanup() }
        let vm = fx.viewModel
        #expect(vm.send("Synthetic reported-count checkpoint"))
        let journal = fx.directory.appendingPathComponent(".streaming-drafts")
        try await waitUntil("receipt framed without another delta") {
            guard vm.isStreaming, vm.draftReply == "usage before completion",
                  let names = try? FileManager.default.contentsOfDirectory(atPath: journal.path),
                  let name = names.first(where: { $0.hasSuffix(".streaming") }),
                  let data = try? Data(contentsOf: journal.appendingPathComponent(name)),
                  let parsed = try? StreamingDraftFrames.decode(data) else { return false }
            return parsed.content == "usage before completion" && parsed.receipt?.inputTokens == 7 && parsed.receipt?.outputTokens == 4
        }
        let names = try FileManager.default.contentsOfDirectory(atPath: journal.path)
        let name = try #require(names.first(where: { $0.hasSuffix(".streaming") }))
        let parsed = try StreamingDraftFrames.decode(Data(contentsOf: journal.appendingPathComponent(name)))
        #expect(parsed.cursor.nextOrdinal == 3) // header, text delta, usage-only receipt
        #expect(parsed.cursor.utf8Count == "usage before completion".utf8.count)
        vm.stop()
        try await waitUntil("reported-count partial saved") { !vm.isStreaming }
        #expect(vm.current?.messages.last?.state == .interrupted)
        #expect(vm.current?.messages.last?.receipt?.inputTokens == 7)
        #expect(vm.current?.messages.last?.receipt?.outputTokens == 4)
        #expect(fx.stub.requestCount == 1)
    }

    @Test func multipleLiveDeltasUseActualAppendOnlyJournalBeforeStop() async throws {
        let tokens = ["first ", "한글 ", "🐿️ ", "last"]
        let fx = OrchestrationFixture(responses: [
            ScriptedResponse(body: tokens.map { SSE.stalledPartial($0) }.joined(), stall: true)
        ])
        defer { fx.cleanup() }
        let vm = fx.viewModel
        #expect(vm.send("Synthetic append-only checkpoint"))
        try await waitUntil("all four checkpointed deltas") {
            vm.isStreaming && vm.draftReply == tokens.joined()
        }
        let directory = fx.directory.appendingPathComponent(".streaming-drafts")
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            .filter { $0.hasSuffix(".streaming") }
        let name = try #require(names.first)
        #expect(names.count == 1)
        let parsed = try StreamingDraftFrames.decode(Data(contentsOf: directory.appendingPathComponent(name)))
        #expect(parsed.cursor.nextOrdinal == 5) // one header and exactly four delta frames
        #expect(parsed.cursor.utf8Count == tokens.joined().utf8.count)
        #expect(parsed.content == tokens.joined())
        #expect(parsed.header.anchor.parentUserID == vm.current?.messages.last?.id)
        #expect(parsed.receipt?.model == "stub-model")
        vm.stop()
        try await waitUntil("stopped append-only checkpoint persisted") { !vm.isStreaming }
        #expect(vm.current?.messages.last?.state == .interrupted)
        #expect(vm.current?.messages.last?.content == tokens.joined())
        let remaining = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect(remaining.filter { $0.hasSuffix(".streaming") }.isEmpty)
        #expect(fx.stub.requestCount == 1)
    }

    @Test func abruptExitMidStreamRecoversPartialReplyAndAllowsRetry() async throws {
        let partial = "partial from interrupted stream"
        let fx = OrchestrationFixture(responses: [
            ScriptedResponse(body: SSE.stalledPartial(partial), stall: true),
            ScriptedResponse(body: "{\"default_model\":\"stub-model\"}"),
            ScriptedResponse(body: "{\"data\":[{\"id\":\"stub-model\"}]}"),
            ScriptedResponse(body: SSE.complete(["recovered answer"])),
        ])
        defer { fx.cleanup() }
        let viewModel = fx.viewModel
        #expect(viewModel.send("question"))
        try await waitUntil("partial draft checkpointed") {
            viewModel.isStreaming && viewModel.draftReply == partial
        }
        let draftsDir = fx.directory.appendingPathComponent(".streaming-drafts", isDirectory: true)
        let journalNames = (try? FileManager.default.contentsOfDirectory(atPath: draftsDir.path)) ?? []
        #expect(journalNames.filter { $0.hasSuffix(".streaming") }.count == 1)

        // Fresh store/view model simulates relaunching after the app exited
        // while the stream was still in flight (no stop()/save ran first).
        let relaunched = fx.relaunchedViewModel()
        await relaunched.loadAll()
        #expect(relaunched.current?.messages.count == 2)
        #expect(relaunched.current?.messages.map(\.role) == [.user, .assistant])
        #expect(relaunched.current?.messages.map(\.content) == ["question", partial])
        #expect(relaunched.current?.messages.map(\.state) == [.complete, .interrupted])
        #expect(relaunched.canRetryLastReply)
        let remainingJournals = (try? FileManager.default.contentsOfDirectory(atPath: draftsDir.path)) ?? []
        #expect(remainingJournals.filter { $0.hasSuffix(".streaming") }.isEmpty)

        relaunched.retryLastReply()
        try await waitUntil("retry completes after recovery") {
            !relaunched.isStreaming
                && relaunched.current?.messages.count == 3
                && relaunched.current?.messages.last?.state == .complete
        }
        #expect(relaunched.current?.messages.map(\.content) == [
            "question", partial, "recovered answer",
        ])
        #expect(relaunched.errorNotice == nil)
        #expect(relaunched.statusMessage == "done")

        // Let the simulated pre-crash stream tear down before cleanup removes
        // its directory.
        viewModel.stop()
        _ = try? await waitUntil("original stream torn down", timeout: .seconds(2)) {
            !viewModel.isStreaming
        }
    }

    /// Normal completion and Stop both remove the streaming journal, so a
    /// later launch has nothing stale to recover.
    @Test func completedAndStoppedRepliesDiscardStreamingJournal() async throws {
        let fx = OrchestrationFixture(responses: [
            ScriptedResponse(body: SSE.complete(["finished answer"])),
            ScriptedResponse(body: SSE.stalledPartial("partial stopped"), stall: true),
        ])
        defer { fx.cleanup() }
        let viewModel = fx.viewModel
        let draftsDir = fx.directory.appendingPathComponent(".streaming-drafts", isDirectory: true)
        func journalCount() -> Int {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: draftsDir.path)) ?? []
            return names.filter { $0.hasSuffix(".streaming") }.count
        }

        #expect(viewModel.send("question one"))
        try await waitUntil("first reply completes") {
            !viewModel.isStreaming
                && viewModel.current?.messages.last?.state == .complete
                && viewModel.current?.messages.last?.content == "finished answer"
        }
        #expect(journalCount() == 0)

        #expect(viewModel.send("question two"))
        try await waitUntil("second reply checkpointed") {
            viewModel.isStreaming && viewModel.draftReply == "partial stopped"
        }
        #expect(journalCount() == 1)
        viewModel.stop()
        try await waitUntil("stopped reply saved") {
            !viewModel.isStreaming
                && viewModel.current?.messages.last?.state == .interrupted
                && viewModel.current?.messages.last?.content == "partial stopped"
        }
        #expect(journalCount() == 0)
        #expect(viewModel.statusMessage == "stopped")
    }
}
