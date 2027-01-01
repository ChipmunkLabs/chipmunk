import Foundation
import ChipmunkCore
import CryptoKit
import Darwin

/// App-owned files, separate from ordinary session backups. A nil directory
/// keeps isolated windows and tests strictly in memory.
struct WorkspaceArchive: Sendable {
    let directory: URL?
    let filename: String
    var limit: Int
    /// A value copy retains the same writer authority; independently
    /// constructing an archive for the same pathname does not.
    private let owner = UUID()
    init(directory: URL?, filename: String, limit: Int = 32 * 1024 * 1024) {
        self.directory = directory; self.filename = filename; self.limit = limit
    }

    /// Deterministic test seams around dangerous filesystem transitions.
    /// No production store invokes these callbacks.
    enum Phase { case afterRead, afterLock, beforePublish, afterPublish, beforeRollback, afterRollback, beforeCleanup, beforeRemove, afterRemove }
    private typealias Directory = WorkspaceArchiveDirectory
    private typealias Entry = WorkspaceArchiveFingerprint
    private typealias EntryInfo = WorkspaceArchiveEntryInfo
    private typealias Identity = WorkspaceArchiveIdentity

    private func directoryHandle(create: Bool, tighten: Bool) throws -> Directory? {
        _ = try WorkspaceArchiveFilesystem.name(filename)
        try WorkspaceArchiveFilesystem.limit(limit)
        guard let directory else { return nil }
        let path = try WorkspaceArchiveFilesystem.path(directory)
        var opened = try Directory.openPath(path, create: false)
        if opened == nil {
            try WorkspaceArchiveLeases.shared.validateMissing(path: path, name: filename)
            guard create else { return nil }
            opened = try Directory.openPath(path, create: true)
        }
        guard let result = opened else { throw WorkspaceArchiveFailure.changed }
        try validate(result)
        if tighten { try result.ensurePrivate() }
        try validate(result)
        return result
    }

    private func stagedName(removal: Bool = false) -> String {
        let prefix = removal ? ".chipmunk-archive-remove-" : ".chipmunk-archive-"
        let suffix = "-" + UUID().uuidString + ".tmp"
        let descriptive = prefix + filename + suffix
        // Archive filenames are compiled app-owned labels, not user paths.
        // Keep the original archive identifiable for manual inspection when
        // it fits the filesystem's leaf-name bound.
        return descriptive.utf8.count <= 255 ? descriptive : prefix + UUID().uuidString + ".tmp"
    }

    private func validate(_ dir: Directory) throws {
        try dir.ensureNamed()
        try WorkspaceArchiveLeases.shared.validate(directory: dir, name: filename, owner: owner)
    }

