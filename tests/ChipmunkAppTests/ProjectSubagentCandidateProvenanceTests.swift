import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

@MainActor
struct ProjectSubagentCandidateProvenanceTests {
    private func open(_ fixture: ScratchProject, model: ChatViewModel) async throws -> ProjectIndex {
        model.coding.open(fixture.url)
        for _ in 0..<100 where model.coding.index == nil { try await Task.sleep(for: .milliseconds(10)) }
        return try #require(model.coding.index)
    }

    private func candidate(_ model: ChatViewModel, index: ProjectIndex, paths: Set<String>,
                           reply: String) async throws -> (ProjectSubagentRecord, ProjectSubagentCandidateContext) {
        let scope = ProjectSubagentScope(root: index.root, endpoint: try #require(model.endpoint))
        let request = try ProjectQuestion(question: "Review exact repair", names: paths, index: index)
        let plan = try ProjectSubagentPlan(request: request, workers: [.reviewer, .tester], synthesizes: false, format: .patchCandidates)
        let review = ProjectSubagentReview(plan: plan, modelName: model.selectedModel, history: model.subagentHistory, scope: scope)
        await review.run(stillCurrent: { true }, send: { _, _, receive in receive(reply); return reply })
        try #require(review.historySaved)
        let record = try #require(model.subagentHistory.report(review.id, in: scope))
        return (record, try ProjectSubagentCandidateContext(record: record, scope: scope, index: index))
    }

    @Test func singleCandidateLinkCannotApproveAfterDeletionAndRecordsActualAppliedReceiptOnly() async throws {
        let f = ScratchProject(), workspace = await WorkspaceModelFixture(persistWorkspace: true)
        defer { f.cleanup(); workspace.cleanup() }
        try f.write("A.swift", "let value = 1")
        try f.write("Context.txt", "Requirement")
        let model = workspace.model
        let index = try await open(f, model: model)
        let root = index.root
        let history = model.subagentHistory, actions = model.projectActions
        let (record, context) = try await candidate(model, index: index, paths: ["A.swift", "Context.txt"],
            reply: #"[{"number":1,"old":"let value = 1","new":"let value = 2"}]"#)
        let selected = try #require(context.candidates.first)
        let origin = try context.origin(selected.id, in: index, currentScope: record.scope)
        let edit = try #require(selected.edits.first)
        #expect(origin.matches(record))
        let forged = ProjectSubagentCandidateOrigin(reviewID: origin.reviewID, resultID: origin.resultID,
            scope: origin.scope, rawDigest: Data(repeating: 0, count: 32), sources: origin.sources, changes: origin.changes)
        #expect(!forged.matches(record))
        #expect(throws: ProjectProblem.self) {
            try history.recordCandidateDecision(requestID: UUID(), origin: forged, kind: .singleEdit)
        }
        let altered = try ProjectEdit(file: edit.file, replacement: "let value = 999")
        #expect(throws: ProjectProblem.self) {
            try actions.request(.edit(altered), root: root, session: model.current?.id,
                reviewedSources: context.files, requiredEndpoint: model.endpoint, candidateOrigin: origin)
        }

        try actions.request(.edit(edit), root: root, session: model.current?.id,
                            reviewedSources: context.files, requiredEndpoint: model.endpoint, candidateOrigin: origin)
        let first = try #require(actions.pending?.id)
        try history.recordCandidateDecision(requestID: first, origin: origin, kind: .singleEdit)
        let staged = try #require(history.candidateDecision(first, in: origin.scope))
        #expect(staged.observation(actions: actions) == .pending)
        #expect(try root.read("A.swift").text == "let value = 1")
        try history.removeCandidateDecision(first, in: origin.scope)
        #expect(!(await actions.approve(first, model: model)))
        #expect(try root.read("A.swift").text == "let value = 1")
        #expect(actions.events.filter { $0.requestID == first }.allSatisfy { $0.label != "Applied" && $0.label != "Started" })

        try actions.request(.edit(edit), root: root, session: model.current?.id,
                            reviewedSources: context.files, requiredEndpoint: model.endpoint, candidateOrigin: origin)
        let approved = try #require(actions.pending?.id)
        try history.recordCandidateDecision(requestID: approved, origin: origin, kind: .singleEdit)
        #expect(await actions.approve(approved, model: model))
        #expect(try root.read("A.swift").text == "let value = 2")
        #expect(!(await actions.approve(approved, model: model)))
        let decision = try #require(history.candidateDecision(approved, in: origin.scope))
        #expect(decision.observation(actions: actions) == .applied)
        let actionEvent = try #require(decision.activityEventID(actions: actions))
        for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        try #require(!model.coding.reading)
        let currentIndex = try #require(model.coding.index)
        let activityTarget = ProjectSubagentActivityTarget(root: root, snapshot: currentIndex.snapshot, session: model.current?.id,
                                                           eventID: actionEvent, requestID: approved, origin: origin)
        #expect(try activityTarget.validate(model: model, index: currentIndex).id == actionEvent)
        let openOnly = try ProjectSubagentNavigationRequest.activity(activityTarget, model: model)
        try openOnly.validate(model: model)
        let wrongEvent = ProjectSubagentActivityTarget(root: root, snapshot: currentIndex.snapshot, session: model.current?.id,
                                                        eventID: UUID(), requestID: approved, origin: origin)
        let wrongRequest = ProjectSubagentActivityTarget(root: root, snapshot: currentIndex.snapshot, session: model.current?.id,
                                                          eventID: actionEvent, requestID: UUID(), origin: origin)
        let wrongSnapshot = ProjectSubagentActivityTarget(root: root, snapshot: UUID(), session: model.current?.id,
                                                           eventID: actionEvent, requestID: approved, origin: origin)
        let wrongOrigin = ProjectSubagentActivityTarget(root: root, snapshot: currentIndex.snapshot, session: model.current?.id,
                                                         eventID: actionEvent, requestID: approved, origin: forged)
        for invalid in [wrongEvent, wrongRequest, wrongSnapshot, wrongOrigin] {
            #expect(throws: ProjectProblem.self) { _ = try ProjectSubagentNavigationRequest.activity(invalid, model: model) }
        }
        #expect(actions.pending == nil && !actions.busy)
        #expect(actions.events.first(where: { $0.id == actionEvent })?.candidateOrigin == origin)
        #expect(actions.events.filter { $0.requestID == approved && $0.label == "Applied" }.count == 1)
        #expect(history.report(record.id, in: origin.scope)?.report == record.report)
        // The ordinary durable journal now holds an exclusive writer lease
        // for this live ProjectActions instance. A competing instance must
        // not infer an Applied association from Activity alone while that
        // exact journal is inaccessible.
        let rootDirectory = workspace.directory.appendingPathComponent("workspace")
        let reopened = ProjectSubagentHistory(directory: rootDirectory)
        let reopenedDecision = try #require(reopened.candidateDecision(approved, in: origin.scope))
        #expect(reopenedDecision == decision)
        let competing = ProjectActions(directory: rootDirectory)
        #expect(competing.batchJournalIssue != nil)
        #expect(competing.events.contains(where: { $0.id == actionEvent }))
        #expect(reopenedDecision.observation(actions: competing) == .unknown)
        // Qualify an independent reopen of exactly the saved bytes, without
        // another writer holding the recovery journal. This snapshot is
        // made only from this disposable, quiescent test fixture's files.
        let snapshotDirectory = workspace.directory.appendingPathComponent("reopen-provenance")
        try FileManager.default.createDirectory(at: snapshotDirectory, withIntermediateDirectories: true)
        for name in ["activity.json", "batch-recovery.json"] {
            try FileManager.default.copyItem(at: rootDirectory.appendingPathComponent(name),
                                             to: snapshotDirectory.appendingPathComponent(name))
        }
        let reopenedActions = ProjectActions(directory: snapshotDirectory)
        #expect(reopenedActions.batchJournalIssue == nil)
        let retainedJournal = try #require(reopenedActions.batchRecords.first(where: { $0.id == approved }))
        #expect(origin.matches(retainedJournal) && retainedJournal.state == .applied)
        #expect(reopenedDecision.observation(actions: reopenedActions) == .applied)
        try reopened.delete(record.id, in: origin.scope)
        #expect(reopened.candidateDecision(approved, in: origin.scope) == nil)
        #expect(reopenedActions.events.contains(where: { $0.id == actionEvent }))
        #expect(try root.read("A.swift").text == "let value = 2")
    }

