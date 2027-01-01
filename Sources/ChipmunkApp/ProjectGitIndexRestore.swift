import CryptoKit
import Darwin
import Foundation

/// Strict decoder for the standard Git v2 index format, as documented in
/// https://git-scm.com/docs/gitformat-index. This is deliberately not a
/// general Git index implementation. A valid checksum, exact sorted
/// stage-zero entries and an optional derived TREE cache are required;
/// v3/v4, split/sparse indexes, conflicts, intent-to-add and unknown
/// extensions are refused before the owner is offered a write action.
struct ProjectGitIndexV2 {
    struct Restore: Equatable, Sendable {
        let path: String
        let indexed: ProjectGitChanges.Blob?
        let head: ProjectGitChanges.Blob?
    }

    private struct Entry {
        let path: Data
        let oid: Data
        let mode: UInt32
        let flags: UInt16
        let raw: Data
    }
    private let objectLength: Int
    private let entries: [Entry]
    private static let magic = Data([68, 73, 82, 67])
    private static let treeMarker = Data([84, 82, 69, 69])

    private static var unsupported: ProjectProblem {
        ProjectProblem("Index restore supports checksum-valid standard Git v2 indexes with only an optional TREE cache, no conflicts, sparse/split entries or unsupported flags. Use Git externally for this index.")
    }

    init(_ bytes: Data, format: String) throws {
        switch format {
        case "sha1": objectLength = 20
        case "sha256": objectLength = 32
        default: throw Self.unsupported
        }
        guard (12 + objectLength...ProjectGitChanges.maxIndexBytes).contains(bytes.count),
              bytes.prefix(4) == Self.magic, Self.u32(bytes, at: 4) == 2 else { throw Self.unsupported }
        let end = bytes.count - objectLength
        guard Self.checksum(Data(bytes.prefix(end)), objectLength: objectLength) == bytes.suffix(objectLength) else {
            throw ProjectProblem("Git index checksum is absent or invalid. Restore was refused.")
        }
        let count = Int(Self.u32(bytes, at: 8))
        guard count <= ProjectFolderScope.maxFiles else { throw Self.unsupported }
        var decoded: [Entry] = [], position = 12
        for _ in 0..<count {
            try Task.checkCancellation()
            let start = position, fixed = 42 + objectLength
            guard end - start >= fixed + 1 else { throw Self.unsupported }
            let mode = Self.u32(bytes, at: start + 24)
            guard [0o100644, 0o100755, 0o120000, 0o160000].contains(mode) else { throw Self.unsupported }
            let oid = bytes.subdata(in: (start + 40)..<(start + 40 + objectLength))
            guard oid.contains(where: { $0 != 0 }) else { throw Self.unsupported }
            let flags = Self.u16(bytes, at: start + 40 + objectLength)
            // v2 extended flag and both merge-stage bits must be zero.
            guard flags & 0x7000 == 0 else { throw Self.unsupported }
            let pathStart = start + fixed
            guard let nul = bytes[pathStart..<end].firstIndex(of: 0), nul > pathStart else { throw Self.unsupported }
            let path = bytes.subdata(in: pathStart..<nul)
            let expectedPathLength = min(path.count, 0xFFF)
            guard Int(flags & 0x0FFF) == expectedPathLength, Self.validPathBytes(path) else { throw Self.unsupported }
            let withoutPadding = nul - start
            let padding = 8 - withoutPadding % 8
            position = nul + padding
            guard position <= end, bytes[nul..<position].allSatisfy({ $0 == 0 }),
                  decoded.last.map({ $0.path.lexicographicallyPrecedes(path) }) ?? true else { throw Self.unsupported }
            decoded.append(Entry(path: path, oid: oid, mode: mode, flags: flags, raw: bytes.subdata(in: start..<position)))
        }
        var hadTree = false
        while position < end {
            guard end - position >= 8 else { throw Self.unsupported }
            let signature = bytes.subdata(in: position..<(position + 4))
            let size = Int(Self.u32(bytes, at: position + 4)); position += 8
            // TREE is only a cache derived from index entries. Deliberately
            // drop it on an actual edit; preserve no obsolete offsets or
            // opaque metadata. All other optional & mandatory extensions,
            // including REUC, UNTR, FSMN, link and sdir, are refused.
            guard signature == Self.treeMarker, !hadTree, size <= end - position else { throw Self.unsupported }
            hadTree = true; position += size
        }
        guard position == end, Self.noDirectoryConflicts(decoded.map(\.path)) else { throw Self.unsupported }
        entries = decoded
    }

