import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

/// Executes only known, disposable standard-library Python fixtures authored
/// by this test. It never runs unreviewed user source or live generated code.
@MainActor
struct ProjectSubagentQualificationTests {
    private func prepare(_ fixture: ScratchProject, testBody: String) async throws -> (ProjectIndex, ProjectSubagentScope, ProjectSubagentHistory, ProjectSubagentQualificationFixture) {
        try fixture.write("calc.py", "def doubled(value):\n    return value + value + 1\n")
        try fixture.write("test_calc.py", testBody)
        try fixture.write("unselected.py", "raise RuntimeError('UNSELECTED_NEVER_COPY')")
        let root = try ProjectFolderScope(fixture.url)
        let index = try await ProjectIndex.load(root)
        let scope = ProjectSubagentScope(root: root, endpoint: .onDevice)
        let request = try ProjectQuestion(question: "Correct arithmetic while preserving the independent test.", names: ["calc.py", "test_calc.py"], index: index)
        let reviewPlan = try ProjectSubagentPlan(request: request, workers: [.reviewer, .tester], synthesizes: false, format: .patchCandidates)
        let history = ProjectSubagentHistory(directory: fixture.parent.appendingPathComponent("history"))
        let review = ProjectSubagentReview(plan: reviewPlan, modelName: "Fixture", history: history, scope: scope)
        let exactOwnerKnownReply = #"[{"number":1,"old":"return value + value + 1","new":"return value + value"}]"#
        await review.run(stillCurrent: { true }, send: { _, _, receive in receive(exactOwnerKnownReply); return exactOwnerKnownReply })
        let record = try history.currentReportForEvidence(review.id, in: scope)
        let context = try ProjectSubagentCandidateContext(record: record, scope: scope, index: index)
        let candidate = try #require(context.candidates.first)
        let preview = try await ProjectSubagentQualificationFixture(context: context, candidateID: candidate.id,
            selected: ["calc.py", "test_calc.py"], index: index, scope: scope, session: "fixture-chat")
        return (index, scope, history, preview)
    }

    @Test func actualTrustedPythonBaselineFailsCandidatePassesInSeparatePrivateCopiesAndOriginalRemainsExact() async throws {
        let fixture = ScratchProject()
        defer { fixture.cleanup() }
        let (index, scope, history, preview) = try await prepare(fixture, testBody: """
        import unittest
        from calc import doubled
        class ArithmeticTest(unittest.TestCase):
            def test_doubled(self):
                self.assertEqual(doubled(2), 4)
        """)
        let test = try #require(preview.tests.first(where: { $0.name == "test_doubled" }))
        #expect(preview.names == ["calc.py", "test_calc.py"] && preview.changedPaths == ["calc.py"])
        await #expect(throws: ProjectProblem.self) { _ = try await preview.plan(test: test, suite: nil, execution: .trustedLocal, ownerReviewedFiles: preview.names, ownerReviewedDiffs: preview.changedPaths, executionAccepted: false, index: index) }
        await #expect(throws: ProjectProblem.self) { _ = try await preview.plan(test: test, suite: nil, execution: .trustedLocal, ownerReviewedFiles: ["calc.py"], ownerReviewedDiffs: preview.changedPaths, executionAccepted: true, index: index) }
        await #expect(throws: ProjectProblem.self) { _ = try await preview.plan(test: test, suite: nil, execution: .trustedLocal, ownerReviewedFiles: preview.names, ownerReviewedDiffs: [], executionAccepted: true, index: index) }
        let plan = try await preview.plan(test: test, suite: nil, execution: .trustedLocal, ownerReviewedFiles: preview.names, ownerReviewedDiffs: preview.changedPaths, executionAccepted: true, index: index)
        try plan.validate(history: history, index: index, scope: scope, session: "fixture-chat")
        #expect(plan.commandExecutable == "/usr/bin/python3" && plan.commandArguments.contains("test_calc.py") && plan.commandArguments.contains("test_doubled"))
        try history.beginQualification(plan, index: index, scope: scope, session: "fixture-chat")
        let baselineClaim = try history.claimQualification(plan, kind: .baseline)
        let baseline = await ProjectSubagentQualificationExecutor.run(plan, claim: baselineClaim, history: history, stillCurrent: { true })
        try history.completeQualification(plan, claim: baselineClaim, result: baseline)
        #expect(baseline.valid && baseline.actualExit == 1 && baseline.observation == .executedOne && baseline.observedCount == 1)
        #expect(!baseline.verifiedPass && baseline.fixtureUnchanged && baseline.originalReviewedSourcesUnchanged && baseline.cleanupIssue == nil)
        #expect(history.qualification(plan.id, in: scope)?.phase == .baselineComplete)
        let candidateClaim = try history.claimQualification(plan, kind: .candidate)
        let candidate = await ProjectSubagentQualificationExecutor.run(plan, claim: candidateClaim, history: history, stillCurrent: { true })
        try history.completeQualification(plan, claim: candidateClaim, result: candidate)
        #expect(candidate.valid && candidate.actualExit == 0 && candidate.verifiedPass && candidate.cleanupIssue == nil)
        #expect(candidate.outputExcerpt.contains("test_doubled") && candidate.outputDigest?.count == 32)
        #expect(baseline.outputDigest != candidate.outputDigest)
        #expect(try index.root.read("calc.py").text == "def doubled(value):\n    return value + value + 1\n")
        #expect(try index.root.read("unselected.py").text == "raise RuntimeError('UNSELECTED_NEVER_COPY')")
        #expect(preview.sources.allSatisfy { (try? index.root.read($0.id).sameVersion(as: $0)) == true })
        let saved = try #require(history.qualification(plan.id, in: scope))
        #expect(saved.phase == .finished && saved.valid && saved.runs == [baseline, candidate])
        #expect(saved.comparison.contains("nonzero exit in the baseline"))
        history.finishQualificationLease(plan.id)
        let reopened = ProjectSubagentHistory(directory: fixture.parent.appendingPathComponent("history"))
        #expect(reopened.qualification(plan.id, in: scope) == saved)
        let replay = await ProjectSubagentQualificationExecutor.run(plan, claim: candidateClaim, history: history, stillCurrent: { true })
        #expect(replay.actualExit == nil && replay.observation == .notRun && !replay.verifiedPass)
        #expect(history.qualification(plan.id, in: scope) == saved)
    }

