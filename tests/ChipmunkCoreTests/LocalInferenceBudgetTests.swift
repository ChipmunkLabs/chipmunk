import Foundation
import Testing
@testable import ChipmunkCore

private actor BudgetProbe {
    private(set) var text = ""
    private(set) var stopped = false
    private(set) var started = false
    private(set) var begins = 0
    private(set) var finishes = 0
    private(set) var interrupted = false
    func append(_ value: String) { text += value }
    func didStop() { stopped = true }
    func didStart() { started = true }
    func begin() -> UUID { begins += 1; return UUID() }
    func finish(_ outcome: ModelUsageHooks.Outcome) {
        finishes += 1
        if case .interrupted = outcome { interrupted = true }
    }
}

struct LocalInferenceBudgetTests {
    @Test func exactUTF8BoundaryRetainsOnlyAcceptedVisibleText() async throws {
        let probe = BudgetProbe()
        let result = try await LocalInferenceRace.run(visibleBytes: 7, timeout: .seconds(2), receive: { await probe.append($0) }) { emit in
            await emit("abc🚀")
            await emit("later")
            return .init(fullText: "abc🚀later", completed: true)
        }
        #expect(result.fullText == "abc🚀")
        #expect(await probe.text == "abc🚀")
        #expect(result.localStop == .visibleOutput && !result.completed && result.disposition == .outputLimit)
        #expect(result.inputTokens == nil && result.outputTokens == nil)
    }

    @Test func splitScalarIsOmittedNotReplacedAndLateTextCannotEscape() async throws {
        let probe = BudgetProbe()
        let result = try await LocalInferenceRace.run(visibleBytes: 5, timeout: .seconds(2), receive: { await probe.append($0) }) { emit in
            await emit("abc🚀")
            await emit("late")
            return .init(fullText: "abc🚀late", completed: true)
        }
        #expect(result.fullText == "abc")
        #expect(await probe.text == "abc")
        #expect(result.localStop == .visibleOutput)
    }

    @Test func exactCompleteAtBoundaryIsNotFalselyInterrupted() async throws {
        let probe = BudgetProbe()
        let result = try await LocalInferenceRace.run(visibleBytes: 7, timeout: .seconds(2), receive: { await probe.append($0) }) { emit in
            await emit("abc🚀")
            return .init(fullText: "abc🚀", completed: true, doneReason: "stop", inputTokens: 4, outputTokens: 3)
        }
        #expect(result.disposition == .complete && result.localStop == nil)
        #expect(await probe.text == "abc🚀")
        #expect(result.inputTokens == 4 && result.outputTokens == 3)
    }

    @Test func timeLimitCancelsWorkerAndWaitsBeforeReturningPartial() async throws {
        let probe = BudgetProbe()
        let result = try await LocalInferenceRace.run(visibleBytes: 1024, timeout: .milliseconds(80), receive: { await probe.append($0) }) { emit in
            await emit("partial")
            do { try await Task.sleep(for: .seconds(5)) }
            catch { await probe.didStop(); throw error }
            await emit("late")
            return .init(fullText: "partiallate", completed: true)
        }
        #expect(result.localStop == .deadline && result.disposition == .incomplete && !result.completed)
        #expect(result.fullText == "partial")
        #expect(await probe.text == "partial")
        #expect(await probe.stopped)
    }

    @Test func ownerCancellationIsNotReportedAsBudgetSuccess() async throws {
        let probe = BudgetProbe()
        let task = Task {
            try await LocalInferenceRace.run(visibleBytes: 1024, timeout: .seconds(5), receive: { await probe.append($0) }) { emit in
                await probe.didStart()
                await emit("partial")
                do { try await Task.sleep(for: .seconds(5)) }
                catch { await probe.didStop(); throw error }
                return .init(fullText: "partial", completed: true)
            }
        }
        for _ in 0..<100 where !(await probe.started) { try await Task.sleep(for: .milliseconds(5)) }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(await probe.stopped)
    }

