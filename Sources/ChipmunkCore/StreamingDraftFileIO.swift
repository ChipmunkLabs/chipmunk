import Foundation
import Darwin

/// POSIX fingerprints avoid re-reading a long chat on each small frame.
/// ctime detects same-inode edits even when mtime was deliberately restored.
/// Every opened descriptor is itself checked and no symlink is followed.
enum StreamingDraftFileIO {
    struct Fingerprint: Equatable {
        let device: dev_t
        let inode: ino_t
        let size: Int
        let mode: mode_t
        let linkCount: nlink_t
        let modifiedSeconds: Int
        let modifiedNanos: Int
        let changedSeconds: Int
        let changedNanos: Int

        init(_ value: stat) throws {
            guard (value.st_mode & S_IFMT) == S_IFREG, value.st_size >= 0,
                  value.st_size <= Int64(Int.max) else { throw StreamingDraftFrames.Failure.unsafeFile }
            device = value.st_dev; inode = value.st_ino; size = Int(value.st_size); mode = value.st_mode
            linkCount = value.st_nlink
            modifiedSeconds = value.st_mtimespec.tv_sec; modifiedNanos = value.st_mtimespec.tv_nsec
            changedSeconds = value.st_ctimespec.tv_sec; changedNanos = value.st_ctimespec.tv_nsec
        }
        func sameNode(_ other: Self) -> Bool { device == other.device && inode == other.inode }
    }

    static func fingerprint(_ url: URL) throws -> Fingerprint {
        var value = stat()
        guard lstat(url.path, &value) == 0 else { throw posix() }
        return try Fingerprint(value)
    }

    private static func fingerprint(_ fd: Int32) throws -> Fingerprint {
        var value = stat()
        guard fstat(fd, &value) == 0 else { throw posix() }
        return try Fingerprint(value)
    }

    static func read(_ url: URL, maximumBytes: Int) throws -> (Data, Fingerprint) {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw posix() }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        let before = try fingerprint(fd)
        guard before.linkCount == 1, try fingerprint(url) == before else { throw StreamingDraftFrames.Failure.unsafeFile }
        guard before.size <= maximumBytes else { throw StreamingDraftFrames.Failure.limit }
        // A racing external writer cannot force unlimited allocation, nor
        // replace the named file while the descriptor silently reads old data.
        let data = try handle.read(upToCount: before.size + 1) ?? Data()
        guard data.count == before.size, try fingerprint(fd) == before,
              try fingerprint(url) == before else { throw StreamingDraftFrames.Failure.staleCursor }
        return (data, before)
    }

    static func writeNew(_ url: URL, bytes: Data) throws {
        // O_EXCL means even a dangling symlink cannot be overwritten or
        // used as the destination. Permission 0600 applies at creation.
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
        guard fd >= 0 else { throw posix() }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        do {
            guard fchmod(fd, mode_t(0o600)) == 0 else { throw posix() }
            let before = try fingerprint(fd)
            guard before.linkCount == 1, before.mode & 0o777 == 0o600 else { throw StreamingDraftFrames.Failure.unsafeFile }
            try handle.write(contentsOf: bytes)
            try handle.synchronize()
            let after = try fingerprint(fd)
            guard before.sameNode(after), after.size == bytes.count, try fingerprint(url) == after else {
                throw StreamingDraftFrames.Failure.staleCursor
            }
        } catch {
            // Only remove the file we created, not a racing replacement.
            if let descriptor = try? fingerprint(fd),
               let current = try? fingerprint(url), descriptor.sameNode(current) { _ = unlink(url.path) }
            throw error
        }
    }

    static func append(_ url: URL, bytes: Data, expected: Fingerprint) throws -> Fingerprint {
        let fd = open(url.path, O_WRONLY | O_APPEND | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw posix() }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw posix() }
        defer { _ = flock(fd, LOCK_UN) }
        let before = try fingerprint(fd)
        guard before == expected, before.linkCount == 1, try fingerprint(url) == expected,
              bytes.count <= StreamingDraftFrames.maximumFileBytes - before.size else { throw StreamingDraftFrames.Failure.staleCursor }
        try handle.write(contentsOf: bytes)
        // A successfully returned cursor is synchronized before the UI adds
        // that delta. A crash during an append leaves a detectable torn tail.
        try handle.synchronize()
        let after = try fingerprint(fd)
        guard expected.sameNode(after), after.size == expected.size + bytes.count,
              try fingerprint(url) == after else { throw StreamingDraftFrames.Failure.staleCursor }
        return after
    }

    static func tightenOwnerOnly(_ url: URL) throws {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw posix() }
        defer { _ = close(fd) }
        let before = try fingerprint(fd)
        guard before.linkCount == 1, try fingerprint(url) == before else { throw StreamingDraftFrames.Failure.unsafeFile }
        guard fchmod(fd, mode_t(0o600)) == 0 else { throw posix() }
        let after = try fingerprint(fd)
        guard before.sameNode(after), after.linkCount == 1, after.mode & 0o777 == 0o600,
              try fingerprint(url) == after else { throw StreamingDraftFrames.Failure.unsafeFile }
    }

    private static func posix() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}
