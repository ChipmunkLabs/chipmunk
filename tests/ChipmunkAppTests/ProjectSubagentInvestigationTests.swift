import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

@MainActor
struct ProjectSubagentInvestigationTests {
    private func response(nextPath: String, tag: String) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: ["summary": "OLD_REPORT_" + tag,
            "findings": [], "additionalEvidence": [["path": nextPath, "reason": "PRIVATE_MODEL_REASON_" + tag]]]), as: UTF8.self)
    }
    private func run(_ plan: ProjectSubagentPlan, history: ProjectSubagentHistory, scope: ProjectSubagentScope,
                     raw: String) async -> (ProjectSubagentReview, [String]) {
        let review = ProjectSubagentReview(plan: plan, modelName: "first", history: history, scope: scope)
        var prompts: [String] = []
        await review.run(stillCurrent: { true }, modelsAvailable: { _ in true }, routedSend: { _, _, prompt, receive in
            prompts.append(prompt); receive(raw); return raw
        })
        return (review, prompts)
    }
    private func project(_ fixture: ScratchProject) throws -> (ProjectIndex, ProjectSubagentScope) {
        for letter in ["A", "B", "C", "D", "E"] { try fixture.write(letter + ".swift", "let SELECTED_\(letter)_SOURCE = 7") }
        let root = try ProjectFolderScope(fixture.url)
        let index = ProjectIndex(root: root, entries: ["A", "B", "C", "D", "E"].map { .init(id: $0 + ".swift") })
        let endpoint = try #require(LocalAPIEndpoint("http://localhost:1234/v1"))
        return (index, ProjectSubagentScope(root: root, endpoint: endpoint))
    }
    private func initial(_ index: ProjectIndex) throws -> ProjectSubagentPlan {
        let request = try ProjectQuestion(question: "Owner-authored dependency investigation", names: ["A.swift"], index: index)
        return try ProjectSubagentPlan(request: request, workers: [.reviewer, .tester], synthesizes: false, format: .sourceLocated)
    }
    private func followUp(_ parent: ProjectSubagentRecord, selected: Set<String>, history: ProjectSubagentHistory,
                          index: ProjectIndex, scope: ProjectSubagentScope) throws -> (ProjectSubagentInvestigationDraft, ProjectSubagentPlan) {
        let setup = try ProjectSubagentExpandedSetup(from: parent, currentScope: scope, index: index)
        let draft = try #require(try ProjectSubagentInvestigationDraft.prepare(setup: setup, selected: selected, index: index, scope: scope))
        _ = try draft.validate(history: history, index: index, scope: scope, names: selected)
        let current = try ProjectQuestion(question: setup.brief, names: selected, index: index)
        let link = try draft.link(for: current, history: history, index: index, scope: scope)
        let plan = try ProjectSubagentPlan(request: current, workers: ProjectSubagentRole.allCases.filter(setup.roles.contains),
            synthesizes: setup.synthesis, execution: setup.execution, format: setup.format, workerSetups: setup.workerSetups, investigation: link)
        return (draft, plan)
    }

    @Test func threeExplicitEvidenceRoundsPersistExactAuthorityAndStopWithoutAutomaticCalls() async throws {
        let fixture = ScratchProject()
        defer { fixture.cleanup() }
        let (index, scope) = try project(fixture)
        let directory = fixture.parent.appendingPathComponent("history")
        let history = ProjectSubagentHistory(directory: directory)
        let initialRun = await run(try initial(index), history: history, scope: scope, raw: try response(nextPath: "B.swift", tag: "BASELINE"))
        try #require(initialRun.0.completedCount == 2 && initialRun.0.historySaved)
        var parent = try history.currentReportForEvidence(initialRun.0.id, in: scope)
        let initialID = parent.id
        var selected: Set<String> = ["A.swift"]
        var totalCalls = initialRun.1.count
        #expect(initialRun.1.allSatisfy { $0.contains("SELECTED_A_SOURCE") && !$0.contains("SELECTED_B_SOURCE") })
        for (offset, letter) in ["B", "C", "D"].enumerated() {
            let nextPath = letter + ".swift"
            let setup = try ProjectSubagentExpandedSetup(from: parent, currentScope: scope, index: index)
            #expect(setup.names == selected)
            #expect(setup.suggestions.filter { $0.request.path == nextPath && $0.availability == .selectable }.count == 2)
            selected.insert(nextPath)
            let draft = try #require(try ProjectSubagentInvestigationDraft.prepare(setup: setup, selected: selected, index: index, scope: scope))
            let parentDigest = try ProjectSubagentInvestigationLink.fingerprint(parent)
            let oldParentID = parent.id
            // A user renaming the report changes only its display metadata,
            // not the immutable request receipt or approved source authority.
            try history.rename(parent.id, in: scope, to: "Prior investigation round \(offset)")
            let renamed = try history.currentReportForEvidence(parent.id, in: scope)
            #expect(try ProjectSubagentInvestigationLink.fingerprint(renamed) == parentDigest)
            let request = try ProjectQuestion(question: setup.brief, names: selected, index: index)
            let link = try draft.link(for: request, history: history, index: index, scope: scope)
            #expect(link.round == offset + 1 && link.originID == oldParentID && link.originDigest == parentDigest)
            #expect(link.approvedSources == request.files.map(ProjectSubagentSourceReceipt.init))
            #expect(link.acceptedRequests.count == 2 && link.acceptedPaths == [nextPath])
            let next = try ProjectSubagentPlan(request: request, workers: [.reviewer, .tester], synthesizes: false, format: .sourceLocated, investigation: link)
            let later = ["C.swift", "D.swift", "E.swift"][offset]
            let completed = await run(next, history: history, scope: scope, raw: try response(nextPath: later, tag: "ROUND_\(offset + 1)"))
            try #require(completed.0.historySaved && completed.0.completedCount == 2)
            totalCalls += completed.1.count
            #expect(completed.1.count == 2 && completed.1.allSatisfy { $0.contains("SELECTED_\(letter)_SOURCE") && !$0.contains("PRIVATE_MODEL_REASON_") && !$0.contains("OLD_REPORT_") })
            parent = try history.currentReportForEvidence(completed.0.id, in: scope)
            #expect(parent.valid && parent.investigationLink == link && parent.sourceReceipts == link.approvedSources)
            let changes = try ProjectSubagentInvestigationSourceChanges(parent: renamed, current: parent)
            #expect(changes.changes.filter { $0.kind == .added }.map(\.path) == [nextPath])
            #expect(changes.changes.filter { $0.kind == .changed }.isEmpty)
            #expect(parent.report.contains("Investigation follow-up round \(offset + 1)/3"))
            #expect(history.report(oldParentID, in: scope)?.results == renamed.results)
        }
        #expect(totalCalls == 8 && history.reports(in: scope).count == 4)
        let exhausted = try ProjectSubagentExpandedSetup(from: parent, currentScope: scope, index: index)
        #expect(exhausted.suggestions.first(where: { $0.request.path == "E.swift" })?.availability == .roundLimit)
        #expect(throws: ProjectProblem.self) {
            _ = try ProjectSubagentInvestigationDraft.prepare(setup: exhausted, selected: selected.union(["E.swift"]), index: index, scope: scope)
        }
        #expect(try ProjectSubagentInvestigationDraft.prepare(setup: exhausted, selected: selected, index: index, scope: scope) == nil)
        #expect(history.reports(in: scope).count == 4)
        let reopened = ProjectSubagentHistory(directory: directory)
        #expect(reopened.issue == nil && reopened.report(parent.id, in: scope)?.investigationLink == parent.investigationLink)
        // Repeating a completed round is a separately reviewed new source
        // version, not a fourth investigation expansion or reused result.
        try fixture.write("A.swift", "let UPDATED_A_SOURCE = 7")
        let latestIndex = ProjectIndex(root: index.root, entries: index.entries)
        let repeated = try ProjectSubagentPlan(repeating: parent, currentScope: scope, modelName: "first", index: latestIndex)
        #expect(repeated.investigation == parent.investigationLink)
        #expect(repeated.sourceReceipts != parent.investigationLink?.approvedSources)
        let fresh = await run(repeated, history: history, scope: scope, raw: try response(nextPath: "E.swift", tag: "REPEAT"))
        #expect(fresh.0.historySaved && fresh.1.count == 2 && fresh.1.allSatisfy { $0.contains("UPDATED_A_SOURCE") && !$0.contains("OLD_REPORT_") })
        let repeatedRecord = try history.currentReportForEvidence(fresh.0.id, in: scope)
        #expect(repeatedRecord.valid && repeatedRecord.repeatLink?.baselineID == parent.id && repeatedRecord.investigationLink == parent.investigationLink)
        try history.delete(initialID, in: scope)
        #expect(history.report(initialID, in: scope) == nil && history.report(repeatedRecord.id, in: scope)?.valid == true)
    }

    @Test func forgedDeletedStaleOrUnrecordedInvestigationCannotDispatchAnyModelCall() async throws {
        let fixture = ScratchProject()
        defer { fixture.cleanup() }
        let (index, scope) = try project(fixture)
        let history = ProjectSubagentHistory(directory: fixture.parent.appendingPathComponent("history"))
        let first = await run(try initial(index), history: history, scope: scope, raw: try response(nextPath: "B.swift", tag: "BASELINE"))
        let parent = try history.currentReportForEvidence(first.0.id, in: scope)
        let (_, realPlan) = try followUp(parent, selected: ["A.swift", "B.swift"], history: history, index: index, scope: scope)
        let real = try #require(realPlan.investigation)
        let one = try #require(real.acceptedRequests.first)
        let altered = try ProjectSubagentInvestigationLink.AcceptedRequest(resultID: one.resultID, number: one.number,
            request: .init(path: one.path, reason: "Forged reason never approved"))
        let forged = ProjectSubagentInvestigationLink(originID: real.originID, originDigest: real.originDigest, round: real.round,
            acceptedRequests: [altered], approvedSources: real.approvedSources)
        #expect(!forged.matches(parent))
        let forgedPlan = try ProjectSubagentPlan(request: realPlan.request, workers: [.reviewer, .tester], synthesizes: false,
                                                format: .sourceLocated, investigation: forged)
        let attempted = await run(forgedPlan, history: history, scope: scope, raw: "NEVER_SEND")
        #expect(attempted.1.isEmpty && !attempted.0.historySaved && history.reports(in: scope).count == 1)
        let unrecorded = ProjectSubagentReview(plan: realPlan, modelName: "first", history: nil, scope: scope)
        var unrecordedCalls = 0
        await unrecorded.run(stillCurrent: { true }, send: { _, _, _ in unrecordedCalls += 1; return "NEVER_SEND" })
        #expect(unrecordedCalls == 0)
        try fixture.write("B.swift", "changed before approval")
        let stale = await run(realPlan, history: history, scope: scope, raw: "NEVER_SEND")
        #expect(stale.1.isEmpty && !stale.0.historySaved && history.reports(in: scope).count == 1)
        // A fresh owner-reviewed version is possible, but deleting the
        // exact source of the copied request still blocks dispatch.
        let (_, freshPlan) = try followUp(parent, selected: ["A.swift", "B.swift"], history: history, index: index, scope: scope)
        try history.delete(parent.id, in: scope)
        let deleted = await run(freshPlan, history: history, scope: scope, raw: "NEVER_SEND")
        #expect(deleted.1.isEmpty && !deleted.0.historySaved && history.reports(in: scope).isEmpty)
    }

    @Test func interruptedInvestigationContinuationRetainsOnlyCompletedRoleAndSameRoundLink() async throws {
        let fixture = ScratchProject()
        defer { fixture.cleanup() }
        let (index, scope) = try project(fixture)
        let history = ProjectSubagentHistory(directory: fixture.parent.appendingPathComponent("history"))
        let first = await run(try initial(index), history: history, scope: scope, raw: try response(nextPath: "B.swift", tag: "BASELINE"))
        let parent = try history.currentReportForEvidence(first.0.id, in: scope)
        let (_, plan) = try followUp(parent, selected: ["A.swift", "B.swift"], history: history, index: index, scope: scope)
        let partial = ProjectSubagentReview(plan: plan, modelName: "first", history: history, scope: scope)
        let complete = try response(nextPath: "C.swift", tag: "ROUND1_COMPLETE")
        var calls = 0
        await partial.run(stillCurrent: { true }, send: { _, _, receive in
            calls += 1; let answer = calls == 1 ? complete : "INVALID_PARTIAL_NEVER_REUSE"; receive(answer); return answer
        })
        let interrupted = try history.currentReportForEvidence(partial.id, in: scope)
        #expect(partial.historySaved && interrupted.canContinue && interrupted.completedWorkers.count == 1)
        let resumedPlan = try ProjectSubagentPlan(continuing: interrupted, currentScope: scope, modelName: "first", index: index)
        #expect(resumedPlan.investigation == interrupted.investigationLink && resumedPlan.callCount == 1)
        let resumed = await run(resumedPlan, history: history, scope: scope, raw: try response(nextPath: "C.swift", tag: "RESUMED"))
        #expect(resumed.1.count == 1 && resumed.1.allSatisfy { !$0.contains("INVALID_PARTIAL_NEVER_REUSE") && !$0.contains("OLD_REPORT_") })
        let finished = try history.currentReportForEvidence(resumed.0.id, in: scope)
        #expect(finished.completedCount == 2 && finished.investigationLink == interrupted.investigationLink)
        #expect(finished.completedWorkers.first?.id == interrupted.completedWorkers.first?.id)
        #expect(history.reports(in: scope).count == 3)
    }
}
