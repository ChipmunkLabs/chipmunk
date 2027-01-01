import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

@MainActor
struct ProjectSubagentLeaseTests {
    private func fixture(_ f: ScratchProject) throws -> (ProjectSubagentScope, ProjectSubagentRecord, URL) {
        try f.write("Source.swift", "let value = 1")
        let root = try ProjectFolderScope(f.url)
        let index = ProjectIndex(root: root, entries: [.init(id: "Source.swift")])
        let question = try ProjectQuestion(question: "Review source", names: ["Source.swift"], index: index)
        let plan = try ProjectSubagentPlan(request: question, workers: [.reviewer, .tester], synthesizes: false)
        let scope = ProjectSubagentScope(root: root, endpoint: .onDevice)
        let now = Date()
        let row = ProjectSubagentRecord(id: UUID(), scope: scope, created: now, updated: now, title: "Review",
            modelName: "Fixture", brief: question.question, paths: ["Source.swift"], results: plan.startingResults(),
            phase: .working, sourceReceipts: plan.sourceReceipts)
        return (scope, row, f.parent.appendingPathComponent("workspace"))
    }

    @Test func liveClaimExcludesSecondWriterButInertOpenHistoryDoesNotBlockReopen() throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        let (scope, original, dir) = try fixture(f)
        let owner = ProjectSubagentHistory(directory: dir)
        let stale = ProjectSubagentHistory(directory: dir)
        #expect(owner.issue == nil && stale.issue == nil)
        var record = original
        try owner.begin(record)
        let archived = dir.appendingPathComponent("code-subagents.json")
        let bytes = try Data(contentsOf: archived)
        // A competing pre-opened owner cannot claim the same archive, and a
        // fresh instance cannot recover live work while the active lease is held.
        #expect(throws: ProjectProblem.self) { try stale.begin(record) }
        let blocked = ProjectSubagentHistory(directory: dir)
        #expect(blocked.issue != nil && blocked.records.isEmpty)
        #expect(try Data(contentsOf: archived) == bytes)
        record.results[0].state = .complete; record.results[0].text = "first"
        record.results[1].state = .complete; record.results[1].text = "second"
        record.phase = .finished; record.updated = max(record.created, Date())
        try owner.checkpoint(record)
        // Owner intentionally remains strongly referenced. Its finished lease
        // must be released independent of optimizer/ARC or autorelease timing.
        let reader = ProjectSubagentHistory(directory: dir)
        #expect(reader.report(record.id, in: scope) == record)
        #expect(try owner.currentReportForEvidence(record.id, in: scope) == record)
        try reader.rename(record.id, in: scope, to: "Newer name")
        let updated = try Data(contentsOf: archived)
        #expect(throws: ProjectProblem.self) { _ = try owner.currentReportForEvidence(record.id, in: scope) }
        #expect(throws: ProjectProblem.self) { try owner.rename(record.id, in: scope, to: "Stale overwrite") }
        #expect(try Data(contentsOf: archived) == updated)
        #expect(owner.issue?.contains("another instance") == true)
        #expect(ProjectSubagentHistory(directory: dir).report(record.id, in: scope)?.title == "Newer name")
        withExtendedLifetime(owner) {}
    }

    @Test func endedActiveLeaseAllowsExactlyOneRecoveryAndRetainsPriorPartialBytes() throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        let (scope, initial, dir) = try fixture(f)
        let crashed = ProjectSubagentHistory(directory: dir)
        var record = initial
        try crashed.begin(record)
        record.results[0].state = .running
        record.results[0].text = "Certain local partial; uncertain request"
        record.updated = max(record.created, Date())
        try crashed.checkpoint(record)
        #expect(ProjectSubagentHistory(directory: dir).issue != nil)
        // Simulate quiesced owner/process exit without final receipt.
        // No model runs in this manually constructed fixture.
        crashed.finishReviewLease(record.id)
        let recovered = ProjectSubagentHistory(directory: dir)
        let saved = try #require(recovered.report(record.id, in: scope))
        #expect(saved.phase == .interrupted)
        #expect(saved.results[0].text == record.results[0].text)
        #expect(saved.results[0].issue?.contains("may have run") == true)
        #expect(saved.results[1].issue == "No request was started.")
        #expect(throws: ProjectProblem.self) { try crashed.checkpoint(record) }
        let bytes = try Data(contentsOf: dir.appendingPathComponent("code-subagents.json"))
        let nextReader = ProjectSubagentHistory(directory: dir)
        #expect(nextReader.report(record.id, in: scope) == saved)
        #expect(try Data(contentsOf: dir.appendingPathComponent("code-subagents.json")) == bytes)
        withExtendedLifetime(crashed) {}
    }
}
