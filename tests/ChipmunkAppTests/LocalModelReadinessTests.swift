import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

struct LocalModelReadinessTests {
    @Test func exactJSONRejectsWrappedDuplicateOrIncompleteResults() {
        let response: (String) -> OMLXStreamResult = { .init(fullText: $0, completed: true) }
        #expect(LocalReadinessCase.arithmetic.succeeds(response(#" {"answer": 42} "#)))
        #expect(!LocalReadinessCase.arithmetic.succeeds(response(#"{"answer":41,"answer":42}"#)))
        #expect(!LocalReadinessCase.arithmetic.succeeds(response(#"{"answer":42.0}"#)))
        #expect(!LocalReadinessCase.arithmetic.succeeds(response("Here is the result: {\"answer\":42}")))
        #expect(LocalReadinessCase.emptyCase.succeeds(response(#"{"case":"empty"}"#)))
        #expect(!LocalReadinessCase.emptyCase.succeeds(response(#"{"case":"nonempty"}"#)))
        #expect(LocalReadinessCase.ordering.succeeds(response(#"["alpha", "beta"]"#)))
        #expect(!LocalReadinessCase.ordering.succeeds(response(#"["beta","alpha"]"#)))
        #expect(!LocalReadinessCase.arithmetic.succeeds(.init(fullText: #"{"answer":42}"#, completed: false)))
        #expect(!LocalReadinessCase.arithmetic.succeeds(.init(fullText: #"{"answer":42}"#, completed: true, doneReason: "length")))
    }
    @Test func reportOmitsRawReplyIdentifiesUnknownCountsAndIncompletePlan() {
        let value = LocalReadinessResult(slot: 1, fixture: .ordering, outcome: .incorrect, elapsed: 750,
            firstVisible: 225, inputTokens: nil, outputTokens: 15, syntheticReply: "private-looking-reply-sentinel")
        let report = LocalReadinessResult.report([value], expected: 9)
        #expect(report.contains("0/1 attempted") && report.contains("9 planned") && report.contains("225 ms"))
        #expect(report.contains("unknown in / 15 out") && !report.contains("private-looking-reply-sentinel"))
    }
    @Test func boundedOwnerPreferenceIsNeverWidenedByFixtureCap() {
        let budget = LocalInferenceBudget(time: .oneMinute, output: .eightKiB)
        #expect(budget.tightened(by: .init(time: .thirtySeconds, output: .sixtyFourKiB)) == LocalReadinessRunner.cap)
        #expect(LocalInferenceBudget.unrestricted.tightened(by: LocalReadinessRunner.cap) == LocalReadinessRunner.cap)
        #expect(LocalReadinessRunner.cap.tightened(by: .unrestricted) == LocalReadinessRunner.cap)
    }
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_READINESS_APPLE_LIVE"] == "1"))
    func actualAppleReadinessChecksReportObservedNotAssumedOutcomes() async throws {
        try #require(AppleOnDevice.available)
        let client = OMLXClient(endpoint: .onDevice)
        var results: [LocalReadinessResult] = []
        for fixture in LocalReadinessCase.allCases {
            let result = await LocalReadinessRunner.run(client: client, model: AppleOnDevice.modelID, slot: 0, fixture: fixture)
            print("READINESS \(fixture.rawValue): \(result.outcome.rawValue), elapsed \(result.elapsed), first \(String(describing: result.firstVisible))")
            #expect(result.elapsed >= 0)
            #expect(result.syntheticReply.map { $0.utf8.count <= 8192 } ?? true)
            if let first = result.firstVisible { #expect(first <= result.elapsed) }
            #expect(result.outcome == .correct || result.outcome == .incorrect)
            results.append(result)
        }
        #expect(results.count == 3)
        #expect(results.contains(where: { $0.outcome == .correct }))
    }
}
