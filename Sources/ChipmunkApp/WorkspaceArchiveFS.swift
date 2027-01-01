import Darwin
import CryptoKit
import Foundation

/// Physical identity for the app-owned directory and its exact archive leaf.
/// Keeping this in compare-and-swap stamps rejects identical-content files
/// or directories substituted at the same pathname.
struct WorkspaceArchiveIdentity: Equatable, Sendable {
    let device: dev_t
    let inode: ino_t
    init(_ info: stat) { device = info.st_dev; inode = info.st_ino }
}

struct WorkspaceArchiveEntryInfo: Equatable {
    let identity: WorkspaceArchiveIdentity
    let mode: mode_t
    let links: nlink_t
    let uid: uid_t
    let gid: gid_t
    let size: off_t
    let modifiedSeconds: Int, modifiedNanos: Int, changedSeconds: Int, changedNanos: Int
    init(_ info: stat) {
        identity = WorkspaceArchiveIdentity(info); mode = info.st_mode; links = info.st_nlink
        uid = info.st_uid; gid = info.st_gid; size = info.st_size
        modifiedSeconds = info.st_mtimespec.tv_sec; modifiedNanos = info.st_mtimespec.tv_nsec
        changedSeconds = info.st_ctimespec.tv_sec; changedNanos = info.st_ctimespec.tv_nsec
    }
    var regularOwned: Bool { mode & S_IFMT == S_IFREG && links == 1 && uid == geteuid() && size >= 0 }
    /// An atomic rename can update ctime. Retain all other identity and
    /// payload metadata, and separately compare exact bytes for save/undo.
    func sameAfterRename(as other: Self) -> Bool {
        identity == other.identity && mode == other.mode && links == other.links &&
            uid == other.uid && gid == other.gid && size == other.size &&
            modifiedSeconds == other.modifiedSeconds && modifiedNanos == other.modifiedNanos
    }
}

struct WorkspaceArchiveEntry {
    let info: WorkspaceArchiveEntryInfo
    let data: Data
}
struct WorkspaceArchiveFingerprint: Equatable {
    let info: WorkspaceArchiveEntryInfo
    let digest: Data
    func sameAfterRename(as other: Self) -> Bool { info.sameAfterRename(as: other.info) && digest == other.digest }
}

enum WorkspaceArchiveFailure: LocalizedError, Equatable {
    case invalidPath
    case changed
    case unsafeEntry
    case writerChanged
    case needsInspection
    var errorDescription: String? {
        switch self {
        case .invalidPath: return "The app-private archive path is unsupported."
        case .changed: return "The app-private archive changed during the operation. Refresh before trying again."
        case .unsafeEntry: return "The app-private archive contains an unsafe linked, foreign, or nonregular entry."
        case .writerChanged: return "The app-private archive writer lock or directory changed. Reopen the workspace."
        case .needsInspection: return "The archive transaction could not be safely finalized or rolled back. Uncertain displaced metadata was retained in an app-private .chipmunk-archive sibling when available; inspect the workspace before trying again."
        }
    }
}

enum WorkspaceArchiveFilesystem {
    static func name(_ filename: String) throws -> String {
        guard (1...200).contains(filename.utf8.count), filename != ".", filename != "..",
              !filename.utf8.contains(0x2f), !filename.utf8.contains(0x5c), !filename.contains(where: { $0.isNewline }),
              !filename.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw WorkspaceArchiveFailure.invalidPath
        }
        return filename
    }
    static func components(_ path: String) -> [String] {
        path.utf8.split(separator: 0x2f).map { String(decoding: $0, as: UTF8.self) }
    }
    static func limit(_ value: Int) throws {
        guard (1...128 * 1024 * 1024).contains(value) else { throw WorkspaceArchiveFailure.invalidPath }
    }
    static func error() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

    /// Foundation sometimes shortens private system temp paths. Permit only
    /// the conventional exact macOS aliases, not arbitrary symlink parents.
    static func path(_ url: URL) throws -> String {
        guard url.isFileURL, url.path.utf8.first == 0x2f else { throw WorkspaceArchiveFailure.invalidPath }
        let parts = components(url.path)
        guard !parts.isEmpty, parts.count <= 128,
              parts.allSatisfy({ $0 != "." && $0 != ".." && $0.utf8.count <= 255 && !$0.utf8.contains(0) }) else {
            throw WorkspaceArchiveFailure.invalidPath
        }
        var path = "/" + parts.joined(separator: "/")
        if path == "/var" || path.utf8.starts(with: "/var/".utf8) || path == "/tmp" || path.utf8.starts(with: "/tmp/".utf8) {
            path = "/private" + path
        }
        return path
    }
}

