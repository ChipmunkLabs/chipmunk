import Foundation
import Testing
@testable import ChipmunkApp

@MainActor struct CodingBoundCheckRecoveryTests {
    private func setup(_ disk: ScratchProject) throws -> (CodingWorkflowDraft, ProjectFolderScope) {
        try disk.write("main.py", "value = 1\n")
        let root = try ProjectFolderScope(disk.url)
        let index = ProjectIndex(root: root, entries: [ProjectEntry(id: "main.py")])
        return (try CodingWorkflowDraft(goal: "Repair value", names: ["main.py"], index: index,
                                        runner: .python, filter: "test_value"), root)
    }

    @Test func primaryDispatchAndTerminalRequireSameUniqueOneShotRequestIDs() throws {
        let disk = ScratchProject(), storage = ScratchProject(); defer { disk.cleanup(); storage.cleanup() }
        let (draft, root) = try setup(disk)
        let record = CodingWorkflowRecoveryRecord(draft: draft, runner: .python, filter: "test_value", bindPrimaryChecks: true)
        let history = CodingWorkflowRecovery(directory: storage.url)
        try history.begin(record)
        #expect(record.bindsPrimaryChecks)
        #expect(throws: ProjectProblem.self) { try history.checkpoint(record.id, root: root, step: .baselineStarted) }
        let baseline = UUID(), verification = UUID()
        try history.checkpoint(record.id, root: root, step: .baselineStarted, requestID: baseline)
        #expect(throws: ProjectProblem.self) {
            try history.checkpoint(record.id, root: root, step: .baselineObserved, status: 1, execution: .positive(1), requestID: verification)
        }
        #expect(throws: ProjectProblem.self) {
            try history.checkpoint(record.id, root: root, step: .baselineObserved, status: 1, requestID: baseline)
        }
        try history.checkpoint(record.id, root: root, step: .baselineObserved, status: 1, execution: .positive(1), requestID: baseline)
        try history.checkpoint(record.id, root: root, step: .editStarted)
        let edit = try #require(draft.edits(["main.py":"value = 2\n"]).first)
        let written = try root.replace(edit)
        try history.checkpoint(record.id, root: root, step: .editObserved, sources: [written])
        #expect(throws: ProjectProblem.self) {
            try history.checkpoint(record.id, root: root, step: .verificationStarted, requestID: baseline)
        }
        try history.checkpoint(record.id, root: root, step: .verificationStarted, requestID: verification)
        #expect(throws: ProjectProblem.self) {
            try history.checkpoint(record.id, root: root, step: .verificationObserved, status: 0, execution: .positive(1), requestID: baseline)
        }
        try history.checkpoint(record.id, root: root, step: .verificationObserved, status: 0, execution: .positive(1), requestID: verification)
        try history.close(record.id, root: root, completed: true)
        let saved = try #require(history.reports(in: root).first)
        #expect(saved.valid && saved.phase == .completed && saved.terminalKnown)
        #expect(saved.events.compactMap(\.requestID) == [baseline, baseline, verification, verification])
        let bytes = try Data(contentsOf: storage.url.appendingPathComponent("coding-workflows.json"))
        #expect(!String(decoding: bytes, as: UTF8.self).contains(draft.command.commandLine))
    }

    @Test func changedSelectedSourceBlocksDurableStartAndPositiveReceipt() throws {
        let disk = ScratchProject(), storage = ScratchProject(); defer { disk.cleanup(); storage.cleanup() }
        let (draft, root) = try setup(disk)
        let record = CodingWorkflowRecoveryRecord(draft: draft, runner: .python, filter: "test_value", bindPrimaryChecks: true)
        let history = CodingWorkflowRecovery(directory: storage.url)
        try history.begin(record)
        let id = UUID()
        try history.checkpoint(record.id, root: root, step: .baselineStarted, requestID: id)
        try disk.write("main.py", "value = 3\n")
        #expect(throws: ProjectProblem.self) {
            try history.checkpoint(record.id, root: root, step: .baselineObserved, status: 0, execution: .positive(1), requestID: id)
        }
        try history.checkpoint(record.id, root: root, step: .baselineUnconfirmed, requestID: id)
        #expect(throws: ProjectProblem.self) {
            try history.checkpoint(record.id, root: root, step: .baselineStarted, requestID: UUID())
        }
        try history.close(record.id, root: root, completed: true)
        #expect(history.reports(in: root).first?.phase == .paused)
        #expect(history.reports(in: root).first?.events.last?.status == nil)
    }

    @Test func v2DigestIncludesNonDisplayedCapabilitiesAndLegacyArchiveStillValid() throws {
        let disk = ScratchProject(); defer { disk.cleanup() }
        let (draft, root) = try setup(disk)
        var altered = draft.command
        altered.byteLimit = 1024
        #expect(altered.commandLine == draft.command.commandLine)
        #expect(CodingWorkflowRecoveryRecord.hashCommand(altered) == CodingWorkflowRecoveryRecord.hashCommand(draft.command))
        #expect(CodingWorkflowRecoveryRecord.hashCommand(altered, exact: true) != CodingWorkflowRecoveryRecord.hashCommand(draft.command, exact: true))
        altered = draft.command
        altered.timeout = 5
        #expect(CodingWorkflowRecoveryRecord.hashCommand(altered, exact: true) != CodingWorkflowRecoveryRecord.hashCommand(draft.command, exact: true))
        let legacy = CodingWorkflowRecoveryRecord(draft: draft, runner: .python, filter: "test_value")
        #expect(!legacy.bindsPrimaryChecks && legacy.valid && legacy.matchesReviewedCommands(in: root))
        let imported = try JSONDecoder().decode(CodingWorkflowRecoveryRecord.self, from: JSONEncoder().encode(legacy))
        #expect(imported == legacy && imported.valid)
        let current = CodingWorkflowRecoveryRecord(draft: draft, runner: .python, filter: "test_value", bindPrimaryChecks: true)
        #expect(current.valid && current.matchesReviewedCommands(in: root))
    }
}
