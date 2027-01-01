import CryptoKit
import Darwin
import Foundation
#if os(macOS)
import ChipmunkCore
#endif

/// The store receives already authenticated AES-GCM ciphertext only. It
/// never receives/decrypts draft or command text. A remembered pairing holds
/// one exact writer lease; every update compares its prior ciphertext bytes
/// and inode, publishes a private sibling, and verifies the committed result.
/// iOS uses only its OS-owned container root, and both platforms refuse linked
/// child paths. Another process or external modification fails closed.
final class DeviceSealedCache {
    enum Problem: Error, Equatable {
        case busy, unsafeEntry, changed, unavailable, tooLarge, needsInspection
    }
    static let maximumBytes = 17 * 1024 * 1024

    struct Identity: Equatable {
        let device: dev_t, inode: ino_t
        init(_ info: stat) { device = info.st_dev; inode = info.st_ino }
    }
    struct Entry: Equatable {
        let identity: Identity
        let mode: mode_t
        let owner: uid_t
        let links: nlink_t
        let size: Int64
        let modifiedSeconds: Int, modifiedNanos: Int
        let changedSeconds: Int, changedNanos: Int
        init(_ info: stat) {
            identity = .init(info); mode = info.st_mode; owner = info.st_uid; links = info.st_nlink
            size = Int64(info.st_size)
            modifiedSeconds = info.st_mtimespec.tv_sec; modifiedNanos = info.st_mtimespec.tv_nsec
            changedSeconds = info.st_ctimespec.tv_sec; changedNanos = info.st_ctimespec.tv_nsec
        }
        var regularOwned: Bool { mode & S_IFMT == S_IFREG && owner == geteuid() && links == 1 && size >= 0 }
        var privateMode: Bool { mode & 0o7777 == 0o600 }
        func sameAfterRename(_ other: Entry) -> Bool {
            identity == other.identity && mode == other.mode && owner == other.owner && links == other.links && size == other.size &&
                modifiedSeconds == other.modifiedSeconds && modifiedNanos == other.modifiedNanos
        }
    }
    struct Fingerprint: Equatable {
        let entry: Entry
        let digest: Data
        func sameAfterRename(_ other: Fingerprint) -> Bool { entry.sameAfterRename(other.entry) && digest == other.digest }
    }
    enum Stamp: Equatable { case missing, present(Fingerprint) }
    struct Readback { let ciphertext: Data?; let stamp: Stamp }

    /// macOS inherited extended ACLs can grant access despite 0600/0700.
    /// Strip only this app-owned descriptor, then prove absence. iOS uses
    /// its OS-owned container and complete file protection instead.
    private static func noExtendedACL(_ fd: Int32) -> Bool {
        #if os(macOS)
        do { try PrivateDescriptorACL.verifyAbsent(fd); return true }
        catch { return false }
        #else
        return true
        #endif
    }
    private static func stripInheritedACL(_ fd: Int32) throws {
        #if os(macOS)
        do { try PrivateDescriptorACL.stripAndVerify(fd) }
        catch { throw Problem.unsafeEntry }
        #endif
    }

    private final class Directory {
        let fd: Int32
        let path: String
        let identity: Identity
        init(fd: Int32, path: String, info: stat) { self.fd = fd; self.path = path; identity = .init(info) }
        deinit { close(fd) }

