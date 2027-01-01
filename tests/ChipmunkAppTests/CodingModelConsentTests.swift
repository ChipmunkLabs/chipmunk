import Foundation
import Testing
import CryptoKit
import ChipmunkCore
@testable import ChipmunkApp

/// No shared fixture queue or real accounts. The mock local server reports
/// an exact digest of the actual decoded system/user strings and model ID.
private final class ConsentTransportProtocol: URLProtocol {
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var counts: [String: Int] = [:]
        func record(_ model: String) { lock.lock(); counts[model, default: 0] += 1; lock.unlock() }
        func count(_ model: String) -> Int { lock.lock(); defer { lock.unlock() }; return counts[model, default: 0] }
    }
    private static let counter = Counter()
    static func calls(_ model: String) -> Int { counter.count(model) }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let stream = request.httpBody.map(InputStream.init(data:)) ?? request.httpBodyStream else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotDecodeContentData)); return
        }
        stream.open(); defer { stream.close() }
        guard let object = try? JSONSerialization.jsonObject(with: stream) as? [String: Any],
              let model = object["model"] as? String, let messages = object["messages"] as? [[String: String]],
              messages.count == 2, messages[0]["role"] == "system", messages[1]["role"] == "user",
              let system = messages[0]["content"], let prompt = messages[1]["content"], let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotDecodeContentData)); return
        }
        Self.counter.record(model)
        let digest = Self.fingerprint(model, system, prompt, effort: object["reasoning_effort"] as? String)
        let sse = "data: {\"choices\":[{\"delta\":{\"content\":\"\(digest)\"}}]}\n\ndata: {\"choices\":[{\"delta\":{},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n"
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/event-stream"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(sse.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
    static func fingerprint(_ model: String, _ system: String, _ prompt: String, effort: String? = nil) -> String {
        let exact = model + "\u{0}" + system + "\u{0}" + prompt + "\u{0}" + (effort.map { "requested:" + $0 } ?? "default")
        return SHA256.hash(data: Data(exact.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

@MainActor
struct CodingModelConsentTests {
    private func prepared(prompt: String = "exact prompt\r\nCafe\u{301}", system: String = "exact system", route: String = "http://localhost:1234/v1",
                          model: String = "first", root: Data = Data(repeating: 9, count: 32), session: String? = "private-chat", snapshot: UUID, purpose: CodingPreparedModelRequest.Purpose = .guided, effort: String? = nil, clientID: UUID = UUID(uuidString: "F8277850-4311-4B89-86C1-E43024ECAF42")!, generation: LocalGenerationContract = .plainText) throws -> CodingPreparedModelRequest {
        .init(prompt: prompt, instructions: system, endpoint: try #require(LocalAPIEndpoint(route)), model: model,
              rootIdentity: root, session: session, snapshot: snapshot, purpose: purpose, effort: effort, clientID: clientID, generation: generation)
    }

    @Test func consentBindsEveryExactByteRouteScopeAndSnapshotAndExpiresOnceOnly() throws {
        let snapshot = UUID(), now = Date(timeIntervalSince1970: 10_000)
        let original = try prepared(snapshot: snapshot)
        let alternatives = try [prepared(prompt: "exact prompt\nCafe\u{301}", snapshot: snapshot),
                                prepared(prompt: "exact prompt\r\nCafé", snapshot: snapshot),
                                prepared(system: "exact system ", snapshot: snapshot),
                                prepared(route: "http://127.0.0.1:1234/v1", snapshot: snapshot),
                                prepared(model: "second", snapshot: snapshot),
                                prepared(root: Data(repeating: 8, count: 32), snapshot: snapshot),
                                prepared(session: nil, snapshot: snapshot),
                                prepared(snapshot: snapshot, purpose: .planner),
                                prepared(snapshot: snapshot, effort: "high"),
                                prepared(snapshot: snapshot, clientID: UUID()),
                                prepared(snapshot: snapshot, generation: .appleTargetedEdits),
                                prepared(snapshot: UUID())]
        for changed in alternatives {
            let consent = CodingModelConsent(reviewed: original, now: now)
            #expect(consent.permits(original, now: now))
            #expect(!consent.permits(changed, now: now))
            #expect(consent.consume(changed, now: now) == nil)
            #expect(consent.consume(original, now: now) == nil)
        }
        let expired = CodingModelConsent(reviewed: original, now: now)
        #expect(expired.consume(original, now: now.addingTimeInterval(180)) == nil)
        #expect(expired.consume(original, now: now) == nil)
        // A rollback of the wall clock cannot extend the elapsed
        // monotonic approval lifetime.
        let clockRollback = CodingModelConsent(reviewed: original, now: now)
        let laterMonotonic = ContinuousClock.now.advanced(by: .seconds(181))
        #expect(!clockRollback.permits(original, now: now.addingTimeInterval(1), monotonicNow: laterMonotonic))
        #expect(clockRollback.consume(original, now: now.addingTimeInterval(1), monotonicNow: laterMonotonic) == nil)
        #expect(clockRollback.consume(original, now: now) == nil)
        let beforeIssue = CodingModelConsent(reviewed: original, now: now)
        #expect(beforeIssue.consume(original, now: now.addingTimeInterval(-1)) == nil)
        let approval = CodingModelConsent(reviewed: original, now: now)
        #expect(approval.consume(original, now: now.addingTimeInterval(179)) != nil)
        #expect(approval.consume(original, now: now) == nil)
    }

    @Test func authorizedTransportSendsExactlyReviewedContentOneTimeAndRefusesChangedRoute() async throws {
        let snapshot = UUID(), endpoint = try #require(LocalAPIEndpoint("http://localhost:1234/v1"))
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ConsentTransportProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let client = OMLXClient(endpoint: endpoint, session: session)
        let request = try prepared(snapshot: snapshot, clientID: client.reviewedClientID)
        let stale = try #require(CodingModelConsent(reviewed: request).consume(request))
        var staleChecks = 0
        await #expect(throws: ProjectProblem.self) {
            _ = try await stale.stream(client: client) { staleChecks += 1; throw ProjectProblem("Synthetic route changed before dispatch") }
        }
        #expect(staleChecks == 1)
        await #expect(throws: ProjectProblem.self) { _ = try await stale.stream(client: client) { } }
        let approval = try #require(CodingModelConsent(reviewed: request).consume(request))
        var validations = 0
        let response = try await approval.stream(client: client) { validations += 1 }
        #expect(response == ConsentTransportProtocol.fingerprint(request.model, request.instructions, request.prompt))
        #expect(validations == 2)
        await #expect(throws: ProjectProblem.self) { _ = try await approval.stream(client: client) { validations += 1 } }
        #expect(validations == 2)
        let changedAfter = try #require(CodingModelConsent(reviewed: request).consume(request))
        var afterChecks = 0
        await #expect(throws: ProjectProblem.self) {
            _ = try await changedAfter.stream(client: client) {
                afterChecks += 1
                if afterChecks == 2 { throw ProjectProblem("Synthetic route changed before reply staging") }
            }
        }
        #expect(afterChecks == 2)
        let expiredDuringValidation = try #require(CodingModelConsent(reviewed: request).consume(request))
        var preflight = 0
        await #expect(throws: ProjectProblem.self) {
            _ = try await expiredDuringValidation.stream(client: client, monotonicNow: {
                ContinuousClock.now.advanced(by: .seconds(preflight == 0 ? 0 : 181))
            }) { preflight += 1 }
        }
        #expect(preflight == 1)
        await #expect(throws: ProjectProblem.self) { _ = try await expiredDuringValidation.stream(client: client) {} }
    }

    @Test(arguments: [LocalGenerationContract.appleTargetedEdits, .applePythonRepair])
    func appleContractCannotFallBackToActualHTTPTransportAndApprovalIsConsumed(_ contract: LocalGenerationContract) async throws {
        let snapshot = UUID(), id = "typed-contract-fixture-" + UUID().uuidString
        let endpoint = try #require(LocalAPIEndpoint("http://localhost:1234/v1"))
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ConsentTransportProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let client = OMLXClient(endpoint: endpoint, session: session)
        let structured = try prepared(model: id, snapshot: snapshot, clientID: client.reviewedClientID, generation: contract)
        let plain = try prepared(model: id, snapshot: snapshot, clientID: client.reviewedClientID)
        #expect(structured.digest != plain.digest)
        var checks = 0
        let auth = try #require(CodingModelConsent(reviewed: structured).consume(structured))
        await #expect(throws: ProjectProblem.self) { _ = try await auth.stream(client: client) { checks += 1 } }
        #expect(checks == 0 && ConsentTransportProtocol.calls(id) == 0)
        await #expect(throws: ProjectProblem.self) { _ = try await auth.stream(client: client) { checks += 1 } }
        #expect(checks == 0 && ConsentTransportProtocol.calls(id) == 0)
        let fresh = try #require(CodingModelConsent(reviewed: plain).consume(plain))
        let actual = try await fresh.stream(client: client) {}
        #expect(actual == ConsentTransportProtocol.fingerprint(id, plain.instructions, plain.prompt))
        #expect(ConsentTransportProtocol.calls(id) == 1)
    }

    @Test func exactReviewedReasoningEffortReachesActualTransportAndCannotBeSwapped() async throws {
        let snapshot = UUID(), endpoint = try #require(LocalAPIEndpoint("http://localhost:1234/v1"))
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ConsentTransportProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let client = OMLXClient(endpoint: endpoint, session: session)
        let review = try prepared(snapshot: snapshot, effort: "high", clientID: client.reviewedClientID)
        let changed = try prepared(snapshot: snapshot, effort: "low", clientID: client.reviewedClientID)
        let wrong = CodingModelConsent(reviewed: review)
        #expect(!wrong.permits(changed) && wrong.consume(changed) == nil && wrong.consume(review) == nil)
        let authorization = try #require(CodingModelConsent(reviewed: review).consume(review))
        let response = try await authorization.stream(client: client) {}
        #expect(response == ConsentTransportProtocol.fingerprint(review.model, review.instructions, review.prompt, effort: "high"))
        #expect(response != ConsentTransportProtocol.fingerprint(review.model, review.instructions, review.prompt))
    }

    @Test func wrongActualClientEndpointCannotStartAndCannotReplayExactConsumedConsent() async throws {
        let snapshot = UUID(), id = "route-fixture-" + UUID().uuidString
        let endpoint = try #require(LocalAPIEndpoint("http://localhost:1234/v1"))
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ConsentTransportProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let wrongEndpoint = try #require(LocalAPIEndpoint("http://127.0.0.1:1234/v1"))
        let wrong = OMLXClient(endpoint: wrongEndpoint, session: session)
        let correct = OMLXClient(endpoint: endpoint, session: session)
        // Even a payload with the wrong client's UUID must reject the wrong endpoint.
        let request = try prepared(model: id, snapshot: snapshot, clientID: wrong.reviewedClientID)
        let authorization = try #require(CodingModelConsent(reviewed: request).consume(request))
        var validations = 0
        #expect(ConsentTransportProtocol.calls(id) == 0)
        await #expect(throws: ProjectProblem.self) { _ = try await authorization.stream(client: wrong) { validations += 1 } }
        #expect(validations == 0 && ConsentTransportProtocol.calls(id) == 0)
        await #expect(throws: ProjectProblem.self) { _ = try await authorization.stream(client: correct) { validations += 1 } }
        #expect(validations == 0 && ConsentTransportProtocol.calls(id) == 0)
        let correctReview = try prepared(model: id, snapshot: snapshot, clientID: correct.reviewedClientID)
        let sameEndpointReplacement = OMLXClient(endpoint: endpoint, session: session)
        let replacementAttempt = try #require(CodingModelConsent(reviewed: correctReview).consume(correctReview))
        await #expect(throws: ProjectProblem.self) { _ = try await replacementAttempt.stream(client: sameEndpointReplacement) { validations += 1 } }
        #expect(validations == 0 && ConsentTransportProtocol.calls(id) == 0)
        await #expect(throws: ProjectProblem.self) { _ = try await replacementAttempt.stream(client: correct) { validations += 1 } }
        #expect(validations == 0 && ConsentTransportProtocol.calls(id) == 0)
        let fresh = try #require(CodingModelConsent(reviewed: correctReview).consume(correctReview))
        _ = try await fresh.stream(client: correct) {}
        #expect(ConsentTransportProtocol.calls(id) == 1)
    }

    @Test func advertisedContextUsesExactTextBytesAndOnlyRoughTokenProxy() throws {
        let request = try prepared(prompt: "🦊한글\r\n", system: "system", snapshot: UUID())
        let bytes = request.prompt.utf8.count + request.instructions.utf8.count
        let unknown = request.budget(advertised: nil)
        #expect(unknown.textBytes == bytes && unknown.roughTokens == (bytes + 3) / 4)
        #expect(unknown.advertisedContext == nil && !unknown.nearAdvertisedWindow)
        let near = request.budget(advertised: unknown.roughTokens)
        #expect(near.nearAdvertisedWindow)
        #expect(!request.budget(advertised: 1000).nearAdvertisedWindow)
    }

}
