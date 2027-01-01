import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

@MainActor
struct ProjectSubagentFocusedRepairTests {
    @Test func focusedRepairUsesOnlyExplicitCurrentOwnerAssessmentsAndNoPrivateNotesWithoutOptIn() async throws {
        let fixture = ScratchProject(), workspace = await WorkspaceModelFixture(persistWorkspace: true)
        defer { fixture.cleanup(); workspace.cleanup() }
        try fixture.write("A.swift", "let first = 1\nlet second = 2\nlet third = 3")
        try fixture.write("Context.txt", "Protected original requirements")
        let model = workspace.model
        model.coding.open(fixture.url)
        for _ in 0..<100 where model.coding.index == nil { try await Task.sleep(for: .milliseconds(10)) }
        let index = try #require(model.coding.index)
        let scope = ProjectSubagentScope(root: index.root, endpoint: try #require(model.endpoint))
        let request = try ProjectQuestion(question: "Review arithmetic semantics", names: ["A.swift", "Context.txt"], index: index)
        let plan = try ProjectSubagentPlan(request: request, workers: [.reviewer, .tester], synthesizes: false, format: .sourceLocated)
        let history = model.subagentHistory
        let review = ProjectSubagentReview(plan: plan, modelName: model.selectedModel, history: history, scope: scope)
        let raw = #"{"summary":"model raw summary intentionally omitted","findings":[{"file":1,"quote":"let first = 1","priority":"concern","title":"Relevant first","detail":"Check first behavior","check":"Boundary test"},{"file":1,"quote":"let second = 2","priority":"concern","title":"Dismissed second","detail":"Do not include dismissed text","check":""},{"file":1,"quote":"let third = 3","priority":"suggestion","title":"Unreviewed third","detail":"Do not include unreviewed text","check":""}]}"#
        await review.run(stillCurrent: { true }, send: { _, _, receive in receive(raw); return raw })
        let record = try history.currentReportForEvidence(review.id, in: scope)
        let findings = ProjectSubagentAssessmentFinding.list(record)
        let first = try #require(findings.first(where: { $0.claim.title == "Relevant first" }))
        let second = try #require(findings.first(where: { $0.claim.title == "Dismissed second" }))
        let third = try #require(findings.first(where: { $0.claim.title == "Unreviewed third" }))
        try history.saveFindingAssessment(first.key, in: scope, judgment: .confirmed, note: "Private owner note")
        try history.saveFindingAssessment(second.key, in: scope, judgment: .dismissed, note: "Dismissed note")
        let context = try ProjectSubagentFocusedRepairContext(recordID: record.id, history: history, index: index, scope: scope)
        #expect(context.eligible.map(\.id) == [first.key])
        #expect(throws: ProjectProblem.self) { _ = try context.suggestedGoal([second.key], includeNotes: true) }
        #expect(throws: ProjectProblem.self) { _ = try context.suggestedGoal([third.key], includeNotes: true) }
        let draftGoal = try context.suggestedGoal([first.key], includeNotes: false)
        #expect(draftGoal.contains("Relevant first"))
        #expect(draftGoal.contains("A.swift:1"))
        #expect(draftGoal.contains("not verified defects"))
        #expect(!draftGoal.contains("Private owner note"))
        #expect(!draftGoal.contains("Dismissed second"))
        #expect(!draftGoal.contains("Unreviewed third"))
        #expect(!draftGoal.contains("model raw summary intentionally omitted"))
        #expect(!draftGoal.contains("let first = 1"))
        #expect(try context.suggestedGoal([first.key], includeNotes: true).contains("Private owner note"))
        let requests = model.usage.snapshot().day.requests
        #expect(throws: ProjectProblem.self) {
            _ = try context.prepare([first.key], names: ["Context.txt"], goal: draftGoal,
                                    history: history, index: index, scope: scope)
        }
        let draft = try context.prepare([first.key], names: ["A.swift"], goal: draftGoal,
                                        history: history, index: index, scope: scope)
        #expect(draft.handoff.names == ["A.swift"])
        #expect(!draft.handoff.verificationOnly)
        #expect(draft.handoff.goal == draftGoal)
        try draft.validate(history: history, index: index, scope: scope, names: ["A.swift"])
        #expect(model.usage.snapshot().day.requests == requests)
        #expect(model.projectActions.pending == nil)
        #expect(try index.root.read("A.swift").text == "let first = 1\nlet second = 2\nlet third = 3")
        let otherEndpoint = try #require(LocalAPIEndpoint("http://127.0.0.1:43121/v1"))
        let otherScope = ProjectSubagentScope(root: index.root, endpoint: otherEndpoint)
        #expect(throws: ProjectProblem.self) { try draft.validate(history: history, index: index, scope: otherScope, names: ["A.swift"]) }
        // A second instance changes the owner assessment while this in-memory
        // draft still presents the old one. Exact archive CAS must refuse it,
        // even though generated output and all original source bytes match.
        let peer = ProjectSubagentHistory(directory: workspace.directory.appendingPathComponent("workspace"))
        try peer.saveFindingAssessment(first.key, in: scope, judgment: .dismissed, note: "Changed owner decision")
        #expect(history.findingAssessments(for: record.id, in: scope).contains(where: { $0.key == first.key && $0.judgment == .confirmed }))
        #expect(throws: ProjectProblem.self) { try draft.validate(history: history, index: index, scope: scope, names: ["A.swift"]) }
    }