        static func normalized(_ url: URL) throws -> String {
            guard url.isFileURL, let path = WorkspaceRawPath.normalizedAbsolute(url.path) else { throw Problem.unsafeEntry }
            return path
        }
        static func openExact(_ path: String, create: Bool) throws -> Directory? {
            #if os(iOS)
            guard let home = WorkspaceRawPath.normalizedAbsolute(NSHomeDirectory()),
                  WorkspaceRawPath.hasExactValue(path, home) || WorkspaceRawPath.starts(path, with: home + "/") else { throw Problem.unsafeEntry }
            var fd = open(home, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            let components = WorkspaceRawPath.components(path, droppingPrefixBytes: home.utf8.count)
            #else
            var fd = open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            let components = WorkspaceRawPath.components(path)
            #endif
            guard fd >= 0 else { throw Problem.unavailable }
            var retained = false
            defer { if !retained { close(fd) } }
            for component in components {
                let name = String(component)
                var child = openat(fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                if child < 0 && errno == ENOENT {
                    guard create else { return nil }
                    if mkdirat(fd, name, 0o700) != 0 && errno != EEXIST { throw Problem.unavailable }
                    child = openat(fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                    if child >= 0 && fsync(fd) != 0 { close(child); throw Problem.unavailable }
                }
                guard child >= 0 else {
                    if errno == ELOOP || errno == ENOTDIR { throw Problem.unsafeEntry }
                    throw Problem.unavailable
                }
                close(fd); fd = child
            }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == geteuid() else { throw Problem.unsafeEntry }
            retained = true
            return Directory(fd: fd, path: path, info: info)
        }
        func verifyNamed() throws {
            guard let named = try Self.openExact(path, create: false), named.identity == identity else { throw Problem.changed }
        }
        func verifyPrivate() throws {
            try verifyNamed()
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_uid == geteuid(), info.st_mode & S_IFMT == S_IFDIR,
                  info.st_mode & 0o7777 == 0o700 else { throw Problem.unsafeEntry }
            #if os(macOS)
            do { try PrivateDescriptorACL.verifyPrivateDirectory(fd) }
            catch { throw Problem.unsafeEntry }
            try verifyNamed()
            #endif
        }
        func named(_ name: String) throws -> Entry? {
            var info = stat()
            if fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 { return .init(info) }
            if errno == ENOENT { return nil }
            throw Problem.unavailable
        }
        func sync() throws { guard fsync(fd) == 0 else { throw Problem.unavailable } }
        func tighten() throws {
            try verifyNamed()
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_uid == geteuid() else { throw Problem.unsafeEntry }
            if info.st_mode & 0o7777 != 0o700 { guard fchmod(fd, 0o700) == 0 else { throw Problem.unavailable } }
            try DeviceSealedCache.stripInheritedACL(fd)
            #if os(iOS) || os(macOS)
            // Only the already-opened app-owned cache folder, never a
            // linked parent/item, is excluded from device backups.
            var url = URL(fileURLWithPath: path, isDirectory: true)
            try verifyNamed()
            var values = URLResourceValues(); values.isExcludedFromBackup = true
            try url.setResourceValues(values)
            try verifyPrivate()
            #endif
        }
    }

    let peerID: UUID
    private let dir: Directory
    private let leaf: String
    private let lockName: String
    private let transactionName: String
    private let lockFD: Int32
    private let lockIdentity: Identity
    private var active = true
    private var retainedSiblings = Set<String>()
    private var transactionRetained = false

    init(peerID: UUID, directory: URL, create: Bool = true) throws {
        self.peerID = peerID
        leaf = peerID.uuidString + ".sealed"
        lockName = "." + peerID.uuidString + ".sealed.lock"
        transactionName = "." + peerID.uuidString + ".sealed.transaction"
        let path = try Directory.normalized(directory)
        guard let opened = try Directory.openExact(path, create: create) else { throw Problem.unavailable }
        dir = opened
        try opened.tighten()
        let fd = openat(opened.fd, lockName, O_RDWR | O_CREAT | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Problem.unsafeEntry }
        var success = false, locked = false
        defer {
            if !success {
                if locked { while flock(fd, LOCK_UN) != 0 && errno == EINTR {} }
                close(fd)
            }
        }
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw Problem.unavailable }
        let initial = Entry(info)
        guard initial.regularOwned, initial.size == 0, try opened.named(lockName) == initial else { throw Problem.unsafeEntry }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw Problem.busy }
        locked = true
        if !initial.privateMode { guard fchmod(fd, 0o600) == 0 else { throw Problem.unavailable } }
        try Self.stripInheritedACL(fd)
        guard fstat(fd, &info) == 0 else { throw Problem.unavailable }
        let final = Entry(info)
        guard final.regularOwned, final.privateMode, final.size == 0, Self.noExtendedACL(fd), try opened.named(lockName) == final else { throw Problem.changed }
        try opened.verifyNamed(); try opened.sync()
        lockFD = fd; lockIdentity = final.identity; success = true
        do { try discoverRecovery() }
        catch { release(); throw error }
    }
    deinit { release() }
    func release() {
        guard active else { return }; active = false
        while flock(lockFD, LOCK_UN) != 0 && errno == EINTR {}
        close(lockFD)
    }
    private func verifyLease() throws {
        guard active else { throw Problem.changed }
        try dir.verifyPrivate()
        var info = stat()
        guard fstat(lockFD, &info) == 0 else { throw Problem.changed }
        let locked = Entry(info)
        guard locked.regularOwned, locked.privateMode, locked.size == 0, locked.identity == lockIdentity, Self.noExtendedACL(lockFD),
              try dir.named(lockName) == locked else { throw Problem.changed }
    }

