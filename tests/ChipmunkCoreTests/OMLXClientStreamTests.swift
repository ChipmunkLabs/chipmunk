import Foundation
import Testing
@testable import ChipmunkCore

// Checkpoint 2: the stream cases checkpoint 1's single-shot stub could not
// express — data delivered in multiple chunks (split SSE and split multi-byte
// UTF-8), and cancellation after partial output.
//
// The stub here can deliver a stream in several `didLoad` calls, can hold a
// stream open (stall), and can be released on demand so a stalled stream is
// torn down explicitly during cleanup.
//
// No test in this file awaits a stream task directly. Awaiting `.value` on a
// task suspended on an unbounded continuation hangs forever when the
// cancellation it is waiting to observe never propagates, which would block
// the whole suite. Instead, every stream task records its outcome in a
// lock-protected mailbox, and the test polls that mailbox under an external
// deadline: a stream that fails to respond to cancellation within the
// deadline is a prompt test failure, never a hang.
//
// Every test owns the session it creates and cancels its stream task in a
// deferred cleanup. Cancelling a task and invalidating a session are both
// synchronous and bounded — they flag the task and tear down the session
// without waiting for the task to finish — so a non-cooperative task cannot
// stall the cleanup or the suite.

// A URLProtocol that replays a scripted sequence of byte chunks, can hold the
// stream open after the last chunk, and can be released on demand. Scripts
// are keyed by the first path component and guarded by a lock, so parallel
// tests never see each other's scripts. Live (stalled) instances are tracked
// per id so a test can force the stub to finish even when the client never
// observes the cancellation.
final class ChunkedURLProtocol: URLProtocol {
    struct Script: Sendable {
        var chunks: [Data]
        var stallAfterChunks: Bool
    }

    private static let lock = NSLock()
    private static var scripts: [String: Script] = [:]
    private static var live: [String: [ChunkedURLProtocol]] = [:]

    static func register(id: String, chunks: [Data], stallAfterChunks: Bool) {
        lock.lock(); scripts[id] = Script(chunks: chunks, stallAfterChunks: stallAfterChunks); lock.unlock()
    }
    static func unregister(id: String) {
        lock.lock()
        scripts[id] = nil
        live[id] = nil
        lock.unlock()
    }

    /// Ends every stalled stream for `id` the same way a server closing the
    /// connection would, so the client's byte iteration terminates even when
    /// task cancellation never propagates to the underlying URL task.
    /// Idempotent, and safe to call from any test cleanup path.
    static func release(id: String) {
        lock.lock()
        let instances = live[id] ?? []
        live[id] = nil
        lock.unlock()
        for instance in instances {
            instance.finish()
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    private var streamID: String?
    private let finishLock = NSLock()
    private var finished = false

    override func startLoading() {
        let id = request.url?.path.split(separator: "/").first.map(String.init) ?? ""
        // Remember the id so stopLoading can deregister this instance from the
        // live registry. Written once here, before the instance is published,
        // and only read afterwards, so no lock is needed on the field itself.
        streamID = id
        ChunkedURLProtocol.lock.lock()
        let script = ChunkedURLProtocol.scripts[id]
        if let script, script.stallAfterChunks {
            ChunkedURLProtocol.live[id, default: []].append(self)
        }
        ChunkedURLProtocol.lock.unlock()
        guard let script else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        let http = HTTPURLResponse(
            url: request.url!,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "text/event-stream"]
        )!
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)

        for chunk in script.chunks {
            client?.urlProtocol(self, didLoad: chunk)
        }
        if script.stallAfterChunks {
            // Hold the stream open by never calling urlProtocolDidFinishLoading.
            // The test can release the stub on demand, and any cancellation
            // that propagates to the underlying URL task also ends the
            // iteration, so the client never waits on this stream forever.
            return
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {
        // The client tore the connection down; the stub is no longer live.
        finishLock.lock()
        let id = streamID
        finished = true
        finishLock.unlock()
        if let id {
            ChunkedURLProtocol.lock.lock()
            ChunkedURLProtocol.live[id]?.removeAll { $0 === self }
            ChunkedURLProtocol.lock.unlock()
        }
    }

    /// Delivers the stub's final callback once, ending the stall. Later calls
    /// are no-ops, so concurrent cleanup paths cannot double-fire.
    private func finish() {
        finishLock.lock()
        let wasFinished = finished
        finished = true
        finishLock.unlock()
        guard !wasFinished else { return }
        client?.urlProtocolDidFinishLoading(self)
    }
}

// Raised when the harness's bounded wait expires. A stream that never produces
// the expected outcome is a test failure, not a reason to stall the suite.
private struct HarnessTimeout: Error {
    let message: String
}

// Lock-protected mailbox a stream task records its outcome in. The test polls
// the mailbox under an external deadline instead of awaiting the stream task
// directly: awaiting `.value` on a task suspended on a continuation that
// cancellation never resumes hangs forever, and a hung task blocks the suite.
private final class OutcomeBox<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<T, any Error>?

    func set(_ result: Result<T, any Error>) {
        lock.lock(); self.result = result; lock.unlock()
    }

    /// Removes and returns the recorded outcome, if one exists.
    func take() -> Result<T, any Error>? {
        lock.lock(); defer { lock.unlock() }
        let result = self.result
        self.result = nil
        return result
    }
}

// Signals the first time an onDelta token is observed, so a test can wait
// until genuine partial output exists before it cancels. The wait is bounded
// (a deadline turns a missing token into a prompt failure instead of a hang)
// and cancellation-aware (a cancelled waiting task tears the wait down instead
// of leaving a suspended continuation behind).
private final class TokenProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var received = false

