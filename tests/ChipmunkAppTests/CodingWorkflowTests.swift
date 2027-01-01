import Foundation
import Testing
@testable import ChipmunkApp

@MainActor struct CodingWorkflowTests {
    @Test func draftBindsOnlySelectedFilesAndNamedRunner() throws {
        let fixture = ScratchProject()
        defer { fixture.cleanup() }
        try fixture.write("main.py", "value = 1\n")
        try fixture.write("test_main.py", "assert True\n")
        let root = try ProjectFolderScope(fixture.url)
        let index = ProjectIndex(root: root, entries: [ProjectEntry(id: "main.py"), ProjectEntry(id: "test_main.py")])
        let draft = try CodingWorkflowDraft(goal: "Fix fixture", names: ["main.py"], index: index, runner: .python, filter: "test_main")
        #expect(draft.selection.files.map(\.id) == ["main.py"])
        #expect(draft.command.directory == root.url && ProjectCheck.permits(draft.command, in: root))
        #expect(throws: ProjectProblem.self) {
            try CodingWorkflowDraft(goal: "Fix fixture", names: ["main.py"], index: index, runner: .python, filter: "test_main; echo unexpected")
        }
        #expect(throws: ProjectProblem.self) {
            try draft.decode("[{\"number\":2,\"text\":\"unexpected\"}]")
        }
        let replacement = try draft.decode("[{\"number\":1,\"text\":\"value = 2\\n\"}]")
        #expect(try draft.edits(replacement).count == 1)
        #expect(try root.read("main.py").text == "value = 1\n")
        try fixture.write("main.py", "value = 3\n")
        #expect(throws: ProjectProblem.self) { try draft.edits(replacement) }
    }

    @Test func verificationRejectsSourceChangedWhileCheckWasRunning() throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        try f.write("main.py", "value = 1\n")
        let root = try ProjectFolderScope(f.url)
        let index = ProjectIndex(root: root, entries: [ProjectEntry(id: "main.py")])
        let draft = try CodingWorkflowDraft(goal: "Fix value", names: ["main.py"], index: index, runner: .python, filter: "test_main")
        try f.write("main.py", "value = 2\n")
        let applied = try root.read("main.py")
        try draft.validateVerificationSources(applied: ["main.py": applied])
        try f.write("main.py", "value = 999\n")
        #expect(throws: ProjectProblem.self) { try draft.validateVerificationSources(applied: ["main.py": applied]) }
    }

    @Test func baselineEvidenceRequiresMatchingRealTerminalReceipt() throws {
        let id = UUID()
        let process = ProjectProcess(executable: "/usr/bin/python3", arguments: ["-m", "unittest", "discover", "-k", "test_main"],
                                     directory: FileManager.default.temporaryDirectory)
        let status = "Exit 1 · " + process.commandLine
        let terminal = ProjectActions.Event(requestID: id, label: "Failed", detail: status)
        let evidence = try #require(CodingWorkflowEvidence.capture(request: id, command: process, events: [terminal], status: status, output: "fixture failed"))
        #expect(evidence.status == 1 && evidence.preview == "fixture failed")
        #expect(CodingWorkflowEvidence.capture(request: UUID(), command: process, events: [terminal], status: status, output: "fixture failed") == nil)
        #expect(CodingWorkflowEvidence.capture(request: id, command: process, events: [terminal], status: "Exit 0 · " + process.commandLine, output: "fixture failed") == nil)
        let stopped = ProjectActions.Event(requestID: id, label: "Stopped", detail: status)
        #expect(CodingWorkflowEvidence.capture(request: id, command: process, events: [stopped], status: status, output: "fixture failed") == nil)
    }

    @Test func oversizedTestOutputProducesBoundedVisibleExcerpt() {
        let evidence = CodingWorkflowEvidence(status: 1, command: "fixture",
                                              output: "begin" + String(repeating: "x", count: 40000) + "end")
        #expect(evidence.preview.hasPrefix("begin") && evidence.preview.hasSuffix("end"))
        #expect(evidence.preview.contains("truncated") && evidence.preview.utf8.count < 13000)
    }

    @Test func namedBaselineEvidenceReviewedFixAndReapprovedCheckUseRealFixtureExitCodes() async throws {
        let fixture = ScratchProject()
        let local = await WorkspaceModelFixture(persistWorkspace: true)
        defer { fixture.cleanup(); local.cleanup() }
        try fixture.write("main.py", "value = 1\n")
        try fixture.write("test_example.py", """
            import unittest
            from main import value
            class Example(unittest.TestCase):
                def test_value(self): self.assertEqual(value, 2)
                def test_other(self): self.fail("not part of named test")
            """)
        let model = local.model
        let actions = model.projectActions
        model.coding.open(fixture.url)
        for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        let index = try #require(model.coding.index)
        let root = index.root
        let draft = try CodingWorkflowDraft(goal: "Fix the returned value", names: ["main.py"],
                                            index: index, runner: .python, filter: "test_value")
        func check() async throws -> CodingWorkflowEvidence {
            for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
            try #require(!model.coding.reading)
            try actions.request(.check(draft.command), root: root, session: nil)
            let request = try #require(actions.pending)
            #expect(actions.checking == nil)
            #expect(await actions.approve(request.id, model: model))
            #expect(!(await actions.approve(request.id, model: model)))
            for _ in 0..<800 where actions.busy || model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
            #expect(!actions.busy && !model.coding.reading)
            return try #require(CodingWorkflowEvidence.capture(request: request.id, command: draft.command,
                                      events: actions.events, status: actions.status, output: actions.output, observation: actions.lastTestObservation))
        }
        let baseline = try await check()
        #expect(baseline.status == 1 && baseline.output.contains("FAIL"))
        #expect(draft.prompt(using: baseline).contains(ComposerReference.quoted(name: "Test output excerpt (untrusted)", content: baseline.preview)))
        let edit = try #require(try draft.edits(["main.py": "value = 2\n"]).first)
        for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        try #require(!model.coding.reading)
        try actions.request(.edit(edit), root: root, session: nil)
        let request = try #require(actions.pending)
        #expect(try root.read("main.py").text == "value = 1\n")
        #expect(await actions.approve(request.id, model: model))
        #expect(try root.read("main.py").text == "value = 2\n")
        let verified = try await check()
        #expect(verified.status == 0 && verified.output.contains("OK") && verified.confirmedSuccess)
        #expect(verified.output.contains("Ran 1 test"))
        #expect(verified.command == baseline.command)
    }


    @Test func repairRequiresLatestFailedReceiptFreshSnapshotsAndBoundedRounds() throws {
        let fixture = ScratchProject()
        defer { fixture.cleanup() }
        try fixture.write("main.py", "value = 1\n")
        try fixture.write("test_fixture.py", "assert True\n")
        let root = try ProjectFolderScope(fixture.url)
        let entries = [ProjectEntry(id: "main.py"), ProjectEntry(id: "test_fixture.py")]
        let old = ProjectIndex(root: root, entries: entries)
        let draft = try CodingWorkflowDraft(goal: "Fix original goal", names: ["main.py", "test_fixture.py"],
                                            index: old, runner: .python, filter: "test_value")
        let edit = try #require(try draft.edits(["main.py": "value = 2\n", "test_fixture.py": "assert True\n"]).first)
        let applied = try root.replace(edit)
        let failed = CodingWorkflowEvidence(status: 1, command: draft.command.commandLine, output: "Latest failure")
        let fresh = ProjectIndex(root: root, entries: entries)
        let repair = try draft.repair(after: failed, index: fresh, runner: .python, filter: "test_value",
                                      completedRounds: 0, applied: ["main.py": applied])
        #expect(repair.selection.question == draft.selection.question)
        #expect(repair.selection.files.first { $0.id == "main.py" }?.text == "value = 2\n")
        #expect(repair.prompt(using: failed).contains("Latest failure"))
        #expect(repair.command.commandLine == draft.command.commandLine)
        #expect(try root.read("main.py").sameVersion(as: applied))
        #expect(throws: ProjectProblem.self) {
            try draft.repair(after: failed, index: old, runner: .python, filter: "test_value", completedRounds: 0, applied: ["main.py": applied])
        }
        #expect(throws: ProjectProblem.self) {
            try draft.repair(after: failed, index: fresh, runner: .python, filter: "different",
                             completedRounds: 0, applied: ["main.py": applied])
        }
        #expect(throws: ProjectProblem.self) {
            try draft.repair(after: failed, index: fresh, runner: .python, filter: "test_value",
                             completedRounds: CodingWorkflowDraft.maxRepairRounds, applied: ["main.py": applied])
        }
        let successful = CodingWorkflowEvidence(status: 0, command: draft.command.commandLine, output: "OK")
        #expect(throws: ProjectProblem.self) {
            try draft.repair(after: successful, index: fresh, runner: .python, filter: "test_value",
                             completedRounds: 0, applied: ["main.py": applied])
        }
        try fixture.write("test_fixture.py", "assert False\n")
        let changed = ProjectIndex(root: root, entries: entries)
        #expect(throws: ProjectProblem.self) {
            try draft.repair(after: failed, index: changed, runner: .python, filter: "test_value",
                             completedRounds: 0, applied: ["main.py": applied])
        }
    }


    @Test func zeroExitIsNotVerifiedWithoutMatchingPositiveRunnerObservation() throws {
        let id = UUID()
        let process = ProjectProcess(executable: "/usr/bin/python3", arguments: ["-m", "unittest", "discover", "-k", "missing"],
                                     directory: FileManager.default.temporaryDirectory)
        let status = "Exit 0 · " + process.commandLine
        let missing = ProjectTestObservation.examine(requestID: id, commandLine: process.commandLine, runner: .python,
                                                    actualExit: 0, output: "Ran 0 tests\nOK")
        let noMatchEvent = ProjectActions.Event(requestID: id, label: "Needs attention", detail: status + " · " + missing.execution.label)
        let none = try #require(CodingWorkflowEvidence.capture(request: id, command: process, events: [noMatchEvent], status: status,
                                                              output: "Ran 0 tests", observation: missing))
        #expect(none.status == 0 && none.stoppedWithoutTests && !none.confirmedSuccess)
        #expect(none.verificationSummary.contains("not verified success"))
        let positive = ProjectTestObservation.examine(requestID: id, commandLine: process.commandLine, runner: .python,
                                                     actualExit: 0, output: "Ran 1 test\nOK")
        let event = ProjectActions.Event(requestID: id, label: "Finished", detail: status + " · " + positive.execution.label)
        let verified = try #require(CodingWorkflowEvidence.capture(request: id, command: process, events: [event], status: status,
                                                                  output: "Ran 1 test", observation: positive))
        #expect(verified.confirmedSuccess && verified.execution == .positive(1))
        let wrong = ProjectTestObservation.examine(requestID: UUID(), commandLine: process.commandLine, runner: .python,
                                                  actualExit: 0, output: "Ran 1 test\nOK")
        #expect(CodingWorkflowEvidence.capture(request: id, command: process, events: [event], status: status,
                                              output: "Ran 1 test", observation: wrong) == nil)
        let legacy = ProjectActions.Event(requestID: id, label: "Finished", detail: status)
        let unbound = try #require(CodingWorkflowEvidence.capture(request: id, command: process, events: [legacy], status: status,
                                                                 output: "Ran 1 test", observation: wrong))
        #expect(unbound.status == 0 && unbound.execution == .unconfirmed && !unbound.confirmedSuccess)
    }

}
