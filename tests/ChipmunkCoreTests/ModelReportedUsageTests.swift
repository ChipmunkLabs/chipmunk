import Foundation
import Testing
@testable import ChipmunkCore

private actor UsageProofRecorder {
    var begins = 0
    var completions: [(String, ReportedModelUsage)] = []
    func begin() -> UUID { begins += 1; return UUID() }
    func finish(_ outcome: ModelUsageHooks.Outcome, _ input: Int?, _ output: Int?) {
        let name: String
        switch outcome { case .completed: name = "complete"; case .failed: name = "failed"
        case .cancelled: name = "cancelled"; case .interrupted: name = "interrupted" }
        completions.append((name, .init(input: input, output: output)))
    }
}

struct ModelReportedUsageTests {
    @Test func actualLocalInterruptedStreamRetainsOnlyReportedCounts() async throws {
        let id = UUID().uuidString, recorder = UsageProofRecorder()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel(); StubURLProtocol.unregister(id: id) }
        let hooks = ModelUsageHooks(begin: { _,_ in await recorder.begin() },
            finish: { _, outcome, input, output in await recorder.finish(outcome, input, output) })
        let endpoint = try #require(LocalAPIEndpoint("http://localhost:1234/" + id))
        let client = OMLXClient(endpoint: endpoint, session: session, usage: hooks)
        let partial = """
        data: {"choices":[{"delta":{"content":"partial"},"finish_reason":null}]}

        data: {"choices":[],"usage":{"prompt_tokens":17,"completion_tokens":3}}

        """ + "\n"
        StubURLProtocol.register(id: id, status: 200, body: partial)
        let messages = [ChatMessage(position: 1, role: .user, content: "test", state: .complete)]
        let updates = ReportedModelUsageWitness()
        do {
            _ = try await client.streamChat(model: "fixture", messages: messages, reportUsage: { input, output in
                _ = updates.record(input: input, output: output)
            }) { _ in }
            Issue.record("Truncated fixture must not appear complete")
        } catch let issue as ModelServerError {
            if case .incomplete(let text, _) = issue { #expect(text == "partial") }
            else { Issue.record("Wrong failure: \(issue.localizedDescription)") }
        }
        #expect(await recorder.begins == 1)
        let completion = try #require(await recorder.completions.first)
        #expect(completion.0 == "interrupted")
        #expect(completion.1 == .init(input: 17, output: 3))
        #expect(updates.current == .init(input: 17, output: 3))
        // A second incomplete attempt with no usage must stay unknown.
        StubURLProtocol.register(id: id, status: 200, body: #"data: {"choices":[{"delta":{"content":"other"},"finish_reason":null}]}"# + "\n\n")
        await #expect(throws: ModelServerError.self) { try await client.streamChat(model: "fixture", messages: messages) { _ in } }
        let next = try #require(await recorder.completions.last)
        #expect(next.1 == .init())
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_APPLE_CONTEXT_LIVE"] == "1"))
    func actualAppleTokenizerStopsOversizedRequestBeforeMetering() async throws {
        guard ProcessInfo.processInfo.environment["CHIPMUNK_APPLE_CONTEXT_LIVE"] == "1",
              #available(macOS 26.4, *), AppleOnDevice.available else { return }
        let short = [ChatMessage(position: 1, role: .user, content: "Explain a binary search.", state: .complete)]
        let long = [ChatMessage(position: 1, role: .user, content: String(repeating: "one two three four five six seven eight nine ten ", count: 1500), state: .complete)]
        let first = try await AppleOnDevice.contextCheck(model: AppleOnDevice.modelID, messages: short, system: "Answer succinctly.")
        #expect(first.inputTokens != nil && !first.exceeded)
        let large = try await AppleOnDevice.contextCheck(model: AppleOnDevice.modelID, messages: long, system: "Answer succinctly.")
        #expect(large.exceeded && large.reservedOutput > 0)
        let recorder = UsageProofRecorder()
        let hooks = ModelUsageHooks(begin: { _,_ in await recorder.begin() },
            finish: { _, outcome, input, output in await recorder.finish(outcome, input, output) })
        let client = OMLXClient(endpoint: .onDevice, usage: hooks)
        await #expect(throws: AppleOnDevice.Issue.tooLong) { try await client.streamChat(model: AppleOnDevice.modelID, messages: long) { _ in } }
        #expect(await recorder.begins == 0)
        #expect(await recorder.completions.isEmpty)
    }
}
