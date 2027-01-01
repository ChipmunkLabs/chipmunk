import Foundation
import ChipmunkCore

/// Invoked only by the documented packaged isolated-Python developer
/// self-check with --temporary-library. The caller owns and cleans the
/// synthetic diagnostic directory. No normal project, account or model runs.
@MainActor
enum ProjectSubagentQualificationDiagnostic {
    static func run(in directory: URL, client: IsolatedPythonClient, status: IsolatedPythonStatus) async throws -> Bool {
        let fixture = directory.appendingPathComponent("candidate-workflow", isDirectory: true)
        let sourceRoot = fixture.appendingPathComponent("project", isDirectory: true)
        let historyRoot = fixture.appendingPathComponent("history", isDirectory: true)
        try FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try FileManager.default.createDirectory(at: sourceRoot, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try FileManager.default.createDirectory(at: historyRoot, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let source = "def doubled(value):\n    return value + value + 1\n"
        let namedTest = """
        import unittest
        from calc import doubled
        class ArithmeticTest(unittest.TestCase):
            def test_doubled(self):
                self.assertEqual(doubled(2), 4)
        """
        let namesake = """
        import unittest
        class Namesake(unittest.TestCase):
            def test_doubled(self):
                self.fail("UNSELECTED_NAMESAKE_MUST_NOT_RUN")
        """
        for (path, contents) in [("calc.py", source), ("test_calc.py", namedTest), ("test_other.py", namesake)] {
            try Data(contents.utf8).write(to: sourceRoot.appendingPathComponent(path), options: .withoutOverwriting)
        }
        let root = try ProjectFolderScope(sourceRoot), index = try await ProjectIndex.load(root)
        let reviewedNames: Set<String> = ["calc.py", "test_calc.py"], fixtureNames = reviewedNames.union(["test_other.py"])
        let authority = try ProjectSubagentSourceAuthority(index: index, names: reviewedNames)
        try await authority.validate()
        let scope = ProjectSubagentScope(root: root, endpoint: .onDevice)
        let request = try ProjectQuestion(question: "Synthetic exact arithmetic correction", names: reviewedNames, index: index)
        let plan = try ProjectSubagentPlan(request: request, workers: [.reviewer, .tester], synthesizes: false,
                                          format: .patchCandidates, sourceAuthority: authority)
        let history = ProjectSubagentHistory(directory: historyRoot)
        let review = ProjectSubagentReview(plan: plan, modelName: "Synthetic diagnostic", history: history, scope: scope)
        let fixedReply = #"[{"number":1,"old":"return value + value + 1","new":"return value + value"}]"#
        await review.run(stillCurrent: { true }, send: { _, _, _ in fixedReply })
        let record = try history.currentReportForEvidence(review.id, in: scope)
        guard record.completedCount == 2 else { return false }
        let context = try ProjectSubagentCandidateContext(record: record, scope: scope, index: index)
        guard let candidate = context.candidates.first, let mode = ProjectSubagentQualificationExecution(status: status) else { return false }
        let preview = try await ProjectSubagentQualificationFixture(context: context, candidateID: candidate.id, selected: fixtureNames,
            index: index, scope: scope, session: "synthetic-diagnostic")
        guard preview.replacements["calc.py"] == "def doubled(value):\n    return value + value\n",
              let test = preview.tests.first(where: { $0.path == "test_calc.py" && $0.name == "test_doubled" }) else { return false }
        let compared = try await preview.plan(test: test, suite: "ArithmeticTest", execution: mode, ownerReviewedFiles: preview.names,
            ownerReviewedDiffs: preview.changedPaths, executionAccepted: true, index: index)
        let route = ProjectSubagentIsolatedQualificationRoute(status: { try await client.status() },
            run: { try await client.run($0, expectedRuntimeDigest: status.runtimeDigest) }, cancel: { await client.cancel($0) })
        let coordinator = ProjectSubagentQualificationCoordinator()
        await coordinator.run(compared, history: history, index: index, scope: scope, session: "synthetic-diagnostic",
                              isolatedRoute: route, stillCurrent: { true })
        guard let saved = coordinator.receipt, saved.valid, saved.phase == .finished, saved.runs.count == 2,
              saved.claims.count == 2, saved.runs.map(\.id) == saved.claims.map(\.id),
              Set(saved.claims.map(\.payloadDigest)).count == 2,
              let baseline = saved.runs.first, baseline.actualExit == 1, baseline.comparableObservation,
              let repair = saved.runs.last, repair.actualExit == 0, repair.verifiedPass,
              saved.runs.allSatisfy({ $0.isolatedProof?.runtimeDigest == status.runtimeDigest &&
                  $0.isolatedProof?.receipt?.testsRun == 1 && $0.isolatedProof?.receipt?.path == "test_calc.py" &&
                  $0.isolatedProof?.receipt?.suite == "ArithmeticTest" && !($0.outputExcerpt.contains("UNSELECTED_NAMESAKE_MUST_NOT_RUN")) }),
              preview.sources.allSatisfy({ (try? root.read($0.id).sameVersion(as: $0)) == true }) else { return false }
        let reopened = ProjectSubagentHistory(directory: historyRoot)
        let exactOriginal = try root.read("calc.py").text
        return reopened.qualification(compared.id, in: scope) == saved && exactOriginal == source
    }
}
