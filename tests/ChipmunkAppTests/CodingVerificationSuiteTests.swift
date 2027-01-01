import Foundation
import Testing
@testable import ChipmunkApp

@MainActor struct CodingVerificationSuiteTests {
    private func fixture(_ disk: ScratchProject) throws -> ProjectIndex {
        try disk.write("main.py", "value = 1\nregression = 0\n")
        try disk.write("test_workflow.py", """
            import unittest
            from main import value, regression
            class Workflow(unittest.TestCase):
                def test_primary(self): self.assertEqual(value, 2)
                def test_regression(self): self.assertEqual(regression, 1)
                def test_sanity(self): self.assertGreaterEqual(value, regression)
                def test_unselected(self): self.fail('not selected by any approved check')
            """)
        let root = try ProjectFolderScope(disk.url)
        return ProjectIndex(root: root, entries: [ProjectEntry(id: "main.py"), ProjectEntry(id: "test_workflow.py")])
    }

    private var primary: CodingVerificationSpec { .init(runner: .python, filter: "test_primary") }
    private var regression: CodingVerificationSpec { .init(runner: .python, filter: "test_regression") }
    private var sanity: CodingVerificationSpec { .init(runner: .python, filter: "test_sanity") }

    private func draft(_ index: ProjectIndex, extra: [CodingVerificationSpec]? = nil) throws -> CodingWorkflowDraft {
        try CodingWorkflowDraft(goal: "Repair named regression with guard checks", names: ["main.py"], index: index,
                                runner: .python, filter: primary.filter, additionalChecks: extra ?? [regression, sanity])
    }

    @Test func receiptOnlyHighlightsFreshCompleteCommandMatchedSuites() throws {
        let disk = ScratchProject(); defer { disk.cleanup() }
        let suite = try draft(fixture(disk), extra: [regression]).suite
        let passed = CodingWorkflowEvidence(status: 0, command: suite.primary.command.commandLine, output: "", execution: .positive(3))
        let extra = CodingWorkflowEvidence(status: 0, command: suite.additional[0].command.commandLine, output: "", execution: .positive(1))
        let complete = [CodingVerificationSuite.Result(evidence: extra, reason: "")]
        func summary(_ primary: CodingWorkflowEvidence, _ additional: [CodingVerificationSuite.Result], fresh: Bool = true) -> CodingResultSummary {
            CodingResultSummary(suite: suite, primary: primary, additional: additional, fresh: fresh)
        }
        #expect(summary(passed, complete).state == .passed)
        #expect(summary(passed, complete).checkCount == 2)
        #expect(summary(passed, complete, fresh: false).state == .historical)
        #expect(summary(passed, []).state == .incomplete && summary(passed, []).remaining == 1)
        #expect(summary(extra, complete).state == .unconfirmed)
        #expect(summary(passed, [.init(evidence: passed, reason: "")]).state == .unconfirmed)
        #expect(summary(passed, [.init(evidence: nil, reason: "stopped")]).state == .unconfirmed)
        for state in [CodingWorkflowEvidence.TestExecution.unconfirmed, .noTests, .reviewedSourceChanged, .buildOnly, .qualityOnly] {
            let invalid = CodingWorkflowEvidence(status: 0, command: passed.command, output: "", execution: state)
            #expect(summary(invalid, complete).state == .unconfirmed)
        }
        let failed = CodingWorkflowEvidence(status: 1, command: passed.command, output: "", execution: .positive(3))
        #expect(summary(failed, []).state == .failed)
        let message = ProjectBatchPlan.Outcome.applied(["example.swift"]).message
        #expect(message == "1 file written and read back.")
        #expect(!message.contains("verified"))
    }