    /// Only exact peer-owned transaction siblings are recognized. Read
    /// names through the held directory descriptor, not arbitrary paths.
    private func discoverRecovery() throws {
        try verifyLease()
        let duplicate = openat(dir.fd, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard duplicate >= 0 else { throw Problem.unavailable }
        guard let stream = fdopendir(duplicate) else { close(duplicate); throw Problem.unavailable }
        defer { closedir(stream) }
        let prefix = ".chipmunk-sealed-" + peerID.uuidString + "-"
        var found = Set<String>(), count = 0
        while true {
            errno = 0
            guard let entry = readdir(stream) else {
                if errno != 0 { throw Problem.unavailable }
                break
            }
            count += 1
            guard count <= 16_384 else { throw Problem.needsInspection }
            let capacity = MemoryLayout.size(ofValue: entry.pointee.d_name)
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: capacity) { String(validatingUTF8: $0) }
            }
            guard let name, name.utf8.count == prefix.utf8.count + 36 + 4,
                  name.utf8.starts(with: prefix.utf8), name.utf8.suffix(4).elementsEqual(".tmp".utf8) else { continue }
            let id = String(decoding: name.utf8.dropFirst(prefix.utf8.count).dropLast(4), as: UTF8.self)
            guard let value = UUID(uuidString: id), value.uuidString.utf8.elementsEqual(id.utf8) else { continue }
            found.insert(name)
        }
        try verifyLease()
        retainedSiblings = found
        transactionRetained = try dir.named(transactionName) != nil
    }

