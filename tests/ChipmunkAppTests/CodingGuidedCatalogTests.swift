import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

@MainActor struct CodingGuidedCatalogTests {
    private func fixture(_ disk: ScratchProject) throws -> ProjectFolderScope {
        try disk.write("main.py", "value = 1\n")
        try disk.write("test_values.py", """
            import unittest
            from main import value
            class Values(unittest.TestCase):
                def test_target(self):
                    self.assertEqual(value, 2)
                def test_guard(self):
                    self.assertIsInstance(value, int)
                def test_unrelated(self):
                    self.fail('must never run')
            # PRIVATE_FIXTURE_MARKER
            """)
        return try ProjectFolderScope(disk.url)
    }
    private func bound(_ name: String, index: ProjectIndex) throws -> CodingVerificationSpec {
        let catalog = try ProjectTestCatalog.load(index: index)
        let candidate = try #require(catalog.entries.first { $0.name == name })
        let selected = try catalog.selection(candidate, index: index)
        let declaration = try CodingGuidedDeclaration(selection: selected, catalog: catalog)
        return .init(runner: candidate.runner, filter: candidate.name, declaration: declaration)
    }

    @Test func declarationEqualityPinsRawPathWithoutChangingHistoricDigest() throws {
        let digest = Data(repeating: 17, count: 32)
        let encoded = try JSONEncoder().encode(digest)
        let digestJSON = String(decoding: encoded, as: UTF8.self)
        let composed = "test_caf\u{00E9}.py", decomposed = "test_cafe\u{0301}.py"
        func decode(_ path: String) throws -> CodingGuidedDeclaration {
            try JSONDecoder().decode(CodingGuidedDeclaration.self, from: Data("{\"path\":\"\(path)\",\"line\":1,\"name\":\"test_target\",\"runnerName\":\"\(ProjectCheck.python.rawValue)\",\"digest\":\(digestJSON)}".utf8))
        }
        let original = try decode(composed), alias = try decode(decomposed)
        #expect(composed == decomposed && !composed.utf8.elementsEqual(decomposed.utf8))
        #expect(original.digest == alias.digest && original.valid && alias.valid)
        #expect(original != alias && Set([original, alias]).count == 2)
        #expect(try JSONDecoder().decode(CodingGuidedDeclaration.self, from: JSONEncoder().encode(original)) == original)
    }

