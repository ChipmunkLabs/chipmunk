import Darwin
import Foundation
import CryptoKit

/// Normal session JSON is published only through descriptor-relative
/// exclusive creation or a checked atomic exchange. The previous inode
/// remains named until the new payload is verified and synchronized.
enum SessionRecordTransaction {
    enum Phase: Sendable { case beforePublish, afterPublish, beforeRollback, afterRollback, beforeCleanup, beforeRemove, afterRemove }
    typealias Permission = (Int32, String, Int) throws -> Void
    typealias Checkpoint = (Phase) throws -> Void
    private static let limit = SessionRecordFilesystem.limit

    // ACL verification is qualified on the Mac's app-private storage. The
    // shared iOS store keeps its established POSIX permission behavior;
    // phone encryption/Data Protection is managed by its own cache policy.
    private static func enforceNewStagePrivacy(_ fd: Int32) throws {
        #if os(macOS)
        try PrivateDescriptorACL.enforceOwnerOnly(fd, mode: 0o600)
        #endif
    }
    private static func verifyNewStagePrivacy(_ fd: Int32) throws {
        #if os(macOS)
        try PrivateDescriptorACL.verifyOwnerOnly(fd, mode: 0o600)
        #endif
    }

    static func write(directory dir: SessionRecordDirectory, originalURL: URL, name: String,
                      bytes: Data, requireNew: Bool, expected: SessionRecordFingerprint? = nil,
                      source: (name: String, fingerprint: SessionRecordFingerprint)? = nil,
                      permission: Permission, checkpoint: Checkpoint? = nil,
                      beforeCommit: (() throws -> Void)? = nil) throws -> SessionRecordFingerprint {
        _ = try SessionRecordFilesystem.name(name)
        guard bytes.count <= limit else { throw CocoaError(.fileWriteOutOfSpace) }
        return try dir.withWriter {
            let previous = try dir.fingerprint(name, limit: limit)
            if requireNew && previous != nil { throw SessionRecordFailure.changed }
            if let expected, previous != expected { throw SessionRecordFailure.changed }
            func verifySource() throws {
                if let source {
                    _ = try SessionRecordFilesystem.name(source.name)
                    guard source.name.utf8.elementsEqual(name.utf8) == false,
                          try dir.fingerprint(source.name, limit: limit) == source.fingerprint else { throw SessionRecordFailure.changed }
                }
            }
            try verifySource()
            let id = String(name.dropLast(5))
            // The original store reserved id.tmp for torn writes. Do not
            // follow or overwrite a blocked legacy slot; clean only an
            // exact previously observed regular owned sibling after commit.
            let legacyName = id + ".tmp"
            let legacy = try dir.fingerprint(legacyName, limit: limit)
            func cleanLegacy() {
                guard let legacy else { return }
                do {
                    try dir.ensureNamed()
                    guard try dir.fingerprint(legacyName, limit: limit) == legacy,
                          unlinkat(dir.fd, legacyName, 0) == 0 else { return }
                    try dir.sync()
                } catch { /* Published record is verified; unknown recovery sibling is preserved. */ }
            }
            let descriptive = ".\(id).rollback-\(UUID().uuidString).tmp"
            let stage = descriptive.utf8.count <= 255 ? descriptive : ".session-record-\(UUID().uuidString).tmp"
            let fd = openat(dir.fd, stage, O_CREAT | O_EXCL | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw SessionRecordFilesystem.error() }
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? file.close() }
            var initial = stat()
            guard fstat(fd, &initial) == 0, SessionRecordEntryInfo(initial).regularOwned else { throw SessionRecordFailure.unsafeEntry }
            let own = SessionRecordEntryInfo(initial).identity
            var retainStage = false
            defer { if !retainStage { try? cleanupOwn(stage, identity: own, approved: bytes, directory: dir) } }
            // Newly allocated app-private staging record only. The existing
            // active session and its established permissions are untouched.
            try enforceNewStagePrivacy(fd)
            try file.write(contentsOf: bytes)
            var stagedInfo = stat()
            guard fstat(fd, &stagedInfo) == 0, try dir.named(stage) == SessionRecordEntryInfo(stagedInfo),
                  SessionRecordIdentity(stagedInfo) == own else { throw SessionRecordFailure.changed }
            try dir.ensureNamed()
            try permission(fd, stage, 0o600)
            guard fsync(fd) == 0,
                  let staged = try dir.fingerprint(stage, limit: limit), staged.info.identity == own,
                  staged.info.mode & 0o7777 == 0o600, staged.digest == Data(SHA256.hash(data: bytes)) else {
                throw SessionRecordFailure.changed
            }
            try verifyNewStagePrivacy(fd)
            try checkpoint?(.beforePublish)
            try dir.ensureNamed()
            try verifyNewStagePrivacy(fd)
            guard try dir.fingerprint(name, limit: limit) == previous,
                  try dir.fingerprint(stage, limit: limit) == staged,
                  try dir.fingerprint(legacyName, limit: limit) == legacy else { throw SessionRecordFailure.changed }
            try verifySource()
            try beforeCommit?()
            if let previous {
                guard renameatx_np(dir.fd, stage, dir.fd, name, UInt32(RENAME_SWAP)) == 0 else { throw SessionRecordFilesystem.error() }
                retainStage = true
                do {
                    try checkpoint?(.afterPublish)
                    try verify(dir, name: name, stage: stage, previous: previous, staged: staged)
                    // Tests can reproduce a late permission failure; production
                    // only touches the descriptor of our still-named inode.
                    try confirmPermission(dir, name: name, expected: staged, permission: permission)
                    try verify(dir, name: name, stage: stage, previous: previous, staged: staged)
                    try dir.sync()
                    try verify(dir, name: name, stage: stage, previous: previous, staged: staged)
                } catch let failure {
                    do {
                        try checkpoint?(.beforeRollback)
                        try verify(dir, name: name, stage: stage, previous: previous, staged: staged)
                        guard renameatx_np(dir.fd, stage, dir.fd, name, UInt32(RENAME_SWAP)) == 0 else { throw SessionRecordFilesystem.error() }
                        try checkpoint?(.afterRollback)
                        try verify(dir, name: name, stage: stage, previous: staged, staged: previous)
                        try dir.sync()
                        try verify(dir, name: name, stage: stage, previous: staged, staged: previous)
                        retainStage = false
                    } catch let rollbackError {
                        let previousRetained = (try? dir.fingerprint(stage, limit: limit))?.sameAfterRename(as: previous) == true
                        let previousNote = previousRetained ? "previous copy retained at \(originalURL.deletingLastPathComponent().appendingPathComponent(stage).path)" : "previous copy could not be verified; inspect the active record and recovery siblings"
                        throw SessionStoreError.writeOutcomeUncertain("\(originalURL.path): \(failure.localizedDescription); rollback failed: \(rollbackError.localizedDescription); \(previousNote)")
                    }
                    throw failure
                }
                do {
                    try checkpoint?(.beforeCleanup)
                    try verify(dir, name: name, stage: stage, previous: previous, staged: staged)
                    guard unlinkat(dir.fd, stage, 0) == 0 else { throw SessionRecordFilesystem.error() }
                    try dir.sync()
                    guard try dir.named(stage) == nil,
                          let published = try dir.fingerprint(name, limit: limit), published.sameAfterRename(as: staged) else { throw SessionRecordFailure.needsInspection }
                    cleanLegacy()
                    guard let final = try dir.fingerprint(name, limit: limit), final.sameAfterRename(as: published) else { throw SessionRecordFailure.needsInspection }
                    try verifyNewStagePrivacy(fd)
                    return final
                } catch { throw SessionStoreError.writeOutcomeUncertain("\(originalURL.path): the committed record or displaced recovery entry changed during finalization; inspect recovery siblings.") }
            } else {
                guard renameatx_np(dir.fd, stage, dir.fd, name, UInt32(RENAME_EXCL)) == 0 else { throw SessionRecordFilesystem.error() }
                retainStage = true
                do {
                    try checkpoint?(.afterPublish)
                    try verifyNew(dir, name: name, stage: stage, staged: staged)
                    try confirmPermission(dir, name: name, expected: staged, permission: permission)
                    try verifyNew(dir, name: name, stage: stage, staged: staged)
                    try dir.sync()
                    try verifyNew(dir, name: name, stage: stage, staged: staged)
                    guard let published = try dir.fingerprint(name, limit: limit), published.sameAfterRename(as: staged) else { throw SessionRecordFailure.needsInspection }
                    cleanLegacy()
                    guard let final = try dir.fingerprint(name, limit: limit), final.sameAfterRename(as: published) else { throw SessionRecordFailure.needsInspection }
                    try verifyNewStagePrivacy(fd)
                    return final
                } catch let failure {
                    do {
                        try checkpoint?(.beforeRollback)
                        try verifyNew(dir, name: name, stage: stage, staged: staged)
                        guard renameatx_np(dir.fd, name, dir.fd, stage, UInt32(RENAME_EXCL)) == 0 else { throw SessionRecordFilesystem.error() }
                        try checkpoint?(.afterRollback)
                        try dir.ensureNamed()
                        guard try dir.named(name) == nil,
                              let restored = try dir.fingerprint(stage, limit: limit), restored.sameAfterRename(as: staged) else { throw SessionRecordFailure.needsInspection }
                        try dir.sync()
                        guard try dir.named(name) == nil,
                              let restored = try dir.fingerprint(stage, limit: limit), restored.sameAfterRename(as: staged) else { throw SessionRecordFailure.needsInspection }
                        retainStage = false
                    } catch let rollbackError {
                        throw SessionStoreError.writeOutcomeUncertain("\(originalURL.path): \(failure.localizedDescription); rollback failed: \(rollbackError.localizedDescription); no previous copy existed")
                    }
                    throw failure
                }
            }
        }
    }

    private struct Removal: Equatable {
        let info: SessionRecordEntryInfo
        let digest: Data?
        func sameAfterRename(as other: Removal) -> Bool {
            info.sameAfterRename(as: other.info) && digest == other.digest
        }
    }
    private static func removal(_ dir: SessionRecordDirectory, name: String) throws -> Removal? {
        guard let info = try dir.entryInfo(name) else { return nil }
        if info.size > limit { return Removal(info: info, digest: nil) }
        guard let exact = try dir.fingerprint(name, limit: limit), exact.info == info else { throw SessionRecordFailure.changed }
        return Removal(info: info, digest: exact.digest)
    }

    /// Explicit delete can remove an oversized corrupt record without
    /// reading unbounded bytes, but cannot follow links or delete a folder.
    /// Quarantine the exact inode first, then confirm the active name is
    /// absent and the isolated entry remains the expected one.
    static func remove(directory dir: SessionRecordDirectory, originalURL: URL, name: String,
                       expected: SessionRecordFingerprint? = nil, checkpoint: Checkpoint? = nil) throws -> Bool {
        _ = try SessionRecordFilesystem.name(name)
        return try dir.withWriter {
            guard let previous = try removal(dir, name: name) else { return false }
            if let expected, (previous.info != expected.info || previous.digest != expected.digest) { throw SessionRecordFailure.changed }
            let id = String(name.dropLast(name.hasSuffix(".json") ? 5 : 4))
            let descriptive = ".\(id).rollback-\(UUID().uuidString).tmp"
            let directID = !id.isEmpty && id.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
            let stage = directID && descriptive.utf8.count <= 255 ? descriptive : ".session-record-\(UUID().uuidString).tmp"
            try checkpoint?(.beforeRemove)
            try dir.ensureNamed()
            guard try removal(dir, name: name) == previous, try dir.named(stage) == nil else { throw SessionRecordFailure.changed }
            guard renameatx_np(dir.fd, name, dir.fd, stage, UInt32(RENAME_EXCL)) == 0 else { throw SessionRecordFilesystem.error() }
            func verifyRemoved() throws {
                try dir.ensureNamed()
                guard try dir.named(name) == nil, let isolated = try removal(dir, name: stage), isolated.sameAfterRename(as: previous) else { throw SessionRecordFailure.changed }
            }
            do {
                try checkpoint?(.afterRemove)
                try verifyRemoved(); try dir.sync(); try verifyRemoved()
            } catch let failure {
                do {
                    try checkpoint?(.beforeRollback)
                    try verifyRemoved()
                    guard renameatx_np(dir.fd, stage, dir.fd, name, UInt32(RENAME_EXCL)) == 0 else { throw SessionRecordFilesystem.error() }
                    try checkpoint?(.afterRollback)
                    guard try dir.named(stage) == nil, let restored = try removal(dir, name: name), restored.sameAfterRename(as: previous) else { throw SessionRecordFailure.needsInspection }
                    try dir.sync()
                    guard try dir.named(stage) == nil, let restored = try removal(dir, name: name), restored.sameAfterRename(as: previous) else { throw SessionRecordFailure.needsInspection }
                } catch { throw SessionStoreError.writeOutcomeUncertain("\(originalURL.path): delete rollback failed; recovery siblings were retained when available.") }
                throw failure
            }
            do {
                try checkpoint?(.beforeCleanup)
                try verifyRemoved()
                guard unlinkat(dir.fd, stage, 0) == 0 else { throw SessionRecordFilesystem.error() }
                try dir.sync()
                guard try dir.named(name) == nil, try dir.named(stage) == nil else { throw SessionRecordFailure.needsInspection }
            } catch { throw SessionStoreError.writeOutcomeUncertain("\(originalURL.path): delete could not be safely finalized; inspect recovery siblings.") }
            return true
        }
    }

    private static func confirmPermission(_ dir: SessionRecordDirectory, name: String,
                                          expected: SessionRecordFingerprint, permission: Permission) throws {
        guard let before = try dir.fingerprint(name, limit: limit), before.sameAfterRename(as: expected) else { throw SessionRecordFailure.changed }
        let fd = openat(dir.fd, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw SessionRecordFailure.changed }
        defer { close(fd) }
        var opened = stat()
        guard fstat(fd, &opened) == 0, SessionRecordEntryInfo(opened) == before.info,
              try dir.named(name) == before.info else { throw SessionRecordFailure.changed }
        try dir.ensureNamed()
        try permission(fd, name, 0o600)
        guard fstat(fd, &opened) == 0, SessionRecordEntryInfo(opened).sameAfterRename(as: expected.info),
              fsync(fd) == 0 else { throw SessionRecordFailure.changed }
    }

    private static func verify(_ dir: SessionRecordDirectory, name: String, stage: String,
                               previous: SessionRecordFingerprint, staged: SessionRecordFingerprint) throws {
        try dir.ensureNamed()
        guard let current = try dir.fingerprint(name, limit: limit), current.sameAfterRename(as: staged),
              let old = try dir.fingerprint(stage, limit: limit), old.sameAfterRename(as: previous) else { throw SessionRecordFailure.changed }
        try dir.ensureNamed()
    }
    private static func verifyNew(_ dir: SessionRecordDirectory, name: String, stage: String, staged: SessionRecordFingerprint) throws {
        try dir.ensureNamed()
        guard try dir.named(stage) == nil, let published = try dir.fingerprint(name, limit: limit),
              published.sameAfterRename(as: staged) else { throw SessionRecordFailure.changed }
    }
    private static func cleanupOwn(_ name: String, identity: SessionRecordIdentity, approved: Data, directory dir: SessionRecordDirectory) throws {
        try dir.ensureNamed()
        guard let current = try dir.fingerprint(name, limit: limit), current.info.identity == identity,
              current.info.size <= approved.count,
              current.digest == Data(SHA256.hash(data: approved.prefix(Int(current.info.size)))) else { return }
        guard try dir.named(name) == current.info, unlinkat(dir.fd, name, 0) == 0 else { throw SessionRecordFailure.changed }
        try dir.sync()
    }
}