/// Every traversal starts at / and uses real directory descriptors. No
/// pathname-based createDirectory/chmod/Data(contentsOf:)/rename after a
/// separate lstat. A caller may work only while its exact directory remains
/// discoverable through the originally selected app-private path.
final class WorkspaceArchiveDirectory {
    let fd: Int32
    let path: String
    let identity: WorkspaceArchiveIdentity
    private init(fd: Int32, path: String, info: stat) {
        self.fd = fd; self.path = path; identity = WorkspaceArchiveIdentity(info)
    }
    deinit { close(fd) }

    static func openPath(_ path: String, create: Bool) throws -> WorkspaceArchiveDirectory? {
        var current = open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard current >= 0 else { throw WorkspaceArchiveFilesystem.error() }
        var retained = false
        defer { if !retained { close(current) } }
        for part in WorkspaceArchiveFilesystem.components(path) {
            let name = String(part)
            var child = openat(current, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            if child < 0 && errno == ENOENT {
                guard create else { return nil }
                let created = mkdirat(current, name, 0o700) == 0
                if !created && errno != EEXIST { throw WorkspaceArchiveFilesystem.error() }
                child = openat(current, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                if created && child >= 0 && fsync(current) != 0 {
                    close(child); throw WorkspaceArchiveFilesystem.error()
                }
            }
            guard child >= 0 else { throw WorkspaceArchiveFailure.unsafeEntry }
            var opened = stat(), named = stat()
            guard fstat(child, &opened) == 0, opened.st_mode & S_IFMT == S_IFDIR,
                  fstatat(current, name, &named, AT_SYMLINK_NOFOLLOW) == 0,
                  WorkspaceArchiveIdentity(opened) == WorkspaceArchiveIdentity(named),
                  named.st_mode & S_IFMT == S_IFDIR else {
                close(child); throw WorkspaceArchiveFailure.changed
            }
            close(current); current = child
        }
        var info = stat()
        guard fstat(current, &info) == 0, info.st_uid == geteuid(), info.st_mode & S_IFMT == S_IFDIR else {
            throw WorkspaceArchiveFailure.unsafeEntry
        }
        retained = true
        return WorkspaceArchiveDirectory(fd: current, path: path, info: info)
    }

    func ensureNamed() throws {
        guard let reopened = try Self.openPath(path, create: false), reopened.identity == identity else {
            throw WorkspaceArchiveFailure.changed
        }
    }
    func ensurePrivate() throws {
        try ensureNamed()
        var info = stat()
        guard fstat(fd, &info) == 0, WorkspaceArchiveIdentity(info) == identity, info.st_uid == geteuid() else {
            throw WorkspaceArchiveFailure.unsafeEntry
        }
        if info.st_mode & 0o7777 != 0o700 {
            guard fchmod(fd, 0o700) == 0 else { throw WorkspaceArchiveFilesystem.error() }
        }
        try ensureNamed()
    }
    func sync() throws {
        try ensureNamed()
        guard fsync(fd) == 0 else { throw WorkspaceArchiveFilesystem.error() }
        try ensureNamed()
    }

    func named(_ name: String) throws -> WorkspaceArchiveEntryInfo? {
        var info = stat()
        if fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) != 0 {
            if errno == ENOENT { return nil }
            throw WorkspaceArchiveFilesystem.error()
        }
        return WorkspaceArchiveEntryInfo(info)
    }

    /// An exact stable read from one regular owned inode, with both its
    /// descriptor and named entry checked after all data was read.
    func read(_ name: String, limit: Int, tighten: Bool = false,
              afterRead: (() throws -> Void)? = nil) throws -> WorkspaceArchiveEntry? {
        var data = Data()
        guard let info = try consume(name, limit: limit, tighten: tighten, afterRead: afterRead,
                                     chunks: { data.append($0) }) else { return nil }
        return WorkspaceArchiveEntry(info: info, data: data)
    }

    /// Saving and stamps need exact fingerprints, not multiple in-memory
    /// copies of a potentially 64 MiB archive. Stream the same bounded,
    /// descriptor-verified payload through SHA-256.
    func fingerprint(_ name: String, limit: Int) throws -> WorkspaceArchiveFingerprint? {
        var hash = SHA256()
        guard let info = try consume(name, limit: limit, tighten: false, afterRead: nil,
                                     chunks: { hash.update(data: $0) }) else { return nil }
        return WorkspaceArchiveFingerprint(info: info, digest: Data(hash.finalize()))
    }

    private func consume(_ name: String, limit: Int, tighten: Bool,
                         afterRead: (() throws -> Void)?,
                         chunks: (Data) -> Void) throws -> WorkspaceArchiveEntryInfo? {
        let input = openat(fd, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if input < 0 {
            guard errno == ENOENT, try named(name) == nil else { throw WorkspaceArchiveFailure.unsafeEntry }
            try ensureNamed(); return nil
        }
        let file = FileHandle(fileDescriptor: input, closeOnDealloc: true)
        defer { try? file.close() }
        var first = stat(), final = stat()
        guard fstat(input, &first) == 0, WorkspaceArchiveEntryInfo(first).regularOwned,
              first.st_size <= limit else { throw WorkspaceArchiveFailure.unsafeEntry }
        if tighten && first.st_mode & 0o7777 != 0o600 {
            guard fchmod(input, 0o600) == 0, fstat(input, &first) == 0 else { throw WorkspaceArchiveFilesystem.error() }
        }
        let expected = WorkspaceArchiveEntryInfo(first)
        guard expected.regularOwned, expected.size <= limit, try named(name) == expected else {
            throw WorkspaceArchiveFailure.changed
        }
        var count = 0
        repeat {
            let bytes = try file.read(upToCount: min(128 * 1024, limit + 1 - count)) ?? Data()
            if bytes.isEmpty { break }
            count += bytes.count
            guard count <= limit else { throw WorkspaceArchiveFailure.changed }
            chunks(bytes)
        } while true
        try afterRead?()
        guard count == expected.size, fstat(input, &final) == 0,
              WorkspaceArchiveEntryInfo(final) == expected, try named(name) == expected else {
            throw WorkspaceArchiveFailure.changed
        }
        try ensureNamed()
        return expected
    }

    /// For explicit reset/remove, an oversized corrupt archive is still
    /// removable. Pin and validate its exact owned regular inode without
    /// allocating arbitrary data; never unlink a directory, link or alias.
    func entryInfo(_ name: String) throws -> WorkspaceArchiveEntryInfo? {
        let input = openat(fd, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if input < 0 {
            guard errno == ENOENT, try named(name) == nil else { throw WorkspaceArchiveFailure.unsafeEntry }
            try ensureNamed(); return nil
        }
        defer { close(input) }
        var info = stat()
        guard fstat(input, &info) == 0, WorkspaceArchiveEntryInfo(info).regularOwned else {
            throw WorkspaceArchiveFailure.unsafeEntry
        }
        let expected = WorkspaceArchiveEntryInfo(info)
        guard try named(name) == expected else { throw WorkspaceArchiveFailure.changed }
        try ensureNamed()
        return expected
    }
}

/// Value copies of the same WorkspaceArchive share its unforgeable process
/// writer authority. Another independently initialized archive for the
/// same path can never borrow that lease. Remember only weak local handles. Every later archive
/// operation checks a held lease's exact named lock and directory. This
/// does not turn advisory flock into protection from an arbitrary process
/// running under the same user; it detects observed path replacement and
/// refuses to continue through a different lock.
final class WorkspaceArchiveLeases: @unchecked Sendable {
    static let shared = WorkspaceArchiveLeases()
    private let mutex = NSLock()
    private final class Binding {
        weak var handle: FileHandle?
        let token = UUID()
        let owner: UUID
        let directory: WorkspaceArchiveIdentity
        let lock: WorkspaceArchiveIdentity
        init(handle: FileHandle, owner: UUID, directory: WorkspaceArchiveIdentity, lock: WorkspaceArchiveIdentity) {
            self.handle = handle; self.owner = owner; self.directory = directory; self.lock = lock
        }
    }
    private var entries: [String: Binding] = [:]
    private var mutations = Set<String>()
    private var mutationTokens: [String: UUID] = [:]
    private func key(_ directory: WorkspaceArchiveDirectory, _ name: String) -> String { directory.path + "/" + name }

    func beginMutation(path: String, name: String) throws {
        mutex.lock(); defer { mutex.unlock() }
        guard mutations.insert(path + "/" + name).inserted else { throw CocoaError(.fileLocking) }
    }
    func endMutation(path: String, name: String) {
        mutex.lock(); defer { mutex.unlock() }
        let key = path + "/" + name
        mutations.remove(key); mutationTokens.removeValue(forKey: key)
    }
    /// Once publication begins, the exact live writer lease is mandatory
    /// until it resolves. A concurrent release/reacquire must not make a
    /// different lease (or no lease) look valid to an in-flight mutation.
    func bindMutation(path: String, name: String, owner: UUID) throws {
        mutex.lock(); defer { mutex.unlock() }
        let key = path + "/" + name
        guard mutations.contains(key), let entry = entries[key], entry.handle != nil, entry.owner == owner else {
            throw WorkspaceArchiveFailure.writerChanged
        }
        mutationTokens[key] = entry.token
    }
    func hasLocalLease(path: String, name: String, owner: UUID) throws -> Bool {
        mutex.lock(); defer { mutex.unlock() }
        let key = path + "/" + name
        guard let binding = entries[key] else { return false }
        guard binding.handle != nil else { entries.removeValue(forKey: key); return false }
        guard binding.owner == owner else { throw CocoaError(.fileLocking) }
        return true
    }

    func record(_ handle: FileHandle, directory: WorkspaceArchiveDirectory, name: String,
                owner: UUID, lock: WorkspaceArchiveIdentity) throws {
        mutex.lock(); defer { mutex.unlock() }
        let key = key(directory, name)
        if let previous = entries[key], previous.handle != nil {
            throw WorkspaceArchiveFailure.writerChanged
        }
        entries[key] = Binding(handle: handle, owner: owner, directory: directory.identity, lock: lock)
    }
    func validate(directory: WorkspaceArchiveDirectory, name: String, owner: UUID) throws {
        mutex.lock(); defer { mutex.unlock() }
        let key = key(directory, name)
        if let expected = mutationTokens[key] {
            guard let active = entries[key], active.token == expected else { throw WorkspaceArchiveFailure.writerChanged }
            // A different archive may read committed values under a live
            // writer lease, but not bytes from an exchange still resolving.
            guard active.owner == owner else { throw CocoaError(.fileLocking) }
        }
        guard let entry = entries[key] else { return }
        guard let handle = entry.handle else {
            entries.removeValue(forKey: key)
            if mutationTokens[key] != nil { throw WorkspaceArchiveFailure.writerChanged }
            return
        }
        let fd = handle.fileDescriptor
        var info = stat()
        guard fd >= 0, directory.identity == entry.directory, fstat(fd, &info) == 0,
              WorkspaceArchiveEntryInfo(info).regularOwned, info.st_size == 0,
              WorkspaceArchiveIdentity(info) == entry.lock,
              let named = try directory.named("." + name + ".lock"), named.regularOwned, named.size == 0,
              named.identity == entry.lock else { throw WorkspaceArchiveFailure.writerChanged }
    }
    /// A live writer lease must never silently attach to a newly created
    /// path after its pinned directory was moved or removed.
    func validateMissing(path: String, name: String) throws {
        mutex.lock(); defer { mutex.unlock() }
        let key = path + "/" + name
        guard mutationTokens[key] == nil else { throw WorkspaceArchiveFailure.writerChanged }
        guard let entry = entries[key] else { return }
        guard entry.handle == nil else { throw WorkspaceArchiveFailure.writerChanged }
        entries.removeValue(forKey: key)
    }
    func unregister(_ handle: FileHandle) {
        mutex.lock(); defer { mutex.unlock() }
        entries = entries.filter { $0.value.handle != nil && $0.value.handle !== handle }
    }
    func release(_ handle: FileHandle) {
        mutex.lock(); defer { mutex.unlock() }
        // Serialize descriptor close against registry validation.
        let fd = handle.fileDescriptor
        if fd >= 0 {
            while flock(fd, LOCK_UN) != 0 && errno == EINTR {}
        }
        try? handle.close()
        entries = entries.filter { $0.value.handle != nil && $0.value.handle !== handle }
    }
}