    @Test func exactBindingRejectsEditableDeclarationAndChangedSourceWithoutSilentlyDowngrading() throws {
        let disk = ScratchProject(); defer { disk.cleanup() }
        let root = try fixture(disk)
        let index = ProjectIndex(root: root, entries: [ProjectEntry(id: "main.py"), ProjectEntry(id: "test_values.py")])
        let primary = try bound("test_target", index: index), additional = try bound("test_guard", index: index)
        let declaration = try #require(primary.declaration)
        #expect(declaration.path == "test_values.py" && declaration.name == "test_target" && declaration.valid)
        let primaryCommand = try #require(primary.process(in: root))
        #expect(primaryCommand.reviewedCheckSource?.id == declaration.path && primaryCommand.reviewedCheckName == declaration.name)
        let exactSource = try #require(primaryCommand.reviewedCheckSource)
        let digest = CatalogPythonIdentity.sourceDigest(exactSource)
        try #require(primaryCommand.arguments.count == 10)
        #expect(Array(primaryCommand.arguments.prefix(3)) == ["-I", "-B", "-c"])
        #expect(IsolatedPythonLimits.digest(Data(primaryCommand.arguments[3].utf8)) == CatalogPythonIdentity.harnessDigest)
        #expect(Array(primaryCommand.arguments.suffix(6)) == [".", declaration.path, "Values", declaration.name, CatalogPythonIdentity.markerID(digest), digest])
        #expect(!primaryCommand.arguments.contains("-k"))
        let manual = try #require(CodingVerificationSpec(runner: .python, filter: "test_target").process(in: root))
        #expect(!CodingVerificationCheck.sameCommand(primaryCommand, manual))
        #expect(throws: ProjectProblem.self) {
            try CodingWorkflowDraft(goal: "Unsafe editable test", names: ["main.py","test_values.py"], index: index,
                runner: .python, filter: "test_target", primaryDeclaration: declaration)
        }
        let draft = try CodingWorkflowDraft(goal: "Fix source", names: ["main.py"], index: index, runner: .python, filter: "test_target",
            additionalChecks: [additional], primaryDeclaration: declaration)
        #expect(draft.suite.declarationPaths == ["test_values.py"])
        let minimal = CodingPortableReceipt(report: CodingWorkflowReport(draft: draft))
        let json = try minimal.json()
        #expect(minimal.rounds.first?.primary.sourceBound == true)
        #expect(!json.contains("test_values.py") && !json.contains("test_target") && !json.contains("test_guard"))
        var bad = primary; bad.filter = "different"
        #expect(!bad.valid && bad.process(in: root) == nil)
        let record = CodingWorkflowRecoveryRecord(draft: draft, runner: .python, filter: "test_target", bindPrimaryChecks: true)
        let bytes = try JSONEncoder().encode(record)
        #expect(!String(decoding: bytes, as: UTF8.self).contains("PRIVATE_FIXTURE_MARKER"))
        #expect(!String(decoding: bytes, as: UTF8.self).contains(root.url.path))
        let decoded = try JSONDecoder().decode(CodingWorkflowRecoveryRecord.self, from: bytes)
        #expect(decoded == record && decoded.valid && decoded.primaryDeclaration == declaration && decoded.matchesReviewedCommands(in: root))
        let prior = try root.read("test_values.py")
        try disk.write("test_values.py", prior.text + "\n# changed\n")
        #expect(primary.process(in: root) == nil && !decoded.matchesReviewedCommands(in: root))
        #expect(throws: ProjectProblem.self) { try draft.validateSources() }
        #expect(throws: ProjectProblem.self) {
            try CodingWorkflowDraft(goal: "Stale bound setup", names: ["main.py"], index: index, runner: .python, filter: "test_target",
                primaryDeclaration: declaration)
        }
        let fresh = try bound("test_target", index: index)
        #expect(fresh.declaration != declaration && fresh.process(in: root) != nil)
    }

    @Test func actualBoundNamedPrimaryAndAdditionalRepairRequireSeparateRequestIDs() async throws {
        let disk = ScratchProject(), storage = ScratchProject(), workspace = await WorkspaceModelFixture(persistWorkspace: true)
        defer { disk.cleanup(); storage.cleanup(); workspace.cleanup() }
        _ = try fixture(disk)
        let model = workspace.model, actions = model.projectActions
        model.coding.open(disk.url)
        for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        let index = try #require(model.coding.index), root = index.root
        let primary = try bound("test_target", index: index), extra = try bound("test_guard", index: index)
        let draft = try CodingWorkflowDraft(goal: "Correct value with exact tests", names: ["main.py"], index: index,
            runner: .python, filter: "test_target", additionalChecks: [extra], primaryDeclaration: primary.declaration)
        let record = CodingWorkflowRecoveryRecord(draft: draft, runner: .python, filter: "test_target", bindPrimaryChecks: true)
        let history = CodingWorkflowRecovery(directory: storage.url)
        try history.begin(record)
        func run(_ check: CodingVerificationCheck, start: CodingWorkflowRecoveryRecord.Step, end: CodingWorkflowRecoveryRecord.Step,
                 additional: Int? = nil) async throws -> CodingWorkflowEvidence {
            for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
            try #require(!model.coding.reading)
            try actions.request(.check(check.command), root: root, session: nil)
            let pending = try #require(actions.pending)
            try history.checkpoint(record.id, root: root, step: start, additionalIndex: additional, requestID: pending.id)
            #expect(actions.checking == nil)
            try #require(await actions.approve(pending.id, model: model))
            for _ in 0..<600 where actions.busy || model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
            try #require(!actions.busy && !model.coding.reading)
            let result = try #require(CodingWorkflowEvidence.capture(request: pending.id, command: check.command, events: actions.events,
                status: actions.status, output: actions.output, observation: actions.lastTestObservation, runner: check.spec.runner))
            try history.checkpoint(record.id, root: root, step: end, status: result.status, execution: result.execution,
                                   additionalIndex: additional, requestID: pending.id)
            #expect(!result.output.contains("must never run"))
            return result
        }
        let baseline = try await run(draft.suite.primary, start: .baselineStarted, end: .baselineObserved)
        try #require(baseline.status == 1 && baseline.execution == .positive(1))
        let edit = try #require(draft.edits(["main.py": "value = 2\n"]).first)
        try history.checkpoint(record.id, root: root, step: .editStarted)
        for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        try #require(!model.coding.reading)
        try actions.request(.edit(edit), root: root, session: nil)
        let editRequest = try #require(actions.pending)
        try #require(await actions.approve(editRequest.id, model: model))
        let updated = try root.read("main.py")
        try draft.validateVerificationSources(applied: ["main.py": updated])
        try history.checkpoint(record.id, root: root, step: .editObserved, sources: [updated])
        let primaryPass = try await run(draft.suite.primary, start: .verificationStarted, end: .verificationObserved)
        try #require(primaryPass.confirmedSuccess && primaryPass.execution == .positive(1))
        #expect(draft.suite.nextIndex(primary: primaryPass, after: []) == 0)
        let additionalPass = try await run(draft.suite.additional[0], start: .additionalStarted, end: .additionalObserved, additional: 0)
        #expect(draft.suite.confirmed(primary: primaryPass, additional: [.init(evidence: additionalPass, reason: "")]))
        try history.close(record.id, root: root, completed: true)
        let saved = try #require(history.records.first)
        #expect(saved.terminalKnown && saved.phase == .completed && saved.valid)
        #expect(Set(saved.events.filter { $0.step.checkStarted }.compactMap(\.requestID)).count == 3)
        #expect(primary.declaration?.source(in: root, runner: .python, filter: "test_target") != nil)
    }

    @Test func actualBoundTestMutatingOwnDeclarationRetainsNegativeExitAndCannotAdvance() async throws {
        let disk = ScratchProject(), storage = ScratchProject(), workspace = await WorkspaceModelFixture(persistWorkspace: true)
        defer { disk.cleanup(); storage.cleanup(); workspace.cleanup() }
        try disk.write("main.py", "value = 1\n")
        try disk.write("test_drift.py", """
            import unittest
            class Drift(unittest.TestCase):
                def test_drift(self):
                    with open(__file__, 'a') as source:
                        source.write('\\n# source mutated by test\\n')
                    self.assertTrue(True)
            """)
        let model = workspace.model, actions = model.projectActions
        model.coding.open(disk.url)
        for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        let index = try #require(model.coding.index), root = index.root
        let primary = try bound("test_drift", index: index)
        let draft = try CodingWorkflowDraft(goal: "Observe declaration drift", names: ["main.py"], index: index,
            runner: .python, filter: "test_drift", primaryDeclaration: primary.declaration)
        let record = CodingWorkflowRecoveryRecord(draft: draft, runner: .python, filter: "test_drift", bindPrimaryChecks: true)
        let history = CodingWorkflowRecovery(directory: storage.url)
        try history.begin(record)
        for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        try #require(!model.coding.reading)
        try actions.request(.check(draft.command), root: root, session: nil)
        let pending = try #require(actions.pending)
        try history.checkpoint(record.id, root: root, step: .baselineStarted, requestID: pending.id)
        try #require(await actions.approve(pending.id, model: model))
        for _ in 0..<600 where actions.busy || model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        try #require(!actions.busy && !model.coding.reading)
        let evidence = try #require(CodingWorkflowEvidence.capture(request: pending.id, command: draft.command, events: actions.events,
            status: actions.status, output: actions.output, observation: actions.lastTestObservation, runner: .python))
        #expect(evidence.status == 0 && evidence.execution == .reviewedSourceChanged && evidence.blocksRepair && !evidence.confirmedSuccess)
        #expect(try root.read("test_drift.py").text.hasSuffix("\n# source mutated by test\n"))
        #expect(throws: ProjectProblem.self) { try draft.validateSources() }
        #expect(throws: ProjectProblem.self) {
            try history.checkpoint(record.id, root: root, step: .baselineObserved, status: 0, execution: .positive(1), requestID: pending.id)
        }
        try history.checkpoint(record.id, root: root, step: .baselineObserved, status: 0, execution: .reviewedSourceChanged, requestID: pending.id)
        #expect(throws: ProjectProblem.self) { try history.checkpoint(record.id, root: root, step: .suggestionStarted) }
        #expect(throws: ProjectProblem.self) { try history.checkpoint(record.id, root: root, step: .editStarted) }
        try history.close(record.id, root: root, completed: true)
        let saved = try #require(history.records.first)
        #expect(saved.phase == .paused && !saved.terminalKnown && saved.valid)
        #expect(saved.events.last?.status == 0 && saved.events.last?.execution == .reviewedSourceChanged)
        #expect(try root.read("main.py").text == "value = 1\n")
    }
}