    @Test func decodedBudgetOnlyAcceptsSupportedPresets() throws {
        let selected = LocalInferenceBudget(time: .oneMinute, output: .thirtyTwoKiB)
        #expect(try JSONDecoder().decode(LocalInferenceBudget.self, from: JSONEncoder().encode(selected)) == selected)
        #expect(selected.time.seconds == 60 && selected.output.bytes == 32768)
        #expect(!LocalInferenceBudget.unrestricted.enabled)
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(LocalInferenceBudget.self, from: Data(#"{"time":-1,"output":4}"#.utf8))
        }
    }
    @Test func actualLocalClientUsesBudgetSnapshotAndMetersInterruptedOnce() async throws {
        let id = UUID().uuidString
        let prefix = String(repeating: "x", count: 8 * 1024 - 2)
        let original = prefix + "🚀tail"
        let body = "data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"\(original)\"},\"finish_reason\":null}]}\n\n" +
            "data: {\"choices\":[{\"index\":0,\"delta\":{},\"finish_reason\":\"stop\"}]}\n\n"
        StubURLProtocol.register(id: id, status: 200, body: body)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel(); StubURLProtocol.unregister(id: id) }
        let endpoint = try #require(LocalAPIEndpoint("http://127.0.0.1:1234/\(id)/v1"))
        let probe = BudgetProbe()
        let hooks = ModelUsageHooks(begin: { _, _ in await probe.begin() },
                                    finish: { _, outcome, _, _ in await probe.finish(outcome) },
                                    localBudget: { LocalInferenceBudget(output: .eightKiB) })
        let client = OMLXClient(endpoint: endpoint, session: session, usage: hooks)
        let result = try await client.streamChat(model: "fixture", messages: [.init(position: 1, role: .user, content: "Synthetic", state: .complete)]) { delta in
            await probe.append(delta)
        }
        #expect(result.localStop == .visibleOutput && result.disposition == .outputLimit)
        #expect(result.fullText == prefix)
        #expect(await probe.text == prefix)
        #expect(await probe.begins == 1)
        #expect(await probe.finishes == 1)
        #expect(await probe.interrupted)
        // No policy is imposed on independently created default clients.
        let standard = OMLXClient(endpoint: endpoint, session: session)
        let full = try await standard.streamChat(model: "fixture", messages: [.init(position: 1, role: .user, content: "Synthetic", state: .complete)]) { _ in }
        #expect(full.disposition == .complete && full.fullText == original)
    }

}

struct LocalInferenceBudgetDeviceTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_LOCAL_BUDGET_LIVE"] == "1"))
    func actualAppleModelKeepsUserSelectedResponseBoundary() async throws {
        try #require(AppleOnDevice.available)
        let probe = BudgetProbe()
        let hooks = ModelUsageHooks(begin: { _, _ in await probe.begin() },
                                    finish: { _, outcome, _, _ in await probe.finish(outcome) },
                                    localBudget: { .init(time: .thirtySeconds, output: .eightKiB) })
        let client = OMLXClient(endpoint: .onDevice, usage: hooks)
        let began = ContinuousClock.now
        let result = try await client.streamChat(model: AppleOnDevice.modelID,
            messages: [.init(position: 1, role: .user,
                content: "Write a numbered list of 500 distinct fictional practice source-file names, with one short sentence describing each practice exercise. Use only invented project content; keep listing without commentary.", state: .complete)]) { delta in
            await probe.append(delta)
        }
        print("ACTUAL LOCAL BUDGET elapsed=\(ContinuousClock.now-began) bytes=\(result.fullText.utf8.count) stop=\(String(describing: result.localStop)) disposition=\(result.disposition)")
        #expect(result.fullText.utf8.count <= 8 * 1024)
        #expect(await probe.text == result.fullText)
        #expect(await probe.begins == 1)
        #expect(await probe.finishes == 1)
        if result.localStop != nil {
            #expect(!result.completed && result.disposition != .complete)
            #expect(await probe.interrupted)
        }
        // Independent short deadline fixture on the real system model: use
        // the same structured race as the user-selected 30s preset, without
        // waiting 30s merely for a cancellation test.
        let shortProbe = BudgetProbe()
        let shortClient = OMLXClient(endpoint: .onDevice)
        let stopped = try await LocalInferenceRace.run(visibleBytes: 8192, timeout: .milliseconds(120),
            receive: { await shortProbe.append($0) }) { receive in
                try await shortClient.streamChat(model: AppleOnDevice.modelID,
                    messages: [.init(position: 1, role: .user, content: "Explain how to write a small unit test for a fictional calculator in ten paragraphs.", state: .complete)], onDelta: receive)
        }
        print("ACTUAL APPLE CANCELLATION stop=\(String(describing: stopped.localStop)) disposition=\(stopped.disposition)")
        #expect(stopped.localStop == .deadline && !stopped.completed && stopped.disposition == .incomplete)
        #expect(await shortProbe.text == stopped.fullText)
        let next = try await shortClient.streamChat(model: AppleOnDevice.modelID,
            messages: [.init(position: 1, role: .user, content: "Reply with one color name.", state: .complete)]) { _ in }
        #expect(next.disposition == .complete)
        print("ACTUAL APPLE CANCELLATION follow-up completed")
    }
}
