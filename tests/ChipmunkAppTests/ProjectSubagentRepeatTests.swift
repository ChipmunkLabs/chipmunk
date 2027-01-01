import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

@MainActor
struct ProjectSubagentRepeatTests {
    @Test func latestSourcesNewFullLineupAndNoBaselineAnswersSupplied() async throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        try f.write("Source.swift", "let value = OLD_SOURCE_MARKER")
        try f.write("Reference.txt", "unchanged requirements")
        let root = try ProjectFolderScope(f.url)
        let oldIndex = ProjectIndex(root: root, entries: [.init(id: "Source.swift"), .init(id: "Reference.txt")])
        let request = try ProjectQuestion(question: "Check the value", names: ["Source.swift", "Reference.txt"], index: oldIndex)
        let lineup: [ProjectSubagentWorkerSetup] = [
            .init(role: .investigator, modelID: "first", focus: "investigate exact value"),
            .init(role: .tester, modelID: "second", focus: "review boundary cases")
        ]
        let plan = try ProjectSubagentPlan(request: request, workers: [.investigator, .tester],
                                           synthesizes: false, workerSetups: lineup)
        let endpoint = try #require(LocalAPIEndpoint("http://localhost:1234/v1"))
        let scope = ProjectSubagentScope(root: root, endpoint: endpoint)
        let history = ProjectSubagentHistory(directory: f.parent.appendingPathComponent("reviews"))
        let first = ProjectSubagentReview(plan: plan, modelName: "first", history: history, scope: scope)
        await first.run(stillCurrent: { true }, modelsAvailable: { _ in true }, routedSend: { id, _, prompt, receive in
            #expect(prompt.contains("OLD_SOURCE_MARKER"))
            let answer = "BASELINE_PRIVATE_ANSWER_" + id
            receive(answer); return answer
        })
        let baseline = try #require(history.reports(in: scope).first)
        #expect(baseline.canRepeat && !baseline.canContinue)
        let previous = try #require(baseline.sourceReceipts)
        try f.write("Source.swift", "let value = NEW_SOURCE_MARKER")
        // Index order may change; keep the original numbered path order and
        // the actual current index snapshot, rather than reusing stale files.
        let currentIndex = ProjectIndex(root: root, entries: [.init(id: "Reference.txt"), .init(id: "Source.swift")])
        let repeatPlan = try ProjectSubagentPlan(repeating: baseline, currentScope: scope, modelName: "first", index: currentIndex)
        #expect(repeatPlan.request.source == currentIndex.snapshot)
        #expect(repeatPlan.request.files.map(\.id) == baseline.paths)
        #expect(repeatPlan.workerSetups == lineup && repeatPlan.callCount == 2)
        #expect(repeatPlan.sourceReceipts[0] != previous[0] && repeatPlan.sourceReceipts[1] == previous[1])
        #expect(repeatPlan.startingResults().allSatisfy { $0.state == .queued && $0.text.isEmpty })
        #expect(!repeatPlan.workerPrompt.contains("OLD_SOURCE_MARKER"))
        #expect(history.reports(in: scope).count == 1)
        let repeated = ProjectSubagentReview(plan: repeatPlan, modelName: "first", history: history, scope: scope)
        var calls: [String] = []
        await repeated.run(stillCurrent: { true }, modelsAvailable: { _ in true }, routedSend: { id, system, prompt, receive in
            calls.append(id)
            #expect(prompt.contains("NEW_SOURCE_MARKER"))
            #expect(!prompt.contains("BASELINE_PRIVATE_ANSWER") && !system.contains("BASELINE_PRIVATE_ANSWER"))
            let answer = "NEW_INDEPENDENT_ANSWER_" + id
            receive(answer); return answer
        })
        #expect(calls == ["first", "second"] && repeated.historySaved)
        let fresh = try #require(history.reports(in: scope).first)
        #expect(fresh.matchesRepeatBaseline(baseline))
        #expect(fresh.continuation == nil)
        #expect(fresh.report.contains("Earlier baseline responses were not supplied"))
        #expect(fresh.report == repeated.report)
        let comparison = try ProjectSubagentRepeatComparison(baseline: baseline, current: fresh)
        #expect(comparison.sources.map(\.unchanged) == [false, true])
        #expect(comparison.pairs.allSatisfy { !$0.exactOutputMatch })
        #expect(comparison.pairs[0].previousText.contains("BASELINE_PRIVATE_ANSWER"))
        #expect(comparison.pairs[0].currentText.contains("NEW_INDEPENDENT_ANSWER"))
        // A baseline can be deleted by the owner without erasing child
        // evidence. A prepared-but-not-dispatched repeat cannot proceed.
        let pending = try ProjectSubagentPlan(repeating: baseline, currentScope: scope, modelName: "first", index: currentIndex)
        try history.delete(baseline.id, in: scope)
        #expect(history.report(fresh.id, in: scope)?.repeatLink?.baselineID == baseline.id)
        let denied = ProjectSubagentReview(plan: pending, modelName: "first", history: history, scope: scope)
        await denied.run(stillCurrent: { true }, modelsAvailable: { _ in true }, routedSend: { _, _, _, _ in
            Issue.record("Deleted baseline must not authorize new calls."); return "unexpected"
        })
        #expect(history.reports(in: scope).count == 1)
        #expect(denied.historyIssue != nil)
    }

    @Test func continuedRepeatRetainsOnlyFreshRepeatReceiptAndOriginalBaselineComparison() async throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        try f.write("Source.swift", "let value = 1")
        let root = try ProjectFolderScope(f.url)
        let index = ProjectIndex(root: root, entries: [.init(id: "Source.swift")])
        let scope = ProjectSubagentScope(root: root, endpoint: .onDevice)
        let request = try ProjectQuestion(question: "Review the number", names: ["Source.swift"], index: index)
        let plan = try ProjectSubagentPlan(request: request, workers: [.reviewer, .tester], synthesizes: true)
        let history = ProjectSubagentHistory(directory: f.parent.appendingPathComponent("reviews"))
        let baselineReview = ProjectSubagentReview(plan: plan, modelName: "Fixture", history: history, scope: scope)
        await baselineReview.run(stillCurrent: { true }, send: { _, _, receive in
            receive("BASELINE_ONLY"); return "BASELINE_ONLY"
        })
        let baseline = try #require(history.reports(in: scope).first)
        let repeatedPlan = try ProjectSubagentPlan(repeating: baseline, currentScope: scope, modelName: "Fixture", index: index)
        let repeated = ProjectSubagentReview(plan: repeatedPlan, modelName: "Fixture", history: history, scope: scope)
        var calls = 0
        await repeated.run(stillCurrent: { calls < 2 }, send: { _, _, receive in
            calls += 1
            if calls == 1 { receive("FRESH_RETAINED"); return "FRESH_RETAINED" }
            receive("FRESH_PARTIAL"); throw ProjectProblem("Synthetic interruption")
        })
        let origin = try #require(history.reports(in: scope).first)
        #expect(origin.repeatLink?.baselineID == baseline.id)
        #expect(origin.canContinue && origin.completedWorkers.count == 1)
        let continuation = try ProjectSubagentPlan(continuing: origin, currentScope: scope, modelName: "Fixture", index: index)
        #expect(continuation.repetition?.link == origin.repeatLink && continuation.callCount == 2)
        let resumed = ProjectSubagentReview(plan: continuation, modelName: "Fixture", history: history, scope: scope)
        await resumed.run(stillCurrent: { true }, send: { _, prompt, receive in
            #expect(!prompt.contains("BASELINE_ONLY") && !prompt.contains("FRESH_PARTIAL"))
            receive("FRESH_FINISHED"); return "FRESH_FINISHED"
        })
        let child = try #require(history.reports(in: scope).first)
        #expect(child.matchesContinuation(of: origin))
        #expect(child.matchesRepeatBaseline(baseline))
        #expect(child.completedCount == 3)
        #expect(child.results[0].sameReceipt(as: origin.results[0]))
        #expect(try ProjectSubagentRepeatComparison(baseline: baseline, current: child).sources.allSatisfy(\.unchanged))
    }
}
