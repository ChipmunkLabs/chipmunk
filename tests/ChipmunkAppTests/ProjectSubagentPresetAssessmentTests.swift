import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

@MainActor
struct ProjectSubagentPresetAssessmentTests {
    private func scope(_ f: ScratchProject, route: LocalAPIEndpoint = .onDevice) throws -> ProjectSubagentScope {
        ProjectSubagentScope(root: try ProjectFolderScope(f.url), endpoint: route)
    }

    @Test func rolePresetIsExplicitScopedAndDoesNotStoreTaskOrSourceInformation() throws {
        let f = ScratchProject(), other = ScratchProject()
        defer { f.cleanup(); other.cleanup() }
        try f.write("PrivateSource.swift", "SOURCE_SENTINEL")
        try other.write("Other.swift", "different")
        let local = try scope(f, route: #require(LocalAPIEndpoint("http://localhost:1234/v1")))
        let differentRoute = try scope(f, route: .onDevice)
        let differentProject = try scope(other, route: #require(LocalAPIEndpoint("http://localhost:1234/v1")))
        let history = ProjectSubagentHistory(directory: f.parent.appendingPathComponent("reviews"))
        let setup = ProjectSubagentPresetDraft(workerSetups: [
            .init(role: .investigator, modelID: "first", focus: "Trace state transitions"),
            .init(role: .tester, modelID: "second", focus: "Check boundary cases")
        ], execution: .two, format: .patchCandidates)
        #expect(setup.valid(scope: local))
        #expect(!setup.valid(scope: differentRoute))
        #expect(history.rolePresets.isEmpty && history.records.isEmpty)
        let saved = try history.saveRolePreset(name: "Arithmetic team", scope: local, settings: setup)
        #expect(history.records.isEmpty)
        #expect(history.rolePresets(in: local) == [saved])
        #expect(history.rolePresets(in: differentProject).isEmpty && history.rolePresets(in: differentRoute).isEmpty)
        #expect(throws: ProjectProblem.self) { _ = try history.saveRolePreset(name: "arithmetic TEAM", scope: local, settings: setup) }
        #expect(throws: ProjectProblem.self) { _ = try history.saveRolePreset(name: "Invalid Apple parallel", scope: differentRoute, settings: setup) }
        let bytes = try String(contentsOf: f.parent.appendingPathComponent("reviews/code-subagents.json"), encoding: .utf8)
        #expect(!bytes.contains("SOURCE_SENTINEL") && !bytes.contains("PrivateSource.swift") && !bytes.contains(f.url.path))
        #expect(!bytes.contains("http://localhost:1234/v1"))
        let reopened = ProjectSubagentHistory(directory: f.parent.appendingPathComponent("reviews"))
        #expect(reopened.rolePreset(saved.id, in: local)?.settings == setup)
        #expect(reopened.rolePreset(saved.id, in: differentRoute) == nil)
        try reopened.deleteRolePreset(saved.id, in: local)
        #expect(reopened.rolePresets.isEmpty)
        #expect(throws: ProjectProblem.self) { try history.deleteRolePreset(saved.id, in: local) }
        #expect(ProjectSubagentHistory(directory: f.parent.appendingPathComponent("reviews")).rolePresets.isEmpty)
    }

    @Test func exactLocatedOwnerAssessmentPersistsSeparatelyAndRejectsForgedOrStaleClaim() async throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        try f.write("Fixture.swift", "let first = true\nlet value = 1\nlet last = true\n")
        let root = try ProjectFolderScope(f.url)
        let index = ProjectIndex(root: root, entries: [.init(id: "Fixture.swift")])
        let scope = ProjectSubagentScope(root: root, endpoint: .onDevice)
        let other = ProjectSubagentScope(root: root, endpoint: try #require(LocalAPIEndpoint("http://localhost:1234/v1")))
        let request = try ProjectQuestion(question: "Review the fixture", names: ["Fixture.swift"], index: index)
        let plan = try ProjectSubagentPlan(request: request, workers: [.reviewer, .tester], synthesizes: false, format: .sourceLocated)
        let reply = #"{"summary":"reviewed","findings":[{"file":1,"quote":"let value = 1","priority":"blocker","title":"Inspect value","detail":"Check the expected number","check":""},{"file":1,"quote":"not in source","priority":"concern","title":"Unlocated claim","detail":"Not established","check":"Run a unit test"}]}"#
        let directory = f.parent.appendingPathComponent("reviews")
        let history = ProjectSubagentHistory(directory: directory)
        let review = ProjectSubagentReview(plan: plan, modelName: "Fixture", history: history, scope: scope)
        await review.run(stillCurrent: { true }, send: { _, _, receive in receive(reply); return reply })
        let record = try #require(history.reports(in: scope).first)
        #expect(record.completedCount == 2)
        #expect(record.report.contains("excerpt not found"))
        let originalReport = record.report
        let context = try ProjectSubagentAssessmentContext(record: record, currentScope: scope, index: index)
        #expect(context.findings.count == 2)
        #expect(context.findings.allSatisfy { $0.firstLine == 2 && $0.lastLine == 2 && $0.claim.check.isEmpty })
        let chosen = try #require(context.findings.first)
        let forged = ProjectSubagentAssessment.Key(recordID: chosen.key.recordID, resultID: chosen.key.resultID,
                                                   findingID: chosen.key.findingID, digest: Data(repeating: 0, count: 32))
        #expect(throws: ProjectProblem.self) { try history.saveFindingAssessment(forged, in: scope, judgment: .confirmed, note: "forged") }
        #expect(throws: ProjectProblem.self) { try history.saveFindingAssessment(chosen.key, in: other, judgment: .confirmed, note: "wrong route") }
        try context.validate(in: index, currentScope: scope)
        try history.saveFindingAssessment(chosen.key, in: scope, judgment: .needsCheck, note: "LOCAL_OWNER_NOTE")
        let stored = try #require(history.findingAssessments(for: record.id, in: scope).first)
        #expect(stored.key == chosen.key && stored.judgment == .needsCheck)
        #expect(history.report(record.id, in: scope)?.report == originalReport)
        #expect(!originalReport.contains("LOCAL_OWNER_NOTE"))
        #expect(context.report([stored]).contains("LOCAL_OWNER_NOTE"))
        #expect(context.report([stored]).contains("not proof of test outcomes"))
        #expect(!context.report([stored]).contains("Suggested check (not executed): "))
        let reopened = ProjectSubagentHistory(directory: directory)
        #expect(reopened.findingAssessments(for: record.id, in: scope) == [stored])
        #expect(reopened.findingAssessments(for: record.id, in: other).isEmpty)
        try f.write("Fixture.swift", "let first = true\nlet value = 2\nlet last = true\n")
        #expect(throws: ProjectProblem.self) { try context.validate(in: index, currentScope: scope) }
        #expect(throws: ProjectProblem.self) { _ = try ProjectSubagentAssessmentContext(record: record, currentScope: scope, index: index) }
        try reopened.delete(record.id, in: scope)
        #expect(reopened.findingAssessments(for: record.id, in: scope).isEmpty)
        #expect(ProjectSubagentHistory(directory: directory).assessments.isEmpty)
    }

    @Test func optionalCheckAndCRLFFenceAcceptedButDuplicateJSONKeysRejected() throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        try f.write("Fixture.swift", "let safe = 1")
        let file = try ProjectFolderScope(f.url).read("Fixture.swift")
        let valid = #"{"summary":"review","findings":[{"file":1,"quote":"let safe = 1","priority":"suggestion","title":"Check","detail":"Inspect the number","check":""}]}"#
        let reply = "```json\r\n" + valid + "\r\n```"
        let accepted = ProjectSubagentEvidencePacket.evaluate(reply, files: [file])
        #expect(accepted.issue == nil && accepted.matchedCount == 1)
        #expect(accepted.findings[0].claim.check.isEmpty)
        #expect(!accepted.report(raw: reply, paths: ["Fixture.swift"]).contains("Suggested check (not executed):"))
        for duplicated in [
            valid.replacingOccurrences(of: #""file":1"#, with: #""file":1,"file":2"#),
            valid.replacingOccurrences(of: #""file":1"#, with: #""file":1,"\u0066ile":2"#),
            valid.replacingOccurrences(of: #""summary":"review""#, with: #""summary":"review","summary":"other""#)
        ] {
            #expect(ProjectSubagentEvidencePacket.evaluate(duplicated, files: [file]).issue != nil)
        }
    }

    @Test func legacyDuplicateKeyHistoryRemainsInspectableButCannotBecomeStrictAssessment() throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        try f.write("Fixture.swift", "let safe = 1")
        let root = try ProjectFolderScope(f.url)
        let index = ProjectIndex(root: root, entries: [.init(id: "Fixture.swift")])
        let scope = ProjectSubagentScope(root: root, endpoint: .onDevice)
        let request = try ProjectQuestion(question: "Review", names: ["Fixture.swift"], index: index)
        let plan = try ProjectSubagentPlan(request: request, workers: [.reviewer, .tester], synthesizes: false, format: .sourceLocated)
        let now = Date()
        var record = ProjectSubagentRecord(id: UUID(), scope: scope, created: now, updated: now, title: "Legacy",
            modelName: "Fixture", brief: request.question, paths: ["Fixture.swift"], results: plan.startingResults(),
            phase: .working, sourceReceipts: plan.sourceReceipts, reviewFormat: .sourceLocated)
        let raw = #"{"summary":"review","findings":[{"file":1,"file":1,"quote":"let safe = 1","priority":"suggestion","title":"Check","detail":"Inspect the number","check":"Run test"}]}"#
        let claim = ProjectSubagentClaim(file: 1, quote: "let safe = 1", priority: .suggestion,
                                         title: "Check", detail: "Inspect the number", check: "Run test")
        let legacy = ProjectSubagentEvidencePacket(summary: "review",
            findings: [.init(id: 1, claim: claim, location: .matched(firstLine: 1, lastLine: 1))], issue: nil)
        #expect(legacy.schemaVersion == nil)
        #expect(legacy.valid(raw: raw, paths: record.paths))
        #expect(ProjectSubagentEvidencePacket.evaluate(raw, files: request.files).issue != nil)
        let dir = f.parent.appendingPathComponent("legacy")
        let history = ProjectSubagentHistory(directory: dir)
        try history.begin(record)
        for i in record.results.indices {
            record.results[i].state = .complete
            record.results[i].text = raw
            record.results[i].evidence = legacy
        }
        record.phase = .finished; record.updated = max(now, Date())
        try history.checkpoint(record)
        let reopened = ProjectSubagentHistory(directory: dir)
        let saved = try #require(reopened.report(record.id, in: scope))
        #expect(saved.report.contains("Inspect the number"))
        #expect(throws: ProjectProblem.self) { _ = try ProjectSubagentAssessmentContext(record: saved, currentScope: scope, index: index) }
    }
}
