import Foundation
import ChipmunkCore
import Testing
@testable import ChipmunkApp

@MainActor struct CodingMissionTests {
    private func makeRoot(_ disk: ScratchProject) throws -> ProjectFolderScope {
        try disk.write("main.py", "value = 1\n# PRIVATE_SOURCE_MARKER\n")
        try disk.write("test_value_fixture.py", """
            import unittest
            from main import value
            class ValueChecks(unittest.TestCase):
                def test_mission_target(self):
                    self.assertEqual(value, 2)
            """)
        return try ProjectFolderScope(disk.url)
    }

    @Test func boundedPlanDoesNotPersistSourceOrConferActionsAndReopensImmediately() throws {
        let disk = ScratchProject(), storage = ScratchProject()
        defer { disk.cleanup(); storage.cleanup() }
        let root = try makeRoot(disk)
        let index = ProjectIndex(root: root, entries: [ProjectEntry(id: "main.py"), ProjectEntry(id: "test_value_fixture.py")])
        var missionID: UUID?
        do {
            let store = CodingMissionStore(directory: storage.url)
            let id = try store.create(root: root, title: "Correct value", objective: "Repair a regression", goals: ["Fix first", "Review tests"])
            missionID = id
            let mission = try #require(store.reports(in: root).first)
            #expect(mission.verifiedCount(guided: []) == 0 && mission.nextStep(guided: []) == mission.steps[0].id)
            #expect(throws: ProjectProblem.self) { try store.handoff(id, step: mission.steps[0].id, index: index) }
            try store.configure(id, step: mission.steps[0].id, index: index, goal: "Fix first", paths: ["main.py"])
            let handoff = try store.handoff(id, step: mission.steps[0].id, index: index)
            #expect(handoff.goal == "Fix first" && handoff.names == ["main.py"])
            try handoff.validate(in: index)
            #expect(handoff.sources.first?.file.text.contains("PRIVATE_SOURCE_MARKER") == true)
            let appended = try store.appendStep(id, root: root, goal: "Inspect later")
            try store.moveStep(id, step: appended, root: root, offset: -1)
            #expect(store.reports(in: root).first?.steps[1].id == appended)
            try store.removeStep(id, step: appended, root: root)
            #expect(store.reports(in: root).first?.steps.count == 2)
            #expect(throws: ProjectProblem.self) {
                try store.create(root: root, title: "Too many", objective: "Invalid", goals: Array(repeating: "Step", count: 9))
            }
            let competing = CodingMissionStore(directory: storage.url)
            #expect(competing.issue != nil)
        }
        let reopened = CodingMissionStore(directory: storage.url)
        #expect(reopened.issue == nil && reopened.reports(in: root).first?.id == missionID)
        let bytes = try Data(contentsOf: storage.url.appendingPathComponent("coding-missions.json"))
        let text = String(decoding: bytes, as: UTF8.self)
        #expect(!text.contains("PRIVATE_SOURCE_MARKER") && !text.contains(root.url.path))
        #expect(text.contains("main.py"))
        try reopened.reset()
        #expect(reopened.missions.isEmpty)
    }

    @Test func actualGuidedRepairAdvancesOneStepOnlyAfterExplicitMatchingClosedReceipt() async throws {
        let disk = ScratchProject(), storage = ScratchProject(), workspace = await WorkspaceModelFixture(persistWorkspace: true)
        defer { disk.cleanup(); storage.cleanup(); workspace.cleanup() }
        _ = try makeRoot(disk)
        let model = workspace.model, actions = model.projectActions
        model.coding.open(disk.url)
        for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        let index = try #require(model.coding.index), root = index.root
        let store = CodingMissionStore(directory: storage.url)
        let history = CodingWorkflowRecovery(directory: storage.url)
        let goal = "Fix mission value"
        let missionID = try store.create(root: root, title: "Fixture repair", objective: "Verify each owner-selected task", goals: [goal, "Review second task"])
        let initial = try #require(store.reports(in: root).first)
        let first = initial.steps[0].id, second = initial.steps[1].id
        try store.configure(missionID, step: first, index: index, goal: goal, paths: ["main.py"])
        let handoff = try store.handoff(missionID, step: first, index: index)
        #expect(!actions.busy && actions.pending == nil && actions.checking == nil)
        let draft = try CodingWorkflowDraft(goal: handoff.goal, names: handoff.names, index: index, runner: .python,
            filter: "test_mission_target", protectedNames: ["test_value_fixture.py"])
        let record = CodingWorkflowRecoveryRecord(draft: draft, runner: .python, filter: "test_mission_target", bindPrimaryChecks: true, bindEdits: true)
        try history.begin(record)
        #expect(throws: ProjectProblem.self) { try store.attachGuided(missionID, step: first, checkpointID: record.id, root: root, history: history) }
        func check(start: CodingWorkflowRecoveryRecord.Step, end: CodingWorkflowRecoveryRecord.Step) async throws -> CodingWorkflowEvidence {
            for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
            try #require(!model.coding.reading)
            try actions.request(.check(draft.command), root: root, session: nil)
            let pending = try #require(actions.pending)
            try history.checkpoint(record.id, root: root, step: start, requestID: pending.id)
            #expect(actions.checking == nil)
            try #require(await actions.approve(pending.id, model: model))
            for _ in 0..<600 where actions.busy || model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
            try #require(!actions.busy && !model.coding.reading)
            let result = try #require(CodingWorkflowEvidence.capture(request: pending.id, command: draft.command,
                events: actions.events, status: actions.status, output: actions.output, observation: actions.lastTestObservation, runner: .python))
            try history.checkpoint(record.id, root: root, step: end, status: result.status, execution: result.execution, requestID: pending.id)
            return result
        }
        let baseline = try await check(start: .baselineStarted, end: .baselineObserved)
        try #require(baseline.status == 1 && baseline.execution == .positive(1))
        for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        let freshIndex = try #require(model.coding.index)
        let transaction = try draft.reviewedTransaction(["main.py": "value = 2\n# PRIVATE_SOURCE_MARKER\n"], index: freshIndex, session: nil)
        try history.checkpoint(record.id, root: root, step: .editStarted, batchRecordID: transaction.id)
        let result = try await actions.applyBatch(transaction, reviewed: ["main.py"], model: model)
        #expect(result == .applied(["main.py"]))
        let applied = try draft.observedTransactionWrites(transaction, records: actions.batchRecords, journalIssue: actions.batchJournalIssue)
        let written = try #require(applied["main.py"]), receipt = try #require(actions.batchRecords.first(where: { $0.id == transaction.id }))
        try history.checkpoint(record.id, root: root, step: .editObserved, sources: [written], batchRecordID: transaction.id, batchReceipt: receipt)
        try draft.validateVerificationSources(applied: applied)
        let passed = try await check(start: .verificationStarted, end: .verificationObserved)
        try #require(passed.confirmedSuccess && passed.execution == .positive(1))
        try history.close(record.id, root: root, completed: true)
        #expect(store.reports(in: root).first?.verifiedCount(guided: history.records) == 0)
        #expect(throws: ProjectProblem.self) { try store.attachGuided(missionID, step: second, checkpointID: record.id, root: root, history: history) }
        try store.attachGuided(missionID, step: first, checkpointID: record.id, root: root, history: history)
        let linked = try #require(store.reports(in: root).first)
        #expect(linked.verifiedCount(guided: history.records) == 1 && linked.nextStep(guided: history.records) == second)
        #expect(linked.steps[0].evidence.first?.recordID == record.id)
        #expect(throws: ProjectProblem.self) { try store.attachGuided(missionID, step: first, checkpointID: record.id, root: root, history: history) }
        #expect(throws: ProjectProblem.self) { try store.configure(missionID, step: first, index: index, goal: "Different", paths: ["main.py"]) }
        // A newly edited working tree doesn't change historical evidence; the
        // next fresh handoff reads its current version and grants no approval.
        try disk.write("main.py", "value = 3\n")
        #expect(linked.status(of: linked.steps[0], guided: history.records) == .verified)
        let fresh = try store.handoff(missionID, step: first, index: index)
        #expect(fresh.sources.first?.file.text == "value = 3\n")
        #expect(!actions.busy && actions.pending == nil)
        try history.delete(record.id, root: root)
        #expect(linked.status(of: linked.steps[0], guided: history.records) == .unavailable)
        #expect(linked.verifiedCount(guided: history.records) == 0)
        let link = try #require(linked.steps[0].evidence.first)
        try store.detach(missionID, step: first, evidenceID: link.id, root: root)
        #expect(store.reports(in: root).first?.steps[0].evidence.isEmpty == true)
    }

    @Test func wrongProjectAndFailedOrPausedReceiptNeverCountAsVerified() throws {
        let disk = ScratchProject(), other = ScratchProject(), storage = ScratchProject()
        defer { disk.cleanup(); other.cleanup(); storage.cleanup() }
        let root = try makeRoot(disk), different = try makeRoot(other)
        let index = ProjectIndex(root: root, entries: [ProjectEntry(id: "main.py")])
        let store = CodingMissionStore(directory: storage.url), history = CodingWorkflowRecovery(directory: storage.url)
        let id = try store.create(root: root, title: "Failure fixture", objective: "Inspect known failures", goals: ["Fix"])
        let step = try #require(store.reports(in: root).first?.steps.first?.id)
        try store.configure(id, step: step, index: index, goal: "Fix", paths: ["main.py"])
        #expect(store.reports(in: different).isEmpty)
        let draft = try CodingWorkflowDraft(goal: "Fix", names: ["main.py"], index: index, runner: .python, filter: "test_mission_target")
        let record = CodingWorkflowRecoveryRecord(draft: draft, runner: .python, filter: "test_mission_target", bindPrimaryChecks: true)
        try history.begin(record)
        let request = UUID()
        try history.checkpoint(record.id, root: root, step: .baselineStarted, requestID: request)
        try history.checkpoint(record.id, root: root, step: .baselineObserved, status: 1, execution: .positive(1), requestID: request)
        try history.close(record.id, root: root, completed: false)
        #expect(throws: ProjectProblem.self) { try store.attachGuided(id, step: step, checkpointID: record.id, root: different, history: history) }
        try store.attachGuided(id, step: step, checkpointID: record.id, root: root, history: history)
        let linked = try #require(store.reports(in: root).first)
        #expect(linked.status(of: linked.steps[0], guided: history.records) == .unconfirmed)
        #expect(linked.verifiedCount(guided: history.records) == 0)
        var tampered = linked
        let original = try #require(tampered.steps[0].evidence.first)
        tampered.steps[0].evidence[0] = .init(kind: original.kind, recordID: original.recordID, resultID: nil,
            fingerprint: Data(repeating: 9, count: 32), attachedAt: original.attachedAt)
        #expect(tampered.valid && tampered.status(of: tampered.steps[0], guided: history.records) == .unavailable)
    }

    @Test func linkedCheckpointFingerprintSurvivesMissionAndWorkflowStoreReopen() throws {
        let disk = ScratchProject(), storage = ScratchProject()
        defer { disk.cleanup(); storage.cleanup() }
        let root = try makeRoot(disk), index = ProjectIndex(root: root, entries: [ProjectEntry(id: "main.py")])
        var missionID: UUID?, checkpointID: UUID?
        do {
            let store = CodingMissionStore(directory: storage.url), history = CodingWorkflowRecovery(directory: storage.url)
            let id = try store.create(root: root, title: "Durable link", objective: "Retain reviewed historical result", goals: ["Fix"])
            missionID = id
            let step = try #require(store.reports(in: root).first?.steps.first?.id)
            try store.configure(id, step: step, index: index, goal: "Fix", paths: ["main.py"])
            let draft = try CodingWorkflowDraft(goal: "Fix", names: ["main.py"], index: index, runner: .python, filter: "test_mission_target")
            let record = CodingWorkflowRecoveryRecord(draft: draft, runner: .python, filter: "test_mission_target", bindPrimaryChecks: true)
            checkpointID = record.id
            try history.begin(record)
            let request = UUID()
            try history.checkpoint(record.id, root: root, step: .baselineStarted, requestID: request)
            try history.checkpoint(record.id, root: root, step: .baselineObserved, status: 1, execution: .positive(1), requestID: request)
            try history.close(record.id, root: root, completed: false)
            try store.attachGuided(id, step: step, checkpointID: record.id, root: root, history: history)
        }
        let reopenedMission = CodingMissionStore(directory: storage.url), reopenedWorkflow = CodingWorkflowRecovery(directory: storage.url)
        #expect(reopenedMission.issue == nil && reopenedWorkflow.issue == nil)
        let linked = try #require(reopenedMission.reports(in: root).first)
        #expect(linked.id == missionID && linked.steps[0].evidence.first?.recordID == checkpointID)
        #expect(linked.status(of: linked.steps[0], guided: reopenedWorkflow.records) == .unconfirmed)
    }

    @Test func everyMissionSourceMustBeCoveredButExplicitReadOnlyContextIsNotAnEditableTarget() throws {
        let disk = ScratchProject(), storage = ScratchProject()
        defer { disk.cleanup(); storage.cleanup() }
        let root = try makeRoot(disk)
        try disk.write("context.txt", "Reference requirements")
        try disk.write("other.py", "extra = 1")
        let index = ProjectIndex(root: root, entries: ["main.py", "context.txt", "other.py"].map { ProjectEntry(id: $0) })
        let store = CodingMissionStore(directory: storage.url), history = CodingWorkflowRecovery(directory: storage.url)
        let id = try store.create(root: root, title: "Context", objective: "Keep reference read-only", goals: ["Fix"])
        let stepID = try #require(store.reports(in: root).first?.steps.first?.id)
        try store.configure(id, step: stepID, index: index, goal: "Fix", paths: ["main.py", "context.txt"])
        let mission = try #require(store.reports(in: root).first), step = try #require(mission.steps.first)
        func closed(_ names: Set<String>, protected: Set<String>) throws -> CodingWorkflowRecoveryRecord {
            let draft = try CodingWorkflowDraft(goal: "Fix", names: names, index: index, runner: .python, filter: "test_mission_target", protectedNames: protected)
            let record = CodingWorkflowRecoveryRecord(draft: draft, runner: .python, filter: "test_mission_target", bindPrimaryChecks: true)
            try history.begin(record); try history.close(record.id, root: root, completed: false)
            return try #require(history.records.first { $0.id == record.id })
        }
        let omitted = try closed(["main.py"], protected: [])
        #expect(!step.matches(omitted, projectIdentity: mission.projectIdentity))
        let extraEditable = try closed(["main.py", "other.py"], protected: ["context.txt"])
        #expect(!step.matches(extraEditable, projectIdentity: mission.projectIdentity))
        let exactCoverage = try closed(["main.py"], protected: ["context.txt"])
        #expect(step.matches(exactCoverage, projectIdentity: mission.projectIdentity))
        try store.attachGuided(id, step: stepID, checkpointID: exactCoverage.id, root: root, history: history)
        #expect(store.reports(in: root).first?.verifiedCount(guided: history.records) == 0)
    }

    @Test func acceptedCandidateLinkIsExactProviderScopedAdvisoryAndSurvivesOnlyMetadataRename() async throws {
        let disk = ScratchProject(), storage = ScratchProject()
        defer { disk.cleanup(); storage.cleanup() }
        let root = try makeRoot(disk), index = ProjectIndex(root: root, entries: [ProjectEntry(id: "main.py")])
        let store = CodingMissionStore(directory: storage.url), history = ProjectSubagentHistory(directory: storage.url)
        let missionID = try store.create(root: root, title: "Candidate fixture", objective: "Compare before applying", goals: ["Fix value"])
        let stepID = try #require(store.reports(in: root).first?.steps.first?.id)
        try store.configure(missionID, step: stepID, index: index, goal: "Fix value", paths: ["main.py"])
        let handoff = try store.handoff(missionID, step: stepID, index: index)
        let request = try ProjectQuestion(question: handoff.goal, names: handoff.names, index: index)
        let plan = try ProjectSubagentPlan(request: request, workers: [.reviewer, .maintainer], synthesizes: false, format: .patchCandidates)
        let scope = ProjectSubagentScope(root: root, endpoint: .onDevice)
        let review = ProjectSubagentReview(plan: plan, modelName: "Fixture", history: history, scope: scope)
        let proposal = #"[{"number":1,"old":"value = 1","new":"value = 2"}]"#
        await review.run(stillCurrent: { true }, send: { _, _, receive in receive(proposal); return proposal })
        let report = try #require(history.reports(in: scope).first)
        let result = try #require(report.results.first(where: { $0.candidate?.accepted == true }))
        #expect(try root.read("main.py").text.contains("value = 1"))
        try store.attachCandidate(missionID, step: stepID, reportID: report.id, resultID: result.id, root: root, history: history, scope: scope)
        let mission = try #require(store.reports(in: root).first), step = try #require(mission.steps.first)
        let link = try #require(step.evidence.first)
        #expect(link.recordID == report.id && link.resultID == result.id)
        #expect(mission.status(of: step, guided: [], candidates: history.records, scope: scope) == .candidate)
        #expect(mission.verifiedCount(guided: []) == 0 && mission.nextStep(guided: []) == stepID)
        try history.rename(report.id, in: scope, to: "Renamed fixture")
        #expect(mission.status(of: link, in: step, guided: [], candidates: history.records, scope: scope) == .candidate)
        let wrongScope = ProjectSubagentScope(root: root, endpoint: try #require(LocalAPIEndpoint("http://127.0.0.1:1234/v1")))
        #expect(mission.status(of: step, guided: [], candidates: history.records, scope: wrongScope) == .unavailable)
        #expect(throws: ProjectProblem.self) {
            try store.attachCandidate(missionID, step: stepID, reportID: report.id, resultID: result.id, root: root, history: history, scope: wrongScope)
        }
        #expect(throws: ProjectProblem.self) {
            try store.attachCandidate(missionID, step: stepID, reportID: report.id, resultID: result.id, root: root, history: history, scope: scope)
        }
        var altered = try #require(history.reports(in: scope).first)
        if let i = altered.results.firstIndex(where: { $0.id == result.id }) { altered.results[i].text += "\nforged" }
        #expect(mission.status(of: link, in: step, guided: [], candidates: [altered], scope: scope) == .unavailable)
        try history.delete(report.id, in: scope)
        #expect(mission.status(of: step, guided: [], candidates: history.records, scope: scope) == .unavailable)
        #expect(try root.read("main.py").text.contains("value = 1"))
    }

}
