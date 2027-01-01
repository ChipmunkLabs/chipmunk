import Darwin
import CryptoKit
import Foundation

/// Physical identity for the app-owned directory and its exact session record leaf.
/// Keeping this in compare-and-swap stamps rejects identical-content files
/// or directories substituted at the same pathname.
struct SessionRecordIdentity: Equatable, Sendable {
    let device: dev_t
    let inode: ino_t
    init(_ info: stat) { device = info.st_dev; inode = info.st_ino }
}

struct SessionRecordEntryInfo: Equatable {
    let identity: SessionRecordIdentity
    let mode: mode_t
    let links: nlink_t
    let uid: uid_t
    let gid: gid_t
    let size: off_t
    let modifiedSeconds: Int, modifiedNanos: Int, changedSeconds: Int, changedNanos: Int
    init(_ info: stat) {
        identity = SessionRecordIdentity(info); mode = info.st_mode; links = info.st_nlink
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

struct SessionRecordEntry {
    let info: SessionRecordEntryInfo
    let data: Data
}
struct SessionRecordFingerprint: Equatable {
    let info: SessionRecordEntryInfo
    let digest: Data
    func sameAfterRename(as other: Self) -> Bool { info.sameAfterRename(as: other.info) && digest == other.digest }
}

enum SessionRecordFailure: LocalizedError, Equatable {
    case invalidPath
    case changed
    case unsafeEntry
    case readerBusy
    case needsInspection
    var errorDescription: String? {
        switch self {
        case .invalidPath: return "The session record path is unsupported."
        case .changed: return "The session record changed during the operation. Refresh before trying again."
        case .unsafeEntry: return "The session record contains an unsafe linked, foreign, or nonregular entry."
        case .readerBusy: return "Another session transaction is still publishing. Reopen the session after it completes."
        case .needsInspection: return "The session record transaction could not be safely finalized or rolled back. Uncertain displaced session records were retained when available; inspect recovery copies before trying again."
        }
    }
}

enum SessionRecordFilesystem {
    static let limit = 128 * 1024 * 1024
    static func name(_ filename: String) throws -> String {
        guard (1...255).contains(filename.utf8.count), filename != ".", filename != "..",
              !filename.utf8.contains(0x2f), !filename.utf8.contains(0x5c), !filename.contains(where: { $0.isNewline }),
              !filename.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw SessionRecordFailure.invalidPath
        }
        return filename
    }
    static func components(_ path: String) -> [String] {
        path.utf8.split(separator: 0x2f).map { String(decoding: $0, as: UTF8.self) }
    }
    static func error() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

    /// Foundation sometimes shortens private system temp paths. Permit only
    /// the conventional exact macOS aliases, not arbitrary symlink parents.
    static func path(_ url: URL) throws -> String {
        guard url.isFileURL, url.path.utf8.first == 0x2f else { throw SessionRecordFailure.invalidPath }
        let parts = components(url.path)
        guard !parts.isEmpty, parts.count <= 128,
              parts.allSatisfy({ $0 != "." && $0 != ".." && $0.utf8.count <= 255 && !$0.utf8.contains(0) }) else {
            throw SessionRecordFailure.invalidPath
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
final class SessionRecordDirectory {
    /// A lifetime pin survives closed operation descriptors without keeping
    /// extra FDs alive across every actor. Birth time additionally rejects
    /// the ordinary inode-reuse case after disposal/recreation.
    struct Lifetime: Equatable, Sendable {
        let identity: SessionRecordIdentity
        let birthSeconds: Int, birthNanos: Int
        init(_ info: stat) { identity = SessionRecordIdentity(info); birthSeconds = info.st_birthtimespec.tv_sec; birthNanos = info.st_birthtimespec.tv_nsec }
    }
    let fd: Int32
    let path: String
    let identity: SessionRecordIdentity
    let lifetime: Lifetime
    private init(fd: Int32, path: String, info: stat) {
        self.fd = fd; self.path = path; identity = SessionRecordIdentity(info); lifetime = Lifetime(info)
    }
    deinit { close(fd) }

    static func openPath(_ path: String, create: Bool) throws -> SessionRecordDirectory? {
        var current = open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard current >= 0 else { throw SessionRecordFilesystem.error() }
        var retained = false
        defer { if !retained { close(current) } }
        for part in SessionRecordFilesystem.components(path) {
            let name = String(part)
            var child = openat(current, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            if child < 0 && errno == ENOENT {
                guard create else { return nil }
                let created = mkdirat(current, name, 0o700) == 0
                if !created && errno != EEXIST { throw SessionRecordFilesystem.error() }
                child = openat(current, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                if created && child >= 0 && fsync(current) != 0 {
                    close(child); throw SessionRecordFilesystem.error()
                }
            }
            guard child >= 0 else { throw SessionRecordFailure.unsafeEntry }
            var opened = stat(), named = stat()
            guard fstat(child, &opened) == 0, opened.st_mode & S_IFMT == S_IFDIR,
                  fstatat(current, name, &named, AT_SYMLINK_NOFOLLOW) == 0,
                  SessionRecordIdentity(opened) == SessionRecordIdentity(named),
                  named.st_mode & S_IFMT == S_IFDIR else {
                close(child); throw SessionRecordFailure.changed
            }
            close(current); current = child
        }
        var info = stat()
        guard fstat(current, &info) == 0, info.st_uid == geteuid(), info.st_mode & S_IFMT == S_IFDIR else {
            throw SessionRecordFailure.unsafeEntry
        }
        retained = true
        return SessionRecordDirectory(fd: current, path: path, info: info)
    }

    func ensureNamed() throws {
        guard let reopened = try Self.openPath(path, create: false), reopened.lifetime == lifetime else {
            throw SessionRecordFailure.changed
        }
    }
    func ensurePrivate(testing hook: (() throws -> Void)? = nil) throws {
        try ensureNamed()
        var info = stat()
        guard fstat(fd, &info) == 0, SessionRecordIdentity(info) == identity, info.st_uid == geteuid() else {
            throw SessionRecordFailure.unsafeEntry
        }
        if let hook { try hook() }
        else if info.st_mode & 0o7777 != 0o700 {
            guard fchmod(fd, 0o700) == 0 else { throw SessionRecordFilesystem.error() }
        }
        guard fstat(fd, &info) == 0, SessionRecordIdentity(info) == identity,
              info.st_uid == geteuid(), info.st_mode & 0o7777 == 0o700 else {
            throw SessionRecordFailure.changed
        }
        try ensureNamed()
    }

    /// Enumerate raw directory names with a hard bound. Re-read the directory
    /// identity and metadata after enumeration; never normalize an invalid
    /// UTF-8 file name into an alias for a different session.
    func names(testing hook: (() throws -> [String])? = nil) throws -> [String] {
        try ensureNamed()
        var start = stat(), final = stat()
        guard fstat(fd, &start) == 0 else { throw SessionRecordFilesystem.error() }
        var names: [String] = []
        if let hook { names = try hook() }
        else {
            // Open a fresh directory descriptor so enumeration does not share
            // a mutable stream offset with another operation.
            let scan = openat(fd, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard scan >= 0 else { throw SessionRecordFilesystem.error() }
            guard let stream = fdopendir(scan) else { close(scan); throw SessionRecordFilesystem.error() }
            defer { closedir(stream) }
            while true {
                // Reconciliation intentionally lists sessions from a canceled
                // generation after orphan cleanup or saving a stopped reply.
                // Keep the existing bounded listing semantics; callers of
                // long portable operations check cancellation separately.
                errno = 0
                guard let entry = readdir(stream) else {
                    if errno != 0 { throw SessionRecordFilesystem.error() }; break
                }
                let count = Int(entry.pointee.d_namlen)
                let raw = withUnsafeBytes(of: entry.pointee.d_name) { Data($0.prefix(count)) }
                let text = String(decoding: raw, as: UTF8.self)
                guard Data(text.utf8) == raw, !raw.contains(0) else { throw SessionRecordFailure.unsafeEntry }
                if text == "." || text == ".." { continue }
                names.append(text)
                guard names.count <= 100_000 else { throw SessionRecordFailure.unsafeEntry }
            }
        }
        guard names.count <= 100_000, fstat(fd, &final) == 0,
              SessionRecordEntryInfo(start) == SessionRecordEntryInfo(final) else { throw SessionRecordFailure.changed }
        try ensureNamed()
        return names
    }

    /// Tighten only the still-named regular descriptor reviewed by a read.
    /// The testing hook is absent from production; compare exact bytes again
    /// after permission tightening, which may legitimately change ctime/mode.
    func tighten(_ name: String, expected: SessionRecordFingerprint,
                 testing hook: (() throws -> Void)? = nil) throws -> SessionRecordFingerprint {
        try ensureNamed()
        let input = openat(fd, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard input >= 0 else { throw SessionRecordFailure.changed }
        defer { close(input) }
        var info = stat()
        guard fstat(input, &info) == 0, SessionRecordEntryInfo(info) == expected.info,
              try named(name) == expected.info else { throw SessionRecordFailure.changed }
        if hook == nil && info.st_mode & 0o7777 == 0o600 {
            // Exact prior bytes and metadata already came from a stable
            // descriptor read. An unchanged current private record needs no
            // second full-content hash just for a no-op permission check.
            try ensureNamed()
            guard fstat(input, &info) == 0, SessionRecordEntryInfo(info) == expected.info,
                  try named(name) == expected.info else { throw SessionRecordFailure.changed }
            return expected
        }
        if let hook { try hook() }
        else if info.st_mode & 0o7777 != 0o600 {
            guard fchmod(input, 0o600) == 0 else { throw SessionRecordFilesystem.error() }
        }
        guard fstat(input, &info) == 0 else { throw SessionRecordFilesystem.error() }
        let tightened = SessionRecordEntryInfo(info)
        guard tightened.regularOwned, tightened.mode & 0o7777 == 0o600,
              tightened.identity == expected.info.identity,
              tightened.size == expected.info.size,
              tightened.modifiedSeconds == expected.info.modifiedSeconds,
              tightened.modifiedNanos == expected.info.modifiedNanos,
              try named(name) == tightened,
              let current = try fingerprint(name, limit: SessionRecordFilesystem.limit),
              current.info == tightened, current.digest == expected.digest else { throw SessionRecordFailure.changed }
        try ensureNamed()
        return current
    }
    /// Independent actors cannot inspect a newly swapped record before
    /// the exclusive writer verifies it or rolls back. Do not upgrade this
    /// shared lock in place: release it before a legacy migration and use
    /// the exact previously captured fingerprint as the writer fence.
    func withReader<T>(_ action: () throws -> T) throws -> T {
        try ensureNamed()
        guard flock(fd, LOCK_SH | LOCK_NB) == 0 else {
            if errno == EWOULDBLOCK || errno == EAGAIN { throw SessionRecordFailure.readerBusy }
            throw SessionRecordFilesystem.error()
        }
        defer { while flock(fd, LOCK_UN) != 0 && errno == EINTR {} }
        try ensureNamed()
        let value = try action()
        try ensureNamed()
        return value
    }

    func withWriter<T>(_ action: () throws -> T) throws -> T {
        try ensureNamed()
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw SessionRecordFilesystem.error() }
        defer { while flock(fd, LOCK_UN) != 0 && errno == EINTR {} }
        try ensureNamed()
        let value = try action()
        do { try ensureNamed() }
        catch {
            // The mutation body already completed. A later directory move
            // must not be mapped to a clean prepublication conflict.
            throw SessionStoreError.writeOutcomeUncertain("The session directory changed after the transaction completed. Inspect the current workspace before retrying.")
        }
        return value
    }

    func sync() throws {
        try ensureNamed()
        guard fsync(fd) == 0 else { throw SessionRecordFilesystem.error() }
        try ensureNamed()
    }

    func named(_ name: String) throws -> SessionRecordEntryInfo? {
        var info = stat()
        if fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) != 0 {
            if errno == ENOENT { return nil }
            throw SessionRecordFilesystem.error()
        }
        return SessionRecordEntryInfo(info)
    }

    /// An exact stable read from one regular owned inode, with both its
    /// descriptor and named entry checked after all data was read.
    func read(_ name: String, limit: Int, tighten: Bool = false,
              afterRead: (() throws -> Void)? = nil) throws -> SessionRecordEntry? {
        var data = Data()
        guard let info = try consume(name, limit: limit, tighten: tighten, afterRead: afterRead,
                                     chunks: { data.append($0) }) else { return nil }
        return SessionRecordEntry(info: info, data: data)
    }

    /// Saving and stamps need exact fingerprints, not multiple in-memory
    /// copies of a potentially 64 MiB session record. Stream the same bounded,
    /// descriptor-verified payload through SHA-256.
    func fingerprint(_ name: String, limit: Int) throws -> SessionRecordFingerprint? {
        var hash = SHA256()
        guard let info = try consume(name, limit: limit, tighten: false, afterRead: nil,
                                     chunks: { hash.update(data: $0) }) else { return nil }
        return SessionRecordFingerprint(info: info, digest: Data(hash.finalize()))
    }

    private func consume(_ name: String, limit: Int, tighten: Bool,
                         afterRead: (() throws -> Void)?,
                         chunks: (Data) -> Void) throws -> SessionRecordEntryInfo? {
        let input = openat(fd, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if input < 0 {
            guard errno == ENOENT, try named(name) == nil else { throw SessionRecordFailure.unsafeEntry }
            try ensureNamed(); return nil
        }
        let file = FileHandle(fileDescriptor: input, closeOnDealloc: true)
        defer { try? file.close() }
        var first = stat(), final = stat()
        guard fstat(input, &first) == 0, SessionRecordEntryInfo(first).regularOwned,
              first.st_size <= limit else { throw SessionRecordFailure.unsafeEntry }
        if tighten && first.st_mode & 0o7777 != 0o600 {
            guard fchmod(input, 0o600) == 0, fstat(input, &first) == 0 else { throw SessionRecordFilesystem.error() }
        }
        let expected = SessionRecordEntryInfo(first)
        guard expected.regularOwned, expected.size <= limit, try named(name) == expected else {
            throw SessionRecordFailure.changed
        }
        var count = 0
        repeat {
            let bytes = try file.read(upToCount: min(128 * 1024, limit + 1 - count)) ?? Data()
            if bytes.isEmpty { break }
            count += bytes.count
            guard count <= limit else { throw SessionRecordFailure.changed }
            chunks(bytes)
        } while true
        try afterRead?()
        guard count == expected.size, fstat(input, &final) == 0,
              SessionRecordEntryInfo(final) == expected, try named(name) == expected else {
            throw SessionRecordFailure.changed
        }
        try ensureNamed()
        return expected
    }

    /// For explicit reset/remove, an oversized corrupt session record is still
    /// removable. Pin and validate its exact owned regular inode without
    /// allocating arbitrary data; never unlink a directory, link or alias.
    func entryInfo(_ name: String) throws -> SessionRecordEntryInfo? {
        let input = openat(fd, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if input < 0 {
            guard errno == ENOENT, try named(name) == nil else { throw SessionRecordFailure.unsafeEntry }
            try ensureNamed(); return nil
        }
        defer { close(input) }
        var info = stat()
        guard fstat(input, &info) == 0, SessionRecordEntryInfo(info).regularOwned else {
            throw SessionRecordFailure.unsafeEntry
        }
        let expected = SessionRecordEntryInfo(info)
        guard try named(name) == expected else { throw SessionRecordFailure.changed }
        try ensureNamed()
        return expected
    }
}

