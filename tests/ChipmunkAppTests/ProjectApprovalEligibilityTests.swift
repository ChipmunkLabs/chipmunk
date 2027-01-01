import Foundation
import Testing
@testable import ChipmunkApp

@MainActor
struct ProjectApprovalEligibilityTests {
    @MainActor final class Checkpoint {
        private var continuation: CheckedContinuation<Void, Never>?
        var reached: Bool { continuation != nil }
        func hold() async {
            await withCheckedContinuation { continuation = $0 }
        }
        func release() { continuation?.resume(); continuation = nil }
    }

    private func open(_ project: ScratchProject, _ model: ChatViewModel) async throws -> ProjectIndex {
        model.coding.open(project.url)
        for _ in 0..<400 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        return try #require(model.coding.index)
    }
    private func stage(_ path: String, _ index: ProjectIndex, _ model: ChatViewModel) throws -> ProjectActions.Request {
        try model.projectActions.request(.edit(ProjectEdit(file: index.root.read(path), replacement: "owner edit\n")),
                                         root: index.root, session: model.current?.id)
        return try #require(model.projectActions.pending)
    }
    private func waitFor(_ gate: Checkpoint) async throws {
        for _ in 0..<500 where !gate.reached { try await Task.sleep(nanoseconds: 1_000_000) }
        try #require(gate.reached)
    }

    @Test func newlyIgnoredUntrackedSourceCannotApplyFromExistingExactPreview() async throws {
        let f = ScratchProject(), fixture = await WorkspaceModelFixture()
        defer { f.cleanup(); fixture.cleanup() }
        try f.write("draft.txt", "original\n")
        _ = try await f.git(["init", "--quiet"])
        let model = fixture.model, actions = model.projectActions
        let index = try await open(f, model)
        let request = try stage("draft.txt", index, model)
        let apparentTime = request.expires.addingTimeInterval(-299)
        #expect(request.isUnexpired(at: apparentTime))
        #expect(!request.isUnexpired(at: apparentTime, monotonicNow: ContinuousClock.now.advanced(by: .seconds(301))))
        try f.write(".gitignore", "draft.txt\n")
        #expect(!(await actions.approve(request.id, model: model)))
        #expect(actions.pending == nil && !actions.busy && actions.issue != nil)
        #expect(actions.events.filter { $0.requestID == request.id && $0.label == "Started" }.isEmpty)
        #expect(actions.events.first(where: { $0.requestID == request.id })?.label == "Stopped")
        #expect(try index.root.read("draft.txt").text == "original\n")
    }

    @Test func oneClaimBlocksConcurrentApprovalAndStillRunsActualEligibility() async throws {
        let f = ScratchProject(), fixture = await WorkspaceModelFixture()
        defer { f.cleanup(); fixture.cleanup() }
        try f.write("draft.txt", "original\n")
        let model = fixture.model, actions = model.projectActions
        let index = try await open(f, model)
        let request = try stage("draft.txt", index, model)
        let gate = Checkpoint()
        actions.approvalEligibilityCheckpoint = { await gate.hold() }
        let first = Task { await actions.approve(request.id, model: model) }
        defer { gate.release(); actions.approvalEligibilityCheckpoint = nil }
        try await waitFor(gate)
        #expect(actions.pending?.id == request.id && actions.validatingApproval && actions.busy)
        #expect(!actions.events.contains { $0.requestID == request.id && $0.label == "Started" })
        #expect(!(await actions.approve(request.id, model: model)))
        gate.release()
        #expect(await first.value)
        #expect(!actions.validatingApproval && actions.pending == nil)
        #expect(actions.events.filter { $0.requestID == request.id && $0.label == "Started" }.count == 1)
        #expect(actions.events.filter { $0.requestID == request.id && $0.label == "Applied" }.count == 1)
        #expect(try index.root.read("draft.txt").text == "owner edit\n")
    }

    @Test func cancellationAndRevokedGrantWhileClaimedNeverDispatch() async throws {
        let f = ScratchProject(), fixture = await WorkspaceModelFixture()
        defer { f.cleanup(); fixture.cleanup() }
        try f.write("draft.txt", "original\n")
        let model = fixture.model, actions = model.projectActions
        let index = try await open(f, model)
        let request = try stage("draft.txt", index, model)
        let gate = Checkpoint()
        var authorized = true
        actions.approvalEligibilityCheckpoint = { await gate.hold() }
        let first = Task { await actions.approve(request.id, model: model, stillAuthorized: { authorized }) }
        defer { gate.release(); actions.approvalEligibilityCheckpoint = nil }
        try await waitFor(gate)
        authorized = false
        gate.release()
        #expect(!(await first.value))
        #expect(actions.pending == nil && !actions.busy)
        #expect(!actions.events.contains { $0.requestID == request.id && $0.label == "Started" })
        let second = try stage("draft.txt", index, model)
        let stopping = Task { await actions.approve(second.id, model: model) }
        try await waitFor(gate)
        stopping.cancel(); gate.release()
        #expect(!(await stopping.value))
        #expect(actions.pending == nil && !actions.busy)
        #expect(!actions.events.contains { $0.requestID == second.id && $0.label == "Started" })
        #expect(try index.root.read("draft.txt").text == "original\n")
    }

