import Darwin
import Foundation
import Testing
@testable import ChipmunkApp

struct WorkspaceArchiveTransactionTests {
    private struct Fixture {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("ChipArchiveFixture-" + UUID().uuidString)
        var directory: URL { base.appendingPathComponent("workspace") }
        var leaf: URL { directory.appendingPathComponent("state.json") }
        var lock: URL { directory.appendingPathComponent(".state.json.lock") }
        var archive: WorkspaceArchive { WorkspaceArchive(directory: directory, filename: "state.json", limit: 1024) }
        func cleanup() { try? FileManager.default.removeItem(at: base) }
        func siblings() throws -> [URL] {
            try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                .filter { $0.lastPathComponent.hasPrefix(".chipmunk-archive-") }
        }
        func write(_ data: Data, to path: URL) throws {
            try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: path)
        }
    }
    private struct FixtureFailure: Error {}

    @Test func saveStampedReturnsExactPublishedInodeNotLaterReplacement() throws {
        let f = Fixture(); defer { f.cleanup() }
        let first = try f.archive.saveStamped([1])
        #expect(first == (try WorkspaceArchiveStamp.read(directory: f.directory, filename: "state.json")))
        let replacement = try f.archive.saveStamped([2])
        #expect(replacement != first)
        #expect(replacement == (try WorkspaceArchiveStamp.read(directory: f.directory, filename: "state.json")))
        try FileManager.default.moveItem(at: f.leaf, to: f.base.appendingPathComponent("published"))
        try Data("[2]".utf8).write(to: f.leaf)
        #expect(replacement != (try WorkspaceArchiveStamp.read(directory: f.directory, filename: "state.json")))
        #expect(try WorkspaceArchive(directory: nil, filename: "state.json").saveStamped([1]) == .memory)
    }

    @Test func expectedStampBindsActualCapturedOldEntryForBothSaveAndRemove() throws {
        let f = Fixture(); defer { f.cleanup() }
        let first = try f.archive.saveStamped([1], expected: .missing)
        #expect(throws: WorkspaceArchiveFailure.self) { try f.archive.saveStamped([2], expected: .missing) }
        let second = try f.archive.saveStamped([2], expected: first)
        #expect(throws: WorkspaceArchiveFailure.self) { try f.archive.saveStamped([3], expected: first) }
        #expect(throws: WorkspaceArchiveFailure.self) { try f.archive.remove(expected: first) }
        try FileManager.default.moveItem(at: f.leaf, to: f.base.appendingPathComponent("second"))
        try Data("[2]".utf8).write(to: f.leaf)
        #expect(throws: WorkspaceArchiveFailure.self) { try f.archive.saveStamped([3], expected: second) }
        #expect(throws: WorkspaceArchiveFailure.self) { try f.archive.remove(expected: second) }
        #expect(try Data(contentsOf: f.leaf) == Data("[2]".utf8))
        let current = try WorkspaceArchiveStamp.read(directory: f.directory, filename: "state.json")
        try f.archive.remove(expected: current)
        #expect(try WorkspaceArchiveStamp.read(directory: f.directory, filename: "state.json") == .missing)
        #expect(throws: WorkspaceArchiveFailure.self) { try f.archive.remove(expected: current) }
        try f.archive.remove(expected: .missing)
    }

    @Test func rejectsAllSymlinkAncestorsWithoutReadingOrChangingExternalArchive() throws {
        let f = Fixture(); defer { f.cleanup() }
        let outside = f.base.appendingPathComponent("outside")
        let externalLeaf = outside.appendingPathComponent("nested/state.json")
        try f.write(Data("[9]".utf8), to: externalLeaf)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: externalLeaf.path)
        try FileManager.default.createSymbolicLink(at: f.directory, withDestinationURL: outside)
        let redirected = WorkspaceArchive(directory: f.directory.appendingPathComponent("nested"), filename: "state.json")
        #expect(throws: (any Error).self) { try redirected.load([Int].self) }
        #expect(throws: (any Error).self) { try redirected.save([2]) }
        #expect(throws: (any Error).self) { try redirected.remove() }
        #expect(throws: (any Error).self) { try redirected.acquireWriter() }
        #expect(throws: (any Error).self) { try WorkspaceArchiveStamp.read(directory: redirected.directory, filename: redirected.filename) }
        #expect(try Data(contentsOf: externalLeaf) == Data("[9]".utf8))
        #expect(try FileManager.default.attributesOfItem(atPath: externalLeaf.path)[.posixPermissions] as? Int == 0o644)
        #expect(!FileManager.default.fileExists(atPath: outside.appendingPathComponent("nested/.state.json.lock").path))
    }

    @Test func stableReadRejectsEvenIdenticalBytesReplacedAtSamePath() throws {
        let f = Fixture(); defer { f.cleanup() }
        try f.archive.save([1])
        let before = try WorkspaceArchiveStamp.read(directory: f.directory, filename: "state.json")
        let moved = f.base.appendingPathComponent("first-state")
        #expect(throws: WorkspaceArchiveFailure.self) {
            try f.archive.load([Int].self) { phase in
                if phase == .afterRead {
                    try FileManager.default.moveItem(at: f.leaf, to: moved)
                    try Data("[1]".utf8).write(to: f.leaf)
                }
            }
        }
        let after = try WorkspaceArchiveStamp.read(directory: f.directory, filename: "state.json")
        #expect(after != before)
        #expect(try Data(contentsOf: moved) == Data("[1]".utf8))
        #expect(try f.archive.load([Int].self) == [1])
    }

    @Test func existingArchiveSubstitutionBeforePublicationCannotOverwriteUnknownLeaf() throws {
        let f = Fixture(); defer { f.cleanup() }
        try f.archive.save([1])
        let moved = f.base.appendingPathComponent("original")
        let outside = f.base.appendingPathComponent("outside")
        try f.write(Data("[7]".utf8), to: outside)
        #expect(throws: (any Error).self) {
            try f.archive.save([2]) { phase in
                if phase == .beforePublish {
                    try FileManager.default.moveItem(at: f.leaf, to: moved)
                    try FileManager.default.createSymbolicLink(at: f.leaf, withDestinationURL: outside)
                }
            }
        }
        #expect(try Data(contentsOf: moved) == Data("[1]".utf8))
        #expect(try Data(contentsOf: outside) == Data("[7]".utf8))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: f.leaf.path) == outside.path)
        #expect(try f.siblings().isEmpty)
    }

    @Test func sameInodeStagedBytesChangedBeforePublicationAreRetainedNotCleaned() throws {
        let f = Fixture(); defer { f.cleanup() }
        try f.archive.save([1])
        let unexpected = Data("unknown private bytes".utf8)
        #expect(throws: WorkspaceArchiveFailure.self) {
            try f.archive.save([2]) { phase in
                if phase == .beforePublish {
                    let stage = try #require(try f.siblings().first)
                    let handle = try FileHandle(forWritingTo: stage)
                    defer { try? handle.close() }
                    try handle.truncate(atOffset: 0); try handle.write(contentsOf: unexpected); try handle.synchronize()
                }
            }
        }
        #expect(try f.archive.load([Int].self) == [1])
        let retained = try #require(try f.siblings().first)
        #expect(try Data(contentsOf: retained) == unexpected)
    }

    @Test func absentArchivePublicationIsExclusiveAndDoesNotOverwriteLateWriter() throws {
        let f = Fixture(); defer { f.cleanup() }
        #expect(throws: WorkspaceArchiveFailure.self) {
            try f.archive.save([2]) { phase in
                if phase == .beforePublish { try Data("[9]".utf8).write(to: f.leaf) }
            }
        }
        #expect(try Data(contentsOf: f.leaf) == Data("[9]".utf8))
        #expect(try f.siblings().isEmpty)
    }

    @Test func newArchiveLateFailureCanRestoreExactOriginalAbsence() throws {
        let f = Fixture(); defer { f.cleanup() }
        #expect(throws: FixtureFailure.self) {
            try f.archive.save([2]) { phase in if phase == .afterPublish { throw FixtureFailure() } }
        }
        #expect(!FileManager.default.fileExists(atPath: f.leaf.path))
        #expect(try f.siblings().isEmpty)
        #expect(try WorkspaceArchiveStamp.read(directory: f.directory, filename: "state.json") == .missing)
    }

    @Test func removeLateFailureRestoresExactOriginalOnlyWhileQuarantineUnchanged() throws {
        let f = Fixture(); defer { f.cleanup() }
        try f.archive.save([1])
        let original = try WorkspaceArchiveStamp.read(directory: f.directory, filename: "state.json")
        #expect(throws: FixtureFailure.self) {
            try f.archive.remove { phase in if phase == .afterRemove { throw FixtureFailure() } }
        }
        #expect(try f.archive.load([Int].self) == [1])
        #expect(try WorkspaceArchiveStamp.read(directory: f.directory, filename: "state.json") == original)
        #expect(try f.siblings().isEmpty)
    }

    @Test func postPublishFailureRollsBackOnlyExactOriginalAndCleansOwnStage() throws {
        let f = Fixture(); defer { f.cleanup() }
        try f.archive.save([1])
        let stamp = try WorkspaceArchiveStamp.read(directory: f.directory, filename: "state.json")
        #expect(throws: FixtureFailure.self) {
            try f.archive.save([2]) { phase in if phase == .afterPublish { throw FixtureFailure() } }
        }
        #expect(try f.archive.load([Int].self) == [1])
        #expect(try WorkspaceArchiveStamp.read(directory: f.directory, filename: "state.json") == stamp)
        #expect(try f.siblings().isEmpty)
        try f.archive.save([3])
        #expect(try f.archive.load([Int].self) == [3])
        #expect(try f.siblings().isEmpty)
    }

    @Test func replacedDisplacedArchiveCannotBeDeletedOrReportedAsRollback() throws {
        let f = Fixture(); defer { f.cleanup() }
        try f.archive.save([1])
        let displaced = f.base.appendingPathComponent("saved-original")
        #expect(throws: WorkspaceArchiveFailure.needsInspection) {
            try f.archive.save([2]) { phase in
                if phase == .afterPublish {
                    let stage = try #require(f.siblings().first)
                    try FileManager.default.moveItem(at: stage, to: displaced)
                    try Data("[8]".utf8).write(to: stage)
                }
            }
        }
        #expect(try Data(contentsOf: displaced) == Data("[1]".utf8))
        #expect(try Data(contentsOf: f.leaf) == Data("[2]".utf8))
        let unknown = try #require(f.siblings().first)
        #expect(try Data(contentsOf: unknown) == Data("[8]".utf8))
    }

    private func overwriteSameInode(_ url: URL, with data: Data) throws {
        let fd = open(url.path, O_RDWR | O_NOFOLLOW | O_CLOEXEC)
        try #require(fd >= 0)
        defer { close(fd) }
        var info = stat()
        try #require(fstat(fd, &info) == 0 && info.st_size == data.count)
        let count = data.withUnsafeBytes { bytes in pwrite(fd, bytes.baseAddress, bytes.count, 0) }
        try #require(count == data.count)
        let times = [info.st_atimespec, info.st_mtimespec]
        try #require(times.withUnsafeBufferPointer { futimens(fd, $0.baseAddress) } == 0)
    }

    @Test func sameInodeDisplacedByteMutationWithRestoredMtimeStillCannotBeDeleted() throws {
        let f = Fixture(); defer { f.cleanup() }
        try f.archive.save([1])
        #expect(throws: WorkspaceArchiveFailure.needsInspection) {
            try f.archive.save([2]) { phase in
                if phase == .afterPublish {
                    try overwriteSameInode(#require(f.siblings().first), with: Data("[7]".utf8))
                }
            }
        }
        #expect(try Data(contentsOf: f.leaf) == Data("[2]".utf8))
        #expect(try Data(contentsOf: #require(f.siblings().first)) == Data("[7]".utf8))
    }

    @Test func boundedRemovalAlsoRejectsSameInodeChangedQuarantinedBytes() throws {
        let f = Fixture(); defer { f.cleanup() }
        try f.archive.save([1])
        #expect(throws: WorkspaceArchiveFailure.needsInspection) {
            try f.archive.remove { phase in
                if phase == .afterRemove {
                    try overwriteSameInode(#require(f.siblings().first), with: Data("[6]".utf8))
                }
            }
        }
        #expect(!FileManager.default.fileExists(atPath: f.leaf.path))
        #expect(try Data(contentsOf: #require(f.siblings().first)) == Data("[6]".utf8))
    }

    @Test func changedDestinationAfterSwapRetainsOldMetadataAndUnknownLeaf() throws {
        let f = Fixture(); defer { f.cleanup() }
        try f.archive.save([1])
        let published = f.base.appendingPathComponent("published")
        #expect(throws: WorkspaceArchiveFailure.needsInspection) {
            try f.archive.save([2]) { phase in
                if phase == .afterPublish {
                    try FileManager.default.moveItem(at: f.leaf, to: published)
                    try Data("[9]".utf8).write(to: f.leaf)
                }
            }
        }
        #expect(try Data(contentsOf: published) == Data("[2]".utf8))
        #expect(try Data(contentsOf: f.leaf) == Data("[9]".utf8))
        #expect(try Data(contentsOf: #require(f.siblings().first)) == Data("[1]".utf8))
    }

    @Test func verifiesRollbackItselfAndRefusesFalseExactReceipt() throws {
        let f = Fixture(); defer { f.cleanup() }
        try f.archive.save([1])
        let restored = f.base.appendingPathComponent("restored")
        #expect(throws: WorkspaceArchiveFailure.needsInspection) {
            try f.archive.save([2]) { phase in
                if phase == .afterPublish { throw FixtureFailure() }
                if phase == .afterRollback {
                    try FileManager.default.moveItem(at: f.leaf, to: restored)
                    try Data("[7]".utf8).write(to: f.leaf)
                }
            }
        }
        #expect(try Data(contentsOf: restored) == Data("[1]".utf8))
        #expect(try Data(contentsOf: f.leaf) == Data("[7]".utf8))
        #expect(try Data(contentsOf: #require(f.siblings().first)) == Data("[2]".utf8))
    }

    @Test func lateDisplacedSubstitutionBeforeCleanupCannotDeleteUnknownSibling() throws {
        let f = Fixture(); defer { f.cleanup() }
        try f.archive.save([1])
        let saved = f.base.appendingPathComponent("saved")
        #expect(throws: WorkspaceArchiveFailure.needsInspection) {
            try f.archive.save([2]) { phase in
                if phase == .beforeCleanup {
                    let stage = try #require(f.siblings().first)
                    try FileManager.default.moveItem(at: stage, to: saved)
                    try Data("[6]".utf8).write(to: stage)
                }
            }
        }
        #expect(try Data(contentsOf: saved) == Data("[1]".utf8))
        #expect(try Data(contentsOf: f.leaf) == Data("[2]".utf8))
        #expect(try Data(contentsOf: #require(f.siblings().first)) == Data("[6]".utf8))
    }

    @Test func removeQuarantineNeverDeletesChangedLeafAndAllowsOversizedReset() throws {
        let f = Fixture(); defer { f.cleanup() }
        try f.archive.save([1])
        let original = f.base.appendingPathComponent("original")
        #expect(throws: WorkspaceArchiveFailure.self) {
            try f.archive.remove { phase in
                if phase == .beforeRemove {
                    try FileManager.default.moveItem(at: f.leaf, to: original)
                    try Data("[8]".utf8).write(to: f.leaf)
                }
            }
        }
        #expect(try Data(contentsOf: original) == Data("[1]".utf8))
        #expect(try Data(contentsOf: f.leaf) == Data("[8]".utf8))
        #expect(try f.siblings().isEmpty)
        #expect(throws: WorkspaceArchiveFailure.needsInspection) {
            try f.archive.remove { phase in
                if phase == .afterRemove { try Data("[9]".utf8).write(to: f.leaf) }
            }
        }
        #expect(try Data(contentsOf: f.leaf) == Data("[9]".utf8))
        #expect(try Data(contentsOf: #require(f.siblings().first)) == Data("[8]".utf8))
        try Data(repeating: 120, count: 2048).write(to: f.leaf)
        #expect(throws: (any Error).self) { try f.archive.load([Int].self) }
        try f.archive.remove()
        #expect(!FileManager.default.fileExists(atPath: f.leaf.path))
        #expect(try f.siblings().count == 1) // uncertain quarantined [8] retained
    }

    @Test func separateInstancesCanReadButCannotBorrowOwnersWriterAndLockReplacementFails() throws {
        let f = Fixture(); defer { f.cleanup() }
        let archive = f.archive
        let first = try archive.acquireWriter()
        defer { WorkspaceArchiveStamp.releaseWriter(first) }
        #expect(throws: (any Error).self) { try archive.acquireWriter() }
        let copy = archive // Same capability; a value copy can finish its transaction.
        try copy.save([1])
        let other = f.archive // New instance for identical directory/filename.
        #expect(try other.load([Int].self) == [1])
        #expect(throws: (any Error).self) { try other.save([9]) }
        #expect(throws: (any Error).self) { try other.remove() }
        #expect(try archive.load([Int].self) == [1])
        let moved = f.base.appendingPathComponent("old-lock")
        try FileManager.default.moveItem(at: f.lock, to: moved)
        try f.write(Data("other fixture lock".utf8), to: f.lock)
        #expect(throws: WorkspaceArchiveFailure.writerChanged) { try archive.save([2]) }
        #expect(throws: WorkspaceArchiveFailure.writerChanged) { try archive.load([Int].self) }
        #expect(throws: WorkspaceArchiveFailure.writerChanged) { try archive.acquireWriter() }
        #expect(throws: WorkspaceArchiveFailure.writerChanged) { try WorkspaceArchiveStamp.read(directory: f.directory, filename: "state.json") }
        #expect(try Data(contentsOf: f.leaf) == Data("[1]".utf8))
        #expect(try Data(contentsOf: f.lock) == Data("other fixture lock".utf8))
        #expect(FileManager.default.fileExists(atPath: moved.path))
    }

    @Test func heldDirectoryCannotBeSilentlyRecreatedOrChangedToNewIdentity() throws {
        let f = Fixture(); defer { f.cleanup() }
        let archive = f.archive
        let first = try archive.acquireWriter()
        defer { WorkspaceArchiveStamp.releaseWriter(first) }
        try archive.save([1])
        let moved = f.base.appendingPathComponent("displaced-directory")
        try FileManager.default.moveItem(at: f.directory, to: moved)
        #expect(throws: WorkspaceArchiveFailure.writerChanged) { try archive.save([2]) }
        #expect(!FileManager.default.fileExists(atPath: f.directory.path))
        #expect(throws: WorkspaceArchiveFailure.writerChanged) { try WorkspaceArchiveStamp.read(directory: f.directory, filename: "state.json") }
        try f.write(Data("[5]".utf8), to: f.leaf)
        #expect(throws: WorkspaceArchiveFailure.writerChanged) { try archive.save([2]) }
        #expect(try Data(contentsOf: f.leaf) == Data("[5]".utf8))
        #expect(try Data(contentsOf: moved.appendingPathComponent("state.json")) == Data("[1]".utf8))
    }

    @Test func formerlyUnleasedMutationsTakeTransientLockAndResetLeavesNoData() throws {
        let f = Fixture(); defer { f.cleanup() }
        try f.archive.remove()
        #expect(!FileManager.default.fileExists(atPath: f.directory.path))
        try f.archive.save([1])
        #expect(try Data(contentsOf: f.lock).isEmpty)
        let otherFD = open(f.lock.path, O_RDWR | O_CLOEXEC | O_NOFOLLOW)
        #expect(otherFD >= 0)
        defer { close(otherFD) }
        #expect(flock(otherFD, LOCK_EX | LOCK_NB) == 0)
        #expect(throws: (any Error).self) { try f.archive.save([2]) }
        #expect(throws: (any Error).self) { try f.archive.remove() }
        #expect(try Data(contentsOf: f.leaf) == Data("[1]".utf8))
        #expect(flock(otherFD, LOCK_UN) == 0)
        try f.archive.save([3])
        #expect(try f.archive.load([Int].self) == [3])
        try f.archive.remove()
        #expect(!FileManager.default.fileExists(atPath: f.leaf.path))
        #expect(try Data(contentsOf: f.lock).isEmpty)
        #expect(try f.siblings().isEmpty)
        let lease = try f.archive.acquireWriter()
        WorkspaceArchiveStamp.releaseWriter(lease)
    }

    @Test func reentrantMutationUsingSameLongLivedLeaseIsRefusedButOwnerCanFinish() throws {
        let f = Fixture(); defer { f.cleanup() }
        let archive = f.archive
        let lease = try archive.acquireWriter()
        defer { WorkspaceArchiveStamp.releaseWriter(lease) }
        try archive.save([1])
        try archive.save([2]) { phase in
            if phase == .beforePublish {
                #expect(throws: (any Error).self) { try archive.save([9]) }
                #expect(throws: (any Error).self) { try archive.remove() }
            }
            if phase == .afterPublish {
                let other = f.archive
                #expect(throws: (any Error).self) { try other.load([Int].self) }
                #expect(throws: (any Error).self) { try WorkspaceArchiveStamp.read(directory: f.directory, filename: "state.json") }
            }
        }
        #expect(try archive.load([Int].self) == [2])
        #expect(try f.siblings().isEmpty)
    }

    @Test func releasingExactWriterDuringExchangeCannotCompleteUnderNoOrDifferentLease() throws {
        let f = Fixture(); defer { f.cleanup() }
        let archive = f.archive
        let lease = try archive.acquireWriter()
        try archive.save([1])
        #expect(throws: WorkspaceArchiveFailure.needsInspection) {
            try archive.save([2]) { phase in
                if phase == .afterPublish {
                    WorkspaceArchiveStamp.releaseWriter(lease)
                    do {
                        let unexpected = try archive.acquireWriter()
                        WorkspaceArchiveStamp.releaseWriter(unexpected)
                        Issue.record("Unexpected replacement writer while a mutation held the original lease token")
                    } catch let failure as WorkspaceArchiveFailure {
                        #expect(failure == .writerChanged)
                    } catch { Issue.record("Unexpected writer refusal: \(error)") }
                }
            }
        }
        // Both exact exchanged entries remain for inspection; the operation
        // did not silently finish after its writer capability was released.
        #expect(try Data(contentsOf: f.leaf) == Data("[2]".utf8))
        #expect(try Data(contentsOf: #require(f.siblings().first)) == Data("[1]".utf8))
        let reopened = try archive.acquireWriter()
        WorkspaceArchiveStamp.releaseWriter(reopened)
    }

    @Test func nonemptyKnownLockIsNeverTreatedAsAnOwnedWriterCapability() throws {
        let f = Fixture(); defer { f.cleanup() }
        try f.archive.save([1])
        try Data("unexpected lock contents".utf8).write(to: f.lock)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: f.lock.path)
        #expect(throws: (any Error).self) { try f.archive.acquireWriter() }
        #expect(throws: (any Error).self) { try f.archive.save([2]) }
        #expect(throws: (any Error).self) { try f.archive.remove() }
        #expect(try Data(contentsOf: f.lock) == Data("unexpected lock contents".utf8))
        #expect(try FileManager.default.attributesOfItem(atPath: f.lock.path)[.posixPermissions] as? Int == 0o644)
        #expect(try f.archive.load([Int].self) == [1])
    }

    @Test func lockSubstitutionDuringAcquireFailsAndDoesNotFollowSymlink() throws {
        let f = Fixture(); defer { f.cleanup() }
        let outside = f.base.appendingPathComponent("outside")
        try f.write(Data("keep".utf8), to: outside)
        let moved = f.base.appendingPathComponent("first-lock")
        #expect(throws: WorkspaceArchiveFailure.writerChanged) {
            try f.archive.acquireWriter { phase in
                if phase == .afterLock {
                    try FileManager.default.moveItem(at: f.lock, to: moved)
                    try FileManager.default.createSymbolicLink(at: f.lock, withDestinationURL: outside)
                }
            }
        }
        #expect(try Data(contentsOf: outside) == Data("keep".utf8))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: f.lock.path) == outside.path)
        #expect(throws: (any Error).self) { try f.archive.acquireWriter() }
        try FileManager.default.removeItem(at: f.lock)
        let fresh = try f.archive.acquireWriter()
        WorkspaceArchiveStamp.releaseWriter(fresh)
        let repeated = try f.archive.acquireWriter()
        WorkspaceArchiveStamp.releaseWriter(repeated)
    }
}
