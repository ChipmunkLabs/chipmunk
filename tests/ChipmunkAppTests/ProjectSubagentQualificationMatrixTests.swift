import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

/// The injected worker here verifies orchestration, selected payload and
/// durable proof handling. Actual packaged XPC execution is independently
/// qualified by the synthetic developer diagnostic.
@MainActor
struct ProjectSubagentQualificationMatrixTests {
    private static let status = IsolatedPythonStatus(version: IsolatedPythonLimits.version, runtime: IsolatedPythonLimits.runtimeVersion,
        runtimeDigest: String(repeating: "d", count: 64), ready: true, issue: nil)
    private static let original = "def doubled(value):\n    return value + value + 1\n"
    private func prepare(_ fixture: ScratchProject) async throws -> (ProjectIndex, ProjectSubagentScope, ProjectSubagentHistory, [ProjectSubagentQualificationPlan]) {
        try fixture.write("calc.py", Self.original)
        try fixture.write("test_calc.py", """
        import unittest
        from calc import doubled
        class ArithmeticTest(unittest.TestCase):
            def test_doubled(self):
                self.assertEqual(doubled(2), 4)
        """)
        try fixture.write("private.py", "NEVER_COPY_THIS_UNSELECTED_FILE")
        let root = try ProjectFolderScope(fixture.url), index = try await ProjectIndex.load(root)
        let scope = ProjectSubagentScope(root: root, endpoint: .onDevice)
        let names: Set<String> = ["calc.py", "test_calc.py"]
        let request = try ProjectQuestion(question: "Correct arithmetic with independent alternatives", names: names, index: index)
        let plan = try ProjectSubagentPlan(request: request, workers: [.reviewer, .tester], synthesizes: false, format: .patchCandidates)
        let history = ProjectSubagentHistory(directory: fixture.parent.appendingPathComponent("history"))
        let review = ProjectSubagentReview(plan: plan, modelName: "Synthetic", history: history, scope: scope)
        var calls = 0
        await review.run(stillCurrent: { true }, send: { _, _, _ in
            calls += 1
            return calls == 1
                ? #"[{"number":1,"old":"return value + value + 1","new":"return value + value"}]"#
                : #"[{"number":1,"old":"return value + value + 1","new":"return value + value + 2"}]"#
        })
        let record = try history.currentReportForEvidence(review.id, in: scope)
        let context = try ProjectSubagentCandidateContext(record: record, scope: scope, index: index)
        #expect(context.candidates.count == 2 && calls == 2)
        let mode = try #require(ProjectSubagentQualificationExecution(status: Self.status))
        var plans: [ProjectSubagentQualificationPlan] = []
        for alternative in context.candidates {
            let preview = try await ProjectSubagentQualificationFixture(context: context, candidateID: alternative.id,
                selected: names, index: index, scope: scope, session: "matrix-chat")
            let test = try #require(preview.tests.first)
            plans.append(try await preview.plan(test: test, suite: "ArithmeticTest", execution: mode,
                ownerReviewedFiles: preview.names, ownerReviewedDiffs: preview.changedPaths, executionAccepted: true, index: index))
        }
        return (index, scope, history, plans)
    }

    private func freshPlans(_ plans: [ProjectSubagentQualificationPlan], index: ProjectIndex) async throws -> [ProjectSubagentQualificationPlan] {
        var fresh: [ProjectSubagentQualificationPlan] = []
        for prior in plans {
            fresh.append(try await prior.fixture.plan(test: prior.test, suite: prior.isolatedSelection?.suite, execution: prior.execution,
                ownerReviewedFiles: prior.fixture.names, ownerReviewedDiffs: prior.fixture.changedPaths, executionAccepted: true, index: index))
        }
        return fresh
    }