    /// Keep this descriptor alive while running scheduled work. A second
    /// app process must not take the same occurrence or recover a live run.
    func acquireWriter(testing hook: ((Phase) throws -> Void)? = nil) throws -> FileHandle? {
        guard let dir = try directoryHandle(create: true, tighten: true) else { return nil }
        let name = "." + filename + ".lock"
        let fd = openat(dir.fd, name, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0o600)
        guard fd >= 0 else { throw WorkspaceArchiveFailure.unsafeEntry }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var retained = false, locked = false
        defer {
            if !retained {
                if locked { while flock(fd, LOCK_UN) != 0 && errno == EINTR {} }
                try? file.close()
            }
        }
        var info = stat()
        guard fstat(fd, &info) == 0, EntryInfo(info).regularOwned, info.st_size == 0,
              try dir.named(name) == EntryInfo(info) else { throw WorkspaceArchiveFailure.unsafeEntry }
        // LibraryLaunch distinguishes a real competing advisory writer
        // from unsafe/corrupt metadata; keep those error cases separate.
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw CocoaError(.fileLocking) }
        locked = true
        if info.st_mode & 0o7777 != 0o600 {
            guard fchmod(fd, 0o600) == 0 else { throw WorkspaceArchiveFilesystem.error() }
        }
        guard fstat(fd, &info) == 0, EntryInfo(info).regularOwned, info.st_size == 0 else { throw WorkspaceArchiveFailure.writerChanged }
        let expected = EntryInfo(info)
        try hook?(.afterLock)
        guard try dir.named(name) == expected else { throw WorkspaceArchiveFailure.writerChanged }
        try dir.sync()
        try WorkspaceArchiveLeases.shared.record(file, directory: dir, name: filename, owner: owner, lock: expected.identity)
        do { try validate(dir) }
        catch {
            WorkspaceArchiveLeases.shared.unregister(file)
            throw error
        }
        retained = true
        return file
    }

    func load<T: Decodable>(_ type: T.Type, testing hook: ((Phase) throws -> Void)? = nil) throws -> T? {
        try loadValue(type, tighten: true, testing: hook)
    }

    /// An ordinary observation of the exact committed local record. Never
    /// create a directory/lock or change existing permissions; retain the
    /// same descriptor identity, bounded decoding and owner validation.
    func loadReadOnly<T: Decodable>(_ type: T.Type, testing hook: ((Phase) throws -> Void)? = nil) throws -> T? {
        try loadValue(type, tighten: false, testing: hook)
    }

    private func loadValue<T: Decodable>(_ type: T.Type, tighten: Bool, testing hook: ((Phase) throws -> Void)?) throws -> T? {
        guard let dir = try directoryHandle(create: false, tighten: tighten),
              let value = try dir.read(filename, limit: limit, tighten: tighten, afterRead: { try hook?(.afterRead) }) else { return nil }
        try validate(dir)
        let decoded = try JSONDecoder().decode(type, from: value.data)
        try validate(dir)
        guard try dir.named(filename) == value.info else { throw WorkspaceArchiveFailure.changed }
        return decoded
    }

    /// Shared stamp path uses precisely the same stable descriptor reads,
    /// without modifying archive permissions. The stamp also binds the
    /// directory and leaf identities, not only a content hash.
    func stableEntryForStamp() throws -> (WorkspaceArchiveIdentity, WorkspaceArchiveFingerprint)? {
        guard let dir = try directoryHandle(create: false, tighten: false),
              let value = try dir.fingerprint(filename, limit: limit) else { return nil }
        try validate(dir)
        return (dir.identity, value)
    }

    func save<T: Encodable>(_ value: T, expected: WorkspaceArchiveStamp? = nil, testing hook: ((Phase) throws -> Void)? = nil) throws {
        _ = try saveStamped(value, expected: expected, testing: hook)
    }

    /// Exact receipt for the bytes and inode verified by this publication.
    /// A caller holding an outer writer lease may compare against a later
    /// read without accidentally blessing a replacement between save/read.
    @discardableResult
    func saveStamped<T: Encodable>(_ value: T, expected: WorkspaceArchiveStamp? = nil, testing hook: ((Phase) throws -> Void)? = nil) throws -> WorkspaceArchiveStamp {
        guard let directory else {
            guard expected == nil || expected == .memory else { throw WorkspaceArchiveFailure.changed }
            return .memory
        }
        guard expected != .memory else { throw WorkspaceArchiveFailure.changed }
        try WorkspaceArchiveFilesystem.limit(limit)
        _ = try WorkspaceArchiveFilesystem.name(filename)
        let data = try JSONEncoder().encode(value)
        guard data.count <= limit else { throw CocoaError(.fileWriteOutOfSpace) }
        let path = try WorkspaceArchiveFilesystem.path(directory)
        let leases = WorkspaceArchiveLeases.shared
        try leases.beginMutation(path: path, name: filename)
        defer { leases.endMutation(path: path, name: filename) }
        // Stores which already retain a writer keep it through the larger
        // transaction. Other app-owned saves still cooperate via an
        // automatic transient advisory lock for this exact publication.
        let transient = try leases.hasLocalLease(path: path, name: filename, owner: owner) ? nil : acquireWriter()
        defer { WorkspaceArchiveStamp.releaseWriter(transient) }
        try leases.bindMutation(path: path, name: filename, owner: owner)
        guard let dir = try directoryHandle(create: true, tighten: true) else { throw WorkspaceArchiveFailure.invalidPath }
        let previous = try dir.fingerprint(filename, limit: limit)
        let previousStamp = previous.map { WorkspaceArchiveStamp.digest($0.digest, directory: dir.identity, leaf: $0.info.identity) } ?? .missing
        guard expected == nil || expected == previousStamp else { throw WorkspaceArchiveFailure.changed }
        let stage = stagedName()
        let fd = openat(dir.fd, stage, O_CREAT | O_EXCL | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw WorkspaceArchiveFilesystem.error() }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var initial = stat()
        guard fstat(fd, &initial) == 0, EntryInfo(initial).regularOwned else { throw WorkspaceArchiveFailure.unsafeEntry }
        let own = EntryInfo(initial).identity
        var retainStage = false
        defer {
            // Never clean a path that might now hold the displaced old
            // archive or another writer's replacement; keep uncertain bytes.
            if !retainStage { try? removeOwnStage(stage, identity: own, approved: data, in: dir) }
        }
        // Only this newly allocated app-owned inode is tightened. Existing
        // archive/parent permissions retain their established behavior.
        try PrivateDescriptorACL.enforceOwnerOnly(fd, mode: 0o600)
        try file.write(contentsOf: data)
        guard fchmod(fd, 0o600) == 0, fsync(fd) == 0 else { throw WorkspaceArchiveFilesystem.error() }
        guard let staged = try dir.fingerprint(stage, limit: limit), staged.info.identity == own, staged.digest == Data(SHA256.hash(data: data)) else {
            throw WorkspaceArchiveFailure.changed
        }
        try PrivateDescriptorACL.verifyOwnerOnly(fd, mode: 0o600)

        try hook?(.beforePublish)
        try validate(dir)
        try PrivateDescriptorACL.verifyOwnerOnly(fd, mode: 0o600)
        guard try dir.fingerprint(filename, limit: limit) == previous,
              try dir.fingerprint(stage, limit: limit) == staged else { throw WorkspaceArchiveFailure.changed }

        if let previous {
            // Swap keeps the exact old archive until the postcondition is
            // verified. No unreviewed path is silently overwritten.
            guard renameatx_np(dir.fd, stage, dir.fd, filename, UInt32(RENAME_SWAP)) == 0 else {
                throw WorkspaceArchiveFilesystem.error()
            }
            retainStage = true
            do {
                try hook?(.afterPublish)
                try verifyExchanged(dir, stage: stage, original: previous, replacement: staged)
                try dir.sync(); try validate(dir)
            } catch {
                // If both exact entries can still be identified, reverse
                // the exchange, verify the rollback itself, then allow
                // cleanup of our own newly staged bytes. Otherwise leave
                // every observed/departed entry in place for inspection.
                do {
                    try hook?(.beforeRollback)
                    try verifyExchanged(dir, stage: stage, original: previous, replacement: staged)
                    guard renameatx_np(dir.fd, stage, dir.fd, filename, UInt32(RENAME_SWAP)) == 0 else {
                        throw WorkspaceArchiveFailure.needsInspection
                    }
                    try hook?(.afterRollback)
                    try validate(dir)
                    guard let restored = try dir.fingerprint(filename, limit: limit), restored.sameAfterRename(as: previous),
                          let sibling = try dir.fingerprint(stage, limit: limit), sibling.sameAfterRename(as: staged) else {
                        throw WorkspaceArchiveFailure.needsInspection
                    }
                    try dir.sync(); try validate(dir)
                    guard let restored = try dir.fingerprint(filename, limit: limit), restored.sameAfterRename(as: previous),
                          let sibling = try dir.fingerprint(stage, limit: limit), sibling.sameAfterRename(as: staged) else { throw WorkspaceArchiveFailure.needsInspection }
                    retainStage = false
                } catch { throw WorkspaceArchiveFailure.needsInspection }
                throw error
            }

            // Release old bytes only after the committed new value and
            // directory are synchronized, and both identities are exact.
            do {
                try hook?(.beforeCleanup)
                try verifyExchanged(dir, stage: stage, original: previous, replacement: staged)
                guard unlinkat(dir.fd, stage, 0) == 0 else { throw WorkspaceArchiveFilesystem.error() }
                try dir.sync(); try validate(dir)
                guard try dir.named(stage) == nil,
                      let published = try dir.fingerprint(filename, limit: limit), published.sameAfterRename(as: staged) else {
                    throw WorkspaceArchiveFailure.needsInspection
                }
                try PrivateDescriptorACL.verifyOwnerOnly(fd, mode: 0o600)
                return .digest(published.digest, directory: dir.identity, leaf: published.info.identity)
            } catch { throw WorkspaceArchiveFailure.needsInspection }
        } else {
            // A previously absent archive is published with exclusive
            // rename, never an overwriting rename to a race-created path.
            guard renameatx_np(dir.fd, stage, dir.fd, filename, UInt32(RENAME_EXCL)) == 0 else {
                throw WorkspaceArchiveFilesystem.error()
            }
            retainStage = true
            do {
                try hook?(.afterPublish)
                try validate(dir)
                guard try dir.named(stage) == nil,
                      let published = try dir.fingerprint(filename, limit: limit), published.sameAfterRename(as: staged) else {
                    throw WorkspaceArchiveFailure.needsInspection
                }
                try dir.sync(); try validate(dir)
                guard let published = try dir.fingerprint(filename, limit: limit), published.sameAfterRename(as: staged) else {
                    throw WorkspaceArchiveFailure.needsInspection
                }
                try PrivateDescriptorACL.verifyOwnerOnly(fd, mode: 0o600)
                return .digest(published.digest, directory: dir.identity, leaf: published.info.identity)
            } catch {
                // Original absence can be restored only if the exact new
                // inode is still named and the original private stage name
                // is still absent. Move it back exclusively; confirm both
                // sides before releasing our own staged bytes.
                do {
                    try hook?(.beforeRollback)
                    try validate(dir)
                    guard try dir.named(stage) == nil,
                          let published = try dir.fingerprint(filename, limit: limit), published.sameAfterRename(as: staged),
                          renameatx_np(dir.fd, filename, dir.fd, stage, UInt32(RENAME_EXCL)) == 0 else {
                        throw WorkspaceArchiveFailure.needsInspection
                    }
                    try hook?(.afterRollback)
                    try validate(dir)
                    guard try dir.named(filename) == nil,
                          let restoredStage = try dir.fingerprint(stage, limit: limit), restoredStage.sameAfterRename(as: staged) else {
                        throw WorkspaceArchiveFailure.needsInspection
                    }
                    try dir.sync(); try validate(dir)
                    guard try dir.named(filename) == nil,
                          let restoredStage = try dir.fingerprint(stage, limit: limit), restoredStage.sameAfterRename(as: staged) else { throw WorkspaceArchiveFailure.needsInspection }
                    retainStage = false
                } catch { throw WorkspaceArchiveFailure.needsInspection }
                throw error
            }
        }
    }

    private func verifyExchanged(_ dir: Directory, stage: String, original: Entry, replacement: Entry) throws {
        try validate(dir)
        guard let published = try dir.fingerprint(filename, limit: limit), published.sameAfterRename(as: replacement),
              let displaced = try dir.fingerprint(stage, limit: limit), displaced.sameAfterRename(as: original) else {
            throw WorkspaceArchiveFailure.needsInspection
        }
        try validate(dir)
    }

    private func removeOwnStage(_ stage: String, identity: Identity, approved: Data, in dir: Directory) throws {
        try validate(dir)
        // The inode alone is not enough: a noncooperating writer may have
        // changed our private stage after a refused exchange. Only our exact
        // approved prefix (including an interrupted partial write) is safe
        // to remove; unknown contents remain available for inspection.
        guard let exact = try dir.fingerprint(stage, limit: limit), exact.info.identity == identity,
              exact.info.size <= approved.count,
              exact.digest == Data(SHA256.hash(data: approved.prefix(Int(exact.info.size)))) else { return }
        guard try dir.named(stage) == exact.info, unlinkat(dir.fd, stage, 0) == 0 else { throw WorkspaceArchiveFailure.changed }
        try dir.sync()
    }

    private struct Removal: Equatable {
        let info: EntryInfo
        let digest: Data?
        func sameAfterRename(as other: Self) -> Bool {
            info.sameAfterRename(as: other.info) && digest == other.digest
        }
    }

    private func removal(_ name: String, in dir: Directory) throws -> Removal? {
        guard let info = try dir.entryInfo(name) else { return nil }
        if info.size <= limit {
            guard let exact = try dir.fingerprint(name, limit: limit), exact.info == info else {
                throw WorkspaceArchiveFailure.changed
            }
            return Removal(info: info, digest: exact.digest)
        }
        // Explicit reset of an oversized archive stays bounded; only the
        // exact owned regular inode may be quarantined, never another leaf.
        return Removal(info: info, digest: nil)
    }

    func remove(expected: WorkspaceArchiveStamp? = nil, testing hook: ((Phase) throws -> Void)? = nil) throws {
        guard let directory else {
            guard expected == nil || expected == .memory else { throw WorkspaceArchiveFailure.changed }; return
        }
        guard expected != .memory else { throw WorkspaceArchiveFailure.changed }
        try WorkspaceArchiveFilesystem.limit(limit)
        _ = try WorkspaceArchiveFilesystem.name(filename)
        let path = try WorkspaceArchiveFilesystem.path(directory)
        let leases = WorkspaceArchiveLeases.shared
        try leases.beginMutation(path: path, name: filename)
        defer { leases.endMutation(path: path, name: filename) }
        // Missing reset is a true no-op: don't create a directory or lock
        // merely to remove an archive that wasn't present.
        guard let preliminary = try directoryHandle(create: false, tighten: false),
              let first = try removal(filename, in: preliminary) else {
            guard expected == nil || expected == .missing else { throw WorkspaceArchiveFailure.changed }; return
        }
        let transient = try leases.hasLocalLease(path: path, name: filename, owner: owner) ? nil : acquireWriter()
        defer { WorkspaceArchiveStamp.releaseWriter(transient) }
        try leases.bindMutation(path: path, name: filename, owner: owner)
        guard let dir = try directoryHandle(create: false, tighten: false), dir.identity == preliminary.identity,
              let previous = try removal(filename, in: dir), previous == first else { throw WorkspaceArchiveFailure.changed }
        if let expected {
            guard let digest = previous.digest,
                  expected == .digest(digest, directory: dir.identity, leaf: previous.info.identity) else { throw WorkspaceArchiveFailure.changed }
        }
        let stage = stagedName(removal: true)
        try hook?(.beforeRemove)
        try validate(dir)
        guard try removal(filename, in: dir) == previous, try dir.named(stage) == nil else { throw WorkspaceArchiveFailure.changed }
        // Quarantine a single exact leaf, never recursive deletion. The
        // previous entry can be oversized/corrupt; no arbitrary data read.
        guard renameatx_np(dir.fd, filename, dir.fd, stage, UInt32(RENAME_EXCL)) == 0 else {
            throw WorkspaceArchiveFilesystem.error()
        }
        do {
            try hook?(.afterRemove)
            try validate(dir)
            guard try dir.named(filename) == nil,
                  let displaced = try removal(stage, in: dir), displaced.sameAfterRename(as: previous) else {
                throw WorkspaceArchiveFailure.needsInspection
            }
            try dir.sync(); try validate(dir)
            guard try dir.named(filename) == nil, let exact = try removal(stage, in: dir), exact.sameAfterRename(as: previous),
                  unlinkat(dir.fd, stage, 0) == 0 else { throw WorkspaceArchiveFailure.needsInspection }
            try dir.sync(); try validate(dir)
            guard try dir.named(filename) == nil, try dir.named(stage) == nil else { throw WorkspaceArchiveFailure.needsInspection }
        } catch {
            // A failed quarantine can be reversed only while the original
            // leaf remains absent and the exact quarantined inode exists.
            // Never overwrite a newly appeared archive or move uncertain
            // metadata back into the active archive path.
            do {
                try hook?(.beforeRollback)
                try validate(dir)
                guard try dir.named(filename) == nil, let displaced = try removal(stage, in: dir),
                      displaced.sameAfterRename(as: previous),
                      renameatx_np(dir.fd, stage, dir.fd, filename, UInt32(RENAME_EXCL)) == 0 else {
                    throw WorkspaceArchiveFailure.needsInspection
                }
                try hook?(.afterRollback)
                try validate(dir)
                guard try dir.named(stage) == nil, let restored = try removal(filename, in: dir),
                      restored.sameAfterRename(as: previous) else { throw WorkspaceArchiveFailure.needsInspection }
                try dir.sync(); try validate(dir)
                guard try dir.named(stage) == nil, let restored = try removal(filename, in: dir),
                      restored.sameAfterRename(as: previous) else { throw WorkspaceArchiveFailure.needsInspection }
            } catch { throw WorkspaceArchiveFailure.needsInspection }
            throw error
        }
    }
}