    private func beginTransaction() throws -> Entry {
        try discoverRecovery()
        guard retainedSiblings.isEmpty, !transactionRetained else { throw Problem.needsInspection }
        let fd = openat(dir.fd, transactionName, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Problem.needsInspection }
        defer { close(fd) }
        transactionRetained = true
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw Problem.unavailable }
        let initial = Entry(info)
        guard initial.regularOwned, initial.size == 0, try dir.named(transactionName) == initial else { throw Problem.needsInspection }
        guard fchmod(fd, 0o600) == 0 else { throw Problem.unavailable }
        try Self.stripInheritedACL(fd)
        guard fstat(fd, &info) == 0 else { throw Problem.unavailable }
        let marker = Entry(info)
        guard marker.regularOwned, marker.privateMode, marker.size == 0, Self.noExtendedACL(fd),
              try dir.named(transactionName) == marker, fsync(fd) == 0 else { throw Problem.needsInspection }
        try dir.sync(); try verifyLease()
        return marker
    }

    private func finishTransaction(_ marker: Entry) throws {
        try verifyLease()
        guard marker.regularOwned, marker.privateMode, marker.size == 0,
              try dir.named(transactionName) == marker else { throw Problem.needsInspection }
        guard unlinkat(dir.fd, transactionName, 0) == 0 else { throw Problem.needsInspection }
        try dir.sync(); try verifyLease()
        guard try dir.named(transactionName) == nil else { throw Problem.needsInspection }
        transactionRetained = false
    }

    #if os(iOS)
    /// Harden an existing or staged encrypted inode to the documented
    /// complete-protection class, with exact descriptor/name checks around
    /// the Foundation metadata operation. Ciphertext is already AES sealed.
    private func completeProtection(_ name: String, fd: Int32, prior: Entry, allowSetting: Bool = false) throws -> Entry {
        let url = URL(fileURLWithPath: dir.path, isDirectory: true).appendingPathComponent(name)
        try verifyLease()
        guard try dir.named(name) == prior else { throw Problem.changed }
        func currentProtection() throws -> FileProtectionType? {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            return (attributes[.protectionKey] as? FileProtectionType) ??
                (attributes[.protectionKey] as? String).map(FileProtectionType.init(rawValue:))
        }
        var protection = try currentProtection()
        if protection != .complete && allowSetting && prior.size == 0 {
            // A fresh private empty stage may receive Foundation's documented
            // protection attribute. Never set it through a previously saved
            // ciphertext path, which may have been externally substituted.
            try verifyLease()
            guard try dir.named(name) == prior else { throw Problem.changed }
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: url.path)
            protection = try currentProtection()
        }
        #if targetEnvironment(simulator)
        // Actual simulator Foundation metadata returns nil even after both
        // setAttributes(.complete) and .completeFileProtection writes. Keep
        // AES sealing and descriptor constraints active; this allowance is
        // compiled out of the physical iPhone build. A reported weaker class
        // is never accepted.
        guard protection == nil || protection == .complete else { throw Problem.unavailable }
        #else
        guard protection == .complete else { throw Problem.unsafeEntry }
        #endif
        try verifyLease()
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw Problem.changed }
        let current = Entry(info)
        guard current.sameAfterRename(prior), try dir.named(name) == current else { throw Problem.changed }
        return current
    }
    #endif

    /// The descriptor is opened no-follow and read bounded. Compare the
    /// exact named entry before/after and ensure bytes match its size.
    private func readEntry(_ name: String, tighten: Bool = false, verifyProtection: Bool = true) throws -> (Data, Fingerprint)? {
        try verifyLease()
        guard let named = try dir.named(name) else { return nil }
        guard named.regularOwned else { throw Problem.unsafeEntry }
        guard named.size <= Self.maximumBytes else { throw Problem.tooLarge }
        let fd = openat(dir.fd, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw Problem.changed }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, Entry(info) == named else { throw Problem.changed }
        var initial = named
        if tighten {
            if !named.privateMode { guard fchmod(fd, 0o600) == 0 else { throw Problem.unavailable } }
            try Self.stripInheritedACL(fd)
            guard fstat(fd, &info) == 0 else { throw Problem.unavailable }
            initial = Entry(info)
            guard initial.regularOwned, initial.privateMode, initial.identity == named.identity,
                  try dir.named(name) == initial else { throw Problem.changed }
        }
        guard Self.noExtendedACL(fd) else { throw Problem.unsafeEntry }
        #if os(iOS)
        if verifyProtection { initial = try completeProtection(name, fd: fd, prior: initial) }
        #endif
        var data = Data(); data.reserveCapacity(Int(initial.size))
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if count == 0 { break }
            if count < 0 { if errno == EINTR { continue }; throw Problem.unavailable }
            guard data.count + count <= Self.maximumBytes else { throw Problem.tooLarge }
            data.append(contentsOf: buffer.prefix(count))
        }
        guard data.count == initial.size, fstat(fd, &info) == 0, Entry(info) == initial,
              try dir.named(name) == initial else { throw Problem.changed }
        try verifyLease()
        return (data, Fingerprint(entry: initial, digest: Data(SHA256.hash(data: data))))
    }
    func read() throws -> Readback {
        try discoverRecovery()
        guard retainedSiblings.isEmpty, !transactionRetained else { throw Problem.needsInspection }
        if let (data, fingerprint) = try readEntry(leaf, tighten: true) { return .init(ciphertext: data, stamp: .present(fingerprint)) }
        return .init(ciphertext: nil, stamp: .missing)
    }
    /// Identical plaintext need not create new ciphertext, but a skipped
    /// write still verifies the exact durable encrypted revision and absence
    /// of interrupted transaction state before reporting confirmation.
    func verify(expected: Stamp) throws {
        try discoverRecovery()
        guard retainedSiblings.isEmpty, !transactionRetained else { throw Problem.needsInspection }
        guard try stamp(leaf) == expected else { throw Problem.changed }
    }
    private func stamp(_ name: String, verifyProtection: Bool = true) throws -> Stamp {
        guard let (_, fingerprint) = try readEntry(name, verifyProtection: verifyProtection) else { return .missing }
        return .present(fingerprint)
    }
    private func sibling() -> String { ".chipmunk-sealed-" + peerID.uuidString + "-" + UUID().uuidString + ".tmp" }

    /// Temp bytes are encrypted already, private before publishing, and
    /// iOS complete file protection is established/verified on the exact
    /// named staged inode, never on a substituted final leaf.
    private func createStage(_ bytes: Data, name: String) throws -> Fingerprint {
        try verifyLease()
        guard !bytes.isEmpty, bytes.count <= Self.maximumBytes else { throw Problem.tooLarge }
        let fd = openat(dir.fd, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Problem.unavailable }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw Problem.changed }
        let created = Entry(info)
        guard created.regularOwned, created.size == 0, try dir.named(name) == created else { throw Problem.changed }
        retainedSiblings.insert(name)
        guard fchmod(fd, 0o600) == 0 else { throw Problem.unavailable }
        try Self.stripInheritedACL(fd)
        guard fstat(fd, &info) == 0 else { throw Problem.unavailable }
        let original = Entry(info)
        guard original.regularOwned, original.privateMode, original.size == 0, Self.noExtendedACL(fd),
              original.identity == created.identity, try dir.named(name) == original else { throw Problem.changed }
        #if os(iOS)
        _ = try completeProtection(name, fd: fd, prior: original, allowSetting: true)
        #endif
        try bytes.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let count = Darwin.write(fd, raw.baseAddress?.advanced(by: offset), raw.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw Problem.unavailable }
                offset += count
            }
        }
        guard fsync(fd) == 0, fstat(fd, &info) == 0 else { throw Problem.unavailable }
        let final = Entry(info)
        guard final.regularOwned, final.privateMode, final.identity == original.identity, Self.noExtendedACL(fd),
              final.size == bytes.count, try dir.named(name) == final else { throw Problem.changed }
        try dir.sync(); try verifyLease()
        let expected = Fingerprint(entry: final, digest: Data(SHA256.hash(data: bytes)))
        guard try stamp(name) == .present(expected) else { throw Problem.changed }
        return expected
    }

    private func removeExactSibling(_ name: String, expected: Fingerprint, verifyProtection: Bool = true) throws {
        try verifyLease()
        guard try stamp(name, verifyProtection: verifyProtection) == .present(expected) else { throw Problem.needsInspection }
        guard unlinkat(dir.fd, name, 0) == 0 else { throw Problem.needsInspection }
        try dir.sync(); try verifyLease()
        guard try dir.named(name) == nil else { throw Problem.needsInspection }
        retainedSiblings.remove(name)
    }

    /// Atomic never-overwrite for a missing leaf; exchange while preserving
    /// the original inode for replacement. Verify both post-rename payloads
    /// and only remove the exact displaced bytes after publication succeeds.
    enum Phase { case afterStage, afterRename }
    /// Optional deterministic fault barrier for disposable tests only. It
    /// cannot replace or bypass any expected-stamp or descriptor validation.
    func write(_ sealed: Data, expected: Stamp, testing hook: ((Phase) throws -> Void)? = nil) throws -> Stamp {
        try verifyLease()
        guard try stamp(leaf) == expected else { throw Problem.changed }
        let marker = try beginTransaction()
        let name = sibling()
        var staged: Fingerprint?, renamed = false
        do {
            let candidate = try createStage(sealed, name: name)
            staged = candidate
            try hook?(.afterStage)
            try verifyLease()
            guard try stamp(leaf) == expected, try stamp(name) == .present(candidate) else { throw Problem.changed }
            switch expected {
            case .missing:
                guard renameatx_np(dir.fd, name, dir.fd, leaf, UInt32(RENAME_EXCL)) == 0 else { throw Problem.changed }
                renamed = true
                try hook?(.afterRename)
                try dir.sync(); try verifyLease()
                guard case .present(let committed) = try stamp(leaf), committed.sameAfterRename(candidate),
                      try dir.named(name) == nil else { throw Problem.needsInspection }
                retainedSiblings.remove(name)
                try finishTransaction(marker)
                return .present(committed)
            case .present(let old):
                guard renameatx_np(dir.fd, name, dir.fd, leaf, UInt32(RENAME_SWAP)) == 0 else { throw Problem.changed }
                renamed = true
                try hook?(.afterRename)
                try dir.sync(); try verifyLease()
                let newStamp = try stamp(leaf), displaced = try stamp(name)
                guard case .present(let committed) = newStamp, committed.sameAfterRename(candidate),
                      case .present(let previous) = displaced, previous.sameAfterRename(old) else {
                    // Do not discard an unknown externally replaced inode.
                    // Both named encrypted stages stay inspectable; no
                    // unverified rollback or new mutation follows.
                    throw Problem.needsInspection
                }
                try removeExactSibling(name, expected: previous)
                guard try stamp(leaf) == newStamp else { throw Problem.needsInspection }
                try finishTransaction(marker)
                return newStamp
            }
        } catch {
            if !renamed {
                if let staged { try? removeExactSibling(name, expected: staged) }
                // Discard the marker only after proving no staged sibling
                // remains and the old exact leaf was never changed. If a
                // crash or external replacement is ambiguous, keep it and
                // fail closed on the next process.
                do {
                    if try stamp(leaf) == expected, try dir.named(name) == nil, retainedSiblings.isEmpty {
                        try finishTransaction(marker)
                    }
                } catch { }
            }
            throw error
        }
    }

    static func removeOwned(peerID: UUID, directory: URL?) -> WorkspaceForgetReceipt.Cache {
        guard let directory else { return .unconfirmed }
        do {
            let path = try Directory.normalized(directory)
            guard try Directory.openExact(path, create: false) != nil else { return .absent }
            let cache = try DeviceSealedCache(peerID: peerID, directory: directory, create: false)
            defer { cache.release() }
            return try cache.remove()
        } catch Problem.unsafeEntry { return .unsafeRetained }
        catch { return .unconfirmed }
    }

    /// Explicit authorized forget may remove only exact peer UUID-owned
    /// encrypted files and its zero-byte transaction marker. No restoration
    /// or replay is inferred from any retained sibling. Unsafe files remain.
    func remove(expected: Stamp? = nil) throws -> WorkspaceForgetReceipt.Cache {
        try discoverRecovery()
        // Explicit forget is also the recovery path for damaged or weakened
        // encryption metadata. It compares bounded exact ciphertext under
        // the same lease but never decrypts, reads into the UI, or requires
        // an existing Data Protection class to authorize deletion.
        let verifyProtection = expected != nil
        let current = try stamp(leaf, verifyProtection: verifyProtection)
        if let expected, current != expected { throw Problem.changed }
        var didRemove = false
        if case .present(let prior) = current {
            let name = sibling()
            guard try stamp(leaf, verifyProtection: verifyProtection) == current else { throw Problem.changed }
            guard renameatx_np(dir.fd, leaf, dir.fd, name, UInt32(RENAME_EXCL)) == 0 else { throw Problem.changed }
            retainedSiblings.insert(name)
            try dir.sync(); try verifyLease()
            guard try dir.named(leaf) == nil, case .present(let displaced) = try stamp(name, verifyProtection: verifyProtection),
                  displaced.sameAfterRename(prior) else { throw Problem.needsInspection }
            try removeExactSibling(name, expected: displaced, verifyProtection: verifyProtection); didRemove = true
        }
        for name in retainedSiblings.sorted() {
            guard case .present(let prior) = try stamp(name, verifyProtection: verifyProtection) else { throw Problem.needsInspection }
            try removeExactSibling(name, expected: prior, verifyProtection: verifyProtection); didRemove = true
        }
        if transactionRetained {
            guard let marker = try dir.named(transactionName), marker.regularOwned, marker.privateMode, marker.size == 0 else { throw Problem.unsafeEntry }
            try finishTransaction(marker); didRemove = true
        }
        try discoverRecovery()
        guard try dir.named(leaf) == nil, retainedSiblings.isEmpty, !transactionRetained else { throw Problem.needsInspection }
        return didRemove ? .removed : .absent
    }
}
