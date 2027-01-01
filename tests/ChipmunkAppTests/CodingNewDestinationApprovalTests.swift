import Foundation
import Testing
@testable import ChipmunkApp

@MainActor struct CodingNewDestinationApprovalTests {
    @Test func canceledExactCreationPreflightConsumesPreviewWithoutStartingAndFreshReviewCanPublish() async throws {
        let disk = ScratchProject(), fixture = await WorkspaceModelFixture(persistWorkspace: true)
        defer { disk.cleanup(); fixture.cleanup() }
        try disk.write("existing.txt", "original\n")
        let model = fixture.model, actions = model.projectActions
        model.coding.open(disk.url)
        for _ in 0..<400 where model.coding.reading { try await Task.sleep(for: .milliseconds(10)) }
        try #require(!model.coding.reading)
        let index = try #require(model.coding.index), root = index.root
        let receipt = try await index.reviewNewDestination("new.txt")
        let plan = try ProjectNewFilePlan(root: root, session: model.current?.id, source: index.snapshot, path: "new.txt", text: "approved\n", destinationReceipt: receipt)
        var entered = false, released = false
        actions.approvalEligibilityCheckpoint = {
            entered = true
            while !released { await Task.yield() }
        }
        let attempt = Task { @MainActor in try await actions.createFile(plan, model: model) }
        for _ in 0..<300 where !entered { try await Task.sleep(for: .milliseconds(10)) }
        attempt.cancel(); released = true
        do { _ = try await attempt.value; Issue.record("Canceled creation unexpectedly completed") } catch {}
        actions.approvalEligibilityCheckpoint = nil
        #expect(entered && !actions.busy && !actions.waiting)
        #expect(root.missing(plan.path) && actions.creationRecords.isEmpty)
        #expect(!actions.events.contains(where: { $0.requestID == plan.id && $0.label == "Started" }))
        // Same exact destination, same index and source eligibility; only the
        // consumed one-shot review is invalid now.
        await #expect(throws: ProjectProblem.self) { try await actions.createFile(plan, model: model) }
        let fresh = try ProjectNewFilePlan(root: root, session: model.current?.id, source: index.snapshot, path: "new.txt", text: "approved\n", destinationReceipt: receipt)
        guard case .created(let file) = try await actions.createFile(fresh, model: model) else { Issue.record("Fresh approved creation did not publish"); return }
        #expect(file.text == "approved\n" && actions.creationRecords.first?.id == fresh.id && actions.creationRecords.first?.state == .created)
    }

    @Test func gitPolicyChangeBeforeAndAfterExclusivePublicationNeverClaimsUnreviewedSuccess() async throws {
        let disk = ScratchProject(); defer { disk.cleanup() }
        try disk.write("existing.txt", "original\n")
        _ = try await disk.git(["init", "-q"])
        try disk.write(".gitignore", "unrelated.txt\n")
        let root = try ProjectFolderScope(disk.url), index = try await ProjectIndex.load(root)
        let before = try await index.reviewNewDestination("before.txt")
        let first = try ProjectNewFilePlan(root: root, session: nil, source: index.snapshot, path: "before.txt", text: "reviewed\n", destinationReceipt: before)
        let refused = first.apply(checkpoint: { checkpoint, _ in
            if case .beforePublish = checkpoint { try disk.write(".gitignore", "before.txt\n") }
        })
        guard case .notCreated = refused else { Issue.record("Prepublication policy drift did not refuse exact creation"); return }
        #expect(root.missing(first.path))
        let updated = try await ProjectIndex.load(root)
        let after = try await updated.reviewNewDestination("after.txt")
        let second = try ProjectNewFilePlan(root: root, session: nil, source: updated.snapshot, path: "after.txt", text: "reviewed\n", destinationReceipt: after)
        let uncertain = second.apply(checkpoint: { checkpoint, _ in
            if case .afterPublish = checkpoint { try disk.write(".gitignore", "after.txt\n") }
        })
        guard case .needsInspection = uncertain else { Issue.record("Postpublication policy drift was not retained as uncertainty"); return }
        #expect(try root.read(second.path).text == "reviewed\n")
        #expect(try root.read("existing.txt").text == "original\n")
    }
}