    func restored(_ selected: [Restore]) throws -> Data {
        guard (1...ProjectGitChanges.maxBundleRows).contains(selected.count) else { throw Self.unsupported }
        var replacements = Dictionary(uniqueKeysWithValues: entries.map { ($0.path, $0) })
        var seen = Set<Data>()
        for change in selected {
            try Task.checkCancellation()
            guard ProjectFolderScope.permitted(change.path), change.indexed != change.head,
                  change.indexed != nil || change.head != nil else { throw Self.unsupported }
            let path = Data(change.path.utf8)
            guard seen.insert(path).inserted else { throw Self.unsupported }
            let current = replacements[path]
            if let expected = change.indexed {
                guard let current, let oid = Self.object(expected.oid, length: objectLength),
                      let mode = Self.mode(expected.mode), current.oid == oid, current.mode == mode,
                      current.flags & 0x8000 == 0 else {
                    throw ProjectProblem("The selected index entry changed or is marked assume-unchanged. Refresh and inspect it first.")
                }
            } else if current != nil { throw ProjectProblem("The selected index path is no longer absent. Refresh Working Changes.") }
            if let target = change.head {
                guard let oid = Self.object(target.oid, length: objectLength), let mode = Self.mode(target.mode) else { throw Self.unsupported }
                // A new stat record is all zero except the Git mode: Git must
                // compare the actual physical file next time, not assume old
                // staged content from a stale stat cache.
                var raw = Data(repeating: 0, count: 40)
                raw.replaceSubrange(24..<28, with: Self.network32(mode))
                raw.append(oid)
                let flags = UInt16(min(path.count, 0xFFF)); raw.append(Self.network16(flags))
                raw.append(path)
                raw.append(Data(repeating: 0, count: 8 - raw.count % 8))
                replacements[path] = Entry(path: path, oid: oid, mode: mode, flags: flags, raw: raw)
            } else { replacements.removeValue(forKey: path) }
        }
        let next = replacements.values.sorted { $0.path.lexicographicallyPrecedes($1.path) }
        guard next.count <= ProjectFolderScope.maxFiles, Self.noDirectoryConflicts(next.map(\.path)) else {
            throw ProjectProblem("Restoring the checked paths would leave conflicting file/directory entries. Check the matching addition/deletion or use Git externally.")
        }
        var result = Self.magic
        result.append(Self.network32(2)); result.append(Self.network32(UInt32(next.count)))
        for entry in next {
            guard result.count + entry.raw.count + objectLength <= ProjectGitChanges.maxIndexBytes else { throw Self.unsupported }
            result.append(entry.raw)
        }
        result.append(Self.checksum(result, objectLength: objectLength))
        // Verify our own output with the same strict decoder, not only the
        // checksum. All unchanged raw entry records were preserved.
        _ = try ProjectGitIndexV2(result, format: objectLength == 20 ? "sha1" : "sha256")
        return result
    }

    private static func validPathBytes(_ path: Data) -> Bool {
        let components = path.split(separator: 47, omittingEmptySubsequences: false)
        return !components.isEmpty && components.allSatisfy { component in
            !component.isEmpty && component != Data([46]) && component != Data([46, 46])
                && component != Data([46, 103, 105, 116])
        }
    }

    private static func noDirectoryConflicts(_ paths: [Data]) -> Bool {
        let existing = Set(paths)
        guard existing.count == paths.count else { return false }
        for path in paths {
            for slash in path.indices where path[slash] == 47 {
                if existing.contains(Data(path.prefix(slash))) { return false }
            }
        }
        return true
    }

