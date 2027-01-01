import Darwin
import Foundation

/// App-private records must not rely on POSIX 0600/0700 alone: an inherited
/// Darwin extended ACL can still grant another principal access. Apply this
/// only to an owner-authorized app-owned descriptor already opened and
/// pinned by the caller. Never pass an arbitrary project/source descriptor.
public enum PrivateDescriptorACL {
    public enum Failure: LocalizedError, Equatable, Sendable {
        case unsafeDescriptor, changed, extendedACLPresent, unavailable(Int32), stripFailed(Int32), modeFailed(Int32)
        public var errorDescription: String? {
            switch self {
            case .unsafeDescriptor: return "The app-private descriptor is not an owned regular single-link file or directory."
            case .changed: return "The app-private descriptor changed while verifying owner-only access."
            case .extendedACLPresent: return "The app-private record still has an extended access-control list."
            case .unavailable: return "Extended access-control permissions could not be verified on this filesystem."
            case .stripFailed: return "The inherited or existing extended access-control list could not be removed safely."
            case .modeFailed: return "Owner-only filesystem permissions could not be set safely."
            }
        }
    }

    private struct Identity: Equatable {
        let device: dev_t, inode: ino_t, mode: mode_t, owner: uid_t, group: gid_t, links: nlink_t, size: off_t
        let modified: Int, modifiedNanos: Int, changed: Int, changedNanos: Int
        init(_ info: stat) {
            device = info.st_dev; inode = info.st_ino; mode = info.st_mode; owner = info.st_uid; group = info.st_gid
            links = info.st_nlink; size = info.st_size; modified = info.st_mtimespec.tv_sec; modifiedNanos = info.st_mtimespec.tv_nsec
            changed = info.st_ctimespec.tv_sec; changedNanos = info.st_ctimespec.tv_nsec
        }
        var regular: Bool { mode & S_IFMT == S_IFREG }
        var directory: Bool { mode & S_IFMT == S_IFDIR }
        func sameExceptPermissions(as other: Self) -> Bool {
            device == other.device && inode == other.inode && owner == other.owner && group == other.group && links == other.links &&
                mode & S_IFMT == other.mode & S_IFMT && size == other.size && modified == other.modified && modifiedNanos == other.modifiedNanos
        }
    }
    private static func identity(_ fd: Int32) throws -> Identity {
        var info = stat()
        guard fd >= 0, fstat(fd, &info) == 0, info.st_uid == geteuid(),
              ((info.st_mode & S_IFMT == S_IFDIR && info.st_nlink > 0) || (info.st_mode & S_IFMT == S_IFREG && info.st_nlink == 1)),
              info.st_size >= 0 else { throw Failure.unsafeDescriptor }
        return Identity(info)
    }
    private static func requiresMode(_ entry: Identity, _ mode: mode_t) throws {
        guard (entry.regular && mode == 0o600) || (entry.directory && mode == 0o700) else { throw Failure.unsafeDescriptor }
    }

    /// On the qualified Darwin/APFS filesystem a valid, stable open object
    /// with no extended ACL returns NULL/ENOENT. Any other retrieval failure
    /// (including unsupported retrieval) stays fail-closed. An explicit
    /// nonnull ACL is not assumed absent from an ambiguous empty-entry call.
    private static func isAbsent(_ fd: Int32, privateDirectory: Bool = false,
                                 afterLookup: () throws -> Void = {}) throws -> Bool {
        var before = try identity(fd)
        if privateDirectory {
            guard before.directory, before.mode & 0o7777 == 0o700 else { throw Failure.unsafeDescriptor }
        }
        for attempt in 0...1 {
            errno = 0
            let acl = acl_get_fd_np(fd, ACL_TYPE_EXTENDED)
            let resultError = errno
            if let acl { _ = acl_free(UnsafeMutableRawPointer(acl)) }
            try afterLookup()
            let after = try identity(fd)
            if after != before {
                // A metadata update can advance only the directory ctime
                // during a lookup. Discard that result and require a second
                // complete, stable absence check on the same pinned object.
                guard privateDirectory, attempt == 0, acl == nil, resultError == ENOENT,
                      after.mode == before.mode, after.sameExceptPermissions(as: before) else { throw Failure.changed }
                before = after
                continue
            }
            if acl != nil { return false }
            guard resultError == ENOENT else { throw Failure.unavailable(resultError) }
            return true
        }
        throw Failure.changed
    }

    public static func verifyAbsent(_ fd: Int32) throws {
        guard try isAbsent(fd) else { throw Failure.extendedACLPresent }
    }

    /// Restricted to owned 0700 directories. Payload files and ordinary
    /// checks always require a stable first lookup.
    public static func verifyPrivateDirectory(_ fd: Int32) throws {
        try verifyPrivateDirectory(fd, afterLookup: {})
    }

    static func verifyPrivateDirectory(_ fd: Int32, afterLookup: () throws -> Void) throws {
        guard try isAbsent(fd, privateDirectory: true, afterLookup: afterLookup) else {
            throw Failure.extendedACLPresent
        }
    }

    @discardableResult
    public static func stripAndVerify(_ fd: Int32) throws -> Bool {
        let before = try identity(fd)
        if try isAbsent(fd) { return false }
        guard let empty = acl_init(0) else { throw Failure.stripFailed(errno) }
        defer { _ = acl_free(UnsafeMutableRawPointer(empty)) }
        errno = 0
        guard acl_set_fd_np(fd, empty, ACL_TYPE_EXTENDED) == 0 else { throw Failure.stripFailed(errno) }
        try verifyAbsent(fd)
        let after = try identity(fd)
        guard after.sameExceptPermissions(as: before), after.mode == before.mode else { throw Failure.changed }
        return true
    }

    public static func verifyOwnerOnly(_ fd: Int32, mode: mode_t) throws {
        let before = try identity(fd)
        try requiresMode(before, mode)
        guard before.mode & 0o7777 == mode else { throw Failure.modeFailed(EACCES) }
        try verifyAbsent(fd)
        guard try identity(fd) == before else { throw Failure.changed }
    }

    /// Call before the first private payload byte on a newly created stage,
    /// and verify again after the exact write/fsync and before publication.
    @discardableResult
    public static func enforceOwnerOnly(_ fd: Int32, mode: mode_t) throws -> Bool {
        let before = try identity(fd)
        try requiresMode(before, mode)
        var changed = false
        if before.mode & 0o7777 != mode {
            guard fchmod(fd, mode) == 0 else { throw Failure.modeFailed(errno) }
            changed = true
        }
        if try stripAndVerify(fd) { changed = true }
        try verifyOwnerOnly(fd, mode: mode)
        guard try identity(fd).sameExceptPermissions(as: before) else { throw Failure.changed }
        return changed
    }
}