    @Test func oneBaselineAndDistinctReplacementCopiesRetainExactClaimsAndNoCrossCandidateContamination() async throws {
        let fixture = ScratchProject(); defer { fixture.cleanup() }
        let (index, scope, history, plans) = try await prepare(fixture)
        #expect(throws: ProjectProblem.self) { _ = try ProjectSubagentQualificationMatrixPlan([plans[0], plans[0]]) }
        let plan = try ProjectSubagentQualificationMatrixPlan(plans)
        let fake = MatrixFixtureRoute(status: Self.status)
        let coordinator = ProjectSubagentQualificationMatrixCoordinator()
        await coordinator.run(plan, history: history, index: index, scope: scope, session: "matrix-chat", route: fake.route, stillCurrent: { true })
        let receipt = try #require(coordinator.receipt)
        let requests = await fake.requests
        #expect(receipt.valid && receipt.phase == .finished && receipt.runs.count == 3 && requests.count == 3)
        #expect(receipt.claims.map(\.id) == requests.map(\.id) && receipt.claims.map(\.step) == [0, 1, 2])
        #expect(Set(receipt.claims.map(\.payloadDigest)).count == 3)
        #expect(receipt.runs.map(\.actualExit) == [1, 0, 1])
        #expect(receipt.status(at: 1).contains("improvement") && !receipt.status(at: 2).contains("improvement"))
        let allComparable = receipt.runs.allSatisfy { $0.comparableObservation }
        #expect(allComparable)
        #expect(requests.allSatisfy { Set($0.files.map(\.path)) == ["calc.py", "test_calc.py"] })
        #expect(Set(requests.compactMap(\.sourceDigest)).count == 1)
        let sources = requests.compactMap { $0.files.first(where: { $0.path == "calc.py" }).map { String(decoding: $0.content, as: UTF8.self) } }
        #expect(sources == [Self.original, "def doubled(value):\n    return value + value\n", "def doubled(value):\n    return value + value + 2\n"])
        #expect(try index.root.read("calc.py").text == Self.original)
        #expect(try index.root.read("private.py").text == "NEVER_COPY_THIS_UNSELECTED_FILE")
        #expect(history.qualifications.isEmpty)
        let reopened = ProjectSubagentHistory(directory: fixture.parent.appendingPathComponent("history"))
        #expect(reopened.matrix(plan.id, in: scope) == receipt)
        #expect(throws: ProjectProblem.self) { try reopened.beginMatrix(plan, index: index, scope: scope, session: "matrix-chat") }
        let sameApprovals = try ProjectSubagentQualificationMatrixPlan(plans)
        #expect(throws: ProjectProblem.self) { try reopened.beginMatrix(sameApprovals, index: index, scope: scope, session: "matrix-chat") }
        #expect(throws: ProjectProblem.self) { try reopened.beginQualification(plans[0], index: index, scope: scope, session: "matrix-chat") }
        var corrupted = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(receipt)) as? [String: Any])
        var claims = try #require(corrupted["claims"] as? [[String: Any]])
        claims[2]["payloadDigest"] = String(repeating: "0", count: 64); corrupted["claims"] = claims
        let forged = try JSONDecoder().decode(ProjectSubagentQualificationMatrixReceipt.self, from: JSONSerialization.data(withJSONObject: corrupted))
        #expect(!forged.valid)
    }

    @Test func deletingReceiptCannotReauthorizeStillHeldSingleOrMatrixPlansButFreshReviewCanRun() async throws {
        let fixture = ScratchProject(); defer { fixture.cleanup() }
        let (index, scope, history, plans) = try await prepare(fixture)
        let matrix = try ProjectSubagentQualificationMatrixPlan(plans)
        let first = MatrixFixtureRoute(status: Self.status)
        await ProjectSubagentQualificationMatrixCoordinator().run(matrix, history: history, index: index, scope: scope,
            session: "matrix-chat", route: first.route, stillCurrent: { true })
        #expect(await first.requests.count == 3 && history.matrix(matrix.id, in: scope)?.phase == .finished)
        try history.deleteMatrix(matrix.id, in: scope)
        #expect(history.matrix(matrix.id, in: scope) == nil)
        #expect(throws: ProjectProblem.self) { try history.beginMatrix(matrix, index: index, scope: scope, session: "matrix-chat") }
        let reused = try ProjectSubagentQualificationMatrixPlan(plans)
        #expect(throws: ProjectProblem.self) { try history.beginMatrix(reused, index: index, scope: scope, session: "matrix-chat") }
        #expect(throws: ProjectProblem.self) { try history.beginQualification(plans[0], index: index, scope: scope, session: "matrix-chat") }
        let fresh = try await freshPlans(plans, index: index)
        // Even a durable single approval stopped before any dispatch cannot
        // be turned into new permission by deleting its receipt.
        try history.beginQualification(fresh[0], index: index, scope: scope, session: "matrix-chat")
        try history.stopQualification(fresh[0], reason: "Owner stopped before any process claim.")
        try history.deleteQualification(fresh[0].id, in: scope)
        #expect(throws: ProjectProblem.self) { try history.beginQualification(fresh[0], index: index, scope: scope, session: "matrix-chat") }
        let mixed = try ProjectSubagentQualificationMatrixPlan(fresh)
        #expect(throws: ProjectProblem.self) { try history.beginMatrix(mixed, index: index, scope: scope, session: "matrix-chat") }
        let reviewedAgain = try ProjectSubagentQualificationMatrixPlan(try await freshPlans(plans, index: index))
        let next = MatrixFixtureRoute(status: Self.status), coordinator = ProjectSubagentQualificationMatrixCoordinator()
        await coordinator.run(reviewedAgain, history: history, index: index, scope: scope, session: "matrix-chat", route: next.route, stillCurrent: { true })
        #expect(await next.requests.count == 3 && coordinator.receipt?.phase == .finished)
        #expect(try index.root.read("calc.py").text == Self.original && history.matrices.count == 1 && history.qualifications.isEmpty)
    }

    @Test func unknownCandidateRetainedButUncertainWorkerStopsRemainingAndRuntimeDriftNeverFallsBack() async throws {
        let fixture = ScratchProject(); defer { fixture.cleanup() }
        let (index, scope, history, plans) = try await prepare(fixture)
        let unknown = MatrixFixtureRoute(status: Self.status, behavior: .candidateNoMatch)
        let first = try ProjectSubagentQualificationMatrixPlan(plans), owner = ProjectSubagentQualificationMatrixCoordinator()
        await owner.run(first, history: history, index: index, scope: scope, session: "matrix-chat", route: unknown.route, stillCurrent: { true })
        let result = try #require(owner.receipt)
        #expect(result.phase == .finished && result.valid && result.runs.count == 3 && !result.runs[1].comparableObservation)
        #expect(result.status(at: 1).contains("not confirmed") && result.runs[2].comparableObservation)
        let uncertain = MatrixFixtureRoute(status: Self.status, behavior: .candidateCleanupUncertain)
        let secondPlans = try await freshPlans(plans, index: index)
        let second = try ProjectSubagentQualificationMatrixPlan(secondPlans), next = ProjectSubagentQualificationMatrixCoordinator()
        await next.run(second, history: history, index: index, scope: scope, session: "matrix-chat", route: uncertain.route, stillCurrent: { true })
        let stopped = try #require(next.receipt)
        #expect(stopped.phase == .stopped && stopped.valid && stopped.runs.count == 2 && stopped.status(at: 2) == "Not dispatched")
        #expect(await uncertain.requests.count == 2)
        let drift = MatrixFixtureRoute(status: Self.status, behavior: .driftAfterBaseline)
        let thirdPlans = try await freshPlans(plans, index: index)
        let third = try ProjectSubagentQualificationMatrixPlan(thirdPlans), last = ProjectSubagentQualificationMatrixCoordinator()
        await last.run(third, history: history, index: index, scope: scope, session: "matrix-chat", route: drift.route, stillCurrent: { true })
        let stale = try #require(last.receipt)
        #expect(stale.valid && stale.phase == .stopped && stale.runs.count == 1 && last.issue != nil)
        #expect(await drift.requests.count == 1)
        #expect(try index.root.read("calc.py").text == Self.original)
    }

    @Test func unfinishedMatrixClaimBlocksCompetingWriterAndRecoversWithoutReplay() async throws {
        let fixture = ScratchProject(); defer { fixture.cleanup() }
        let (index, scope, history, plans) = try await prepare(fixture)
        let plan = try ProjectSubagentQualificationMatrixPlan(plans)
        try history.beginMatrix(plan, index: index, scope: scope, session: "matrix-chat")
        let claim = try history.claimMatrix(plan)
        #expect(history.matrix(plan.id, in: scope)?.activeClaim == claim)
        #expect(throws: ProjectProblem.self) { _ = try history.claimMatrix(plan) }
        #expect(throws: ProjectProblem.self) { try history.beginQualification(plans[0], index: index, scope: scope, session: "matrix-chat") }
        #expect(throws: ProjectProblem.self) { try history.delete(plan.baselinePlan.fixture.origin.reviewID, in: scope) }
        let samePlanRoute = MatrixFixtureRoute(status: Self.status)
        let samePlanCompetitor = ProjectSubagentQualificationMatrixCoordinator()
        await samePlanCompetitor.run(plan, history: history, index: index, scope: scope, session: "matrix-chat", route: samePlanRoute.route, stillCurrent: { true })
        #expect(samePlanCompetitor.issue != nil && samePlanCompetitor.receipt == nil)
        #expect(await samePlanRoute.requests.isEmpty)
        try history.confirmMatrixClaim(plan, claim: claim)
        #expect(history.matrix(plan.id, in: scope)?.activeClaim == claim)
        try history.beginMatrixInvocation(plan, claim: claim)
        #expect(throws: ProjectProblem.self) { try history.beginMatrixInvocation(plan, claim: claim) }
        let competing = ProjectSubagentHistory(directory: fixture.parent.appendingPathComponent("history"))
        #expect(competing.issue != nil)
        history.finishQualificationLease(plan.id)
        let reopened = ProjectSubagentHistory(directory: fixture.parent.appendingPathComponent("history"))
        let saved = try #require(reopened.matrix(plan.id, in: scope))
        #expect(saved.valid && saved.phase == .interrupted && saved.claims == [claim] && saved.runs.isEmpty)
        let fake = MatrixFixtureRoute(status: Self.status)
        await #expect(throws: ProjectProblem.self) { _ = try await ProjectSubagentQualificationExecutor.runMatrix(plan, claim: claim, history: reopened, route: fake.route, stillCurrent: { true }) }
        #expect(await fake.requests.isEmpty)
        #expect(throws: ProjectProblem.self) { try reopened.beginMatrix(plan, index: index, scope: scope, session: "matrix-chat") }
    }
}

