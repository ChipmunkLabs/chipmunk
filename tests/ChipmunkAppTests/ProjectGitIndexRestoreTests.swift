import CryptoKit
import Darwin
import Foundation
import Testing
@testable import ChipmunkApp

struct ProjectGitIndexRestoreTests {
    private func commit(_ f: ScratchProject) async throws -> String {
        let tree = try await f.git(["write-tree"]).trimmingCharacters(in: .whitespacesAndNewlines)
        let oid = try await f.git(["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit-tree", tree, "-m", "Fixture"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        _ = try await f.git(["update-ref", "refs/heads/sample", oid])
        return oid
    }
    private func prepare(_ f: ScratchProject, format: String) async throws -> (head: String, root: ProjectFolderScope, metadata: ProjectGitMetadataIdentity, before: Data, after: Data) {
        try f.write("modify.txt", "committed modify\n")
        try f.write("delete.txt", "committed delete\n")
        try f.write("unrelated.txt", "committed unrelated\n")
        _ = try await f.git(["init", "--quiet", "--initial-branch=sample", "--object-format=" + format])
        _ = try await f.git(["add", "--", "modify.txt", "delete.txt", "unrelated.txt"])
        let head = try await commit(f)
        try f.write("modify.txt", "staged modify\n")
        try f.write("new.txt", "staged new\n")
        try f.write("unrelated.txt", "staged unrelated\n")
        try FileManager.default.removeItem(at: f.url.appendingPathComponent("delete.txt"))
        _ = try await f.git(["add", "--", "modify.txt", "delete.txt", "new.txt", "unrelated.txt"])
        try f.write("modify.txt", "working modify after stage\n")
        let root = try ProjectFolderScope(f.url)
        let metadata = try ProjectGitMetadataIdentity(root: root)
        let service = try ProjectGitChanges(root: root)
        let snapshot = try await service.capture()
        let rows = snapshot.rows(in: .staged).filter { $0.path != "unrelated.txt" }
        #expect(rows.map(\.path) == ["delete.txt", "modify.txt", "new.txt"])
        func blob(_ side: ProjectGitChanges.Side) -> ProjectGitChanges.Blob? { if case .object(let value) = side { return value }; return nil }
        let changes = rows.map { ProjectGitIndexV2.Restore(path: $0.path, indexed: blob($0.after), head: blob($0.before)) }
        let before = try ProjectGitIndexFile.read(root: root, metadata: metadata)
        let after = try ProjectGitIndexV2(before, format: format).restored(changes)
        return (head, root, metadata, before, after)
    }

    @Test(arguments: ["sha1", "sha256"])
    func actualIndexOnlySwapAndExactUndoPreserveWorktreeAndUnrelatedStages(format: String) async throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        let p = try await prepare(f, format: format)
        let originalListing = try await f.git(["ls-files", "--stage"])
        let originalWork = try p.root.read("modify.txt")
        let originalNew = try p.root.read("new.txt")
        let applied = try await ProjectGitIndexFile.replace(root: p.root, metadata: p.metadata, expected: p.before, replacement: p.after) { bytes in
            guard try ProjectGitIndexFile.read(root: p.root, metadata: p.metadata) == bytes,
                  try await f.git(["rev-parse", "HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines) == p.head else { throw ProjectProblem("Stale fixture index") }
        }
        #expect(applied.warning == nil)
        #expect(try ProjectGitIndexFile.read(root: p.root, metadata: p.metadata) == p.after)
        #expect(try p.root.read("modify.txt").sameVersion(as: originalWork))
        #expect(try p.root.read("new.txt").sameVersion(as: originalNew))
        #expect(p.root.missing("delete.txt"))
        let changed = try await f.git(["diff", "--cached", "--name-only"])
        #expect(changed.trimmingCharacters(in: .whitespacesAndNewlines) == "unrelated.txt")
        let listing = try await f.git(["ls-files", "--stage"])
        #expect(listing.contains("delete.txt") && !listing.contains("new.txt"))
        // Git can write a tree from the app-produced index; no source changes.
        #expect(ProjectGitHistory.validOID(try await f.git(["write-tree"]).trimmingCharacters(in: .whitespacesAndNewlines)))
        // write-tree may refresh the TREE cache, so undo is deliberately
        // refused unless the current index bytes still equal the exact receipt.
        let refreshed = try ProjectGitIndexFile.read(root: p.root, metadata: p.metadata)
        if refreshed != p.after {
            await #expect(throws: ProjectProblem.self) {
                try await ProjectGitIndexFile.replace(root: p.root, metadata: p.metadata, expected: p.after, replacement: p.before) { _ in }
            }
            // Disposable test fixture only: put the exact applied bytes back
            // to exercise the transaction's inverse without unrelated edits.
            try p.after.write(to: f.url.appendingPathComponent(".git/index"), options: .atomic)
        }
        _ = try await ProjectGitIndexFile.replace(root: p.root, metadata: p.metadata, expected: p.after, replacement: p.before) { bytes in
            guard try ProjectGitIndexFile.read(root: p.root, metadata: p.metadata) == bytes else { throw ProjectProblem("Stale undo fixture") }
        }
        #expect(try ProjectGitIndexFile.read(root: p.root, metadata: p.metadata) == p.before)
        #expect(try await f.git(["ls-files", "--stage"]) == originalListing)
        #expect(!FileManager.default.fileExists(atPath: f.url.appendingPathComponent(".git/index.lock").path))
    }

    @Test func existingGitLockAndStaleIndexAreNeverOverwritten() async throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        let p = try await prepare(f, format: "sha1")
        let lock = f.url.appendingPathComponent(".git/index.lock")
        try Data("other writer fixture".utf8).write(to: lock)
        await #expect(throws: ProjectProblem.self) {
            try await ProjectGitIndexFile.replace(root: p.root, metadata: p.metadata, expected: p.before, replacement: p.after) { _ in }
        }
        #expect(try Data(contentsOf: lock) == Data("other writer fixture".utf8))
        #expect(try ProjectGitIndexFile.read(root: p.root, metadata: p.metadata) == p.before)
        try FileManager.default.removeItem(at: lock)
        try f.write("unrelated.txt", "another user staging action\n")
        _ = try await f.git(["add", "--", "unrelated.txt"])
        let changed = try ProjectGitIndexFile.read(root: p.root, metadata: p.metadata)
        await #expect(throws: ProjectProblem.self) {
            try await ProjectGitIndexFile.replace(root: p.root, metadata: p.metadata, expected: p.before, replacement: p.after) { _ in }
        }
        #expect(try ProjectGitIndexFile.read(root: p.root, metadata: p.metadata) == changed)
        #expect(!FileManager.default.fileExists(atPath: lock.path))
    }

    @Test func postSwapStaleHeadAndCancellationRollBackExactPriorIndex() async throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        let p = try await prepare(f, format: "sha1")
        await #expect(throws: ProjectProblem.self) {
            try await ProjectGitIndexFile.replace(root: p.root, metadata: p.metadata, expected: p.before, replacement: p.after) { bytes in
                if bytes == p.after { throw ProjectProblem("Simulated late HEAD change") }
            }
        }
        #expect(try ProjectGitIndexFile.read(root: p.root, metadata: p.metadata) == p.before)
        #expect(!FileManager.default.fileExists(atPath: f.url.appendingPathComponent(".git/index.lock").path))
        let task = Task {
            try await ProjectGitIndexFile.replace(root: p.root, metadata: p.metadata, expected: p.before, replacement: p.after) { bytes in
                if bytes == p.after { withUnsafeCurrentTask { $0?.cancel() }; try Task.checkCancellation() }
            }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try ProjectGitIndexFile.read(root: p.root, metadata: p.metadata) == p.before)
        #expect(!FileManager.default.fileExists(atPath: f.url.appendingPathComponent(".git/index.lock").path))
    }

    @Test func symlinkSubstitutionBeforeSwapNeverTouchesTargetOrDiscardsIndex() async throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        let p = try await prepare(f, format: "sha1")
        let index = f.url.appendingPathComponent(".git/index")
        let displaced = f.parent.appendingPathComponent("original-index")
        let target = f.parent.appendingPathComponent("unrelated-copy")
        try Data("not the Git index".utf8).write(to: target)
        await #expect(throws: ProjectProblem.self) {
            try await ProjectGitIndexFile.replace(root: p.root, metadata: p.metadata, expected: p.before, replacement: p.after) { bytes in
                if bytes == p.before {
                    try FileManager.default.moveItem(at: index, to: displaced)
                    try FileManager.default.createSymbolicLink(at: index, withDestinationURL: target)
                }
            }
        }
        #expect(try Data(contentsOf: target) == Data("not the Git index".utf8))
        #expect(try Data(contentsOf: displaced) == p.before)
        var linked = stat()
        #expect(lstat(index.path, &linked) == 0 && linked.st_mode & S_IFMT == S_IFLNK)
        #expect(!FileManager.default.fileExists(atPath: f.url.appendingPathComponent(".git/index.lock").path))
    }

    @Test func decoderRefusesCorruptionUnknownExtensionsAndPathCollisions() async throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        let p = try await prepare(f, format: "sha1")
        var corrupt = p.before; corrupt[12] ^= 1
        #expect(throws: ProjectProblem.self) { try ProjectGitIndexV2(corrupt, format: "sha1") }
        var unknown = Data(p.before.dropLast(20)); unknown.append(Data("REUC".utf8)); unknown.append(Data(repeating: 0, count: 4))
        unknown.append(Data(Insecure.SHA1.hash(data: unknown)))
        #expect(throws: ProjectProblem.self) { try ProjectGitIndexV2(unknown, format: "sha1") }
        _ = try await f.git(["update-index", "--index-version", "4"])
        #expect(throws: ProjectProblem.self) { try ProjectGitIndexV2(ProjectGitIndexFile.read(root: p.root, metadata: p.metadata), format: "sha1") }

        let collision = ScratchProject()
        defer { collision.cleanup() }
        try collision.write("parent", "committed regular file\n")
        _ = try await collision.git(["init", "--quiet", "--initial-branch=sample"])
        _ = try await collision.git(["add", "--", "parent"])
        _ = try await commit(collision)
        try FileManager.default.removeItem(at: collision.url.appendingPathComponent("parent"))
        try collision.write("parent/child.txt", "staged replacement directory\n")
        _ = try await collision.git(["add", "-A", "--", "parent"])
        let service = try ProjectGitChanges(root: ProjectFolderScope(collision.url))
        let snapshot = try await service.capture()
        let target = try #require(snapshot.rows(in: .staged).first { $0.path == "parent" })
        let blob: ProjectGitChanges.Blob
        if case .object(let value) = target.before { blob = value } else { throw ProjectProblem("Missing fixture HEAD object") }
        let bytes = try Data(contentsOf: collision.url.appendingPathComponent(".git/index"))
        let codec = try ProjectGitIndexV2(bytes, format: "sha1")
        #expect(throws: ProjectProblem.self) { try codec.restored([ProjectGitIndexV2.Restore(path: "parent", indexed: nil, head: blob)]) }
    }

    @Test func explicitOwnerPlanRejectsWrongApprovalAndCannotReplayAfterUndo() async throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        let p = try await prepare(f, format: "sha1")
        let service = try ProjectGitChanges(root: p.root)
        let snapshot = try await service.capture()
        let chosen = snapshot.rows(in: .staged).filter { $0.path != "unrelated.txt" }
        let plan = try await service.prepareIndexRestore(chosen, in: snapshot)
        #expect(plan.available && plan.review.rows.count == 3 && plan.head == p.head)
        #expect(try ProjectGitIndexFile.read(root: p.root, metadata: p.metadata) == p.before)
        await #expect(throws: ProjectProblem.self) { try await service.applyIndexRestore(plan, approved: UUID()) }
        #expect(plan.available)
        let receipt = try await service.applyIndexRestore(plan, approved: plan.id)
        #expect(!plan.available && receipt.plan.id == plan.id)
        #expect(try ProjectGitIndexFile.read(root: p.root, metadata: p.metadata) == p.after)
        let undo = try await service.prepareIndexUndo(receipt)
        #expect(undo.available && undo.isUndo && undo.id != plan.id)
        _ = try await service.applyIndexRestore(undo, approved: undo.id)
        #expect(!undo.available)
        #expect(try ProjectGitIndexFile.read(root: p.root, metadata: p.metadata) == p.before)
        await #expect(throws: ProjectProblem.self) { try await service.applyIndexRestore(plan, approved: plan.id) }
        #expect(try ProjectGitIndexFile.read(root: p.root, metadata: p.metadata) == p.before)
    }

    @Test func ownerApprovalConsumedOnStaleAttemptAndHeadChangeBlocksUndo() async throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        let p = try await prepare(f, format: "sha1")
        let service = try ProjectGitChanges(root: p.root)
        let snapshot = try await service.capture()
        let chosen = snapshot.rows(in: .staged).filter { $0.path != "unrelated.txt" }
        let stale = try await service.prepareIndexRestore(chosen, in: snapshot)
        try f.write("unrelated.txt", "staged another value\n")
        _ = try await f.git(["add", "--", "unrelated.txt"])
        let intervening = try ProjectGitIndexFile.read(root: p.root, metadata: p.metadata)
        await #expect(throws: ProjectProblem.self) { try await service.applyIndexRestore(stale, approved: stale.id) }
        #expect(!stale.available)
        #expect(try ProjectGitIndexFile.read(root: p.root, metadata: p.metadata) == intervening)
        let refreshed = try await service.capture()
        let plan = try await service.prepareIndexRestore(refreshed.rows(in: .staged).filter { $0.path != "unrelated.txt" }, in: refreshed)
        let receipt = try await service.applyIndexRestore(plan, approved: plan.id)
        // A synchronous ref update is deliberately a fixture-only intervening
        // action and does not rewrite its live index. Undo must still refuse.
        let applied = try ProjectGitIndexFile.read(root: p.root, metadata: p.metadata)
        let tree = try await f.git(["rev-parse", "HEAD^{tree}"]).trimmingCharacters(in: .whitespacesAndNewlines)
        let next = try await f.git(["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit-tree", tree, "-p", p.head, "-m", "Other HEAD"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        _ = try await f.git(["update-ref", "refs/heads/sample", next])
        #expect(try ProjectGitIndexFile.read(root: p.root, metadata: p.metadata) == applied)
        await #expect(throws: ProjectProblem.self) { try await service.prepareIndexUndo(receipt) }
    }


    @Test func noncooperatingPostSwapLockSubstitutionPreservesUnknownAndDisplacedMetadata() async throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        let p = try await prepare(f, format: "sha1")
        let lock = f.url.appendingPathComponent(".git/index.lock")
        let displaced = f.parent.appendingPathComponent("preserved-original-index")
        do {
            _ = try await ProjectGitIndexFile.replace(root: p.root, metadata: p.metadata, expected: p.before, replacement: p.after) { bytes in
                if bytes == p.after {
                    try FileManager.default.moveItem(at: lock, to: displaced)
                    try Data("unrelated writer lock".utf8).write(to: lock)
                }
            }
            Issue.record("Expected an explicitly uncertain outcome; a noncooperating fixture substituted the old lock.")
        } catch {
            #expect(error.localizedDescription.contains("could not be safely verified or rolled back"))
        }
        // Do not delete or overwrite either file when another process
        // bypasses the conventional Git lock discipline. The original index
        // remains at the intentionally displaced fixture path; unknown lock
        // stays untouched and the live index is exactly the approved bytes.
        #expect(try Data(contentsOf: displaced) == p.before)
        #expect(try Data(contentsOf: lock) == Data("unrelated writer lock".utf8))
        #expect(try ProjectGitIndexFile.read(root: p.root, metadata: p.metadata) == p.after)
    }

    @Test func inPlaceMutationOfDisplacedIndexNeverClaimsExactRollback() async throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        let p = try await prepare(f, format: "sha1")
        let lock = f.url.appendingPathComponent(".git/index.lock")
        let changed = Data("noncooperating same-inode modification".utf8)
        do {
            _ = try await ProjectGitIndexFile.replace(root: p.root, metadata: p.metadata, expected: p.before, replacement: p.after) { bytes in
                if bytes == p.after {
                    var old = stat(), after = stat()
                    #expect(lstat(lock.path, &old) == 0)
                    try changed.write(to: lock)
                    #expect(lstat(lock.path, &after) == 0 && old.st_ino == after.st_ino)
                }
            }
            Issue.record("Expected an uncertain outcome, never a purported exact rollback of altered displaced bytes.")
        } catch {
            #expect(error.localizedDescription.contains("could not be safely verified or rolled back"))
        }
        #expect(try Data(contentsOf: lock) == changed)
        #expect(try ProjectGitIndexFile.read(root: p.root, metadata: p.metadata) == p.after)
    }

}
