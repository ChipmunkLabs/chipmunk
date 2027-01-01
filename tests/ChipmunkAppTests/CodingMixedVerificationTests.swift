import Foundation
import Testing
@testable import ChipmunkApp

@MainActor struct CodingMixedVerificationTests {
    private var primary: CodingVerificationSpec { .init(runner: .python, filter: "test_value") }
    private var build: CodingVerificationSpec { .init(runner: .swiftBuild, filter: "") }
    private var extra: CodingVerificationSpec { .init(runner: .python, filter: "test_guard") }

    private func fixture(_ disk: ScratchProject) throws -> (CodingWorkflowDraft, ProjectIndex) {
        try disk.write("main.py", "value = 1\n")
        try disk.write("Package.swift", "// swift-tools-version: 5.9\nimport PackageDescription\nlet package = Package(name: \"Mixed\")\n")
        let root = try ProjectFolderScope(disk.url)
        let index = ProjectIndex(root: root, entries: [ProjectEntry(id: "main.py"), ProjectEntry(id: "Package.swift")])
        return (try CodingWorkflowDraft(goal: "Repair named test then check build", names: ["main.py"], index: index,
                                        runner: .python, filter: primary.filter, additionalChecks: [build, extra]), index)
    }

    @Test func fixedNonTestChecksRequireNoFilterAndNeverCountAsNamedTestExecution() throws {
        let disk = ScratchProject(); defer { disk.cleanup() }
        let (draft, index) = try fixture(disk)
        #expect(draft.suite.additional.map(\.spec) == [build, extra])
        #expect(draft.suite.hasQualityChecks && build.isQualityCheck && build.valid)
        #expect(!CodingVerificationSpec(runner: .swiftBuild, filter: "some_test").valid)
        #expect(!CodingVerificationSuite.validSetup(primary: build, additional: []))
        #expect(throws: ProjectProblem.self) {
            try CodingWorkflowDraft(goal: "Build is not baseline testing", names: ["main.py"], index: index,
                                    runner: .swiftBuild, filter: "")
        }
        let primaryPass = CodingWorkflowEvidence(status: 0, command: draft.command.commandLine, output: "Ran 1 test", execution: .positive(1))
        let command = draft.suite.additional[0].command.commandLine
        let unconfirmed = CodingVerificationSuite.Result(evidence: .init(status: 0, command: command, output: "Build done"), reason: "")
        let falseTestKind = CodingVerificationSuite.Result(evidence: .init(status: 0, command: command, output: "Ran 9 tests", execution: .positive(9)), reason: "")
        let buildEvidence = CodingWorkflowEvidence(status: 0, command: command, output: "Build done", execution: .buildOnly)
        #expect(buildEvidence.confirmedQuality && !buildEvidence.confirmedSuccess)
        #expect(buildEvidence.verificationSummary.contains("No unit-test execution is claimed"))
        #expect(draft.suite.nextIndex(primary: primaryPass, after: [unconfirmed]) == nil)
        #expect(draft.suite.nextIndex(primary: primaryPass, after: [falseTestKind]) == nil)
        let built = CodingVerificationSuite.Result(evidence: buildEvidence, reason: "")
        #expect(draft.suite.nextIndex(primary: primaryPass, after: [built]) == 1)
        let testWrongKind = CodingVerificationSuite.Result(evidence: .init(status: 0, command: draft.suite.additional[1].command.commandLine,
                                                                           output: "No tests", execution: .buildOnly), reason: "")
        #expect(!draft.suite.confirmed(primary: primaryPass, additional: [built, testWrongKind]))
        let testRight = CodingVerificationSuite.Result(evidence: .init(status: 0, command: draft.suite.additional[1].command.commandLine,
                                                                       output: "Ran 1 test", execution: .positive(1)), reason: "")
        #expect(draft.suite.confirmed(primary: primaryPass, additional: [built, testRight]))
        var report = CodingWorkflowReport(draft: draft)
        report.recordEditAttempt(["main.py"]); report.recordApplied(); report.recordVerification(primaryPass, reason: "")
        report.recordAdditional(index: 0, result: falseTestKind)
        #expect(report.rounds[0].additional.isEmpty)
        report.recordAdditional(index: 0, result: built); report.recordAdditional(index: 1, result: testRight)
        #expect(report.suiteConfirmed(report.rounds[0]))
        let text = report.render(includeOutput: false)
        #expect(text.contains("(non-test)") && text.contains("No unit-test execution is claimed") && text.contains("All reviewed named tests and non-test checks confirmed"))
        #expect(!text.contains("Observed exit: 0 · At least 9"))
    }

    @Test func typedProcessReceiptDistinguishesBuildAndStaticCheckFromTestObservation() throws {
        let id = UUID()
        let directory = FileManager.default.temporaryDirectory
        let buildCommand = ProjectProcess(executable: "/usr/bin/swift", arguments: ["build"], directory: directory)
        let status = "Exit 0 · " + buildCommand.commandLine
        let observed = ProjectTestObservation.examine(requestID: id, commandLine: buildCommand.commandLine, runner: .swiftBuild, actualExit: 0, output: "Build done")
        #expect(observed.execution == .unconfirmed)
        let typed = SyncCodingCheckEvidence(runner: .swiftBuild, actualExit: 0, observation: .buildOnly, observedCount: nil)
        let event = ProjectActions.Event(requestID: id, label: "Finished", detail: status + " · " + typed.explanation, checkEvidence: typed)
        let evidence = try #require(CodingWorkflowEvidence.capture(request: id, command: buildCommand, events: [event], status: status,
                                                                   output: "Build done", observation: observed, runner: .swiftBuild))
        #expect(evidence.execution == .buildOnly && evidence.confirmedQuality && !evidence.confirmedSuccess)
        #expect(CodingWorkflowEvidence.capture(request: id, command: buildCommand, events: [event], status: status,
                                               output: "Build done", observation: observed, runner: .swift) == nil)
        let legacy = ProjectActions.Event(requestID: id, label: "Finished", detail: status + " · " + observed.execution.label)
        let legacyEvidence = try #require(CodingWorkflowEvidence.capture(request: id, command: buildCommand, events: [legacy], status: status,
                                                                         output: "Build done", observation: observed, runner: .swiftBuild))
        #expect(legacyEvidence.execution == .unconfirmed && !legacyEvidence.confirmedQuality)
        let check = ProjectProcess(executable: "/usr/local/bin/go", arguments: ["vet", "./..."], directory: directory)
        let vetStatus = "Exit 0 · " + check.commandLine
        let vetObservation = ProjectTestObservation.examine(requestID: id, commandLine: check.commandLine, runner: .goVet, actualExit: 0, output: "")
        let vet = SyncCodingCheckEvidence(runner: .goVet, actualExit: 0, observation: .qualityOnly, observedCount: nil)
        let vetEvent = ProjectActions.Event(requestID: id, label: "Finished", detail: vetStatus + " · " + vet.explanation, checkEvidence: vet)
        let vetEvidence = try #require(CodingWorkflowEvidence.capture(request: id, command: check, events: [vetEvent], status: vetStatus,
                                                                      output: "", observation: vetObservation, runner: .goVet))
        #expect(vetEvidence.execution == .qualityOnly && vetEvidence.confirmedQuality && !vetEvidence.confirmedSuccess)
    }

    @Test func reviewedSourceDriftKeepsActualExitButNeverConfirmsOrSeedsRepair() throws {
        let id = UUID(), disk = ScratchProject()
        defer { disk.cleanup() }
        try disk.write("test_drift.py", "import unittest\nclass Drift(unittest.TestCase):\n    def test_drift(self): pass\n")
        let root = try ProjectFolderScope(disk.url)
        let index = ProjectIndex(root: root, entries: [ProjectEntry(id: "test_drift.py")])
        let catalog = try ProjectTestCatalog.load(index: index)
        let selected = try catalog.selection(try #require(catalog.entries.first), index: index)
        let command = selected.command
        for exit in [Int32(0), 1] {
            let status = "Exit \(exit) · " + command.commandLine
            let observed = ProjectTestObservation(requestID: id, commandLine: command.commandLine, actualExit: exit, execution: .unconfirmed)
            let typed = SyncCodingCheckEvidence(runner: .python, actualExit: exit, observation: .unconfirmed, observedCount: nil, reviewedSourceChanged: true)
            let event = ProjectActions.Event(requestID: id, label: exit == 0 ? "Needs attention" : "Failed",
                detail: status + " · " + typed.explanation, checkEvidence: typed)
            let evidence = try #require(CodingWorkflowEvidence.capture(request: id, command: command, events: [event], status: status,
                output: "Ran 1 test", observation: observed, runner: .python))
            #expect(evidence.status == exit && evidence.execution == .reviewedSourceChanged)
            #expect(!evidence.confirmedSuccess && !evidence.confirmedQuality && evidence.blocksRepair)
            #expect(!CodingVerificationSuite.Result(evidence: evidence, reason: "").knownFailure)
            #expect(evidence.verificationSummary.contains("No test execution proof"))
            var manual = command; manual.reviewedCheckSource = nil; manual.reviewedCheckName = nil
            #expect(CodingWorkflowEvidence.capture(request: id, command: manual, events: [event], status: status, output: "", observation: observed, runner: .python) == nil)
        }
    }

    @Test func recoveryAdditionalKindMustMatchAndActualBuildExitUnlocksNextNamedCheck() throws {
        let disk = ScratchProject(), storage = ScratchProject()
        defer { disk.cleanup(); storage.cleanup() }
        let (draft, index) = try fixture(disk), root = index.root
        let history = CodingWorkflowRecovery(directory: storage.url)
        let record = CodingWorkflowRecoveryRecord(draft: draft, runner: .python, filter: primary.filter)
        let id = record.id
        try history.begin(record)
        try history.checkpoint(id, root: root, step: .baselineStarted)
        try history.checkpoint(id, root: root, step: .baselineObserved, status: 1, execution: .positive(1))
        try history.checkpoint(id, root: root, step: .editStarted)
        let applied = try root.replace(try #require(try draft.edits(["main.py": "value = 2\n"]).first))
        try history.checkpoint(id, root: root, step: .editObserved, sources: [applied])
        try history.checkpoint(id, root: root, step: .verificationStarted)
        try history.checkpoint(id, root: root, step: .verificationObserved, status: 0, execution: .positive(1))
        let request = UUID()
        try history.checkpoint(id, root: root, step: .additionalStarted, additionalIndex: 0, requestID: request)
        #expect(throws: ProjectProblem.self) {
            try history.checkpoint(id, root: root, step: .additionalObserved, status: 0, execution: .positive(1), additionalIndex: 0, requestID: request)
        }
        #expect(throws: ProjectProblem.self) {
            try history.checkpoint(id, root: root, step: .additionalObserved, status: 0, execution: .qualityOnly, additionalIndex: 0, requestID: request)
        }
        try history.checkpoint(id, root: root, step: .additionalObserved, status: 0, execution: .buildOnly, additionalIndex: 0, requestID: request)
        let second = UUID()
        try history.checkpoint(id, root: root, step: .additionalStarted, additionalIndex: 1, requestID: second)
        #expect(throws: ProjectProblem.self) {
            try history.checkpoint(id, root: root, step: .additionalObserved, status: 0, execution: .buildOnly, additionalIndex: 1, requestID: second)
        }
        try history.checkpoint(id, root: root, step: .additionalObserved, status: 0, execution: .positive(1), additionalIndex: 1, requestID: second)
        try history.close(id, root: root, completed: true)
        let saved = try #require(history.records.first)
        #expect(saved.phase == .completed && saved.valid && saved.terminalKnown)
        #expect(saved.events.first { $0.step == .additionalObserved }?.execution == .buildOnly)
        #expect(saved.events.last?.execution == .positive(1))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_QUALITY_GUIDED_FIXTURE"] == "1"))
    func actualSwiftNamedRepairFollowedByApprovedNonTestBuild() async throws {
        let disk = ScratchProject(), storage = ScratchProject()
        let workspace = await WorkspaceModelFixture(persistWorkspace: true)
        defer { disk.cleanup(); storage.cleanup(); workspace.cleanup() }
        try disk.write("Package.swift", """
            // swift-tools-version: 5.9
            import PackageDescription
            let package = Package(name: "GuidedQuality", products: [.library(name: "Value", targets: ["Value"])], targets: [
                .target(name: "Value"), .testTarget(name: "ValueTests", dependencies: ["Value"])
            ])
            """)
        try disk.write("Sources/Value/Value.swift", "public func answer() -> Int { 1 }\n")
        let tests = """
            import XCTest
            @testable import Value
            final class GuidedTests: XCTestCase {
                func testAnswer() { XCTAssertEqual(answer(), 2) }
            }
            """
        try disk.write("Tests/ValueTests/GuidedTests.swift", tests)
        let model = workspace.model, actions = model.projectActions
        model.coding.open(disk.url)
        for _ in 0..<400 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        let index = try #require(model.coding.index), root = index.root
        let path = "Sources/Value/Value.swift"
        let draft = try CodingWorkflowDraft(goal: "Fix answer and verify build separately", names: [path], index: index,
            runner: .swift, filter: "testAnswer", additionalChecks: [.init(runner: .swiftBuild, filter: "")], protectedNames: ["Tests/ValueTests/GuidedTests.swift"])
        let history = CodingWorkflowRecovery(directory: storage.url)
        let record = CodingWorkflowRecoveryRecord(draft: draft, runner: .swift, filter: "testAnswer", bindPrimaryChecks: true)
        try history.begin(record)
        var report = CodingWorkflowReport(draft: draft)
        func run(_ check: CodingVerificationCheck, baseline: Bool = false, quality: Bool = false) async throws -> (CodingWorkflowEvidence, UUID) {
            for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
            try #require(!model.coding.reading)
            try actions.request(.check(check.command), root: root, session: nil)
            let request = try #require(actions.pending)
            if quality { try history.checkpoint(record.id, root: root, step: .additionalStarted, additionalIndex: 0, requestID: request.id) }
            else { try history.checkpoint(record.id, root: root, step: baseline ? .baselineStarted : .verificationStarted, requestID: request.id) }
            #expect(actions.checking == nil)
            try #require(await actions.approve(request.id, model: model))
            for _ in 0..<12000 where actions.busy || model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
            try #require(!actions.busy && !model.coding.reading)
            let evidence = try #require(CodingWorkflowEvidence.capture(request: request.id, command: check.command, events: actions.events,
                status: actions.status, output: actions.output, observation: actions.lastTestObservation, runner: check.spec.runner))
            return (evidence, request.id)
        }
        let (baseline, baselineID) = try await run(draft.suite.primary, baseline: true)
        try #require(baseline.status != 0 && baseline.execution == .positive(1))
        try draft.validateSources()
        try history.checkpoint(record.id, root: root, step: .baselineObserved, status: baseline.status, execution: baseline.execution, requestID: baselineID)
        report.recordBaseline(baseline)
        let edit = try #require(try draft.edits([path: "public func answer() -> Int { 2 }\n"]).first)
        try history.checkpoint(record.id, root: root, step: .editStarted)
        report.recordEditAttempt([path])
        for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        try #require(!model.coding.reading)
        try actions.request(.edit(edit), root: root, session: nil)
        let pending = try #require(actions.pending)
        try #require(await actions.approve(pending.id, model: model))
        let applied = try root.read(path)
        try history.checkpoint(record.id, root: root, step: .editObserved, sources: [applied]); report.recordApplied()
        let (verified, verificationID) = try await run(draft.suite.primary)
        try #require(verified.confirmedSuccess)
        try draft.validateVerificationSources(applied: [path: applied])
        try history.checkpoint(record.id, root: root, step: .verificationObserved, status: verified.status, execution: verified.execution, requestID: verificationID)
        report.recordVerification(verified, reason: "")
        #expect(!report.suiteConfirmed(report.rounds[0]))
        let (built, requestID) = try await run(draft.suite.additional[0], quality: true)
        try #require(built.confirmedQuality)
        #expect(built.execution == .buildOnly && !built.confirmedSuccess)
        try draft.validateVerificationSources(applied: [path: applied])
        try history.checkpoint(record.id, root: root, step: .additionalObserved, status: built.status, execution: built.execution,
                               additionalIndex: 0, requestID: requestID)
        report.recordAdditional(index: 0, result: .init(evidence: built, reason: ""))
        #expect(report.suiteConfirmed(report.rounds[0]))
        #expect(try root.read("Tests/ValueTests/GuidedTests.swift").text == tests)
        try history.close(record.id, root: root, completed: true)
        #expect(history.records.first?.phase == .completed)
    }
}
