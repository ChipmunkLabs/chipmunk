import Foundation
import Testing
@testable import ChipmunkCore

// OMLXClient's stream and error-mapping logic, tested against a stubbed
// transport so the completion gate is verified without a server. The rule
// under test: a stream that ends without an explicit finish record is
// reported as incomplete with its partial text preserved — never complete.
//
// Each test registers its response under a unique id embedded in the URL
// path, so parallel tests can never observe each other's responses.

// A URLProtocol that replays the response registered for the request's id
// (the first path component). The registry is lock-protected.
final class StubURLProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var responses: [String: (status: Int, body: Data)] = [:]

    static func register(id: String, status: Int, body: String) {
        lock.lock(); defer { lock.unlock() }
        responses[id] = (status, Data(body.utf8))
    }
    static func unregister(id: String) {
        lock.lock(); defer { lock.unlock() }
        responses.removeValue(forKey: id)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let id = request.url?.path.split(separator: "/").first.map(String.init) ?? ""
        StubURLProtocol.lock.lock()
        let response = StubURLProtocol.responses[id]
        StubURLProtocol.lock.unlock()
        guard let (status, body) = response else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        let http = HTTPURLResponse(
            url: request.url!,
            statusCode: status,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "text/event-stream"]
        )!
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

struct OMLXClientTests {
    private func contentChunk(_ content: String) -> String {
        "data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"\(content)\"},\"finish_reason\":null}]}\n\n"
    }
    private func finishChunk(_ reason: String = "stop") -> String {
        "data: {\"choices\":[{\"index\":0,\"delta\":{},\"finish_reason\":\"\(reason)\"}]}\n\n"
    }
    private let doneSentinel = "data: [DONE]\n\n"

    private func messages() -> [ChatMessage] {
        [ChatMessage(position: 1, role: .user, content: "hi", state: .complete)]
    }

    // Lock-protected accumulator for onDelta tokens, mirroring the app's
    // draftReply. onDelta is called sequentially from one stream, but the
    // sink is read from the test after the stream returns, so a lock keeps
    // the read/write race-free and satisfies @Sendable.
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

    // Registers `body` under a fresh unique id and returns a client pointed at
    // a base URL containing that id, plus the session backing it. The caller
    // must unregister the id and invalidate the session when done (the tests do
    // so with defer); an un-invalated session keeps its resources alive until
    // every task completes.
    private func stubbedClient(id: String, status: Int, body: String) -> (OMLXClient, URLSession) {
        StubURLProtocol.register(id: id, status: status, body: body)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: config)
        let client = OMLXClient(baseURL: URL(string: "http://stub.local/\(id)")!, session: session)
        return (client, session)
    }

    @Test func validStreamReturnsCompleted() async throws {
        let id = UUID().uuidString
        let (client, session) = stubbedClient(
            id: id,
            status: 200,
            body: contentChunk("Hello") + contentChunk(" world") + finishChunk() + doneSentinel
        )
        defer {
            session.invalidateAndCancel()
            StubURLProtocol.unregister(id: id)
        }
        let sink = TokenSink()
        let result = try await client.streamChat(model: "stub", messages: messages()) { token in
            sink.append(token)
        }
        #expect(result.completed)
        #expect(result.fullText == "Hello world")
        #expect(result.doneReason == "stop")
        #expect(result.malformed == 0)
        #expect(sink.current == "Hello world")
    }

    @Test func truncatedStreamThrowsIncompleteAndKeepsPartial() async throws {
        // The stream ends without a finish chunk. The client must throw
        // .incomplete carrying the partial text, never report completion.
        let id = UUID().uuidString
        let (client, session) = stubbedClient(id: id, status: 200, body: contentChunk("Hello") + contentChunk(" world"))
        defer {
            session.invalidateAndCancel()
            StubURLProtocol.unregister(id: id)
        }
        do {
            _ = try await client.streamChat(model: "stub", messages: messages()) { _ in }
            Issue.record("expected .incomplete to be thrown")
        } catch let error as ModelServerError {
            guard case .incomplete(let partialText, let malformed) = error else {
                Issue.record("expected .incomplete, got \(error)")
                return
            }
            #expect(partialText == "Hello world")
            #expect(malformed == 0)
        }
    }

    @Test func doneSentinelWithoutFinishChunkThrowsIncomplete() async throws {
        // [DONE] alone is not a completion record.
        let id = UUID().uuidString
        let (client, session) = stubbedClient(id: id, status: 200, body: contentChunk("Hello") + doneSentinel)
        defer {
            session.invalidateAndCancel()
            StubURLProtocol.unregister(id: id)
        }
        do {
            _ = try await client.streamChat(model: "stub", messages: messages()) { _ in }
            Issue.record("expected .incomplete to be thrown")
        } catch let error as ModelServerError {
            guard case .incomplete(let partialText, _) = error else {
                Issue.record("expected .incomplete, got \(error)")
                return
            }
            #expect(partialText == "Hello")
        }
    }

    @Test func non2xxThrowsHttpStatusWithDetail() async throws {
        let id = UUID().uuidString
        let (client, session) = stubbedClient(id: id, status: 400, body: "{\"error\":{\"message\":\"model not found\"}}")
        defer {
            session.invalidateAndCancel()
            StubURLProtocol.unregister(id: id)
        }
        do {
            _ = try await client.streamChat(model: "stub", messages: messages()) { _ in }
            Issue.record("expected .httpStatus to be thrown")
        } catch let error as ModelServerError {
            guard case .httpStatus(let code, let detail) = error else {
                Issue.record("expected .httpStatus, got \(error)")
                return
            }
            #expect(code == 400)
            #expect(detail == "model not found")
        }
    }

    @Test func unexpectedModelsResponseThrowsTransport() async throws {
        let id = UUID().uuidString
        let (client, session) = stubbedClient(id: id, status: 200, body: "{\"unexpected\":true}")
        defer {
            session.invalidateAndCancel()
            StubURLProtocol.unregister(id: id)
        }
        do {
            _ = try await client.listModels()
            Issue.record("expected .transport to be thrown")
        } catch let error as ModelServerError {
            guard case .transport(let message) = error else {
                Issue.record("expected .transport, got \(error)")
                return
            }
            #expect(message == "The local server returned an invalid or ambiguous model catalog.")
        }
    }

    @Test func oversizedLineThrowsTransport() async throws {
        // A single SSE line over the 1 MiB bound must fail as a transport
        // error rather than grow memory without limit.
        let hugeContent = String(repeating: "a", count: OMLXClient.maxLineBytes + 10)
        let id = UUID().uuidString
        let (client, session) = stubbedClient(
            id: id,
            status: 200,
            body: "data: {\"choices\":[{\"delta\":{\"content\":\"\(hugeContent)\"}}]}\n\n"
        )
        defer {
            session.invalidateAndCancel()
            StubURLProtocol.unregister(id: id)
        }
        do {
            _ = try await client.streamChat(model: "stub", messages: messages()) { _ in }
            Issue.record("expected a size-limit error to be thrown")
        } catch let error as ModelServerError {
            guard case .transport(let message) = error else {
                Issue.record("expected .transport, got \(error)")
                return
            }
            #expect(message == "stream exceeded size limit")
        }
    }
}