    @Test func trustedPrivateFixtureUsesRawUnicodeParentDelimitersAndExactCleanupNames() async throws {
        let fixture = ScratchProject(); defer { fixture.cleanup() }
        let nested = "nested/\u{301}notes.txt"
        try fixture.write(nested, "selected nested fixture marker")
        let (index, scope, history, _) = try await prepare(fixture, testBody: """
        import unittest
        from pathlib import Path
        from calc import doubled
        class ArithmeticTest(unittest.TestCase):
            def test_doubled(self):
                self.assertEqual(Path('nested/\u{301}notes.txt').read_text(), 'selected nested fixture marker')
                self.assertEqual(doubled(2), 4)
                Path('\u{FEFF}generated.txt').write_text('disposable cleanup fixture')
        """)
        #expect(ProjectFolderScope.rawPathParts(nested).map { Data($0.utf8) } == [Data("nested".utf8), Data("\u{301}notes.txt".utf8)])
        #expect(ProjectSubagentQualificationFixture.supportsFixturePath(nested))
        #expect(index.entries.contains(where: { $0.id.utf8.elementsEqual(nested.utf8) }))
        let report = try #require(history.reports(in: scope).first)
        let retained = try history.currentReportForEvidence(report.id, in: scope)
        let context = try ProjectSubagentCandidateContext(record: retained, scope: scope, index: index)
        let candidate = try #require(context.candidates.first)
        let fixturePreview = try await ProjectSubagentQualificationFixture(context: context, candidateID: candidate.id,
            selected: ["calc.py", "test_calc.py", nested], index: index, scope: scope, session: "fixture-chat")
        let test = try #require(fixturePreview.tests.first)
        let plan = try await fixturePreview.plan(test: test, suite: nil, execution: .trustedLocal,
            ownerReviewedFiles: fixturePreview.names, ownerReviewedDiffs: fixturePreview.changedPaths, executionAccepted: true, index: index)
        let coordinator = ProjectSubagentQualificationCoordinator()
        await coordinator.run(plan, history: history, index: index, scope: scope, session: "fixture-chat", stillCurrent: { true })
        let saved = try #require(coordinator.receipt)
        #expect(saved.valid && saved.phase == .finished && saved.runs.map(\.actualExit) == [1, 0])
        #expect(saved.runs.first?.comparableObservation == true && saved.runs.last?.verifiedPass == true)
        #expect(saved.runs.allSatisfy { $0.cleanupIssue == nil })
        #expect(try index.root.read(nested).text == "selected nested fixture marker")
        #expect(try index.root.read("calc.py").text.contains("return value + value + 1"))
        #expect(!FileManager.default.fileExists(atPath: fixture.url.appendingPathComponent("\u{FEFF}generated.txt").path))
    }

