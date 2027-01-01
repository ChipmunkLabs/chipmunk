import Darwin
import Foundation
import Testing
@testable import ChipmunkApp

struct ProjectGitIndexRecoveryTests {
    private func setup(_ f: ScratchProject, format: String = "sha1") async throws -> (ProjectFolderScope, ProjectGitChanges, ProjectGitIndexRecoveryStore, ProjectGitChanges.IndexRestorePlan, Data, Data) {
        try f.write("selected.txt", "committed fixture\n")
        try f.write("other.txt", "other committed fixture\n")
        _ = try await f.git(["init", "--quiet", "--initial-branch=sample", "--object-format=" + format])
        _ = try await f.git(["add", "--", "selected.txt", "other.txt"])
        let tree = try await f.git(["write-tree"]).trimmingCharacters(in: .whitespacesAndNewlines)
        let head = try await f.git(["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit-tree", tree, "-m", "Fixture"]).trimmingCharacters(in: .whitespacesAndNewlines)
        _ = try await f.git(["update-ref", "refs/heads/sample", head])
        try f.write("selected.txt", "staged private fixture text\n")
        try f.write("other.txt", "other staged fixture\n")
        _ = try await f.git(["add", "--", "selected.txt", "other.txt"])
        try f.write("selected.txt", "working after staged fixture\n")
        let root = try ProjectFolderScope(f.url)
        let service = try ProjectGitChanges(root: root)
        let snapshot = try await service.capture()
        let plan = try await service.prepareIndexRestore(snapshot.rows(in: .staged).filter { $0.path == "selected.txt" }, in: snapshot)
        let before = try ProjectGitIndexFile.read(root: root, metadata: ProjectGitMetadataIdentity(root: root))
        let record = try service.recoveryRecord(for: plan)
        let store = ProjectGitIndexRecoveryStore(directory: f.parent.appendingPathComponent("private-recovery"))
        return (root, service, store, plan, before, record.replacement)
    }
    private func bytes(_ root: ProjectFolderScope) throws -> Data {
        try ProjectGitIndexFile.read(root: root, metadata: ProjectGitMetadataIdentity(root: root))
    }

    @Test(arguments: ["sha1", "sha256"])
    func reopenedReceiptRequiresFreshUndoAndConsumesRawMetadata(format: String) async throws {
        let f = ScratchProject(); defer { f.cleanup() }
        let (root, service, store, plan, before, after) = try await setup(f, format: format)
        let working = try root.read("selected.txt")
        _ = try await service.applyIndexRestore(plan, approved: plan.id, recovery: store)
        #expect(try bytes(root) == after)
        let reopened = ProjectGitIndexRecoveryStore(directory: store.archive.directory)
        let record = try #require(try reopened.record(for: root.identity))
        #expect(record.phase == .restored && record.previous == before && record.replacement == after)
        let file = try #require(store.archive.directory).appendingPathComponent(ProjectGitIndexRecoveryStore.filename)
        let encoded = try String(contentsOf: file, encoding: .utf8)
        #expect(!encoded.contains(root.url.path) && !encoded.contains("staged private fixture text") && !encoded.contains(plan.id.uuidString))
        var info = stat()
        #expect(lstat(file.path, &info) == 0 && info.st_mode & 0o777 == 0o600)
        let restarted = try ProjectGitChanges(root: root)
        #expect(try await restarted.indexRecoveryStatus(record).state == .available)
        let undo = try await restarted.prepareDurableIndexUndo(record)
        #expect(undo.id != plan.id && undo.isUndo)
        #expect(undo.review.patch.files.first?.text.contains("staged private fixture text") == true)
        #expect(undo.review.patch.files.first?.exactLines.values.contains { $0.bytes == Data("staged private fixture text\n".utf8) } == true)
        await #expect(throws: ProjectProblem.self) { try await restarted.applyIndexRestore(undo, approved: undo.id) }
        // Missing store is rejected after consuming the token; reconstruct a fresh owner review.
        let fresh = try await restarted.prepareDurableIndexUndo(record)
        _ = try await restarted.applyIndexRestore(fresh, approved: fresh.id, recovery: reopened)
        #expect(try bytes(root) == before)
        #expect(try root.read("selected.txt").sameVersion(as: working))
        let consumed = try #require(try reopened.record(for: root.identity))
        #expect(consumed.phase == .undone && consumed.previous.isEmpty && consumed.replacement.isEmpty)
        #expect(try await restarted.indexRecoveryStatus(consumed).state == .completed)
        await #expect(throws: ProjectProblem.self) { try await restarted.prepareDurableIndexUndo(consumed) }
        await #expect(throws: ProjectProblem.self) { try await restarted.applyIndexRestore(fresh, approved: fresh.id, recovery: reopened) }
        #expect(try bytes(root) == before)
    }

