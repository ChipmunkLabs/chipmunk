import Foundation
import ChipmunkCore

/// Invoked only by the documented packaged isolated-Python developer
/// self-check with --temporary-library. The caller owns and cleans the
/// synthetic diagnostic directory. No normal project, account or model runs.
@MainActor
enum ProjectSubagentQualificationMatrixDiagnostic {
    static func run(in directory: URL, client: IsolatedPythonClient, status: IsolatedPythonStatus) async throws -> Bool {
        let fixture = directory.appendingPathComponent("candidate-matrix-workflow", isDirectory: true)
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
        var sent = 0
        await review.run(stillCurrent: { true }, send: { _, _, _ in
            sent += 1
            return sent == 1
                ? #"[{"number":1,"old":"return value + value + 1","new":"return value + value"}]"#
                : #"[{"number":1,"old":"return value + value + 1","new":"return value + value + 2"}]"#
        })
        let record = try history.currentReportForEvidence(review.id, in: scope)
        guard record.completedCount == 2 && sent == 2 else { return false }
        let context = try ProjectSubagentCandidateContext(record: record, scope: scope, index: index)
        guard context.candidates.count == 2, let mode = ProjectSubagentQualificationExecution(status: status) else { return false }
        var plans: [ProjectSubagentQualificationPlan] = []
        for candidate in context.candidates {
            let preview = try await ProjectSubagentQualificationFixture(context: context, candidateID: candidate.id, selected: fixtureNames,
                index: index, scope: scope, session: "synthetic-diagnostic")
            guard let test = preview.tests.first(where: { $0.path == "test_calc.py" && $0.name == "test_doubled" }) else { return false }
            plans.append(try await preview.plan(test: test, suite: "ArithmeticTest", execution: mode, ownerReviewedFiles: preview.names,
                ownerReviewedDiffs: preview.changedPaths, executionAccepted: true, index: index))
        }
        guard plans[0].fixture.replacements["calc.py"] == "def doubled(value):\n    return value + value\n",
              plans[1].fixture.replacements["calc.py"] == "def doubled(value):\n    return value + value + 2\n" else { return false }
        let matrix = try ProjectSubagentQualificationMatrixPlan(plans)
        let route = ProjectSubagentIsolatedQualificationRoute(status: { try await client.status() },
            run: { try await client.run($0, expectedRuntimeDigest: status.runtimeDigest) }, cancel: { await client.cancel($0) })
        let coordinator = ProjectSubagentQualificationMatrixCoordinator()
        await coordinator.run(matrix, history: history, index: index, scope: scope, session: "synthetic-diagnostic", route: route, stillCurrent: { true })
        guard let saved = coordinator.receipt, saved.valid, saved.phase == .finished, saved.runs.count == 3,
              saved.claims.map(\.step) == [0, 1, 2], saved.runs.map(\.id) == saved.claims.map(\.id),
              Set(saved.claims.map(\.payloadDigest)).count == 3, saved.runs.map(\.actualExit) == [1, 0, 1],
              saved.runs.allSatisfy({ $0.comparableObservation && $0.isolatedProof?.runtimeDigest == status.runtimeDigest &&
                  $0.isolatedProof?.receipt?.testsRun == 1 && $0.isolatedProof?.receipt?.path == "test_calc.py" &&
                  $0.isolatedProof?.receipt?.suite == "ArithmeticTest" && !$0.outputExcerpt.contains("UNSELECTED_NAMESAKE_MUST_NOT_RUN") }),
              saved.status(at: 1).contains("improvement"), !saved.status(at: 2).contains("improvement"),
              plans[0].fixture.sources.allSatisfy({ (try? root.read($0.id).sameVersion(as: $0)) == true }) else { return false }
        let reopened = ProjectSubagentHistory(directory: historyRoot)
        let exactOriginal = try root.read("calc.py").text
        return reopened.matrix(matrix.id, in: scope) == saved && exactOriginal == source
    }
}
