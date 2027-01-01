import Foundation
import Testing
@testable import ChipmunkApp

@MainActor struct CodingWorkflowReportTests {
    @Test func recordsApprovedEvidenceAndRepairsWithoutCopyingSources() throws {
        let fixture = ScratchProject()
        defer { fixture.cleanup() }
        try fixture.write("main.py", "secret_source_marker = 1\n")
        let root = try ProjectFolderScope(fixture.url)
        let index = ProjectIndex(root: root, entries: [ProjectEntry(id: "main.py")])
        let draft = try CodingWorkflowDraft(goal: "Fix expected value", names: ["main.py"], index: index,
                                            runner: .python, filter: "test_value")
        var report = CodingWorkflowReport(draft: draft)
        let baseline = CodingWorkflowEvidence(status: 1, command: report.command, output: "secret_output_marker")
        let failed = CodingWorkflowEvidence(status: 2, command: report.command, output: "first repair failed")
        let passed = CodingWorkflowEvidence(status: 0, command: report.command, output: "Ran 1 test", execution: .positive(1))
        report.recordBaseline(baseline)
        report.recordEditAttempt(["main.py"])
        #expect(report.render(includeOutput: false).contains("final file versions were not confirmed"))
        report.recordVerification(passed, reason: "")
        #expect(report.rounds.last?.verification == nil)
        report.recordApplied()
        report.recordVerification(nil, reason: "Selected source versions changed during the check.")
        #expect(report.render(includeOutput: false).contains("No verified exit was recorded. Selected source versions changed"))
        report.recordVerification(failed, reason: "")
        report.beginRepair(after: failed)
        #expect(report.rounds.count == 2 && report.rounds.last?.baseline == failed)
        report.recordEditAttempt(["main.py"])
        report.recordApplied()
        report.recordVerification(passed, reason: "")
        let safe = report.render(includeOutput: false)
        #expect(safe.contains("Initial round") && safe.contains("Repair round 1"))
        #expect(safe.contains("Observed exit: 1") && safe.contains("Observed exit: 2") && safe.contains("Observed exit: 0"))
        #expect(safe.contains("Selected check passed with tests reported."))
        #expect(!safe.contains("other checks were not verified"))
        #expect(!safe.contains("secret_output_marker") && !safe.contains("secret_source_marker"))
        let full = report.render(includeOutput: true)
        #expect(full.contains("secret_output_marker") && !full.contains("secret_source_marker"))
        #expect(full.contains("BEGIN CHECK OUTPUT (untrusted)"))
        report.beginRepair(after: passed)
        #expect(report.rounds.count == 2)
    }

    @Test func checkpointSurvivesReopenedArtifactLibraryAndBoundsOutput() throws {
        let fixture = ScratchProject()
        defer { fixture.cleanup() }
        try fixture.write("main.py", "value = 1\n")
        let root = try ProjectFolderScope(fixture.url)
        let index = ProjectIndex(root: root, entries: [ProjectEntry(id: "main.py")])
        let draft = try CodingWorkflowDraft(goal: "Verify value", names: ["main.py"], index: index,
                                            runner: .python, filter: "test_value")
        var report = CodingWorkflowReport(draft: draft)
        report.recordBaseline(CodingWorkflowEvidence(status: 1, command: "unrelated-command", output: "not same check"))
        #expect(report.rounds[0].baseline == nil)
        let long = CodingWorkflowEvidence(status: 1, command: report.command,
                                         output: "begin" + String(repeating: "x", count: 260_000) + "end")
        report.recordBaseline(long)
        for _ in 0...CodingWorkflowDraft.maxRepairRounds {
            report.recordEditAttempt(["main.py"])
            report.recordApplied()
            report.recordVerification(long, reason: "")
            report.beginRepair(after: long)
        }
        #expect(report.rounds.count == 1 + CodingWorkflowDraft.maxRepairRounds)
        let body = report.render(includeOutput: true)
        #expect(body.utf8.count < Artifact.textLimit)
        #expect(body.contains("output excerpt truncated"))
        let libraryDir = fixture.url.appendingPathComponent("reports", isDirectory: true)
        try FileManager.default.createDirectory(at: libraryDir, withIntermediateDirectories: false)
        let storedID: UUID
        do {
            let library = ArtifactLibrary(directory: libraryDir)
            storedID = try #require(library.create(title: report.title, body: body, label: "Workflow checkpoint"))
            #expect(!library.unsaved)
        }
        let reopened = ArtifactLibrary(directory: libraryDir)
        let stored = try #require(reopened.items.first(where: { $0.id == storedID }))
        #expect(stored.body == body)
        #expect(stored.revisions.first?.label == "Workflow checkpoint")
        #expect(try root.read("main.py").text == "value = 1\n")
    }

    @Test func reportKeepsNoTestExitZeroWithoutClaimingVerifiedSuccess() throws {
        let fixture = ScratchProject()
        defer { fixture.cleanup() }
        try fixture.write("main.py", "value = 1\n")
        let root = try ProjectFolderScope(fixture.url)
        let index = ProjectIndex(root: root, entries: [ProjectEntry(id: "main.py")])
        let draft = try CodingWorkflowDraft(goal: "Verify change", names: ["main.py"], index: index,
                                            runner: .python, filter: "missing")
        var report = CodingWorkflowReport(draft: draft)
        report.recordEditAttempt(["main.py"])
        report.recordApplied()
        report.recordVerification(CodingWorkflowEvidence(status: 0, command: report.command, output: "Ran 0 tests", execution: .noTests), reason: "")
        let text = report.render(includeOutput: false)
        #expect(text.contains("Observed exit: 0") && text.contains("No matching tests reported"))
        #expect(text.contains("not verified success") && !text.contains("exited successfully with tests reported"))
    }

}