    @Test func evenAnUnforwardedOriginalReferenceMustRemainExactForFocusedSetup() async throws {
        let fixture = ScratchProject(), workspace = await WorkspaceModelFixture(persistWorkspace: true)
        defer { fixture.cleanup(); workspace.cleanup() }
        try fixture.write("A.swift", "let first = 1")
        try fixture.write("Context.txt", "Original protected requirement")
        let model = workspace.model
        model.coding.open(fixture.url)
        for _ in 0..<100 where model.coding.index == nil { try await Task.sleep(for: .milliseconds(10)) }
        let index = try #require(model.coding.index)
        let scope = ProjectSubagentScope(root: index.root, endpoint: try #require(model.endpoint))
        let request = try ProjectQuestion(question: "Review exact first", names: ["A.swift", "Context.txt"], index: index)
        let plan = try ProjectSubagentPlan(request: request, workers: [.reviewer, .tester], synthesizes: false, format: .sourceLocated)
        let history = model.subagentHistory
        let review = ProjectSubagentReview(plan: plan, modelName: model.selectedModel, history: history, scope: scope)
        let raw = #"{"summary":"review","findings":[{"file":1,"quote":"let first = 1","priority":"concern","title":"First claim","detail":"Check a case","check":""}]}"#
        await review.run(stillCurrent: { true }, send: { _, _, receive in receive(raw); return raw })
        let record = try history.currentReportForEvidence(review.id, in: scope)
        let selected = try #require(ProjectSubagentAssessmentFinding.list(record).first)
        try history.saveFindingAssessment(selected.key, in: scope, judgment: .needsCheck, note: "")
        let context = try ProjectSubagentFocusedRepairContext(recordID: record.id, history: history, index: index, scope: scope)
        let goal = try context.suggestedGoal([selected.key], includeNotes: false)
        let draft = try context.prepare([selected.key], names: ["A.swift"], goal: goal,
                                        history: history, index: index, scope: scope)
        try fixture.write("Context.txt", "Changed protected requirement")
        #expect(throws: ProjectProblem.self) {
            try draft.validate(history: history, index: index, scope: scope, names: ["A.swift"])
        }
        #expect(throws: ProjectProblem.self) {
            _ = try ProjectSubagentFocusedRepairContext(recordID: record.id, history: history, index: index, scope: scope)
        }
        #expect(model.projectActions.pending == nil)
    }

    @Test func focusedCandidateContinuationRetainsProtectedAuthorityAndRequiresCurrentOwnerJudgment() async throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        try f.write("A.swift", "let first = 1")
        try f.write("Context.txt", "PRIVATE_PROTECTED_NOT_FORWARDED")
        _ = try await f.git(["init", "-q"])
        let root = try ProjectFolderScope(f.url), index = try await ProjectIndex.load(root)
        let scope = ProjectSubagentScope(root: root, endpoint: .onDevice)
        let history = ProjectSubagentHistory(directory: f.parent.appendingPathComponent("focused-history"))
        let allNames: Set<String> = ["A.swift", "Context.txt"], selectedNames: Set<String> = ["A.swift"]
        let reviewRequest = try ProjectQuestion(question: "Review exact first", names: allNames, index: index)
        let initialAuthority = try ProjectSubagentSourceAuthority(index: index, names: allNames)
        let reviewPlan = try ProjectSubagentPlan(request: reviewRequest, workers: [.reviewer, .tester], synthesizes: false,
                                                format: .sourceLocated, sourceAuthority: initialAuthority)
        let initial = ProjectSubagentReview(plan: reviewPlan, modelName: "Fixture", history: history, scope: scope)
        let evidence = #"{"summary":"review","findings":[{"file":1,"quote":"let first = 1","priority":"concern","title":"First claim","detail":"Check a case","check":""}]}"#
        await initial.run(stillCurrent: { true }, send: { _, _, _ in evidence })
        let parent = try history.currentReportForEvidence(initial.id, in: scope)
        let finding = try #require(ProjectSubagentAssessmentFinding.list(parent).first)
        try history.saveFindingAssessment(finding.key, in: scope, judgment: .needsCheck, note: "LOCAL_ONLY_NOTE")
        let selected = try #require(history.findingAssessments(for: parent.id, in: scope).first)
        let link = try ProjectSubagentFocusedLink(parent: parent, selected: [selected], required: selectedNames)
        try link.validateCurrent(history: history, scope: scope)
        let forwarded = try ProjectSubagentSourceAuthority(index: index, names: selectedNames)
        let draft = try ProjectQuestion(question: "Owner-selected relevant case", names: selectedNames, index: index)
        let plan = try ProjectSubagentPlan(request: draft, workers: [.reviewer, .tester], synthesizes: false, format: .patchCandidates,
            sourceAuthority: forwarded, focused: link, protectedAuthority: initialAuthority)
        let candidate = ProjectSubagentReview(plan: plan, modelName: "Fixture", history: history, scope: scope)
        var requests = 0
        let replacement = #"[{"number":1,"old":"let first = 1","new":"let first = 2"}]"#
        await candidate.run(stillCurrent: { true }, send: { _, prompt, _ in
            requests += 1
            #expect(!prompt.contains("PRIVATE_PROTECTED_NOT_FORWARDED") && !prompt.contains("LOCAL_ONLY_NOTE"))
            if requests == 2 { throw ProjectProblem("Fixture simulated unavailable second role") }
            return replacement
        })
        let saved = try history.currentReportForEvidence(candidate.id, in: scope)
        #expect(requests == 2 && saved.completedCount == 1 && saved.focusedLink == link && !saved.canRepeat && saved.canContinue)
        #expect(saved.paths == ["A.swift"] && saved.focusedLink?.protectedSources.count == 2)
        let reopened = ProjectSubagentHistory(directory: f.parent.appendingPathComponent("focused-history"))
        #expect(reopened.report(saved.id, in: scope)?.focusedLink == link)
        // Continue only with the exact previous protected authority; changing
        // Git eligibility alone blocks it even when every source byte matches.
        let continuation = try ProjectSubagentPlan(continuing: saved, currentScope: scope, modelName: "Fixture", index: index,
            sourceAuthority: forwarded, protectedAuthority: initialAuthority)
        try f.write(".gitignore", "Context.txt\n")
        #expect(try root.read("Context.txt").text == "PRIVATE_PROTECTED_NOT_FORWARDED")
        let blocked = ProjectSubagentReview(plan: continuation, modelName: "Fixture", history: history, scope: scope)
        var continuationCalls = 0
        await blocked.run(stillCurrent: { true }, send: { _, _, _ in continuationCalls += 1; return replacement })
        #expect(continuationCalls == 0 && !blocked.historySaved)
        try f.write(".gitignore", "")
        try history.saveFindingAssessment(finding.key, in: scope, judgment: .dismissed, note: "Owner changed judgment")
        let blockedJudgment = ProjectSubagentReview(plan: continuation, modelName: "Fixture", history: history, scope: scope)
        await blockedJudgment.run(stillCurrent: { true }, send: { _, _, _ in continuationCalls += 1; return replacement })
        #expect(continuationCalls == 0 && !blockedJudgment.historySaved)
        #expect(history.report(saved.id, in: scope) == saved)
        #expect(try root.read("A.swift").text == "let first = 1")
    }

}
