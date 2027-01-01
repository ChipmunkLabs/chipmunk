import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

@MainActor
struct ProjectSubagentCandidateVerificationTests {
    @Test func onlyActualAppliedMatchingCandidateCanPrepareFreshVerificationOnlySetup() async throws {
        let f = ScratchProject(), workspace = await WorkspaceModelFixture(persistWorkspace: true)
        defer { f.cleanup(); workspace.cleanup() }
        try f.write("A.swift", "let a = 1")
        try f.write("B.swift", "let b = 1")
        try f.write("Context.txt", "Original reviewed requirement")
        let model = workspace.model
        model.coding.open(f.url)
        for _ in 0..<100 where model.coding.index == nil { try await Task.sleep(for: .milliseconds(10)) }
        let index = try #require(model.coding.index)
        let root = index.root
        let scope = ProjectSubagentScope(root: root, endpoint: try #require(model.endpoint))
        let request = try ProjectQuestion(question: "Check exact arithmetic behavior", names: ["A.swift", "B.swift", "Context.txt"], index: index)
        let plan = try ProjectSubagentPlan(request: request, workers: [.reviewer, .tester], synthesizes: false, format: .patchCandidates)
        let history = model.subagentHistory, actions = model.projectActions
        let review = ProjectSubagentReview(plan: plan, modelName: model.selectedModel, history: history, scope: scope)
        let raw = #"[{"number":1,"old":"let a = 1","new":"let a = 2"},{"number":2,"old":"let b = 1","new":"let b = 2"}]"#
        await review.run(stillCurrent: { true }, send: { _, _, receive in receive(raw); return raw })
        let report = try #require(history.report(review.id, in: scope))
        let context = try ProjectSubagentCandidateContext(record: report, scope: scope, index: index)
        let candidate = try #require(context.candidates.first)
        let origin = try context.origin(candidate.id, in: index, currentScope: scope)
        let batch = try context.batch(candidate.id, in: index, currentScope: scope, session: model.current?.id)
        try history.recordCandidateDecision(requestID: batch.id, origin: origin, kind: .batch)
        let decision = try #require(history.candidateDecision(batch.id, in: scope))
        #expect(throws: ProjectProblem.self) {
            _ = try ProjectSubagentCandidateVerificationHandoff.prepare(decision: decision, history: history,
                                                                        actions: actions, index: index, currentScope: scope)
        }
        let applied = try await actions.applyBatch(batch, reviewed: ["A.swift", "B.swift"], model: model, candidateOrigin: origin)
        #expect(applied == .applied(["A.swift", "B.swift"]))
        let currentIndex = ProjectIndex(root: root, entries: index.entries)
        let usage = model.usage.snapshot().day.requests
        let handoff = try ProjectSubagentCandidateVerificationHandoff.prepare(decision: decision, history: history,
                                                                            actions: actions, index: currentIndex, currentScope: scope)
        #expect(handoff.verificationOnly)
        #expect(handoff.goal == report.brief)
        #expect(handoff.indexID == currentIndex.snapshot)
        #expect(handoff.names == ["A.swift", "B.swift", "Context.txt"])
        #expect(handoff.sources.first(where: { $0.file.id == "A.swift" })?.file.text == "let a = 2")
        #expect(handoff.sources.first(where: { $0.file.id == "Context.txt" })?.file.text == "Original reviewed requirement")
        try handoff.validate(in: currentIndex)
        #expect(model.usage.snapshot().day.requests == usage)
        #expect(actions.events.filter { $0.label == "Applied" }.count == 1)
        #expect(!actions.events.contains(where: { $0.checkEvidence != nil }))
        // The previously accepted candidate is not enough if current bytes
        // differ. A prepared setup is also stale after any version changes.
        try f.write("A.swift", "let a = 3")
        #expect(throws: ProjectProblem.self) { try handoff.validate(in: currentIndex) }
        #expect(throws: ProjectProblem.self) {
            _ = try ProjectSubagentCandidateVerificationHandoff.prepare(decision: decision, history: history,
                                                                        actions: actions, index: currentIndex, currentScope: scope)
        }
        try f.write("A.swift", "let a = 2")
        try f.write("Context.txt", "Changed requirement")
        #expect(throws: ProjectProblem.self) {
            _ = try ProjectSubagentCandidateVerificationHandoff.prepare(decision: decision, history: history,
                                                                        actions: actions, index: currentIndex, currentScope: scope)
        }
        #expect(try root.read("B.swift").text == "let b = 2")
        #expect(model.usage.snapshot().day.requests == usage)
    }

    @Test func durableSingleCandidateVerificationUsesExactJournalAndRefusesAfterUndoOrMissingReceipt() async throws {
        let f = ScratchProject(), workspace = await WorkspaceModelFixture(persistWorkspace: true)
        defer { f.cleanup(); workspace.cleanup() }
        try f.write("A.swift", "let a = 1")
        try f.write("Context.txt", "Protected requirement")
        let model = workspace.model
        model.coding.open(f.url)
        for _ in 0..<100 where model.coding.index == nil { try await Task.sleep(for: .milliseconds(10)) }
        let startIndex = try #require(model.coding.index), root = startIndex.root
        let scope = ProjectSubagentScope(root: root, endpoint: try #require(model.endpoint))
        let request = try ProjectQuestion(question: "Verify one selected candidate", names: ["A.swift", "Context.txt"], index: startIndex)
        let plan = try ProjectSubagentPlan(request: request, workers: [.reviewer, .tester], synthesizes: false, format: .patchCandidates)
        let history = model.subagentHistory, actions = model.projectActions
        let review = ProjectSubagentReview(plan: plan, modelName: model.selectedModel, history: history, scope: scope)
        let raw = #"[{"number":1,"old":"let a = 1","new":"let a = 2"}]"#
        await review.run(stillCurrent: { true }, send: { _, _, receive in receive(raw); return raw })
        let report = try history.currentReportForEvidence(review.id, in: scope)
        let context = try ProjectSubagentCandidateContext(record: report, scope: scope, index: startIndex)
        let candidate = try #require(context.candidates.first)
        let origin = try context.origin(candidate.id, in: startIndex, currentScope: scope)
        try actions.request(.edit(try #require(candidate.edits.first)), root: root, session: model.current?.id,
                            reviewedSources: context.files, requiredEndpoint: model.endpoint, candidateOrigin: origin)
        let actionID = try #require(actions.pending?.id)
        try history.recordCandidateDecision(requestID: actionID, origin: origin, kind: .singleEdit)
        let decision = try #require(history.candidateDecision(actionID, in: scope))
        #expect(await actions.approve(actionID, model: model))
        let journal = try #require(actions.batchRecords.first(where: { $0.id == actionID }))
        #expect(journal.state == .applied && origin.matches(journal))
        #expect(actions.events.contains(where: { $0.requestID == actionID && $0.label == "Applied" && $0.transactionRecordID == actionID && $0.candidateOrigin == origin }))
        #expect(decision.observation(actions: actions) == .applied)
        for _ in 0..<100 where model.coding.index?.snapshot == startIndex.snapshot { try await Task.sleep(for: .milliseconds(10)) }
        let currentIndex = try #require(model.coding.index)
        let handoff = try ProjectSubagentCandidateVerificationHandoff.prepare(decision: decision, history: history,
            actions: actions, index: currentIndex, currentScope: scope)
        #expect(handoff.verificationOnly)
        #expect(handoff.sources.first(where: { $0.file.id == "A.swift" })?.file.text == "let a = 2")
        let reverse = try #require(journal.undoEdits(in: root).first)
        try actions.request(.edit(reverse), root: root, session: model.current?.id, reversingBatchID: actionID)
        let undoID = try #require(actions.pending?.id)
        #expect(await actions.approve(undoID, model: model))
        #expect(try root.read("A.swift").text == "let a = 1")
        #expect(decision.observation(actions: actions) == .undone)
        #expect(throws: ProjectProblem.self) {
            _ = try ProjectSubagentCandidateVerificationHandoff.prepare(decision: decision, history: history,
                actions: actions, index: currentIndex, currentScope: scope)
        }
        // Simulate an externally unavailable journal in this disposable
        // fixture only. A matching durable Activity row is not sufficient
        // to assert an applied current recovery association on reopening.
        let directory = workspace.directory.appendingPathComponent("workspace")
        try FileManager.default.removeItem(at: directory.appendingPathComponent("batch-recovery.json"))
        let reopened = ProjectActions(directory: directory)
        #expect(reopened.events.contains(where: { $0.requestID == actionID && $0.label == "Applied" && $0.transactionRecordID == actionID }))
        #expect(reopened.batchRecords.isEmpty)
        #expect(decision.observation(actions: reopened) == .unknown)
    }

}