    @Test func limitsDistinctExactNamedChecksAndNoExecutionWithoutPriorPositiveReceipt() throws {
        let disk = ScratchProject(); defer { disk.cleanup() }
        let index = try fixture(disk)
        let reviewed = try draft(index)
        let suite = reviewed.suite
        #expect(suite.additional.map(\.spec) == [regression, sanity])
        #expect(suite.additional.allSatisfy { ProjectCheck.permits($0.command, in: index.root) })
        #expect(throws: ProjectProblem.self) { try draft(index, extra: [primary]) }
        #expect(throws: ProjectProblem.self) { try draft(index, extra: [regression, regression]) }
        #expect(throws: ProjectProblem.self) { try draft(index, extra: [.init(runner: .npm, filter: "test_a")]) }
        #expect(throws: ProjectProblem.self) { try draft(index, extra: [.init(runner: .python, filter: "test; cat private")]) }
        #expect(throws: ProjectProblem.self) { try draft(index, extra: [regression, sanity, .init(runner: .python, filter: "test_c"), .init(runner: .python, filter: "test_d")]) }
        let passed = CodingWorkflowEvidence(status: 0, command: reviewed.command.commandLine, output: "Ran 1 test", execution: .positive(1))
        let passedAdditional = CodingWorkflowEvidence(status: 0, command: suite.additional[0].command.commandLine, output: "Ran 1 test", execution: .positive(1))
        let noTests = CodingWorkflowEvidence(status: 0, command: suite.additional[0].command.commandLine, output: "Ran 0 tests", execution: .noTests)
        let failed = CodingWorkflowEvidence(status: 1, command: suite.additional[0].command.commandLine, output: "failed")
        #expect(suite.nextIndex(primary: nil, after: []) == nil)
        #expect(suite.nextIndex(primary: passed, after: []) == 0)
        #expect(!suite.confirmed(primary: passed, additional: []))
        #expect(suite.nextIndex(primary: passed, after: [.init(evidence: noTests, reason: "")]) == nil)
        #expect(suite.nextIndex(primary: passed, after: [.init(evidence: nil, reason: "interrupted")]) == nil)
        #expect(suite.nextIndex(primary: passed, after: [.init(evidence: failed, reason: "")]) == nil)
        #expect(suite.nextIndex(primary: passed, after: [.init(evidence: passed, reason: "wrong command")]) == nil)
        #expect(suite.nextIndex(primary: passed, after: [.init(evidence: passedAdditional, reason: "")]) == 1)
        let final = CodingWorkflowEvidence(status: 0, command: suite.additional[1].command.commandLine, output: "Ran 1 test", execution: .positive(1))
        #expect(suite.confirmed(primary: passed, additional: [.init(evidence: passedAdditional, reason: ""), .init(evidence: final, reason: "")]))
        #expect(!suite.confirmed(primary: passed, additional: [.init(evidence: final, reason: ""), .init(evidence: passedAdditional, reason: "")]))
    }

