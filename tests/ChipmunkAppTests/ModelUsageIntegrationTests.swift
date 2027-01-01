import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

private final class UsageFixtureProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var posts: [String: Int] = [:]
    static func count(_ path: String) -> Int { lock.lock(); defer { lock.unlock() }; return posts[path] ?? 0 }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let body: String
        if request.httpMethod == "GET" {
            body = #"{"data":[{"id":"stats-fixture"}]}"#
        } else {
            Self.lock.lock()
            Self.posts[request.url?.path ?? "", default: 0] += 1
            Self.lock.unlock()
            body = """
                data: {"choices":[{"delta":{"content":"fixture reply"}}]}

                data: {"choices":[{"finish_reason":"stop"}]}

                data: {"choices":[],"usage":{"prompt_tokens":12,"completion_tokens":3}}

                data: [DONE]

                """
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor
struct ModelUsageIntegrationTests {
    private func finish(_ model: ChatViewModel) async throws {
        for _ in 0..<400 where model.isGenerating { try await Task.sleep(for: .milliseconds(5)) }
        try #require(!model.isGenerating)
    }

    @Test func chatChipAndEachMiniChipInferenceShareAnActualDurableCap() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [UsageFixtureProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel(); try? FileManager.default.removeItem(at: root) }
        let path = "/" + UUID().uuidString
        let workspace = root.appendingPathComponent("workspace")
        let m = ChatViewModel(store: SessionStore(directory: root.appendingPathComponent("sessions")),
                              miniChipsDirectory: root.appendingPathComponent("team"),
                              workspaceDirectory: workspace, autoLoad: false)
        await m.applyEndpoint(LocalAPIEndpoint("http://127.0.0.1:1234" + path), session: session)
        #expect(m.usage.snapshot().day.requests == 0) // discovery isn't an inference
        try m.usage.setDailyRequestCap(2)
        #expect(m.send("fixture chat"))
        try await finish(m)
        #expect(m.current?.messages.last?.receipt?.inputTokens == 12)
        #expect(m.current?.messages.last?.receipt?.outputTokens == 3)
        m.chip.draft = "fixture Chip"
        m.sendToChip()
        try await finish(m)
        #expect(m.usage.snapshot().day.requests == 2)
        #expect(m.usage.snapshot().day.knownInputTokens == 24 && m.usage.snapshot().day.knownOutputTokens == 6)
        #expect(m.usage.snapshot().localCapRemaining == 0)
        #expect(m.usage.snapshot().nextLocalSlotAt != nil)
        m.chip.draft = "refused by cap"
        m.sendToChip()
        try await finish(m)
        #expect(m.chip.problem?.contains("cap") == true)
        #expect(UsageFixtureProtocol.count(path + "/chat/completions") == 2)
        #expect(m.usage.snapshot().day.requests == 2)
        try m.usage.setDailyRequestCap(nil)
        m.miniChips.draft = "@Scout @Sage check the result"
        try m.miniChips.send(using: m)
        try await finish(m)
        #expect(m.usage.snapshot().day.requests == 4)
        #expect(m.usage.snapshot().day.completed == 4)
        #expect(m.usage.snapshot().day.performance.firstVisibleSamples == 4)
        #expect(m.usage.snapshot().day.performance.elapsedSamples == 4)
        #expect(m.usage.snapshot().day.knownInputTokens == 48 && m.usage.snapshot().day.knownOutputTokens == 12)
        #expect(UsageFixtureProtocol.count(path + "/chat/completions") == 4)
        let restarted = UsageLedger(directory: workspace)
        #expect(restarted.snapshot().day.requests == 4)
        #expect(restarted.snapshot().day.knownInputTokens == 48)
        #expect(restarted.snapshot().day.performance.firstVisibleSamples == 4)
        #expect(restarted.snapshot().providerLimit == nil && restarted.snapshot().providerReset == nil)
    }
}
