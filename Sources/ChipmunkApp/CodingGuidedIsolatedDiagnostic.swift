import Foundation
import ChipmunkCore

/// Developer diagnostic helper called only by the existing packaged worker
/// diagnostic with its explicit temporary-library flag. Fixed synthetic
/// bytes, one actual named isolated test, no model or ordinary process.
enum CodingGuidedIsolatedDiagnostic {
    /// Exercise the actual pre-write route with two deliberately different
    /// proposed constants. Both must leave the source and test bytes intact.
    @MainActor static func runUnapplied(in diagnosticRoot: URL, client: IsolatedPythonClient,
                                        status: IsolatedPythonStatus) async throws -> Bool {
        let folder = diagnosticRoot.appendingPathComponent("unapplied", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let tests = """
            import unittest
            from sample import sample
            class Values(unittest.TestCase):
                def test_expected(self):
                    self.assertEqual(sample, 23)
                def test_excluded(self):
                    self.fail("unselected method")
            """
        let originals = ["sample.py": "sample = 2\n", "test_values.py": tests]
        for (name, text) in originals {
            try Data(text.utf8).write(to: folder.appendingPathComponent(name), options: .withoutOverwriting)
        }
        let root = try ProjectFolderScope(folder)
        let index = try await ProjectIndex.load(root)
        let draft = try await CodingWorkflowDraft.prepare(goal: "Change the synthetic sample constant",
            names: ["sample.py"], index: index, runner: .python, filter: "test_values",
            additionalChecks: [], protectedNames: ["test_values.py"], primaryDeclaration: nil, mode: .repair)
        let route = IsolatedPythonRoute(client: client)
        for value in [17, 23] {
            let plan = try draft.reviewedTransaction(["sample.py": "sample = \(value)\n"], index: index, session: nil)
            guard let trial = CodingProposalTrial(draft: draft, plan: plan),
                  let choice = trial.methods.first(where: { $0.method == "test_expected" }) else { return false }
            let approval = try CodingProposalTrial.Approval(trial: trial, method: choice, runtime: status)
            let result = try await approval.run(route: route, index: index, session: nil, currentPlan: { plan.id })
            guard result.state == (value == 23 ? .passed : .failed),
                  result.method == "Values.test_expected", result.planID == plan.id,
                  !result.output.contains("unselected method") else { return false }
            try draft.validateSources()
            for (name, text) in originals {
                guard try Data(contentsOf: folder.appendingPathComponent(name)) == Data(text.utf8) else { return false }
            }
        }
        return true
    }

    @MainActor static func run(in diagnosticRoot: URL, client: IsolatedPythonClient,
                               status: IsolatedPythonStatus) async throws -> Bool {
        let project = diagnosticRoot.appendingPathComponent("guided-source", isDirectory: true)
        let archive = diagnosticRoot.appendingPathComponent("guided-history", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let main = "value = 5\n# PRIVATE_GUIDED_DIAGNOSTIC_SOURCE\n"
        let context = "synthetic protected context\n"
        let tests = """
            import unittest
            from main import value
            class Values(unittest.TestCase):
                def test_target(self):
                    print("PRIVATE_GUIDED_DIAGNOSTIC_OUTPUT")
                    self.assertEqual(value, 5)
                def test_unselected(self):
                    self.fail("unselected test ran")
            """
        let originals = ["main.py": Data(main.utf8), "context.txt": Data(context.utf8), "test_values.py": Data(tests.utf8)]
        for (path, bytes) in originals { try bytes.write(to: project.appendingPathComponent(path), options: .withoutOverwriting) }
        let root = try ProjectFolderScope(project), index = try await ProjectIndex.load(root)
        let catalog = try ProjectTestCatalog.load(index: index)
        guard let candidate = catalog.entries.first(where: { $0.path == "test_values.py" && $0.name == "test_target" }) else {
            throw ProjectProblem("The synthetic Guided isolated diagnostic declaration could not be discovered.")
        }
        // Ordinary command construction binds the recipe only. No ordinary
        // executable is dispatched by this diagnostic.
        let selected = try catalog.selection(candidate, index: index)
        let declaration = try CodingGuidedDeclaration(selection: selected, catalog: catalog)
        let draft = try await CodingWorkflowDraft.prepare(goal: "Verify the synthetic owner-reviewed arithmetic",
            names: ["main.py"], index: index, runner: .python, filter: "test_target",
            additionalChecks: [], protectedNames: ["context.txt"], primaryDeclaration: declaration, mode: .verifyOnly)
        let preparedRecord = CodingWorkflowRecoveryRecord(draft: draft, runner: .python, filter: "test_target", bindPrimaryChecks: true, bindEdits: false)
        var history: CodingWorkflowRecovery? = CodingWorkflowRecovery(directory: archive)
        try history!.begin(preparedRecord)
        let record = try history!.currentReportForEvidence(preparedRecord.id, in: root, allowActive: true)
        let binding = try await CodingGuidedIsolatedBinding.prepare(record: record, index: index, sessionID: nil)
        guard binding.requiredPaths == Set(originals.keys), let suite = binding.preparation.suggestedSuite, suite == "Values" else {
            throw ProjectProblem("The isolated Guided fixture does not exactly include the reviewed synthetic sources.")
        }
        let reviewed = try await binding.preparation.prepare(paths: binding.requiredPaths, suite: suite)
        try await binding.validate(reviewed, index: index, sessionID: nil)
        let currentRuntime = try await client.status()
        guard status.ready, currentRuntime == status else { throw IsolatedPythonClient.Issue.signature }
        // The explicit developer diagnostic is the only authorizer of this
        // fixed synthetic request; no owner/project files are touched.
        let observation = try await client.run(reviewed.request, expectedRuntimeDigest: status.runtimeDigest)
        try await binding.validate(reviewed, index: index, sessionID: nil)
        let result = IsolatedPythonResultPresentation(reviewed: reviewed, expectedStatus: status, observation: observation,
                                                       currentSource: true, currentIssue: nil)
        guard observation.verifiedNamedExecution(reviewed.request), observation.exitCode == 0,
              observation.receipt?.testsRun == 1, observation.cleanupConfirmed, observation.changedPaths.isEmpty,
              observation.output.contains("PRIVATE_GUIDED_DIAGNOSTIC_OUTPUT"), !observation.output.contains("unselected test ran") else {
            throw ProjectProblem("The actual isolated Guided named test did not return its exact clean passing receipt.")
        }
        let receipt = try await binding.receipt(for: result, record: record, index: index, sessionID: nil)
        guard receipt.execution == .onePassed, receipt.currentSourceAtCapture else { throw ProjectProblem("No exact current isolated observation was captured.") }
        try history!.saveIsolatedReceiptAndClose(receipt, root: root)
        guard let saved = history!.records.first, saved.valid, saved.phase == .paused, saved.events == preparedRecord.events,
              saved.isolatedReceipt == receipt, !saved.terminalKnown else {
            throw ProjectProblem("The isolated receipt was not kept separate from ordinary Guided verification.")
        }
        history = nil // release the exact history writer lease before reopen
        let reopened = CodingWorkflowRecovery(directory: archive)
        let readback = try reopened.currentReportForEvidence(preparedRecord.id, in: root)
        let bytes = try Data(contentsOf: archive.appendingPathComponent("coding-workflows.json"))
        let redacted = String(decoding: bytes, as: UTF8.self)
        guard readback.isolatedReceipt == receipt, readback.phase == .paused, !readback.terminalKnown,
              !redacted.contains("PRIVATE_GUIDED_DIAGNOSTIC_SOURCE"), !redacted.contains("PRIVATE_GUIDED_DIAGNOSTIC_OUTPUT"),
              !redacted.contains(project.path) else { return false }
        for (path, expected) in originals {
            guard try Data(contentsOf: project.appendingPathComponent(path)) == expected else { return false }
        }
        return true
    }
}