    @Test func recoveryCorrelatesExactAdditionalRequestRefusesOutOfOrderReplayAndSourceChange() throws {
        let disk = ScratchProject(); let storage = ScratchProject()
        defer { disk.cleanup(); storage.cleanup() }
        let index = try fixture(disk), root = index.root
        let reviewed = try draft(index)
        let history = CodingWorkflowRecovery(directory: storage.url)
        let record = CodingWorkflowRecoveryRecord(draft: reviewed, runner: .python, filter: primary.filter)
        let id = record.id
        try history.begin(record)
        try history.checkpoint(id, root: root, step: .baselineStarted)
        try history.checkpoint(id, root: root, step: .baselineObserved, status: 1, execution: .positive(1))
        try history.checkpoint(id, root: root, step: .editStarted)
        let edit = try #require(try reviewed.edits(["main.py": "value = 2\nregression = 1\n"]).first)
        let applied = try root.replace(edit)
        try history.checkpoint(id, root: root, step: .editObserved, sources: [applied])
        try history.checkpoint(id, root: root, step: .verificationStarted)
        try history.checkpoint(id, root: root, step: .verificationObserved, status: 0, execution: .positive(1))
        let request = UUID()
        #expect(throws: ProjectProblem.self) {
            try history.checkpoint(id, root: root, step: .additionalStarted, additionalIndex: 1, requestID: request)
        }
        #expect(throws: ProjectProblem.self) {
            try history.checkpoint(id, root: root, step: .additionalStarted, additionalIndex: 0)
        }
        try history.checkpoint(id, root: root, step: .additionalStarted, additionalIndex: 0, requestID: request)
        #expect(throws: ProjectProblem.self) {
            try history.checkpoint(id, root: root, step: .additionalObserved, status: 0, execution: .positive(1), additionalIndex: 0, requestID: UUID())
        }
        #expect(throws: ProjectProblem.self) {
            try history.checkpoint(id, root: root, step: .additionalObserved, status: 0, execution: .positive(1), additionalIndex: 1, requestID: request)
        }
        try history.checkpoint(id, root: root, step: .additionalObserved, status: 0, execution: .positive(1), additionalIndex: 0, requestID: request)
        #expect(throws: ProjectProblem.self) {
            try history.checkpoint(id, root: root, step: .additionalStarted, additionalIndex: 1, requestID: request)
        }
        let secondRequest = UUID()
        try history.checkpoint(id, root: root, step: .additionalStarted, additionalIndex: 1, requestID: secondRequest)
        try disk.write("main.py", "value = 2\nregression = 999\n")
        #expect(throws: ProjectProblem.self) {
            try history.checkpoint(id, root: root, step: .additionalObserved, status: 0, execution: .positive(1), additionalIndex: 1, requestID: secondRequest)
        }
        try history.checkpoint(id, root: root, step: .additionalUnconfirmed, additionalIndex: 1, requestID: secondRequest)
        try history.close(id, root: root, completed: true)
        let saved = try #require(history.records.first)
        #expect(saved.phase == .paused && !saved.terminalKnown)
        #expect(saved.checks.map(\.spec) == [regression, sanity])
        #expect(saved.events.last?.requestID == secondRequest && saved.events.last?.status == nil)
        let inspection = try saved.inspect(index: index)
        #expect(inspection.hasChanges && inspection.additionalRunnerStatus.count == 2)
        let archiveText = try String(contentsOf: storage.url.appendingPathComponent("coding-workflows.json"), encoding: .utf8)
        #expect(!archiveText.contains("regression = 999") && !archiveText.contains(reviewed.command.commandLine))
        let roundTrip = try JSONDecoder().decode(CodingWorkflowRecoveryRecord.self, from: JSONEncoder().encode(saved))
        #expect(roundTrip.valid && roundTrip == saved)
        let fresh = try draft(ProjectIndex(root: root, entries: index.entries), extra: saved.checks.map(\.spec))
        let restarted = CodingWorkflowRecoveryRecord(draft: fresh, runner: .python, filter: primary.filter, resumedFrom: saved.id)
        try history.begin(restarted)
        #expect(restarted.events.map(\.step) == [.prepared])
        #expect(restarted.events.allSatisfy { $0.requestID == nil })
    }

    @Test func realPrimaryPassAdditionalFailureRepairAndWholeSuiteReapprovedThroughProjectActions() async throws {
        let disk = ScratchProject(); let storage = ScratchProject()
        let workspace = await WorkspaceModelFixture(persistWorkspace: true)
        defer { disk.cleanup(); storage.cleanup(); workspace.cleanup() }
        _ = try fixture(disk)
        let model = workspace.model
        let actions = model.projectActions
        model.coding.open(disk.url)
        for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        let index = try #require(model.coding.index), root = index.root
        var reviewed = try draft(index)
        var report = CodingWorkflowReport(draft: reviewed)
        let history = CodingWorkflowRecovery(directory: storage.url)
        let record = CodingWorkflowRecoveryRecord(draft: reviewed, runner: .python, filter: primary.filter)
        let id = record.id
        try history.begin(record)

        func run(_ check: CodingVerificationCheck, additional i: Int? = nil, baseline: Bool = false,
                 selectedDraft: CodingWorkflowDraft, applied: [String: ProjectFile]) async throws -> CodingWorkflowEvidence {
            try selectedDraft.suite.validate(in: root)
            if baseline { try selectedDraft.validateSources() }
            else { try selectedDraft.validateVerificationSources(applied: applied) }
            for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
            try #require(!model.coding.reading)
            try actions.request(.check(check.command), root: root, session: nil)
            let request = try #require(actions.pending)
            #expect(actions.checking == nil)
            if let i { try history.checkpoint(id, root: root, step: .additionalStarted, additionalIndex: i, requestID: request.id) }
            else { try history.checkpoint(id, root: root, step: baseline ? .baselineStarted : .verificationStarted) }
            #expect(actions.checking == nil) // Persisting a plan is never dispatch.
            #expect(await actions.approve(request.id, model: model))
            #expect(!(await actions.approve(request.id, model: model)))
            for _ in 0..<800 where actions.busy || model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
            #expect(!actions.busy && !model.coding.reading)
            let evidence = try #require(CodingWorkflowEvidence.capture(request: request.id, command: check.command,
                events: actions.events, status: actions.status, output: actions.output,
                observation: actions.lastTestObservation, runner: check.spec.runner))
            #expect(evidence.execution == .positive(1))
            #expect(!evidence.output.contains("not selected by any approved check"))
            if baseline { try selectedDraft.validateSources() }
            else { try selectedDraft.validateVerificationSources(applied: applied) }
            if let i {
                try history.checkpoint(id, root: root, step: .additionalObserved, status: evidence.status, execution: evidence.execution,
                                       additionalIndex: i, requestID: request.id)
            } else {
                try history.checkpoint(id, root: root, step: baseline ? .baselineObserved : .verificationObserved,
                                       status: evidence.status, execution: evidence.execution)
            }
            return evidence
        }

        func apply(_ replacement: String, using draft: CodingWorkflowDraft) async throws -> [String: ProjectFile] {
            let edit = try #require(try draft.edits(["main.py": replacement]).first)
            try history.checkpoint(id, root: root, step: .editStarted)
            report.recordEditAttempt([edit.file.id])
            for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
            try #require(!model.coding.reading)
            try actions.request(.edit(edit), root: root, session: nil)
            let request = try #require(actions.pending)
            #expect(await actions.approve(request.id, model: model))
            let written = try root.read(edit.file.id)
            #expect(written.text == replacement)
            try history.checkpoint(id, root: root, step: .editObserved, sources: [written])
            report.recordApplied()
            return [written.id: written]
        }

        let baseline = try await run(reviewed.suite.primary, baseline: true, selectedDraft: reviewed, applied: [:])
        #expect(baseline.status == 1)
        report.recordBaseline(baseline)
        var applied = try await apply("value = 2\nregression = 0\n", using: reviewed)
        let primaryPassed = try await run(reviewed.suite.primary, selectedDraft: reviewed, applied: applied)
        #expect(primaryPassed.confirmedSuccess)
        report.recordVerification(primaryPassed, reason: "")
        #expect(!reviewed.suite.confirmed(primary: primaryPassed, additional: []))
        let regressionFailed = try await run(reviewed.suite.additional[0], additional: 0, selectedDraft: reviewed, applied: applied)
        #expect(regressionFailed.status == 1)
        let failed = CodingVerificationSuite.Result(evidence: regressionFailed, reason: "")
        report.recordAdditional(index: 0, result: failed)
        #expect(reviewed.suite.nextIndex(primary: primaryPassed, after: [failed]) == nil)
        #expect(!report.suiteConfirmed(report.rounds[0]))
        let freshIndex = ProjectIndex(root: root, entries: index.entries)
        #expect(throws: ProjectProblem.self) {
            try reviewed.repair(after: regressionFailed, index: freshIndex, runner: .python, filter: primary.filter,
                                completedRounds: 0, applied: applied)
        }
        let fresh = try reviewed.repair(after: regressionFailed, index: freshIndex, runner: .python, filter: primary.filter,
                                        completedRounds: 0, applied: applied, additionalFailure: 0)
        #expect(fresh.suite.samePlan(as: reviewed.suite))
        #expect(fresh.prompt(using: regressionFailed).contains(regressionFailed.command))
        try history.checkpoint(id, root: root, step: .repairPrepared, sources: fresh.selection.files)
        report.beginRepair(after: regressionFailed)
        #expect(report.rounds.count == 2)
        reviewed = fresh
        applied = try await apply("value = 2\nregression = 1\n", using: reviewed)
        let primaryAgain = try await run(reviewed.suite.primary, selectedDraft: reviewed, applied: applied)
        report.recordVerification(primaryAgain, reason: "")
        #expect(reviewed.suite.nextIndex(primary: primaryAgain, after: []) == 0)
        var results: [CodingVerificationSuite.Result] = []
        for (i, check) in reviewed.suite.additional.enumerated() {
            #expect(reviewed.suite.nextIndex(primary: primaryAgain, after: results) == i)
            let evidence = try await run(check, additional: i, selectedDraft: reviewed, applied: applied)
            let result = CodingVerificationSuite.Result(evidence: evidence, reason: "")
            #expect(result.confirmedSuccess)
            report.recordAdditional(index: i, result: result)
            results.append(result)
        }
        #expect(reviewed.suite.confirmed(primary: primaryAgain, additional: results))
        #expect(report.suiteConfirmed(report.rounds[1]))
        let rendered = report.render(includeOutput: false)
        #expect(rendered.contains("Full reviewed check suite not confirmed") && rendered.contains("All reviewed named checks confirmed"))
        #expect(rendered.contains("Not run; no approval or receipt recorded.") && !rendered.contains("not selected by any approved check"))
        try history.close(id, root: root, completed: true)
        let saved = try #require(history.records.first)
        #expect(saved.phase == .completed && saved.terminalKnown)
        let requestIDs = saved.events.filter { $0.step == .additionalStarted }.compactMap(\.requestID)
        #expect(requestIDs.count == 3 && Set(requestIDs).count == 3)
        #expect(try root.read("main.py").text == "value = 2\nregression = 1\n")
    }

    @Test func typedReceiptMustAgreeWithObservedTestCountAndRunner() throws {
        let command = ProjectProcess(executable: "/usr/bin/python3", arguments: ["-m", "unittest", "discover", "-k", "test_value"], directory: FileManager.default.temporaryDirectory)
        let id = UUID()
        let status = "Exit 0 · " + command.commandLine
        let observation = ProjectTestObservation.examine(requestID: id, commandLine: command.commandLine, runner: .python, actualExit: 0, output: "Ran 1 test")
        let exact = SyncCodingCheckEvidence(runner: .python, actualExit: 0, observation: .testsObserved, observedCount: 1)
        let wrong = SyncCodingCheckEvidence(runner: .rust, actualExit: 0, observation: .testsObserved, observedCount: 2)
        let good = ProjectActions.Event(requestID: id, label: "Finished", detail: status + " · " + observation.execution.label, checkEvidence: exact)
        let bad = ProjectActions.Event(requestID: id, label: "Finished", detail: status + " · " + observation.execution.label, checkEvidence: wrong)
        #expect(CodingWorkflowEvidence.capture(request: id, command: command, events: [good], status: status, output: "Ran 1 test", observation: observation, runner: .python)?.confirmedSuccess == true)
        #expect(CodingWorkflowEvidence.capture(request: id, command: command, events: [bad], status: status, output: "Ran 1 test", observation: observation, runner: .python) == nil)
        #expect(CodingWorkflowEvidence.capture(request: id, command: command, events: [good], status: status, output: "Ran 1 test", observation: nil, runner: .python) == nil)
    }
}