    @Test func canonicallyEquivalentAlternatePathSpellingCannotCountAsAnExactFixtureReview() async throws {
        let fixture = ScratchProject(); defer { fixture.cleanup() }
        try fixture.write("nested/café.txt", "exact reviewed data")
        let (index, scope, history, _) = try await prepare(fixture, testBody: """
        import unittest
        from calc import doubled
        class ArithmeticTest(unittest.TestCase):
            def test_doubled(self):
                self.assertEqual(doubled(2), 4)
        """)
        let rawPath = try #require(index.entries.first(where: { $0.id == "nested/café.txt" })?.id)
        let composed = rawPath.precomposedStringWithCanonicalMapping
        let decomposed = rawPath.decomposedStringWithCanonicalMapping
        let alias = rawPath.utf8.elementsEqual(composed.utf8) ? decomposed : composed
        #expect(rawPath == alias && !rawPath.utf8.elementsEqual(alias.utf8))
        let record = try #require(history.reports(in: scope).first)
        let context = try ProjectSubagentCandidateContext(record: record, scope: scope, index: index)
        let candidate = try #require(context.candidates.first)
        let preview = try await ProjectSubagentQualificationFixture(context: context, candidateID: candidate.id,
            selected: ["calc.py", "test_calc.py", rawPath], index: index, scope: scope, session: "fixture-chat")
        let test = try #require(preview.tests.first)
        var forged = preview.names; forged.remove(rawPath); forged.insert(alias)
        #expect(forged == preview.names && Set(forged.map(CodingExactPath.key)) != Set(preview.names.map(CodingExactPath.key)))
        await #expect(throws: ProjectProblem.self) {
            _ = try await preview.plan(test: test, suite: nil, execution: .trustedLocal, ownerReviewedFiles: forged,
                ownerReviewedDiffs: preview.changedPaths, executionAccepted: true, index: index)
        }
        let exact = try await preview.plan(test: test, suite: nil, execution: .trustedLocal, ownerReviewedFiles: preview.names,
            ownerReviewedDiffs: preview.changedPaths, executionAccepted: true, index: index)
        #expect(exact.fixture.names == preview.names && history.qualifications.isEmpty)
    }

    @Test func actualTrustedMutationOfPrivateFixtureCannotQualifyEvenAfterZeroExit() async throws {
        let fixture = ScratchProject()
        defer { fixture.cleanup() }
        let (index, scope, history, preview) = try await prepare(fixture, testBody: """
        import unittest
        from pathlib import Path
        from calc import doubled
        class ArithmeticTest(unittest.TestCase):
            def test_doubled(self):
                self.assertEqual(doubled(2), 4)
                Path('calc.py').write_text('mutated private fixture only')
        """)
        let test = try #require(preview.tests.first(where: { $0.name == "test_doubled" }))
        let plan = try await preview.plan(test: test, suite: nil, execution: .trustedLocal, ownerReviewedFiles: preview.names, ownerReviewedDiffs: preview.changedPaths, executionAccepted: true, index: index)
        try plan.validate(history: history, index: index, scope: scope, session: "fixture-chat")
        let secondPlan = try await preview.plan(test: test, suite: nil, execution: .trustedLocal, ownerReviewedFiles: preview.names, ownerReviewedDiffs: preview.changedPaths, executionAccepted: true, index: index)
        let coordinator = ProjectSubagentQualificationCoordinator()
        await coordinator.run(plan, history: history, index: index, scope: scope, session: "fixture-chat", stillCurrent: { true })
        let record = try #require(coordinator.receipt)
        #expect(record.runs.count == 2 && record.phase == .finished)
        let result = try #require(record.runs.last)
        #expect(result.valid && result.actualExit == 0 && result.observation == .executedOne)
        #expect(!result.verifiedPass && !result.fixtureUnchanged && result.originalReviewedSourcesUnchanged)
        #expect(try index.root.read("calc.py").text.contains("return value + value + 1"))
        // Stale reviewed originals or a changed active context are refused
        // before any private process is launched.
        try fixture.write("test_calc.py", "# changed after review")
        #expect(throws: ProjectProblem.self) { try secondPlan.validate(history: history, index: index, scope: scope, session: "fixture-chat") }
        let stale = ProjectSubagentQualificationCoordinator()
        await stale.run(secondPlan, history: history, index: index, scope: scope, session: "fixture-chat", stillCurrent: { true })
        #expect(stale.issue != nil && stale.receipt == nil)
        #expect(history.qualifications.count == 1)
        let changedContext = ProjectSubagentQualificationCoordinator()
        await changedContext.run(secondPlan, history: history, index: index, scope: scope, session: "fixture-chat", stillCurrent: { false })
        #expect(changedContext.issue != nil && changedContext.receipt == nil && history.qualifications.count == 1)
    }

    @Test func persistedUnfinishedProcessClaimRecoversInterruptedWithoutReplayOrConcurrentHistoryMutation() async throws {
        let fixture = ScratchProject()
        defer { fixture.cleanup() }
        let (index, scope, history, preview) = try await prepare(fixture, testBody: """
        import unittest
        from calc import doubled
        class ArithmeticTest(unittest.TestCase):
            def test_doubled(self):
                self.assertEqual(doubled(2), 4)
        """)
        let test = try #require(preview.tests.first(where: { $0.name == "test_doubled" }))
        let plan = try await preview.plan(test: test, suite: nil, execution: .trustedLocal, ownerReviewedFiles: preview.names, ownerReviewedDiffs: preview.changedPaths, executionAccepted: true, index: index)
        try history.beginQualification(plan, index: index, scope: scope, session: "fixture-chat")
        let claim = try history.claimQualification(plan, kind: .baseline)
        #expect(history.qualification(plan.id, in: scope)?.activeClaim == claim)
        let contender = ProjectSubagentHistory(directory: fixture.parent.appendingPathComponent("history"))
        #expect(contender.issue != nil)
        #expect(throws: ProjectProblem.self) { try history.delete(plan.fixture.origin.reviewID, in: scope) }
        #expect(throws: ProjectProblem.self) { _ = try history.claimQualification(plan, kind: .candidate) }
        // Fixture deliberately quiesces its writer without launching the
        // process, simulating recovery of an app interrupted after claim.
        history.finishQualificationLease(plan.id)
        let reopened = ProjectSubagentHistory(directory: fixture.parent.appendingPathComponent("history"))
        let interrupted = try #require(reopened.qualification(plan.id, in: scope))
        #expect(interrupted.valid && interrupted.phase == .interrupted && interrupted.claims == [claim] && interrupted.runs.isEmpty)
        #expect(interrupted.report.contains("may have run") && interrupted.report.contains("No terminal result or automatic replay"))
        #expect(throws: ProjectProblem.self) { try reopened.beginQualification(plan, index: index, scope: scope, session: "fixture-chat") }
        let refused = await ProjectSubagentQualificationExecutor.run(plan, claim: claim, history: reopened, stillCurrent: { true })
        #expect(refused.actualExit == nil && refused.observation == .notRun)
        #expect(reopened.qualification(plan.id, in: scope) == interrupted)
        #expect(try index.root.read("calc.py").text.contains("return value + value + 1"))
    }


    @Test func refusedSamePlanCoordinatorCannotStopOrReleaseExistingDurableClaim() async throws {
        let fixture = ScratchProject()
        defer { fixture.cleanup() }
        let (index, scope, history, preview) = try await prepare(fixture, testBody: """
        import unittest
        from calc import doubled
        class ArithmeticTest(unittest.TestCase):
            def test_doubled(self):
                self.assertEqual(doubled(2), 4)
        """)
        let test = try #require(preview.tests.first)
        let plan = try await preview.plan(test: test, suite: nil, execution: .trustedLocal,
            ownerReviewedFiles: preview.names, ownerReviewedDiffs: preview.changedPaths, executionAccepted: true, index: index)
        try history.beginQualification(plan, index: index, scope: scope, session: "fixture-chat")
        let claim = try history.claimQualification(plan, kind: .baseline)
        let original = try #require(history.qualification(plan.id, in: scope))
        let refused = ProjectSubagentQualificationCoordinator()
        await refused.run(plan, history: history, index: index, scope: scope, session: "fixture-chat", stillCurrent: { true })
        #expect(refused.issue != nil && refused.receipt == nil && !refused.running)
        #expect(history.qualification(plan.id, in: scope) == original && original.activeClaim == claim)
        try history.confirmQualificationClaim(plan, claim: claim)
        let competitor = ProjectSubagentHistory(directory: fixture.parent.appendingPathComponent("history"))
        #expect(competitor.issue != nil)
        // No process launched in this test. The original owner can close
        // its exact claim, after which a fresh reader sees the terminal row.
        try history.stopQualification(plan, reason: "Disposable owner stopped before launch", interrupted: true)
        let reopened = ProjectSubagentHistory(directory: fixture.parent.appendingPathComponent("history"))
        #expect(reopened.qualification(plan.id, in: scope)?.phase == .interrupted)
        #expect(reopened.qualification(plan.id, in: scope)?.runs.isEmpty == true)
        #expect(try index.root.read("calc.py").text == "def doubled(value):\n    return value + value + 1\n")
    }


    private static let runtimeDigest = String(repeating: "a", count: 64)
    private static let runtime = IsolatedPythonLimits.runtimeVersion
    private static let isolatedStatus = IsolatedPythonStatus(version: IsolatedPythonLimits.version, runtime: runtime, runtimeDigest: runtimeDigest, ready: true, issue: nil)

    @Test func restrictedComparisonBindsExactPayloadsRuntimeAndNamedProofWithoutTrustedFallback() async throws {
        let fixture = ScratchProject()
        defer { fixture.cleanup() }
        let (index, scope, history, preview) = try await prepare(fixture, testBody: """
        import unittest
        from calc import doubled
        class ArithmeticTest(unittest.TestCase):
            def test_doubled(self):
                self.assertEqual(doubled(2), 4)
        """)
        let test = try #require(preview.tests.first)
        let mode = try #require(ProjectSubagentQualificationExecution(status: Self.isolatedStatus))
        await #expect(throws: ProjectProblem.self) {
            _ = try await preview.plan(test: test, suite: nil, execution: mode, ownerReviewedFiles: preview.names,
                    ownerReviewedDiffs: preview.changedPaths, executionAccepted: true, index: index)
        }
        let plan = try await preview.plan(test: test, suite: "ArithmeticTest", execution: mode, ownerReviewedFiles: preview.names,
                ownerReviewedDiffs: preview.changedPaths, executionAccepted: true, index: index)
        #expect(plan.commandExecutable == "bundled-isolated-python" && plan.commandArguments.isEmpty)
        let fake = RestrictedFixtureRoute(status: Self.isolatedStatus)
        let coordinator = ProjectSubagentQualificationCoordinator()
        await coordinator.run(plan, history: history, index: index, scope: scope, session: "fixture-chat", isolatedRoute: fake.route, stillCurrent: { true })
        let saved = try #require(coordinator.receipt)
        let sent = await fake.requests
        #expect(sent.count == 2 && saved.runs.count == 2 && saved.phase == .finished && saved.valid)
        let baseline = try #require(sent.first), replacement = try #require(sent.last)
        #expect(baseline.id != replacement.id && baseline.selection == replacement.selection)
        #expect(baseline.sourceDigest == replacement.sourceDigest && baseline.sourceDigest == saved.test.sourceContentDigest)
        #expect(baseline.files.map(\.path) == replacement.files.map(\.path))
        #expect(Set(baseline.files.map(\.path)) == ["calc.py", "test_calc.py"])
        #expect(baseline.files.first(where: { $0.path == "test_calc.py" }) == replacement.files.first(where: { $0.path == "test_calc.py" }))
        #expect(baseline.files.first(where: { $0.path == "calc.py" })?.content == Data("def doubled(value):\n    return value + value + 1\n".utf8))
        #expect(replacement.files.first(where: { $0.path == "calc.py" })?.content == Data("def doubled(value):\n    return value + value\n".utf8))
        #expect(saved.claims.map(\.id) == sent.map(\.id) && saved.runs.first?.actualExit == 1 && saved.runs.last?.verifiedPass == true)
        #expect(Set(saved.claims.map(\.payloadDigest)).count == 2 && saved.claims.allSatisfy { ProjectSubagentQualificationExecution.validDigest($0.payloadDigest) })
        let encoded = try JSONEncoder().encode(saved)
        var forged = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        var claims = try #require(forged["claims"] as? [[String: Any]])
        claims[0]["payloadDigest"] = String(repeating: "0", count: 64)
        forged["claims"] = claims
        let altered = try JSONDecoder().decode(ProjectSubagentQualificationReceipt.self, from: JSONSerialization.data(withJSONObject: forged))
        #expect(!altered.valid)
        #expect(saved.runs.allSatisfy { $0.isolatedProof?.runtimeDigest == Self.runtimeDigest })
        #expect(saved.comparison.contains("nonzero exit in the baseline"))
        #expect(preview.sources.allSatisfy { (try? index.root.read($0.id).sameVersion(as: $0)) == true })
        let reopened = ProjectSubagentHistory(directory: fixture.parent.appendingPathComponent("history"))
        #expect(reopened.qualification(plan.id, in: scope) == saved)
    }

    @Test func exactActiveProcessClaimCanBeInvokedOnlyOnceEvenWhileOriginalIsAwaitingWorker() async throws {
        let fixture = ScratchProject(); defer { fixture.cleanup() }
        let (index, scope, history, preview) = try await prepare(fixture, testBody: """
        import unittest
        from calc import doubled
        class ArithmeticTest(unittest.TestCase):
            def test_doubled(self):
                self.assertEqual(doubled(2), 4)
        """)
        let test = try #require(preview.tests.first)
        let mode = try #require(ProjectSubagentQualificationExecution(status: Self.isolatedStatus))
        let plan = try await preview.plan(test: test, suite: "ArithmeticTest", execution: mode,
            ownerReviewedFiles: preview.names, ownerReviewedDiffs: preview.changedPaths, executionAccepted: true, index: index)
        try history.beginQualification(plan, index: index, scope: scope, session: "fixture-chat")
        let claim = try history.claimQualification(plan, kind: .baseline)
        let route = RestrictedFixtureRoute(status: Self.isolatedStatus, behavior: .gated)
        let first = Task { @MainActor in
            await ProjectSubagentQualificationExecutor.run(plan, claim: claim, history: history, isolatedRoute: route.route, stillCurrent: { true })
        }
        defer { Task { await route.release() } }
        for _ in 0..<100 {
            if !(await route.requests.isEmpty) { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let entered = await route.requests.count
        try #require(entered == 1)
        let duplicate = await ProjectSubagentQualificationExecutor.run(plan, claim: claim, history: history, isolatedRoute: route.route, stillCurrent: { true })
        #expect(duplicate.id != claim.id && duplicate.actualExit == nil && duplicate.observation == .notRun)
        #expect(await route.requests.count == 1)
        #expect(throws: ProjectProblem.self) { try history.completeQualification(plan, claim: claim, result: duplicate) }
        try history.confirmQualificationClaim(plan, claim: claim)
        await route.release()
        let result = await first.value
        #expect(result.id == claim.id && result.comparableObservation && result.actualExit == 1)
        try history.completeQualification(plan, claim: claim, result: result)
        #expect(history.qualification(plan.id, in: scope)?.runs == [result])
        try history.stopQualification(plan, reason: "Disposable proof complete", interrupted: false)
    }

    @Test func restrictedRuntimeDriftAndRejectedNoExitNeverDispatchCandidateOrPretendTrustedPass() async throws {
        let fixture = ScratchProject()
        defer { fixture.cleanup() }
        let (index, scope, history, preview) = try await prepare(fixture, testBody: """
        import unittest
        from calc import doubled
        class ArithmeticTest(unittest.TestCase):
            def test_doubled(self):
                self.assertEqual(doubled(2), 4)
        """)
        let test = try #require(preview.tests.first), mode = try #require(ProjectSubagentQualificationExecution(status: Self.isolatedStatus))
        func makePlan() async throws -> ProjectSubagentQualificationPlan {
            try await preview.plan(test: test, suite: "ArithmeticTest", execution: mode, ownerReviewedFiles: preview.names,
                           ownerReviewedDiffs: preview.changedPaths, executionAccepted: true, index: index)
        }
        let changed = RestrictedFixtureRoute(status: Self.isolatedStatus, behavior: .driftAfterBaseline)
        let first = try await makePlan(), owner = ProjectSubagentQualificationCoordinator()
        await owner.run(first, history: history, index: index, scope: scope, session: "fixture-chat", isolatedRoute: changed.route, stillCurrent: { true })
        let drifted = try #require(owner.receipt)
        #expect(await changed.requests.count == 1 && drifted.phase == .stopped && drifted.runs.count == 1)
        #expect(drifted.valid && !drifted.comparison.contains("nonzero exit in the baseline"))
        let rejected = RestrictedFixtureRoute(status: Self.isolatedStatus, behavior: .reject)
        let second = try await makePlan(), next = ProjectSubagentQualificationCoordinator()
        await next.run(second, history: history, index: index, scope: scope, session: "fixture-chat", isolatedRoute: rejected.route, stillCurrent: { true })
        let refusal = try #require(next.receipt), run = try #require(refusal.runs.first)
        #expect(await rejected.requests.count == 1 && refusal.phase == .stopped && refusal.valid)
        #expect(run.actualExit == nil && run.isolatedProof?.outcome == .rejected && run.outputDigest?.count == 32 && !run.verifiedPass)
        let third = try await makePlan(), missing = ProjectSubagentQualificationCoordinator()
        await missing.run(third, history: history, index: index, scope: scope, session: "fixture-chat", stillCurrent: { true })
        #expect(missing.issue?.contains("No fallback") == true && missing.receipt == nil && history.qualifications.count == 2)
    }

}


/// A deterministic test double, not an execution/OS sandbox attestation.
private actor RestrictedFixtureRoute {
    enum Behavior: Sendable, Equatable { case compare, driftAfterBaseline, reject, gated }
    private var current: IsolatedPythonStatus
    private let behavior: Behavior
    private(set) var requests: [IsolatedPythonRequest] = []
    private var released = false
    private var waiter: CheckedContinuation<Void, Never>?
    func release() { released = true; waiter?.resume(); waiter = nil }
    init(status: IsolatedPythonStatus, behavior: Behavior = .compare) { current = status; self.behavior = behavior }
    nonisolated var route: ProjectSubagentIsolatedQualificationRoute {
        .init(status: { await self.current }, run: { try await self.run($0) }, cancel: { _ in false })
    }
    private func run(_ request: IsolatedPythonRequest) async throws -> IsolatedPythonObservation {
        requests.append(request)
        if behavior == .gated && !released { await withCheckedContinuation { waiter = $0 } }
        let digest = current.runtimeDigest, runtime = current.runtime
        if behavior == .reject {
            return .init(id: request.id, runtime: runtime, runtimeDigest: digest, outcome: .rejected, exitCode: nil,
                         output: "Fixture rejected before process", changedPaths: [], receipt: nil, cleanupConfirmed: true, issue: "Rejected test")
        }
        let passing = requests.count == 2
        let proof: [String: Any] = ["id": request.id.uuidString.lowercased(), "path": request.selection.path,
            "suite": request.selection.suite, "method": request.selection.method, "sourceDigest": request.sourceDigest ?? "",
            "testsRun": 1, "failures": passing ? 0 : 1, "errors": 0, "skipped": 0, "expectedFailures": 0, "unexpectedSuccesses": 0]
        let receipt = try JSONDecoder().decode(IsolatedPythonTestReceipt.self, from: JSONSerialization.data(withJSONObject: proof))
        if behavior == .driftAfterBaseline {
            current = .init(version: IsolatedPythonLimits.version, runtime: runtime, runtimeDigest: String(repeating: "b", count: 64), ready: true, issue: nil)
        }
        return .init(id: request.id, runtime: runtime, runtimeDigest: digest, outcome: .exited, exitCode: passing ? 0 : 1,
                     output: "Fixture synthetic receipt test_doubled", changedPaths: [], receipt: receipt, cleanupConfirmed: true, issue: nil)
    }
}
