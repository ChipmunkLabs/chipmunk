import Foundation
import Testing
@testable import ChipmunkApp

@MainActor struct CodingExactPathAuthorityTests {
    @Test func verificationCannotSubstituteAnotherStableFileForSelectedAppliedKey() throws {
        let disk = ScratchProject(); defer { disk.cleanup() }
        try disk.write("main.py", "value = 1\n")
        try disk.write("other.py", "value = 2\n")
        try disk.write("test_values.py", "import unittest\n")
        let root = try ProjectFolderScope(disk.url)
        let index = ProjectIndex(root: root, entries: [.init(id: "main.py"), .init(id: "other.py"), .init(id: "test_values.py")])
        let draft = try CodingWorkflowDraft(goal: "Check exact selected source", names: ["main.py"], index: index, runner: .python, filter: "test_target")
        let substitute = try root.read("other.py")
        // The key belongs to the selected set, but the value must describe
        // that exact file. The other file must never stand in for it.
        #expect(throws: ProjectProblem.self) { try draft.validateVerificationSources(applied: ["main.py": substitute]) }
        try disk.write("main.py", "value = 9\n")
        #expect(throws: ProjectProblem.self) { try draft.validateVerificationSources(applied: ["main.py": substitute]) }
        let actual = try root.read("main.py")
        try draft.validateVerificationSources(applied: ["main.py": actual])
        #expect(throws: ProjectProblem.self) { try draft.validateVerificationSources(applied: ["other.py": actual]) }
    }

    @Test func canonicallyEquivalentReplacementAndCheckpointKeysDoNotAuthorizeDifferentSpelling() async throws {
        let disk = ScratchProject(); defer { disk.cleanup() }
        let composed = "caf\u{00E9}.py", decomposed = "cafe\u{0301}.py"
        try disk.write(composed, "value = 1\n")
        try disk.write("test_values.py", "import unittest\n")
        let root = try ProjectFolderScope(disk.url), index = try await ProjectIndex.load(root)
        // Read the actual spelling returned by this volume's inventory,
        // then construct a different canonically equivalent key.
        let exact = try #require(index.entries.first(where: { $0.id == composed })?.id)
        let alias = exact.utf8.elementsEqual(composed.utf8) ? decomposed : composed
        try #require(exact == alias && !exact.utf8.elementsEqual(alias.utf8))
        let draft = try CodingWorkflowDraft(goal: "Review exact source key", names: [exact], index: index, runner: .python, filter: "test_target")
        let file = try #require(draft.selection.files.first), replacement = "value = 2\n"
        let focus = try CodingFocusedSourceContext(files: [file], selections: [.init(number: 1, firstLine: 1, lastLine: 1)])
        #expect(throws: ProjectProblem.self) { _ = try draft.edits([alias: replacement]) }
        #expect(throws: ProjectProblem.self) { try focus.validateReplacements([alias: replacement], files: [file]) }
        #expect(throws: ProjectProblem.self) { try draft.validateVerificationSources(applied: [alias: file]) }
        let selection = try ProjectBatchSelection(names: [exact], index: index, allowSingle: true)
        #expect(throws: ProjectProblem.self) { _ = try ProjectBatchPlan(selection: selection, replacements: [alias: replacement], session: nil, allowSingle: true) }
        #expect(try draft.edits([exact: replacement]).count == 1)
        try focus.validateReplacements([exact: replacement], files: [file])
        #expect(try root.read(exact).sameVersion(as: file))

        // Same historic metadata digest remains compatible; raw path
        // spelling is independent of that digest and cannot be substituted.
        let counterfeit = ProjectFile(id: alias, text: file.text, device: file.device, inode: file.inode,
            mode: file.mode, modifiedSeconds: file.modifiedSeconds, modifiedNanos: file.modifiedNanos)
        let original = CodingWorkflowRecoveryRecord.Snapshot(file), different = CodingWorkflowRecoveryRecord.Snapshot(counterfeit)
        #expect(original.digest == different.digest && original != different)
        let history = CodingWorkflowRecovery(directory: nil)
        let record = CodingWorkflowRecoveryRecord(draft: draft, runner: .python, filter: "test_target")
        try history.begin(record)
        // Synthetic structural checkpoint sequence only, not a claim of
        // actual test execution. The exact source update must still fail.
        try history.checkpoint(record.id, root: root, step: .baselineStarted)
        try history.checkpoint(record.id, root: root, step: .baselineObserved, status: 1, execution: .positive(1))
        try history.checkpoint(record.id, root: root, step: .editStarted)
        #expect(throws: ProjectProblem.self) { try history.checkpoint(record.id, root: root, step: .editObserved, sources: [counterfeit]) }
        #expect(history.records.first?.events.last?.step == .editStarted)
        #expect(try root.read(exact).sameVersion(as: file))
    }
}
