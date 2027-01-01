import ChipmunkCore
import Foundation
import Testing
@testable import ChipmunkApp

@MainActor struct CodingProposalTrialTests {
    private var ready: IsolatedPythonStatus {
        .init(version: IsolatedPythonLimits.version, runtime: IsolatedPythonLimits.runtimeVersion,
              runtimeDigest: String(repeating: "a", count: 64), ready: true, issue: nil)
    }

    private func fixture(_ disk: ScratchProject) throws -> (ProjectIndex, CodingProposalTrial) {
        try disk.write("sentinel.txt", "never disclosed")
        let repair = StarterRepair.pages
        let root = try StarterCodingProject(parent: disk.url, repair: repair).create()
        let index = ProjectIndex(root: root, entries: repair.files.map { ProjectEntry(id: $0.id) })
        let draft = try CodingWorkflowDraft(goal: repair.goal, names: [repair.source], index: index, runner: .python,
                                           filter: repair.filter, protectedNames: [repair.tests])
        let plan = try draft.reviewedTransaction([repair.source: "def page_count(records, capacity):\n    return 0\n"],
                                                 index: index, session: "test")
        return (index, try #require(CodingProposalTrial(draft: draft, plan: plan)))
    }

    private func approval(_ trial: CodingProposalTrial) throws -> CodingProposalTrial.Approval {
        try .init(trial: trial, method: trial.methods[0], runtime: ready)
    }

    private func noExecution(_ status: IsolatedPythonStatus) -> IsolatedPythonRoute {
        IsolatedPythonRoute(status: { status }, run: { _, _ in
            Issue.record("An ineligible or stale proposal reached the worker.")
            throw ProjectProblem("Unexpected run.")
        }, cancel: { _ in false })
    }

    @Test func exactPayloadAndOneUseNeverAffectTheRealProject() async throws {
        let disk = ScratchProject(); defer { disk.cleanup() }
        let (index, trial) = try fixture(disk)
        #expect(trial.methods.map(\.method) == ["test_partial", "test_exact", "test_invalid"])
        #expect(trial.request(for: .init(path: trial.tests.id, suite: "Other", method: "test_partial")) == nil)
        let consent = try approval(trial)
        let request = consent.request
        #expect(request.files.map(\.path) == [trial.source.file.id, trial.tests.id])
        #expect(request.files[0].content == Data(trial.source.replacement.utf8))
        #expect(request.files[1].content == Data(trial.tests.text.utf8))
        let runtime = ready
        let route = IsolatedPythonRoute(status: { runtime }, run: { received, digest in
            #expect(request == received && digest == runtime.runtimeDigest)
            return try Self.result(received, digest: digest)
        }, cancel: { _ in false })
        let result = try await consent.run(route: route, index: index, session: "test", currentPlan: { trial.id })
        #expect(result.state == .passed && result.method == "VisibleTests.test_partial")
        #expect(result.planID == trial.id)
        await #expect(throws: ProjectProblem.self) {
            try await consent.run(route: noExecution(runtime), index: index, session: "test", currentPlan: { trial.id })
        }
        try trial.draft.validateSources()
        #expect(try index.root.read(trial.source.file.id).sameVersion(as: trial.source.file))
        #expect(try index.root.read(trial.tests.id).sameVersion(as: trial.tests))
    }