    private static func u16(_ data: Data, at offset: Int) -> UInt16 {
        (UInt16(data[offset]) << 8) | UInt16(data[offset + 1])
    }
    private static func u32(_ data: Data, at offset: Int) -> UInt32 {
        (UInt32(data[offset]) << 24) | (UInt32(data[offset + 1]) << 16) | (UInt32(data[offset + 2]) << 8) | UInt32(data[offset + 3])
    }
    private static func network16(_ value: UInt16) -> Data { Data([UInt8(truncatingIfNeeded: value >> 8), UInt8(truncatingIfNeeded: value)]) }
    private static func network32(_ value: UInt32) -> Data {
        Data([UInt8(truncatingIfNeeded: value >> 24), UInt8(truncatingIfNeeded: value >> 16), UInt8(truncatingIfNeeded: value >> 8), UInt8(truncatingIfNeeded: value)])
    }
    private static func checksum(_ data: Data, objectLength: Int) -> Data {
        objectLength == 20 ? Data(Insecure.SHA1.hash(data: data)) : Data(SHA256.hash(data: data))
    }
    private static func mode(_ mode: String) -> UInt32? {
        switch mode { case "100644": return 0o100644; case "100755": return 0o100755; default: return nil }
    }
    private static func object(_ hex: String, length: Int) -> Data? {
        guard ProjectGitHistory.validOID(hex), hex.utf8.count == length * 2 else { return nil }
        let input = Array(hex.utf8)
        var bytes = Data()
        for offset in stride(from: 0, to: input.count, by: 2) {
            func nibble(_ c: UInt8) -> UInt8 { c < 58 ? c - 48 : c - 87 }
            bytes.append(nibble(input[offset]) << 4 | nibble(input[offset + 1]))
        }
        return bytes.contains(where: { $0 != 0 }) ? bytes : nil
    }
}

/// Index-only transaction using Git's conventional exclusive index.lock and
/// a same-directory atomic exchange on the authorized metadata descriptor.
/// No objects, refs, worktree files or Git commands are written. Cooperating
/// Git writers cannot race past the lock; same-user noncooperating path
/// substitution is detected where possible and any uncertain state retains
/// the displaced index for manual inspection rather than deleting it.
enum ProjectGitIndexFile {
    struct Applied: Sendable {
        let warning: String?
    }
    private struct Node: Equatable {
        let device: dev_t
        let inode: ino_t
        let owner: uid_t
        let group: gid_t
        let mode: mode_t
        init(_ info: stat) {
            device = info.st_dev; inode = info.st_ino; owner = info.st_uid; group = info.st_gid; mode = info.st_mode
        }
    }
    private static var stale: ProjectProblem { ProjectProblem("The local Git index or HEAD changed after approval. No further index action was taken.") }
    private static var blocked: ProjectProblem { ProjectProblem("Git is busy or index.lock already exists. Chipmunk did not remove another writer’s lock.") }
    private static var uncertain: ProjectProblem { ProjectProblem("Index exchange could not be safely verified or rolled back. Inspect .git/index and .git/index.lock with Git closed. Chipmunk retained the displaced metadata and did not delete an uncertain lock.") }

