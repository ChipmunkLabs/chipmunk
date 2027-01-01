import Darwin
import Foundation
import Testing
@testable import ChipmunkApp

struct ProjectEditTransactionTests {
    private func setup(_ fixture: ScratchProject, path: String = "file.txt") throws -> (ProjectFolderScope, ProjectEdit) {
        try fixture.write(path, "original bytes\n")
        let root = try ProjectFolderScope(fixture.url)
        let file = try root.read(path)
        return (root, try ProjectEdit(file: file, replacement: "replacement bytes\n"))
    }

    private func sibling(_ fixture: ScratchProject, _ name: String, parent: String? = nil) -> URL {
        let directory = parent.map { fixture.url.appendingPathComponent($0) } ?? fixture.url
        return directory.appendingPathComponent(name)
    }

    private func contents(_ url: URL) throws -> Data { try Data(contentsOf: url) }

    @Test func exactReplacementPreservesModeAndReturnsVerifiedNewVersion() throws {
        let f = ScratchProject(); defer { f.cleanup() }
        try f.write("tool.sh", "echo old\n")
        let path = f.url.appendingPathComponent("tool.sh")
        #expect(chmod(path.path, 0o750) == 0)
        let root = try ProjectFolderScope(f.url)
        let original = try root.read("tool.sh")
        let edit = try ProjectEdit(file: original, replacement: "echo new\n")
        let result = try root.replace(edit)
        #expect(result.text == "echo new\n" && result.mode == original.mode && result.inode != original.inode)
        #expect(result.modifiedSeconds != original.modifiedSeconds || result.modifiedNanos != original.modifiedNanos)
        #expect(try root.read("tool.sh").sameVersion(as: result))
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.url.path) == ["tool.sh"])
    }

    @Test func preSwapSourceSubstitutionRefusesAndNeverTouchesLinkedTarget() throws {
        let f = ScratchProject(); defer { f.cleanup() }
        let (root, edit) = try setup(f)
        let path = f.url.appendingPathComponent("file.txt")
        let preserved = f.url.appendingPathComponent("preserved.txt")
        let target = f.url.appendingPathComponent("sentinel.txt")
        try f.write("sentinel.txt", "unrelated target\n")
        #expect(throws: ProjectProblem.self) {
            try root.replace(edit, checkpoint: { phase, _ in
                if case .beforeSwap = phase {
                    try FileManager.default.moveItem(at: path, to: preserved)
                    try FileManager.default.createSymbolicLink(at: path, withDestinationURL: target)
                }
            })
        }
        #expect(try contents(preserved) == Data("original bytes\n".utf8))
        #expect(try contents(target) == Data("unrelated target\n".utf8))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: path.path) == target.path)
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.url.path).allSatisfy { !$0.hasPrefix(".chipmunk-") })
    }

    @Test func sameInodeDisplacedMutationIsNeverSwappedBackOrDiscarded() throws {
        let f = ScratchProject(); defer { f.cleanup() }
        let (root, edit) = try setup(f)
        var name: String?
        let changed = Data("competing write to displaced original\n".utf8)
        do {
            _ = try root.replace(edit, checkpoint: { phase, temporary in
                if case .afterSwap = phase {
                    name = temporary
                    let old = sibling(f, temporary)
                    var before = stat(), after = stat()
                    #expect(lstat(old.path, &before) == 0)
                    try changed.write(to: old)
                    #expect(lstat(old.path, &after) == 0 && before.st_ino == after.st_ino)
                }
            })
            Issue.record("Expected needsInspection, not a falsely verified rollback.")
        } catch let error as ProjectEditTransactionError {
            #expect(error.localizedDescription.contains("sibling") && error.localizedDescription.contains("exact rollback could not be verified"))
        } catch { Issue.record("Unexpected rollback claim: \(error)") }
        let retained = try #require(name)
        #expect(try contents(sibling(f, retained)) == changed)
        #expect(try root.read("file.txt").text == "replacement bytes\n")
    }

    @Test func substitutedDisplacedSiblingAndMovedOriginalRemainUntouched() throws {
        let f = ScratchProject(); defer { f.cleanup() }
        let (root, edit) = try setup(f)
        var name: String?
        let moved = f.url.appendingPathComponent("preserved-original.txt")
        try f.write("sentinel.txt", "unrelated target\n")
        let sentinel = f.url.appendingPathComponent("sentinel.txt")
        #expect(throws: ProjectEditTransactionError.self) {
            try root.replace(edit, checkpoint: { phase, temporary in
                if case .afterSwap = phase {
                    name = temporary
                    let old = sibling(f, temporary)
                    try FileManager.default.moveItem(at: old, to: moved)
                    try FileManager.default.createSymbolicLink(at: old, withDestinationURL: sentinel)
                }
            })
        }
        let retained = try #require(name)
        #expect(try contents(moved) == Data("original bytes\n".utf8))
        #expect(try contents(sentinel) == Data("unrelated target\n".utf8))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: sibling(f, retained).path) == sentinel.path)
        #expect(try root.read("file.txt").text == "replacement bytes\n")
    }

    @Test func interruptedSwapWithBothExactVersionsRollsBackOriginalInodeAndBytes() throws {
        let f = ScratchProject(); defer { f.cleanup() }
        let (root, edit) = try setup(f)
        var synchronized: [ProjectEditSyncPoint] = []
        #expect(throws: ProjectProblem.self) {
            try root.replace(edit, checkpoint: { phase, _ in
                if case .afterSwap = phase { throw ProjectProblem("fixture cancellation") }
            }, synchronizeParent: { point, descriptor in synchronized.append(point); return fsync(descriptor) == 0 })
        }
        #expect(try root.read("file.txt").sameVersion(as: edit.file))
        #expect(synchronized.count == 2)
        if let first = synchronized.first, case .rolledBack = first {} else { Issue.record("Rollback directory durability was not verified.") }
        if let last = synchronized.last, case .cleanedUp = last {} else { Issue.record("Rollback sibling cleanup durability was not verified.") }
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.url.path) == ["file.txt"])
    }

    @Test func competingLiveCandidateWriteIsNotOverwrittenDuringRollback() throws {
        let f = ScratchProject(); defer { f.cleanup() }
        let (root, edit) = try setup(f)
        var name: String?
        let manual = Data("manual edit after exchange\n".utf8)
        #expect(throws: ProjectEditTransactionError.self) {
            try root.replace(edit, checkpoint: { phase, temporary in
                if case .beforeCleanup = phase {
                    name = temporary
                    try manual.write(to: f.url.appendingPathComponent("file.txt"))
                }
            })
        }
        #expect(try contents(f.url.appendingPathComponent("file.txt")) == manual)
        #expect(try contents(sibling(f, try #require(name))) == Data("original bytes\n".utf8))
    }

    @Test func movedParentAfterExchangePreservesBothVersionsAndNeverTouchesReplacementDirectory() throws {
        let f = ScratchProject(); defer { f.cleanup() }
        let (root, edit) = try setup(f, path: "nested/file.txt")
        var oldSibling: String?
        let moved = f.url.appendingPathComponent("moved")
        #expect(throws: ProjectEditTransactionError.self) {
            try root.replace(edit, checkpoint: { phase, temporary in
                if case .afterSwap = phase {
                    oldSibling = temporary
                    try FileManager.default.moveItem(at: f.url.appendingPathComponent("nested"), to: moved)
                    try f.write("nested/file.txt", "unrelated replacement parent\n")
                }
            })
        }
        #expect(try root.read("nested/file.txt").text == "unrelated replacement parent\n")
        #expect(try contents(moved.appendingPathComponent("file.txt")) == Data("replacement bytes\n".utf8))
        #expect(try contents(moved.appendingPathComponent(try #require(oldSibling))) == Data("original bytes\n".utf8))
    }

    @Test func preSwapTemporarySubstitutionIsNotDeleted() throws {
        let f = ScratchProject(); defer { f.cleanup() }
        let (root, edit) = try setup(f)
        var name: String?
        let retained = f.url.appendingPathComponent("preserved-candidate.txt")
        try f.write("sentinel.txt", "unrelated target\n")
        let sentinel = f.url.appendingPathComponent("sentinel.txt")
        #expect(throws: ProjectEditTransactionError.self) {
            try root.replace(edit, checkpoint: { phase, temporary in
                if case .beforeSwap = phase {
                    name = temporary
                    let candidate = sibling(f, temporary)
                    try FileManager.default.moveItem(at: candidate, to: retained)
                    try FileManager.default.createSymbolicLink(at: candidate, withDestinationURL: sentinel)
                }
            })
        }
        #expect(try root.read("file.txt").sameVersion(as: edit.file))
        #expect(try contents(retained) == Data("replacement bytes\n".utf8))
        #expect(try contents(sentinel) == Data("unrelated target\n".utf8))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: sibling(f, try #require(name)).path) == sentinel.path)
    }

    @Test func rollbackCleanupSyncFailureReportsRestoredButUncertainSiblingCleanup() throws {
        let f = ScratchProject(); defer { f.cleanup() }
        let (root, edit) = try setup(f)
        do {
            _ = try root.replace(edit, checkpoint: { phase, _ in
                if case .afterSwap = phase { throw ProjectProblem("fixture interruption") }
            }, synchronizeParent: { point, fd in
                if case .cleanedUp = point { return false }
                return fsync(fd) == 0
            })
            Issue.record("Rollback cleanup synchronization failure must not be silently swallowed.")
        } catch let error as ProjectEditTransactionError {
            #expect(error.localizedDescription.contains("original was durably restored") &&
                    error.localizedDescription.contains("sibling may already have been removed"))
        } catch { Issue.record("Expected explicit rollback cleanup uncertainty: \(error)") }
        #expect(try root.read("file.txt").sameVersion(as: edit.file))
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.url.path) == ["file.txt"])
    }

    @Test func parentSyncFailureRollsBackOrReportsUncertainCleanupWithoutFalseSuccess() throws {
        let f = ScratchProject(), g = ScratchProject(), h = ScratchProject()
        defer { f.cleanup(); g.cleanup(); h.cleanup() }
        let (root, edit) = try setup(f)
        #expect(throws: ProjectProblem.self) {
            try root.replace(edit, synchronizeParent: { point, fd in
                if case .swapped = point { return false }
                return fsync(fd) == 0
            })
        }
        #expect(try root.read("file.txt").sameVersion(as: edit.file))
        let (second, next) = try setup(g)
        var secondSibling: String?
        #expect(throws: ProjectEditTransactionError.self) {
            try second.replace(next, checkpoint: { phase, temporary in
                if case .afterSwap = phase { secondSibling = temporary; throw ProjectProblem("fixture interruption") }
            }, synchronizeParent: { point, fd in
                if case .rolledBack = point { return false }
                return fsync(fd) == 0
            })
        }
        #expect(try second.read("file.txt").sameVersion(as: next.file))
        #expect(try contents(sibling(g, try #require(secondSibling))) == Data("replacement bytes\n".utf8))
        let (third, thirdEdit) = try setup(h)
        do {
            _ = try third.replace(thirdEdit, synchronizeParent: { point, fd in
                if case .cleanedUp = point { return false }
                return fsync(fd) == 0
            })
            Issue.record("Cleanup sync failure must not be called fully verified.")
        } catch let error as ProjectEditTransactionError {
            #expect(error.localizedDescription.contains("sibling may already have been removed"))
        } catch { Issue.record("Expected explicit uncertain cleanup: \(error)") }
        #expect(try third.read("file.txt").text == "replacement bytes\n")
        #expect(try FileManager.default.contentsOfDirectory(atPath: h.url.path) == ["file.txt"])
    }
}
