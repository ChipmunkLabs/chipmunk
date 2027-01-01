import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

@MainActor
struct ProjectSubagentTimelineTests {
    private func plan(_ f: ScratchProject) throws -> (ProjectSubagentPlan, ProjectIndex) {
        try f.write("Source.swift", "let fixture = 7")
        let root = try ProjectFolderScope(f.url)
        let index = ProjectIndex(root: root, entries: [ProjectEntry(id: "Source.swift")])
        let request = try ProjectQuestion(question: "Inspect the constant.", names: ["Source.swift"], index: index)
        return (try ProjectSubagentPlan(request: request, workers: [.investigator, .tester], synthesizes: true), index)
    }

    @Test func dispatchClaimAndFirstOutputAreDurableAndTerminalRowsImmutable() async throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        let (plan, _) = try plan(f)
        let scope = ProjectSubagentScope(root: plan.request.root, endpoint: .onDevice)
        let directory = f.parent.appendingPathComponent("workspace")
        var id: UUID?
        var receipt: ProjectSubagentLifecycle?
        var reportText: String?
        do {
            let history = ProjectSubagentHistory(directory: directory)
            let review = ProjectSubagentReview(plan: plan, modelName: "Fixture", history: history, scope: scope)
            var calls = 0
            await review.run(stillCurrent: { true }, send: { _, _, receive in
                let record = try #require(history.reports(in: scope).first)
                let running = try #require(record.results.first(where: { $0.state == .running }))
                #expect(running.lifecycle?.claimedAt != nil)
                #expect(running.lifecycle?.firstOutputAt == nil)
                #expect(running.lifecycle?.terminalAt == nil)
                #expect(record.results.prefix(calls).allSatisfy { $0.state == .complete && $0.lifecycle?.terminalAt != nil })
                receive("Observed ")
                let partial = try #require(history.reports(in: scope).first?.results.first(where: { $0.id == running.id }))
                #expect(partial.lifecycle?.firstOutputAt != nil)
                #expect(partial.text == "Observed ")
                receive("report")
                calls += 1
                return "Observed report"
            })
            #expect(calls == 3 && review.historySaved)
            let record = try #require(history.reports(in: scope).first)
            #expect(record.results.allSatisfy { $0.lifecycle?.terminalAt != nil })
            #expect(record.report.contains("First visible output"))
            #expect(record.report.contains("terminal observation"))
            #expect(record.report == review.report)
            id = record.id
            receipt = record.results[0].lifecycle
            reportText = record.report
        }
        let history = ProjectSubagentHistory(directory: directory)
        let savedID = try #require(id)
        let reopened = try #require(history.report(savedID, in: scope), "History reopen: \(history.issue ?? "no reported issue")")
        #expect(reopened.results[0].lifecycle == receipt)
        #expect(reopened.report == reportText)
    }

    @Test func recoveryPreservesUncertainClaimAndContinuationKeepsPriorTimesExactly() async throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        let (plan, index) = try plan(f)
        let scope = ProjectSubagentScope(root: plan.request.root, endpoint: .onDevice)
        let directory = f.parent.appendingPathComponent("workspace")
        let start = Date(timeIntervalSinceNow: -15)
        var rows = plan.startingResults()
        for i in rows.indices { rows[i].lifecycle = .init(queuedAt: start) }
        var record = ProjectSubagentRecord(id: UUID(), scope: scope, created: start, updated: start,
            title: "Review", modelName: "Fixture", brief: plan.request.question, paths: ["Source.swift"],
            results: rows, phase: .working, sourceReceipts: plan.sourceReceipts)
        do {
            let history = ProjectSubagentHistory(directory: directory)
            try history.begin(record)
            record.results[0].state = .running
            record.results[0].lifecycle?.claim(at: start.addingTimeInterval(1))
            record.updated = start.addingTimeInterval(1)
            try history.checkpoint(record)
            record.results[0].text = "Retained output"
            record.results[0].lifecycle?.observeOutput(at: start.addingTimeInterval(2))
            record.updated = start.addingTimeInterval(2)
            try history.checkpoint(record)
            var forged = record
            forged.results[0].lifecycle?.claimedAt = start
            #expect(throws: ProjectProblem.self) { try history.checkpoint(forged) }
            forged = record
            forged.results[0].text = "Replaced partial"
            #expect(throws: ProjectProblem.self) { try history.checkpoint(forged) }
            record.results[0].state = .complete
            record.results[0].lifecycle?.finish(at: start.addingTimeInterval(3))
            record.results[1].state = .running
            record.results[1].lifecycle?.claim(at: start.addingTimeInterval(3))
            record.results[1].text = "Uncertain partial"
            record.results[1].lifecycle?.observeOutput(at: start.addingTimeInterval(4))
            record.updated = start.addingTimeInterval(4)
            try history.checkpoint(record)
            history.finishReviewLease(record.id)
        }
        let history = ProjectSubagentHistory(directory: directory)
        let recovered = try #require(history.report(record.id, in: scope))
        #expect(recovered.phase == .interrupted)
        #expect(recovered.results[0].lifecycle == record.results[0].lifecycle)
        #expect(recovered.results[1].lifecycle?.claimedAt == record.results[1].lifecycle?.claimedAt)
        #expect(recovered.results[1].lifecycle?.terminalAt != nil)
        #expect(recovered.results[2].lifecycle?.claimedAt == nil && recovered.results[2].lifecycle?.terminalAt != nil)
        #expect(recovered.report.contains("No recorded dispatch"))
        let continued = try ProjectSubagentPlan(continuing: recovered, currentScope: scope, modelName: "Fixture", index: index)
        let review = ProjectSubagentReview(plan: continued, modelName: "Fixture", history: history, scope: scope)
        var calls = 0
        await review.run(stillCurrent: { true }, send: { _, prompt, receive in
            #expect(!prompt.contains("Uncertain partial"))
            receive("Fresh output")
            calls += 1
            return "Fresh output"
        })
        #expect(calls == 2 && review.historySaved)
        let saved = try #require(history.reports(in: scope).first)
        #expect(saved.results[0].sameReceipt(as: recovered.results[0]))
        #expect(saved.results[1].lifecycle?.claimedAt != recovered.results[1].lifecycle?.claimedAt)
    }

    @Test func repeatedTerminalTimelinesReopenWithoutOwnerDeinitOrRetry() async throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        let (plan, _) = try plan(f)
        let scope = ProjectSubagentScope(root: plan.request.root, endpoint: .onDevice)
        for iteration in 0..<32 {
            let directory = f.parent.appendingPathComponent("timeline-roundtrip-\(iteration)")
            let owner = ProjectSubagentHistory(directory: directory)
            let review = ProjectSubagentReview(plan: plan, modelName: "Fixture", history: owner, scope: scope)
            await review.run(stillCurrent: { true }, send: { _, _, receive in
                receive("Partial "); receive("reply"); return "Partial reply"
            })
            try #require(review.historySaved, "Terminal save failed: \(owner.issue ?? "no reported issue")")
            let expected = try #require(owner.reports(in: scope).first)
            // Retain the completed owner deliberately. A second reader must
            // succeed immediately; no timing wait, retry or deinit is needed.
            let reader = ProjectSubagentHistory(directory: directory)
            let actual = try #require(reader.report(expected.id, in: scope),
                                      "Round trip \(iteration) failed: \(reader.issue ?? "no reported issue")")
            #expect(actual == expected)
            withExtendedLifetime(owner) {}
        }
    }
}