    func signalReceived() {
        lock.lock()
        received = true
        lock.unlock()
    }

    /// Waits until a token is observed, or throws `HarnessTimeout` if the
    /// token has not arrived within `timeout`.
    func waitUntilReceived(timeout: Duration, pollNanoseconds: UInt64 = 5_000_000) async throws {
        let deadline = ContinuousClock.now + timeout
        while true {
            try Task.checkCancellation()
            if checkReceived() { return }
            if ContinuousClock.now >= deadline {
                throw HarnessTimeout(message: "token wait timed out")
            }
            try await Task.sleep(nanoseconds: pollNanoseconds)
        }
    }

    private func checkReceived() -> Bool {
        lock.lock(); defer { lock.unlock() }
        return received
    }
}

// Lock-protected gate the stream task must pass through before it can touch
// the network. The parent applies the cancellation and only then opens the
// gate, so a stream task provably cannot call `streamChat` on an
// uncancelled task. Waiting on the gate is deliberately not cancellation-
// aware: the cancellation is the event being waited for, and the parent's
// own bounded poll of the outcome box guarantees the harness terminates
// whether or not the gate ever opens.
private final class CancellationGate: @unchecked Sendable {
    private let lock = NSLock()
    private var open = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    /// Opens the gate, releasing every waiting stream task.
    func close() {
        lock.lock()
        open = true
        let waiting = waiters
        waiters = []
        lock.unlock()
        for waiter in waiting { waiter.resume() }
    }

    /// Suspends until the gate opens.
    func waitUntilOpen() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            if open {
                lock.unlock()
                continuation.resume()
            } else {
                waiters.append(continuation)
                lock.unlock()
            }
        }
    }
}

// Lock-protected accumulator for onDelta tokens, mirroring the app's
// draftReply.
private final class TokenSink: @unchecked Sendable {
    private let lock = NSLock()
    private var text = ""
    func append(_ token: String) {
        lock.lock(); text += token; lock.unlock()
    }
    var current: String {
        lock.lock(); defer { lock.unlock() }
        return text
    }
}

struct OMLXClientStreamTests {
    private func contentChunk(_ content: String) -> String {
        "data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"\(content)\"},\"finish_reason\":null}]}\n\n"
    }
    private func finishChunk(_ reason: String = "stop") -> String {
        "data: {\"choices\":[{\"index\":0,\"delta\":{},\"finish_reason\":\"\(reason)\"}]}\n\n"
    }
    private func messages() -> [ChatMessage] {
        [ChatMessage(position: 1, role: .user, content: "hi", state: .complete)]
    }