    @Test func noWorkerDispatchForStaleOrSubstitutedInputs() async throws {
        let disk = ScratchProject(); defer { disk.cleanup() }
        let (index, trial) = try fixture(disk)
        let changed = IsolatedPythonStatus(version: ready.version, runtime: ready.runtime,
            runtimeDigest: String(repeating: "c", count: 64), ready: true, issue: nil)
        let clean = noExecution(ready)
        await #expect(throws: ProjectProblem.self) {
            try await approval(trial).run(route: noExecution(changed), index: index, session: "test", currentPlan: { trial.id })
        }
        await #expect(throws: ProjectProblem.self) {
            try await approval(trial).run(route: clean, index: index, session: "other", currentPlan: { trial.id })
        }
        await #expect(throws: ProjectProblem.self) {
            try await approval(trial).run(route: clean, index: index, session: "test", currentPlan: { UUID() })
        }
        let freshIndex = ProjectIndex(root: index.root, entries: index.entries)
        await #expect(throws: ProjectProblem.self) {
            try await approval(trial).run(route: clean, index: freshIndex, session: "test", currentPlan: { trial.id })
        }
        let changedSource = try ProjectEdit(file: trial.tests, replacement: trial.tests.text + "# changed\n")
        _ = try index.root.replace(changedSource)
        await #expect(throws: ProjectProblem.self) {
            try await approval(trial).run(route: clean, index: index, session: "test", currentPlan: { trial.id })
        }
    }

    @Test func anExpiredOrCanceledReviewCannotReachTheWorker() async throws {
        let disk = ScratchProject(); defer { disk.cleanup() }
        let (index, trial) = try fixture(disk)
        let past = try trial.draft.reviewedTransaction([trial.source.file.id: trial.source.replacement],
            index: index, session: "test", now: Date().addingTimeInterval(-301))
        let expired = try #require(CodingProposalTrial(draft: trial.draft, plan: past))
        await #expect(throws: ProjectProblem.self) {
            try await approval(expired).run(route: noExecution(ready), index: index, session: "test", currentPlan: { past.id })
        }
        let pending = try approval(trial)
        let canceled = Task { @MainActor in
            try await pending.run(route: noExecution(ready), index: index, session: "test", currentPlan: { trial.id })
        }
        canceled.cancel()
        await #expect(throws: CancellationError.self) { try await canceled.value }
        await #expect(throws: ProjectProblem.self) {
            try await pending.run(route: noExecution(ready), index: index, session: "test", currentPlan: { trial.id })
        }
        try trial.draft.validateSources()
    }

    @Test func passingAnotherMethodCannotHideAFailureOrAccumulatePrivateOutput() {
        let first = UUID(), next = UUID()
        var history = CodingProposalTrial.History()
        func result(_ plan: UUID, _ method: String, _ state: CodingProposalTrial.Result.State) -> CodingProposalTrial.Result {
            .init(planID: plan, method: method, state: state, output: "private test output", detail: "exit")
        }
        history.observe(result(first, "test_one", .unconfirmed), activePlan: first)
        history.observe(result(first, "test_two", .failed), activePlan: first)
        history.observe(result(first, "test_three", .passed), activePlan: first)
        #expect(history.last?.state == .passed && history.runs == 3)
        #expect(history.concern(for: first)?.method == "test_two")
        #expect(history.last?.output == "" && history.concern(for: first)?.output == "")
        #expect(history.concern(for: next) == nil)
        history.observe(result(next, "test_two", .passed), activePlan: next)
        history.observe(result(first, "test_one", .failed), activePlan: next)
        #expect(history.concern(for: next) == nil && history.runs == 1)
        #expect(history.last?.planID == next)
    }

    enum Outcome: CaseIterable { case failed, wrongID, differentRuntime, missingReceipt, changedCopy, uncertainCleanup, sourceChanged, wrongTest }
    @Test(arguments: Outcome.allCases)
    func failuresAndAmbiguousWorkerOutcomesStayDistinct(_ outcome: Outcome) async throws {
        let disk = ScratchProject(); defer { disk.cleanup() }
        let (index, trial) = try fixture(disk)
        let files = trial.tests, root = index.root, runtime = ready
        let route = IsolatedPythonRoute(status: { runtime }, run: { request, digest in
            if outcome == .sourceChanged {
                _ = try root.replace(ProjectEdit(file: files, replacement: files.text + "# drift\n"))
            }
            return try Self.result(request, digest: digest, outcome: outcome)
        }, cancel: { _ in false })
        let result = try await approval(trial).run(route: route, index: index, session: "test", currentPlan: { trial.id })
        #expect(result.state == (outcome == .failed ? .failed : .unconfirmed))
    }

    @Test func anUnprotectedOrAmbiguousMethodCannotBecomeADispatchTarget() throws {
        let disk = ScratchProject(); defer { disk.cleanup() }
        let (index, trial) = try fixture(disk)
        let unprotected = try CodingWorkflowDraft(goal: "fix", names: [trial.source.file.id], index: index,
                                                   runner: .python, filter: "test_partial")
        #expect(CodingProposalTrial(draft: unprotected, plan: trial.plan) == nil)
        let duplicate = "import unittest\nclass Example(unittest.TestCase):\n" +
            "    def test_one(self): pass\n    def test_one(self): pass\n    async def test_two(self): pass\n"
        _ = try index.root.replace(ProjectEdit(file: trial.tests, replacement: duplicate))
        let protected = try CodingWorkflowDraft(goal: "fix", names: [trial.source.file.id], index: index,
            runner: .python, filter: "test_one", protectedNames: [trial.tests.id])
        let plan = try protected.reviewedTransaction([trial.source.file.id: trial.source.replacement], index: index, session: nil)
        #expect(CodingProposalTrial(draft: protected, plan: plan) == nil)
    }

    nonisolated private static func result(_ request: IsolatedPythonRequest, digest: String,
                                           outcome: Outcome? = nil) throws -> IsolatedPythonObservation {
        let failed = outcome == .failed
        let fields: [String: Any] = [
            "id": request.id.uuidString.lowercased(), "path": request.selection.path, "suite": request.selection.suite,
            "method": outcome == .wrongTest ? "test_other" : request.selection.method,
            "sourceDigest": request.sourceDigest ?? "", "testsRun": 1, "failures": failed ? 1 : 0,
            "errors": 0, "skipped": 0, "expectedFailures": 0, "unexpectedSuccesses": 0
        ]
        let receipt = try JSONDecoder().decode(IsolatedPythonTestReceipt.self, from: JSONSerialization.data(withJSONObject: fields))
        return .init(id: outcome == .wrongID ? UUID() : request.id, runtime: IsolatedPythonLimits.runtimeVersion,
                     runtimeDigest: outcome == .differentRuntime ? String(repeating: "b", count: 64) : digest, outcome: .exited,
                     exitCode: failed ? 1 : 0, output: "Synthetic output", changedPaths: outcome == .changedCopy ? [request.files[0].path] : [],
                     receipt: outcome == .missingReceipt ? nil : receipt, cleanupConfirmed: outcome != .uncertainCleanup, issue: nil)
    }
}