    @Test func batchRequiresExactPersistedCandidateOriginAndDerivesActualRecoveryReceipt() async throws {
        let f = ScratchProject(), workspace = await WorkspaceModelFixture(persistWorkspace: true)
        defer { f.cleanup(); workspace.cleanup() }
        try f.write("A.swift", "let a = 1")
        try f.write("B.swift", "let b = 1")
        try f.write("Context.txt", "Original requirement")
        let model = workspace.model
        let index = try await open(f, model: model), root = index.root
        let (record, context) = try await candidate(model, index: index, paths: ["A.swift", "B.swift", "Context.txt"],
            reply: #"[{"number":1,"old":"let a = 1","new":"let a = 2"},{"number":2,"old":"let b = 1","new":"let b = 2"}]"#)
        let selected = try #require(context.candidates.first)
        let origin = try context.origin(selected.id, in: index, currentScope: record.scope)
        let unlinked = try context.batch(selected.id, in: index, currentScope: record.scope, session: model.current?.id)
        let history = model.subagentHistory, actions = model.projectActions
        await #expect(throws: ProjectProblem.self) {
            try await actions.applyBatch(unlinked, reviewed: ["A.swift", "B.swift"], model: model, candidateOrigin: origin)
        }
        #expect(try root.read("A.swift").text == "let a = 1")
        // Any plan reaching the one-shot async claim is consumed even if
        // later candidate-link authority refused. Review a new plan ID.
        let batch = try context.batch(selected.id, in: index, currentScope: record.scope, session: model.current?.id)
        #expect(batch.id != unlinked.id)
        try history.recordCandidateDecision(requestID: batch.id, origin: origin, kind: .batch)
        let decision = try #require(history.candidateDecision(batch.id, in: origin.scope))
        #expect(decision.observation(actions: actions) == .unknown)
        await #expect(throws: ProjectProblem.self) {
            try await actions.applyBatch(batch, reviewed: ["A.swift"], model: model, candidateOrigin: origin)
        }
        #expect(try root.read("B.swift").text == "let b = 1")
        // Exact candidate and accepted source manifest. Only the actual
        // standard batch approval can produce applied recovery evidence.
        let outcome = try await actions.applyBatch(batch, reviewed: ["A.swift", "B.swift"], model: model, candidateOrigin: origin)
        #expect(outcome == .applied(["A.swift", "B.swift"]))
        let journal = try #require(actions.batchRecords.first(where: { $0.id == batch.id }))
        #expect(origin.matches(journal))
        #expect(decision.observation(actions: actions) == .applied)
        #expect(actions.events.filter { $0.requestID == batch.id }.allSatisfy { $0.candidateOrigin == origin })
        #expect(try root.read("A.swift").text == "let a = 2")
        #expect(try root.read("B.swift").text == "let b = 2")
        #expect(try root.read("Context.txt").text == "Original requirement")
        await #expect(throws: ProjectProblem.self) {
            try await actions.applyBatch(batch, reviewed: ["A.swift", "B.swift"], model: model, candidateOrigin: origin)
        }
    }

    @Test func anotherInstanceRevokingExactLinkBlocksPendingPairedApprovalAndForgedAssociationIsNotApplied() async throws {
        let f = ScratchProject(), workspace = await WorkspaceModelFixture(persistWorkspace: true)
        defer { f.cleanup(); workspace.cleanup() }
        try f.write("A.swift", "let value = 1")
        let model = workspace.model
        let index = try await open(f, model: model), root = index.root
        let (record, context) = try await candidate(model, index: index, paths: ["A.swift"],
            reply: #"[{"number":1,"old":"let value = 1","new":"let value = 2"}]"#)
        let selected = try #require(context.candidates.first)
        let origin = try context.origin(selected.id, in: index, currentScope: record.scope)
        let edit = try #require(selected.edits.first)
        let history = model.subagentHistory, actions = model.projectActions
        // An unrelated manually staged action never acquires candidate
        // provenance merely because a record copied its request UUID.
        try actions.request(.edit(edit), root: root, session: model.current?.id)
        let unrelated = try #require(actions.pending?.id)
        try history.recordCandidateDecision(requestID: unrelated, origin: origin, kind: .singleEdit)
        let forgedAssociation = try #require(history.candidateDecision(unrelated, in: origin.scope))
        #expect(forgedAssociation.observation(actions: actions) == .mismatch)
        actions.discard()
        try history.removeCandidateDecision(unrelated, in: origin.scope)

        try actions.request(.edit(edit), root: root, session: model.current?.id,
                            reviewedSources: context.files, requiredEndpoint: model.endpoint, candidateOrigin: origin)
        let pending = try #require(actions.pending?.id)
        try history.recordCandidateDecision(requestID: pending, origin: origin, kind: .singleEdit)
        let peer = ProjectSubagentHistory(directory: workspace.directory.appendingPathComponent("workspace"))
        try peer.removeCandidateDecision(pending, in: origin.scope)
        // Original in-memory history is deliberately stale. The final
        // approval checks exact saved bytes under its own writer lease.
        #expect(history.candidateDecision(pending, in: origin.scope) != nil)
        #expect(!(await actions.approve(pending, model: model, paired: true)))
        #expect(try root.read("A.swift").text == "let value = 1")
        #expect(history.issue?.contains("another instance") == true)
        #expect(actions.events.filter { $0.requestID == pending }.allSatisfy { $0.label != "Applied" && $0.label != "Started" })
    }

    @Test func newGitIgnoreOfProtectedReferenceStopsExactCandidateBeforeAnyActionBegins() async throws {
        let f = ScratchProject(), workspace = await WorkspaceModelFixture(persistWorkspace: true)
        defer { f.cleanup(); workspace.cleanup() }
        try f.write("A.swift", "let value = 1")
        try f.write("Context.txt", "Exact protected requirement")
        _ = try await f.git(["init", "-q"])
        let model = workspace.model
        let index = try await open(f, model: model), root = index.root
        let history = model.subagentHistory, actions = model.projectActions
        let (record, context) = try await candidate(model, index: index, paths: ["A.swift", "Context.txt"],
            reply: #"[{"number":1,"old":"let value = 1","new":"let value = 2"}]"#)
        let selected = try #require(context.candidates.first)
        let origin = try context.origin(selected.id, in: index, currentScope: record.scope)
        let edit = try #require(selected.edits.first)
        try actions.request(.edit(edit), root: root, session: model.current?.id, reviewedSources: context.files,
                            requiredEndpoint: model.endpoint, candidateOrigin: origin)
        let requestID = try #require(actions.pending?.id)
        try history.recordCandidateDecision(requestID: requestID, origin: origin, kind: .singleEdit)
        let decision = try #require(history.candidateDecision(requestID, in: origin.scope))
        #expect(decision.observation(actions: actions) == .pending)
        try f.write(".gitignore", "Context.txt\n")
        #expect(model.coding.index?.snapshot == index.snapshot)
        #expect(try root.read("Context.txt").text == "Exact protected requirement")
        #expect(!(await actions.approve(requestID, model: model)))
        #expect(actions.pending == nil)
        #expect(try root.read("A.swift").sameVersion(as: edit.file))
        #expect(!actions.batchRecords.contains(where: { $0.id == requestID }))
        let events = actions.events.filter { $0.requestID == requestID }
        #expect(events.allSatisfy { $0.label != "Started" && $0.label != "Applied" && $0.transactionRecordID == nil })
        #expect(events.contains(where: { $0.label == "Stopped" && $0.detail == "Approval stopped before any action began; review again." && $0.candidateOrigin == origin }))
        #expect(decision.observation(actions: actions) == .notApplied)
        #expect(throws: ProjectProblem.self) {
            _ = try ProjectSubagentCandidateVerificationHandoff.prepare(decision: decision, history: history, actions: actions,
                                                                         index: index, currentScope: record.scope)
        }
    }


    @Test func candidateBatchPreflightStopsWithoutStartedAndConsumedIDRequiresNewReviewedPlan() async throws {
        let f = ScratchProject(), workspace = await WorkspaceModelFixture(persistWorkspace: true)
        defer { f.cleanup(); workspace.cleanup() }
        try f.write("A.swift", "let a = 1")
        try f.write("B.swift", "let b = 1")
        try f.write("Context.txt", "Protected exact review evidence")
        _ = try await f.git(["init", "-q"])
        let model = workspace.model
        let firstIndex = try await open(f, model: model), root = firstIndex.root
        let history = model.subagentHistory, actions = model.projectActions
        let (record, context) = try await candidate(model, index: firstIndex, paths: ["A.swift", "B.swift", "Context.txt"],
            reply: #"[{"number":1,"old":"let a = 1","new":"let a = 2"},{"number":2,"old":"let b = 1","new":"let b = 2"}]"#)
        let selected = try #require(context.candidates.first)
        let origin = try context.origin(selected.id, in: firstIndex, currentScope: record.scope)
        let batch = try context.batch(selected.id, in: firstIndex, currentScope: record.scope, session: model.current?.id)
        try history.recordCandidateDecision(requestID: batch.id, origin: origin, kind: .batch)
        try f.write(".gitignore", "Context.txt\n")
        await #expect(throws: ProjectProblem.self) {
            _ = try await actions.applyBatch(batch, reviewed: ["A.swift", "B.swift"], model: model, candidateOrigin: origin)
        }
        let first = try #require(history.candidateDecision(batch.id, in: origin.scope))
        #expect(first.observation(actions: actions) == .notApplied)
        #expect(actions.events.filter { $0.requestID == batch.id }.allSatisfy { $0.label != "Started" && $0.label != "Applied" && $0.transactionRecordID == nil })
        #expect(!actions.batchRecords.contains(where: { $0.id == batch.id }))
        #expect(try root.read("A.swift").text == "let a = 1" && root.read("B.swift").text == "let b = 1")

        // Restore eligibility, then make a fresh explicit preview. A second
        // preflight whose current owner authorization is revoked after
        // claim is one-shot even without any source/index version drift.
        try f.write(".gitignore", "")
        model.coding.refresh()
        for _ in 0..<100 where model.coding.index?.snapshot == firstIndex.snapshot || model.coding.reading {
            try await Task.sleep(for: .milliseconds(10))
        }
        try await Task.sleep(for: .milliseconds(300))
        let current = try #require(model.coding.index)
        let freshContext = try ProjectSubagentCandidateContext(record: record, scope: record.scope, index: current)
        let fresh = try freshContext.batch(selected.id, in: current, currentScope: record.scope, session: model.current?.id)
        #expect(fresh.id != batch.id)
        try history.recordCandidateDecision(requestID: fresh.id, origin: origin, kind: .batch)
        var authorizationChecks = 0
        await #expect(throws: ProjectProblem.self) {
            _ = try await actions.applyBatch(fresh, reviewed: ["A.swift", "B.swift"], model: model, candidateOrigin: origin,
                stillAuthorized: { authorizationChecks += 1; return authorizationChecks == 1 })
        }
        #expect(authorizationChecks >= 2)
        #expect(model.coding.index?.snapshot == current.snapshot)
        let stopped = try #require(history.candidateDecision(fresh.id, in: origin.scope))
        #expect(stopped.observation(actions: actions) == .notApplied)
        await #expect(throws: ProjectProblem.self) {
            _ = try await actions.applyBatch(fresh, reviewed: ["A.swift", "B.swift"], model: model, candidateOrigin: origin, stillAuthorized: { true })
        }
        #expect(actions.events.filter { $0.requestID == fresh.id }.allSatisfy { $0.label != "Started" && $0.label != "Applied" })
        #expect(!actions.batchRecords.contains(where: { $0.id == fresh.id }))
        #expect(try root.read("A.swift").text == "let a = 1" && root.read("B.swift").text == "let b = 1")

        let next = try freshContext.batch(selected.id, in: current, currentScope: record.scope, session: model.current?.id)
        #expect(next.id != fresh.id)
        try history.recordCandidateDecision(requestID: next.id, origin: origin, kind: .batch)
        let result = try await actions.applyBatch(next, reviewed: ["A.swift", "B.swift"], model: model, candidateOrigin: origin)
        if case .applied = result {} else { Issue.record("A genuinely new reviewed candidate plan should apply.") }
        #expect(try root.read("A.swift").text == "let a = 2" && root.read("B.swift").text == "let b = 2")
    }

}