    // Creates a client backed by a fresh ephemeral session. The session is
    // returned alongside the client so the test can invalidate it on every
    // exit path; a session left un-invalated keeps its delegate queue alive
    // until every task completes, which a stalled stub can delay indefinitely.
    private func clientAndSession(id: String) -> (OMLXClient, URLSession) {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ChunkedURLProtocol.self]
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 60
        let session = URLSession(configuration: config)
        let client = OMLXClient(
            baseURL: URL(string: "http://stub.local/\(id)")!,
            session: session
        )
        return (client, session)
    }

    /// Polls the mailbox until an outcome arrives or `timeout` expires. A
    /// stream task that fails to record an outcome within the deadline is a
    /// prompt failure, never a hang.
    private func waitOutcome<T>(
        from box: OutcomeBox<T>,
        timeout: Duration,
        pollNanoseconds: UInt64 = 2_000_000
    ) async throws -> T {
        let deadline = ContinuousClock.now + timeout
        while true {
            try Task.checkCancellation()
            if let result = box.take() {
                return try result.get()
            }
            if ContinuousClock.now >= deadline {
                throw HarnessTimeout(message: "outcome record timed out after \(timeout)")
            }
            try await Task.sleep(nanoseconds: pollNanoseconds)
        }
    }

    // MARK: - Split SSE / split UTF-8

    /// A multi-byte character split across chunk boundaries must reassemble.
    /// The client buffers bytes until a newline, so a 4-byte character whose
    /// bytes straddle two chunks is still decoded as one token.
    @Test func multiByteCharacterSplitAcrossChunksReassembles() async throws {
        // U+1F680 rocket: F0 9F 9A 80 in UTF-8. Split the byte stream right
        // after the rocket's leading byte so its remaining bytes land in the
        // next chunk. In valid UTF-8 a leading byte >= 0xF0 only starts a
        // 4-byte character, so the first 0xF0 in the stream is the rocket.
        let rocket = "\u{1F680}"
        let full = "a\(rocket)b"
        // A content line carrying the rocket, then a finish record so the
        // stream can actually complete.
        let stream = contentChunk(full) + finishChunk()
        let bytes = Array(stream.utf8)
        let rocketOffset = bytes.firstIndex { $0 == 0xF0 }!
        let chunk1 = Data(bytes[0...rocketOffset]) // includes the leading F0
        let chunk2 = Data(bytes[(rocketOffset + 1)...]) // 9F 9A 80 ...
        ChunkedURLProtocol.register(id: "split-utf8", chunks: [chunk1, chunk2], stallAfterChunks: false)
        let (client, session) = self.clientAndSession(id: "split-utf8")
        defer {
            session.invalidateAndCancel()
            ChunkedURLProtocol.unregister(id: "split-utf8")
        }

        let result = try await client.streamChat(model: "stub", messages: messages()) { _ in }
        #expect(result.completed)
        #expect(result.fullText == full)
    }

    /// The same stream delivered one byte at a time must produce the same
    /// result as one chunk: the client reassembles at newline boundaries.
    @Test func chunkedByByteDeliveryMatchesSingleChunk() async throws {
        let body = contentChunk("Hello") + contentChunk(" world") + finishChunk()
        let bodyBytes = Array(body.utf8)
        let oneByteChunks = (0..<bodyBytes.count).map { i in Data([bodyBytes[i]]) }
        ChunkedURLProtocol.register(id: "chunked", chunks: oneByteChunks, stallAfterChunks: false)
        let (client, session) = self.clientAndSession(id: "chunked")
        defer {
            session.invalidateAndCancel()
            ChunkedURLProtocol.unregister(id: "chunked")
        }

        let result = try await client.streamChat(model: "stub", messages: messages()) { _ in }
        #expect(result.completed)
        #expect(result.fullText == "Hello world")
        #expect(result.doneReason == "stop")
    }

    /// A finish record split across two chunks is still recognized: the
    /// completion gate keys on the parsed record, not on chunk alignment.
    @Test func finishRecordSplitAcrossChunksStillCompletes() async throws {
        let finish = finishChunk()
        let finishBytes = Array(finish.utf8)
        let mid = finishBytes.count / 2
        ChunkedURLProtocol.register(id: "split-finish", chunks: [Data(finishBytes[0..<mid]), Data(finishBytes[mid...])], stallAfterChunks: false)
        let (client, session) = self.clientAndSession(id: "split-finish")
        defer {
            session.invalidateAndCancel()
            ChunkedURLProtocol.unregister(id: "split-finish")
        }

        let result = try await client.streamChat(model: "stub", messages: messages()) { _ in }
        #expect(result.completed)
        #expect(result.doneReason == "stop")
    }

    // MARK: - Cancellation after partial output

    /// Cancelling the task after the first chunk throws CancellationError,
    /// never reporting the partial output as complete.
    @Test func cancellationAfterPartialOutputThrows() async throws {
        let id = "cancel"
        // Deliver one chunk, then hold the stream open. The test cancels while
        // the stub holds the stream, so there is genuine partial output.
        ChunkedURLProtocol.register(id: id, chunks: [Data(contentChunk("Hello").utf8)], stallAfterChunks: true)

        let (client, session) = self.clientAndSession(id: id)
        let sink = TokenSink()
        let probe = TokenProbe()
        let outcome = OutcomeBox<OMLXStreamResult>()
        let stream = Task {
            do {
                let value = try await client.streamChat(model: "stub", messages: messages()) { token in
                    sink.append(token)
                    probe.signalReceived()
                }
                outcome.set(.success(value))
            } catch {
                outcome.set(.failure(error))
            }
        }

        // Whether the test passes or fails, the task, session, and stub must
        // not outlive it. Cancelling the task and invalidating the session are
        // both synchronous and bounded: they flag the task and tear down the
        // session without waiting for the task to finish, so a non-cooperative
        // task cannot stall the cleanup.
        defer {
            stream.cancel()
            session.invalidateAndCancel()
            ChunkedURLProtocol.release(id: id)
            ChunkedURLProtocol.unregister(id: id)
        }

        // Wait until the first chunk has actually produced a token. The wait
        // is bounded: if the stub never delivers a token, the test fails
        // promptly instead of hanging, and the deferred cleanup cancels the
        // task and releases the stub either way.
        try await probe.waitUntilReceived(timeout: .seconds(5))
        stream.cancel()

        // Observe the outcome while the stub still holds the stream open: if
        // the cancellation genuinely reaches the underlying request, the
        // client records its cancellation outcome within the deadline,
        // without the test ever releasing the stall. Releasing the stub is
        // cleanup that runs only after the outcome is observed (or the
        // deadline expires), never a step that can rescue the assertion.
        do {
            let result = try await waitOutcome(from: outcome, timeout: .seconds(5))
            Issue.record("expected cancellation to throw, got completed result with \(result.fullText.count) chars")
        } catch is CancellationError {
            // Expected: the client maps task cancellation to CancellationError.
        } catch {
            Issue.record("expected CancellationError, got \(error)")
        }
        // The partial output was captured before cancellation.
        #expect(sink.current == "Hello")
    }

    /// A task already cancelled before the stream starts must not emit tokens
    /// or report completion.
    @Test func alreadyCancelledTaskDoesNotStream() async throws {
        let id = "pre-cancel"
        ChunkedURLProtocol.register(id: id, chunks: [Data((contentChunk("Hi") + finishChunk()).utf8)], stallAfterChunks: false)

        let (client, session) = self.clientAndSession(id: id)
        let sink = TokenSink()
        let gate = CancellationGate()
        let outcome = OutcomeBox<OMLXStreamResult>()
        let stream = Task {
            // The gate only opens after the parent has applied the
            // cancellation, so this task provably cannot call `streamChat`
            // on an uncancelled task.
            await gate.waitUntilOpen()
            do {
                let value = try await client.streamChat(model: "stub", messages: messages()) { token in
                    sink.append(token)
                }
                outcome.set(.success(value))
            } catch {
                outcome.set(.failure(error))
            }
        }

        // Apply the cancellation, then release the stream task: the task is
        // flagged cancelled before its first turn on the network, so any token
        // or completion it produces would be a contract violation, not a race.
        stream.cancel()
        gate.close()

        // Whether the test passes or fails, the task, session, and stub must
        // not outlive it. Cancelling the task and invalidating the session are
        // both synchronous and bounded: they flag the task and tear down the
        // session without waiting for the task to finish.
        defer {
            stream.cancel()
            session.invalidateAndCancel()
            ChunkedURLProtocol.release(id: id)
            ChunkedURLProtocol.unregister(id: id)
        }

        do {
            let result = try await waitOutcome(from: outcome, timeout: .seconds(5))
            Issue.record("expected cancellation to throw, got completed result with \(result.fullText.count) chars")
        } catch is CancellationError {
            // Expected: the client maps task cancellation to CancellationError.
        } catch {
            Issue.record("expected CancellationError, got \(error)")
        }
        // No tokens were emitted before the cancellation took effect.
        #expect(sink.current.isEmpty)
    }
}