    @Test func staleClaimCannotTouchNewReviewAfterWithdraw() async throws {
        let f = ScratchProject(), fixture = await WorkspaceModelFixture()
        defer { f.cleanup(); fixture.cleanup() }
        try f.write("a.txt", "a\n"); try f.write("b.txt", "b\n")
        let model = fixture.model, actions = model.projectActions
        let index = try await open(f, model)
        let first = try stage("a.txt", index, model)
        let gate = Checkpoint()
        actions.approvalEligibilityCheckpoint = { await gate.hold() }
        let stale = Task { await actions.approve(first.id, model: model) }
        defer { gate.release(); actions.approvalEligibilityCheckpoint = nil }
        try await waitFor(gate)
        actions.discard()
        let second = try stage("b.txt", index, model)
        gate.release()
        #expect(!(await stale.value))
        #expect(actions.pending?.id == second.id && !actions.validatingApproval)
        #expect(!actions.events.contains { $0.requestID == first.id && $0.label == "Started" })
        actions.approvalEligibilityCheckpoint = nil
        #expect(await actions.approve(second.id, model: model))
        #expect(try index.root.read("a.txt").text == "a\n")
        #expect(try index.root.read("b.txt").text == "owner edit\n")
    }

    @Test func failedDirectBatchEligibilityConsumesExactPlanEvenAfterIgnoreRemoved() async throws {
        let f = ScratchProject(), fixture = await WorkspaceModelFixture()
        defer { f.cleanup(); fixture.cleanup() }
        try f.write("a.txt", "a\n"); try f.write("b.txt", "b\n")
        _ = try await f.git(["init", "--quiet"])
        let model = fixture.model, actions = model.projectActions
        let index = try await open(f, model)
        let names: Set<String> = ["a.txt", "b.txt"]
        let selection = try ProjectBatchSelection(names: names, index: index)
        let replacements = ["a.txt": "updated a\n", "b.txt": "updated b\n"]
        let plan = try ProjectBatchPlan(selection: selection, replacements: replacements, session: model.current?.id)
        try f.write(".gitignore", "b.txt\n")
        await #expect(throws: ProjectProblem.self) { _ = try await actions.applyBatch(plan, reviewed: names, model: model) }
        #expect(!actions.busy && !actions.events.contains { $0.requestID == plan.id && $0.label == "Started" })
        #expect(!actions.batchRecords.contains { $0.id == plan.id })
        try f.write(".gitignore", "")
        await #expect(throws: ProjectProblem.self) { _ = try await actions.applyBatch(plan, reviewed: names, model: model) }
        #expect(!actions.events.contains { $0.requestID == plan.id && $0.label == "Started" })
        #expect(!actions.batchRecords.contains { $0.id == plan.id })
        #expect(try index.root.read("a.txt").text == "a\n" && index.root.read("b.txt").text == "b\n")
        let fresh = try ProjectBatchPlan(selection: selection, replacements: replacements, session: model.current?.id)
        #expect(try await actions.applyBatch(fresh, reviewed: names, model: model) == .applied(["a.txt", "b.txt"]))
        #expect(try index.root.read("a.txt").text == "updated a\n" && index.root.read("b.txt").text == "updated b\n")
    }
    @Test func refreshDuringClaimCannotDispatchAgainstRetainedOldIndex() async throws {
        let f = ScratchProject(), fixture = await WorkspaceModelFixture()
        defer { f.cleanup(); fixture.cleanup() }
        try f.write("draft.txt", "original\n")
        let model = fixture.model, actions = model.projectActions
        let index = try await open(f, model)
        let pending = try stage("draft.txt", index, model)
        let gate = Checkpoint()
        actions.approvalEligibilityCheckpoint = { await gate.hold() }
        let claimed = Task { await actions.approve(pending.id, model: model) }
        defer { gate.release(); actions.approvalEligibilityCheckpoint = nil }
        try await waitFor(gate)
        #expect(actions.validatingApproval && actions.pending?.id == pending.id)
        model.coding.refresh()
        #expect(model.coding.reading) // old index may still be retained
        gate.release()
        #expect(!(await claimed.value))
        #expect(actions.pending == nil && !actions.validatingApproval)
        #expect(!actions.events.contains { $0.requestID == pending.id && $0.label == "Started" })
        #expect(!actions.batchRecords.contains { $0.id == pending.id })
        #expect(try index.root.read("draft.txt").text == "original\n")
        for _ in 0..<600 where model.coding.reading || model.coding.index?.snapshot == index.snapshot {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let freshIndex = try #require(model.coding.index)
        try #require(!model.coding.reading && freshIndex.snapshot != index.snapshot)
        actions.approvalEligibilityCheckpoint = nil
        let fresh = try stage("draft.txt", freshIndex, model)
        #expect(await actions.approve(fresh.id, model: model))
        #expect(try freshIndex.root.read("draft.txt").text == "owner edit\n")
    }
}
