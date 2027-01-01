import Foundation
import Testing
@testable import ChipmunkApp

@MainActor struct CodingBatchDeadlineTests {
    @Test func wallClockRollbackCannotReviveMonotonicReviewedBatchWindow() throws {
        let disk = ScratchProject(); defer { disk.cleanup() }
        try disk.write("a.py", "a = 1\n"); try disk.write("b.py", "b = 1\n")
        let root = try ProjectFolderScope(disk.url), index = ProjectIndex(root: root, entries: [ProjectEntry(id: "a.py"), ProjectEntry(id:"b.py")])
        let selection = try ProjectBatchSelection(names: ["a.py","b.py"], index: index)
        let wall = Date()
        let plan = try ProjectBatchPlan(selection: selection, replacements: ["a.py":"a = 2\n","b.py":"b = 2\n"], session: nil, now: wall)
        #expect(plan.isUnexpired(at: wall))
        #expect(!plan.isUnexpired(at: plan.expires))
        #expect(!plan.isUnexpired(at: wall.addingTimeInterval(-3600), monotonicNow: ContinuousClock.now.advanced(by: .seconds(301))))
        #expect(try root.read("a.py").text == "a = 1\n" && root.read("b.py").text == "b = 1\n")
    }

    @Test func newFileApprovalAlsoUsesMonotonicDeadlineAndDoesNotPublishExpiredPlan() throws {
        let disk = ScratchProject(); defer { disk.cleanup() }
        try disk.write("existing.txt", "synthetic existing project root")
        let root = try ProjectFolderScope(disk.url), wall = Date()
        let item = try ProjectNewFilePlan(root: root, session: nil, source: UUID(), path: "new.py", text: "value = 1\n", now: wall)
        #expect(item.isUnexpired(at: wall))
        #expect(!item.isUnexpired(at: wall.addingTimeInterval(-3600), monotonicNow: ContinuousClock.now.advanced(by: .seconds(301))))
        guard case .notCreated = item.apply(now: item.expires) else { Issue.record("Expired plan was accepted"); return }
        #expect(root.missing("new.py"))
    }
}