    static func read(root: ProjectFolderScope, metadata: ProjectGitMetadataIdentity) throws -> Data {
        let rootFD = try root.openRoot(); defer { close(rootFD) }
        let directory = try metadata.open(in: rootFD); defer { close(directory) }
        let file = openat(directory, "index", O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else { throw ProjectProblem("A regular existing Git index is required.") }
        defer { close(file) }
        let identity = try node(file)
        let bytes = try stableBytes(file)
        guard sameNamed(directory, "index", identity), try ProjectGitMetadataIdentity(root: root) == metadata else { throw stale }
        return bytes
    }

    /// The caller provides an async exact reviewed HEAD/root/index validator.
    /// It is run on both sides of the swap *while index.lock exists*. It may
    /// read Git, but never write. The validator receives the bytes expected
    /// at the live index pathname for that phase.
    static func replace(root: ProjectFolderScope, metadata: ProjectGitMetadataIdentity, expected: Data, replacement: Data,
                        verify: @escaping (Data) async throws -> Void) async throws -> Applied {
        guard !expected.isEmpty, !replacement.isEmpty, expected != replacement,
              expected.count <= ProjectGitChanges.maxIndexBytes, replacement.count <= ProjectGitChanges.maxIndexBytes else { throw stale }
        try Task.checkCancellation()
        let rootFD = try root.openRoot(); defer { close(rootFD) }
        let directory = try metadata.open(in: rootFD); defer { close(directory) }
        let lock = openat(directory, "index.lock", O_CREAT | O_EXCL | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard lock >= 0 else { throw blocked }
        defer { close(lock) }
        // The lock was created by this call. Never remove any different
        // pathname entry, even during failure cleanup.
        let initialLock: Node
        do { initialLock = try node(lock) }
        catch { throw ProjectProblem("Could not verify the newly created index.lock. Inspect it before using Git again.") }
        var ownedLock: Node? = initialLock
        var swapped = false
        var originalIdentity: Node?
        var stagedIdentity: Node?
        defer {
            if let ownedLock, sameIdentityNamed(directory, "index.lock", ownedLock) { _ = unlinkat(directory, "index.lock", 0) }
        }
        let original = openat(directory, "index", O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard original >= 0 else { throw stale }
        defer { close(original) }
        let old = try node(original)
        originalIdentity = old
        guard old.mode & 0o7000 == 0, old.mode & 0o200 != 0, sameNamed(directory, "index", old),
              try stableBytes(original) == expected else { throw stale }
        // Keep the same owner/group/mode and metadata. A refreshed mtime
        // prevents Git from assuming the previous stat-cache time survived.
        try writeAll(replacement, to: lock)
        guard fcopyfile(original, lock, nil, copyfile_flags_t(COPYFILE_METADATA)) == 0,
              fchmod(lock, old.mode & 0o777) == 0 else {
            throw ProjectProblem("The index’s metadata could not be preserved. The original remains in place.")
        }
        var times = [timespec(tv_sec: 0, tv_nsec: Int(UTIME_OMIT)), timespec(tv_sec: 0, tv_nsec: Int(UTIME_NOW))]
        guard futimens(lock, &times) == 0, fsync(lock) == 0 else {
            throw ProjectProblem("The replacement index could not be synchronized. Nothing was exchanged.")
        }
        let fresh = try node(lock)
        stagedIdentity = fresh; ownedLock = fresh
        guard fresh.device == old.device, fresh.owner == old.owner, fresh.group == old.group,
              fresh.mode == old.mode, sameNamed(directory, "index.lock", fresh), try stableBytes(lock) == replacement else { throw stale }
        try await verify(expected)
        try Task.checkCancellation()
        guard sameNamed(directory, "index", old), sameNamed(directory, "index.lock", fresh),
              try stableBytes(original) == expected, try stableBytes(lock) == replacement,
              try ProjectGitMetadataIdentity(root: root) == metadata else { throw stale }
        let swapFlags = UInt32(RENAME_SWAP)
        guard renameatx_np(directory, "index.lock", directory, "index", swapFlags) == 0 else {
            throw ProjectProblem("This volume does not allow an atomic index exchange. Nothing was exchanged.")
        }
        swapped = true; ownedLock = nil

        // Restore the exact displaced namespace entries on a safely
        // identified failure; never overwrite an unknown lock or live index.
        func rollback() -> Bool {
            guard swapped, let originalIdentity, let stagedIdentity,
                  sameNamed(directory, "index", stagedIdentity), sameNamed(directory, "index.lock", originalIdentity),
                  (try? stableBytes(lock, checkCancellation: false)) == replacement,
                  (try? stableBytes(original, checkCancellation: false)) == expected,
                  renameatx_np(directory, "index", directory, "index.lock", swapFlags) == 0,
                  sameNamed(directory, "index", originalIdentity), sameNamed(directory, "index.lock", stagedIdentity),
                  (try? stableBytes(original, checkCancellation: false)) == expected,
                  (try? stableBytes(lock, checkCancellation: false)) == replacement,
                  fsync(directory) == 0 else { return false }
            swapped = false; ownedLock = stagedIdentity
            return true
        }
        do {
            guard sameNamed(directory, "index", fresh), sameNamed(directory, "index.lock", old),
                  try stableBytes(original) == expected, try stableBytes(lock) == replacement else { throw stale }
            try await verify(replacement)
            try Task.checkCancellation()
            guard sameNamed(directory, "index", fresh), sameNamed(directory, "index.lock", old),
                  try stableBytes(original) == expected, try stableBytes(lock) == replacement,
                  try ProjectGitMetadataIdentity(root: root) == metadata, fsync(directory) == 0 else { throw stale }
        } catch {
            if rollback() { throw error }
            throw uncertain
        }
        // The exchanged index is verified, durable before releasing the
        // conventional lock, and the exact displaced version still exists at
        // that lock pathname. Only now is the old lock removed.
        do {
            try Task.checkCancellation()
            guard sameNamed(directory, "index", fresh), sameNamed(directory, "index.lock", old),
                  try stableBytes(original) == expected, try stableBytes(lock) == replacement,
                  try ProjectGitMetadataIdentity(root: root) == metadata else { throw stale }
        } catch {
            if rollback() { throw error }; throw uncertain
        }
        if unlinkat(directory, "index.lock", 0) != 0 {
            if rollback() { throw ProjectProblem("The old index lock could not be released; the index exchange was rolled back.") }
            throw uncertain
        }
        swapped = false
        let warning = fsync(directory) == 0 ? nil : "The index exchange was verified, but synchronizing the final lock cleanup could not be confirmed. Check Git if a stale lock appears after restart."
        return Applied(warning: warning)
    }

    private static func node(_ file: Int32) throws -> Node {
        var info = stat()
        guard fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == geteuid(), info.st_nlink == 1,
              info.st_flags & UInt32(UF_IMMUTABLE | UF_APPEND | SF_IMMUTABLE | SF_APPEND) == 0 else {
            throw ProjectProblem("Index and lock must be regular single-link files owned by this Mac account.")
        }
        return Node(info)
    }
    private static func sameNamed(_ directory: Int32, _ name: String, _ expected: Node) -> Bool {
        var info = stat()
        return fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0 && info.st_nlink == 1
            && info.st_mode & S_IFMT == S_IFREG && Node(info) == expected
    }
    private static func sameIdentityNamed(_ directory: Int32, _ name: String, _ expected: Node) -> Bool {
        var info = stat()
        return fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0 && info.st_nlink == 1
            && info.st_mode & S_IFMT == S_IFREG && info.st_uid == expected.owner
            && info.st_dev == expected.device && info.st_ino == expected.inode
    }
    private static func stableBytes(_ file: Int32, checkCancellation: Bool = true) throws -> Data {
        var before = stat(), after = stat()
        guard fstat(file, &before) == 0, before.st_mode & S_IFMT == S_IFREG, before.st_nlink == 1,
              before.st_size > 0, before.st_size <= ProjectGitChanges.maxIndexBytes else { throw stale }
        var bytes = Data(count: Int(before.st_size))
        try bytes.withUnsafeMutableBytes { buffer in
            guard let base = buffer.baseAddress else { throw stale }
            var offset = 0
            while offset < buffer.count {
                if checkCancellation { try Task.checkCancellation() }
                let count = pread(file, base.advanced(by: offset), buffer.count - offset, off_t(offset))
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw stale }
                offset += count
            }
        }
        guard fstat(file, &after) == 0, Node(before) == Node(after), after.st_nlink == 1,
              before.st_size == after.st_size, before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
              before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec,
              before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec, before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec else { throw stale }
        return bytes
    }
    private static func writeAll(_ bytes: Data, to file: Int32) throws {
        try bytes.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { throw stale }
            var offset = 0
            while offset < buffer.count {
                try Task.checkCancellation()
                let count = write(file, base.advanced(by: offset), buffer.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw ProjectProblem("Could not write replacement index.lock. The original remains in place.") }
                offset += count
            }
        }
    }
}