private actor MatrixFixtureRoute {
    enum Behavior: Sendable, Equatable { case normal, candidateNoMatch, candidateCleanupUncertain, driftAfterBaseline }
    var current: IsolatedPythonStatus
    let behavior: Behavior
    private(set) var requests: [IsolatedPythonRequest] = []
    init(status: IsolatedPythonStatus, behavior: Behavior = .normal) { current = status; self.behavior = behavior }
    nonisolated var route: ProjectSubagentIsolatedQualificationRoute {
        .init(status: { await self.current }, run: { try await self.run($0) }, cancel: { _ in false })
    }
    private func run(_ request: IsolatedPythonRequest) throws -> IsolatedPythonObservation {
        requests.append(request)
        let runtime = current.runtime, digest = current.runtimeDigest
        let second = requests.count == 2
        if second && behavior == .candidateCleanupUncertain {
            return .init(id: request.id, runtime: runtime, runtimeDigest: digest, outcome: .cleanupUncertain, exitCode: nil,
                         output: "Synthetic uncertain worker cleanup", changedPaths: [], receipt: nil, cleanupConfirmed: false, issue: "Uncertain cleanup")
        }
        let noMatch = second && behavior == .candidateNoMatch
        let passing = second && !noMatch
        let proof: [String: Any] = ["id": request.id.uuidString.lowercased(), "path": request.selection.path,
            "suite": request.selection.suite, "method": request.selection.method, "sourceDigest": request.sourceDigest ?? "",
            "testsRun": noMatch ? 0 : 1, "failures": passing || noMatch ? 0 : 1, "errors": 0,
            "skipped": 0, "expectedFailures": 0, "unexpectedSuccesses": 0]
        let receipt = try JSONDecoder().decode(IsolatedPythonTestReceipt.self, from: JSONSerialization.data(withJSONObject: proof))
        if requests.count == 1 && behavior == .driftAfterBaseline {
            current = .init(version: current.version, runtime: runtime, runtimeDigest: String(repeating: "e", count: 64), ready: true, issue: nil)
        }
        return .init(id: request.id, runtime: runtime, runtimeDigest: digest, outcome: .exited,
                     exitCode: passing ? 0 : 1, output: "Synthetic exact worker receipt", changedPaths: [], receipt: receipt, cleanupConfirmed: true, issue: nil)
    }
}
