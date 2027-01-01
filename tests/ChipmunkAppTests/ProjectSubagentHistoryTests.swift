import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

@MainActor
struct ProjectSubagentHistoryTests {
    private func fixturePlan(_ f: ScratchProject) throws -> ProjectSubagentPlan {
        try f.write("Source.swift", "let SOURCE_SNAPSHOT_ONLY_MARKER = true")
        let root = try ProjectFolderScope(f.url)
        let index = ProjectIndex(root: root, entries: [ProjectEntry(id: "Source.swift")])
        let request = try ProjectQuestion(question: "Inspect the constant.", names: ["Source.swift"], index: index)
        return try ProjectSubagentPlan(request: request, workers: [.investigator, .tester], synthesizes: true)
    }

    @Test func completedReceiptsSurviveReopeningAndAreScopedByProjectAndRoute() async throws {
        let f = ScratchProject(), other = ScratchProject()
        defer { f.cleanup(); other.cleanup() }
        try other.write("Other.swift", "let x = 1")
        let plan = try fixturePlan(f)
        let scope = ProjectSubagentScope(root: plan.request.root, endpoint: .onDevice)
        let route = try #require(LocalAPIEndpoint("http://127.0.0.1:1234/v1"))
        let differentRoute = ProjectSubagentScope(root: plan.request.root, endpoint: route)
        let differentProject = ProjectSubagentScope(root: try ProjectFolderScope(other.url), endpoint: .onDevice)
        let directory = f.parent.appendingPathComponent("workspace")
        var id: UUID?
        do {
            let history = ProjectSubagentHistory(directory: directory)
            let review = ProjectSubagentReview(plan: plan, modelName: "Fixture", history: history, scope: scope)
            await review.run(stillCurrent: { true }, send: { _, _, receive in
                receive("Result marker")
                return "Result marker"
            })
            #expect(review.completedCount == 3 && review.historySaved)
            let record = try #require(history.reports(in: scope).first)
            id = record.id
            #expect(record.phase == .finished && record.completedCount == 3)
            #expect(record.report == review.report)
            #expect(history.reports(in: differentRoute).isEmpty && history.reports(in: differentProject).isEmpty)
            #expect(throws: ProjectProblem.self) { try history.rename(record.id, in: differentRoute, to: "Cross-route") }
            #expect(throws: ProjectProblem.self) { try history.delete(record.id, in: differentProject) }
            let stored = try String(contentsOf: directory.appendingPathComponent("code-subagents.json"), encoding: .utf8)
            #expect(!stored.contains("SOURCE_SNAPSHOT_ONLY_MARKER"))
            #expect(!stored.contains(f.url.path))
            #expect(!stored.contains(LocalAPIEndpoint.onDevice.url.absoluteString))
            try history.rename(record.id, in: scope, to: "Reviewed constant")
        }
        let reopened = ProjectSubagentHistory(directory: directory)
        let savedID = try #require(id)
        let record = try #require(reopened.report(savedID, in: scope))
        #expect(record.title == "Reviewed constant" && record.phase == .finished)
        #expect(record.report.contains("Result marker"))
        try reopened.delete(savedID, in: scope)
        #expect(reopened.reports(in: scope).isEmpty)
        #expect(try plan.request.root.read("Source.swift").sameVersion(as: plan.request.files[0]))
    }

    @Test func activeReceiptsRecoverAsInterruptedWithoutReplayAndKeepLastCheckpoint() throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        let plan = try fixturePlan(f)
        let scope = ProjectSubagentScope(root: plan.request.root, endpoint: .onDevice)
        let directory = f.parent.appendingPathComponent("workspace")
        let created = Date()
        var record = ProjectSubagentRecord(id: UUID(), scope: scope, created: created, updated: created,
            title: "Review", modelName: "Fixture", brief: plan.request.question, paths: ["Source.swift"],
            results: [.init(role: .investigator), .init(role: .tester), .init(role: nil)], phase: .working)
        do {
            let history = ProjectSubagentHistory(directory: directory)
            try history.begin(record)
            record.results[0].state = .complete
            record.results[0].text = "completed finding"
            record.results[1].state = .running
            record.results[1].text = "partial checkpoint"
            record.updated = Date()
            try history.checkpoint(record)
            // No actual sender is running in this crash fixture.
            history.finishReviewLease(record.id)
        }
        let reopened = ProjectSubagentHistory(directory: directory)
        let recovered = try #require(reopened.report(record.id, in: scope))
        #expect(recovered.phase == .interrupted)
        #expect(recovered.results.map(\.state) == [.complete, .interrupted, .interrupted])
        #expect(recovered.results[1].text == "partial checkpoint")
        #expect(recovered.report.contains("No model calls were replayed"))
        #expect(recovered.results[2].issue == "No request was started.")
        #expect(throws: ProjectProblem.self) { try reopened.checkpoint(record) }
    }

    @Test func damagedHistoryPausesDispatchAndRetainsOriginalBytes() async throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        let plan = try fixturePlan(f)
        let scope = ProjectSubagentScope(root: plan.request.root, endpoint: .onDevice)
        let directory = f.parent.appendingPathComponent("workspace")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("code-subagents.json")
        let damaged = Data("broken history bytes".utf8)
        try damaged.write(to: url)
        let history = ProjectSubagentHistory(directory: directory)
        #expect(history.issue != nil && history.records.isEmpty)
        let review = ProjectSubagentReview(plan: plan, modelName: "Fixture", history: history, scope: scope)
        var calls = 0
        await review.run(stillCurrent: { true }, send: { _, _, _ in calls += 1; return "should not dispatch" })
        #expect(calls == 0 && review.historyIssue != nil)
        #expect(try Data(contentsOf: url) == damaged)
    }
}