    @Test func interruptedRestoreCanOnlyOfferNewExplicitUndoForExactAppliedBytes() async throws {
        let f = ScratchProject(); defer { f.cleanup() }
        let (root, service, store, plan, before, after) = try await setup(f)
        let intent = try service.recoveryRecord(for: plan)
        var transaction: ProjectGitIndexRecoveryStore.Transaction? = try store.beginRestore(intent)
        #expect(transaction?.recordID == intent.id)
        #expect(throws: (any Error).self) { try store.record(for: root.identity) }
        transaction = nil
        let pending = try #require(try store.record(for: root.identity))
        #expect(try await service.indexRecoveryStatus(pending).state == .notApplied)
        #expect(try bytes(root) == before)
        await #expect(throws: ProjectProblem.self) { try await service.prepareDurableIndexUndo(pending) }
        // Fixture simulates process stopping after raw exchange, before journal finalization.
        _ = try await service.applyIndexRestore(plan, approved: plan.id)
        #expect(try bytes(root) == after)
        let reopened = ProjectGitIndexRecoveryStore(directory: store.archive.directory)
        let saved = try #require(try reopened.record(for: root.identity))
        #expect(saved.phase == .restorePending)
        #expect(try await service.indexRecoveryStatus(saved).state == .interruptedAvailable)
        let lock = f.url.appendingPathComponent(".git/index.lock")
        try Data("fixture active writer".utf8).write(to: lock)
        #expect(try await service.indexRecoveryStatus(saved).state == .blocked)
        await #expect(throws: ProjectProblem.self) { try await service.prepareDurableIndexUndo(saved) }
        #expect(try Data(contentsOf: lock) == Data("fixture active writer".utf8))
        try FileManager.default.removeItem(at: lock)
        let undo = try await service.prepareDurableIndexUndo(saved)
        _ = try await service.applyIndexRestore(undo, approved: undo.id, recovery: reopened)
        #expect(try bytes(root) == before)
    }

    @Test func undoPendingIsConsumedEvenWhenInverseNeverHappened() async throws {
        let f = ScratchProject(); defer { f.cleanup() }
        let (root, service, store, plan, _, after) = try await setup(f)
        _ = try await service.applyIndexRestore(plan, approved: plan.id, recovery: store)
        let saved = try #require(try store.record(for: root.identity))
        var transaction: ProjectGitIndexRecoveryStore.Transaction? = try store.beginUndo(saved)
        #expect(transaction?.recordID == saved.id)
        transaction = nil
        let pending = try #require(try store.record(for: root.identity))
        #expect(pending.phase == .undoPending)
        #expect(try await service.indexRecoveryStatus(pending).state == .undoConsumed)
        await #expect(throws: ProjectProblem.self) { try await service.prepareDurableIndexUndo(pending) }
        #expect(throws: ProjectProblem.self) { try store.beginUndo(saved) }
        #expect(try bytes(root) == after)
        #expect(throws: ProjectProblem.self) { try store.discard(saved) }
        try store.discard(pending)
        #expect(try store.record(for: root.identity) == nil)
        #expect(try bytes(root) == after)
    }

    @Test func activeRecordAndTemporaryStoreBlockMutationBeforeExchange() async throws {
        let f = ScratchProject(); defer { f.cleanup() }
        let (root, service, store, plan, before, _) = try await setup(f)
        let intent = try service.recoveryRecord(for: plan)
        var transaction: ProjectGitIndexRecoveryStore.Transaction? = try store.beginRestore(intent)
        #expect(transaction?.recordID == intent.id)
        transaction = nil
        await #expect(throws: ProjectProblem.self) { try await service.applyIndexRestore(plan, approved: plan.id, recovery: store) }
        #expect(!plan.available)
        #expect(try bytes(root) == before)
        try store.discard(intent)
        let snap = try await service.capture()
        let next = try await service.prepareIndexRestore(snap.rows(in: .staged).filter { $0.path == "selected.txt" }, in: snap)
        await #expect(throws: ProjectProblem.self) { try await service.applyIndexRestore(next, approved: next.id, recovery: ProjectGitIndexRecoveryStore(directory: nil)) }
        #expect(!next.available)
        #expect(try bytes(root) == before)
    }

    @Test func foreignOrStaleReceiptAndCorruptJournalFailClosed() async throws {
        let f = ScratchProject(); defer { f.cleanup() }
        let (root, service, store, plan, _, after) = try await setup(f)
        _ = try await service.applyIndexRestore(plan, approved: plan.id, recovery: store)
        let saved = try #require(try store.record(for: root.identity))
        let g = ScratchProject(); defer { g.cleanup() }
        let (otherRoot, other, _, _, otherBefore, _) = try await setup(g)
        #expect(try await other.indexRecoveryStatus(saved).state == .stale)
        await #expect(throws: ProjectProblem.self) { try await other.prepareDurableIndexUndo(saved) }
        #expect(try bytes(otherRoot) == otherBefore)
        try f.write("other.txt", "different external stage\n")
        _ = try await f.git(["add", "--", "other.txt"])
        let changed = try bytes(root)
        #expect(changed != after)
        #expect(try await service.indexRecoveryStatus(saved).state == .stale)
        await #expect(throws: ProjectProblem.self) { try await service.prepareDurableIndexUndo(saved) }
        let file = try #require(store.archive.directory).appendingPathComponent(ProjectGitIndexRecoveryStore.filename)
        var document = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        var records = try #require(document["records"] as? [[String: Any]])
        records[0]["previous"] = Data("malformed fixture".utf8).base64EncodedString()
        document["records"] = records
        try JSONSerialization.data(withJSONObject: document).write(to: file, options: .atomic)
        #expect(throws: ProjectProblem.self) { try store.record(for: root.identity) }
        #expect(try bytes(root) == changed)
    }
}
