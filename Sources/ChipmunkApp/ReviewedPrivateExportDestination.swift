import ChipmunkCore
import CryptoKit
import Darwin
import Foundation

enum ReviewedPrivateExportIssue: LocalizedError, Equatable {
    case stale, destination, exists, publication, needsInspection(String)
    var errorDescription: String? {
        switch self {
        case .stale: return "The exact export review, destination or scope changed. Review a fresh export."
        case .destination: return "Choose a new regular filename of the reviewed type in an existing ordinary export folder. The reviewed folder may have changed."
        case .exists: return "An existing file, folder or symbolic link occupies that name. Choose a new filename."
        case .publication: return "The exact reviewed private file could not be published. No existing destination was overwritten."
        case .needsInspection(let path): return "Export staging, publication or final identity verification could not be confirmed. Inspect this location before trying again: " + path
        }
    }
}

/// Exact new-file destination review; never opens or replaces an existing
/// destination. The selected physical parent is bound across the preview and
/// final publication, not simply resolved again after a confirmation.
struct ReviewedPrivateExportDestination: Equatable, Sendable {
    let parent: String
    private let device: dev_t
    private let inode: ino_t
    let filename: String
    let fingerprint: String
    private let byteCount: Int
    private let limit: Int
    private let expires: Date
    var url: URL { URL(fileURLWithPath: parent, isDirectory: true).appendingPathComponent(filename) }

    static func prepare(_ url: URL, bytes: Data, fileExtension: String, limit: Int) throws -> Self {
        guard url.isFileURL, !url.hasDirectoryPath, (1...20).contains(fileExtension.utf8.count),
              fileExtension.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) }),
              url.pathExtension.lowercased() == fileExtension, !bytes.isEmpty, bytes.count <= limit, limit > 0 else { throw ReviewedPrivateExportIssue.destination }
        let filename = url.lastPathComponent
        guard filename.utf8.first != 0x2e, !filename.utf8.contains(where: { [0x2f, 0x5c, 0x3a, 0].contains($0) }),
              filename == filename.trimmingCharacters(in: .whitespacesAndNewlines),
              !filename.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || $0.properties.isBidiControl || $0.properties.generalCategory == .format }),
              (1...255).contains(filename.utf8.count),
              let resolved = realpath(url.deletingLastPathComponent().path, nil) else { throw ReviewedPrivateExportIssue.destination }
        defer { free(resolved) }
        let parent = String(cString: resolved)
        let components = URL(fileURLWithPath: parent).pathComponents.map { $0.lowercased() }
        guard !components.contains(where: { [".git", ".ssh", ".aws", ".gnupg", ".kube", ".azure", ".config", "keychains"].contains($0) }) else { throw ReviewedPrivateExportIssue.destination }
        let fd = open(parent, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { throw ReviewedPrivateExportIssue.destination }
        defer { close(fd) }
        var info = stat(), named = stat()
        guard fstat(fd, &info) == 0, lstat(parent, &named) == 0, info.st_dev == named.st_dev, info.st_ino == named.st_ino else { throw ReviewedPrivateExportIssue.destination }
        try checkVacant(fd: fd, name: filename)
        return Self(parent: parent, device: info.st_dev, inode: info.st_ino, filename: filename, fingerprint: Self.digest(bytes),
                    byteCount: bytes.count, limit: limit, expires: Date().addingTimeInterval(300))
    }

    private static func checkVacant(fd: Int32, name: String) throws {
        var info = stat()
        guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) != 0 else { throw ReviewedPrivateExportIssue.exists }
        guard errno == ENOENT else { throw ReviewedPrivateExportIssue.destination }
    }

    static func digest(_ bytes: Data) -> String { SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() }

    func requireOutside(_ directory: URL?) throws {
        guard let directory else { return }
        guard let resolved = realpath(directory.path, nil) else { throw ReviewedPrivateExportIssue.destination }
        defer { free(resolved) }
        let root = String(cString: resolved)
        guard !parent.utf8.elementsEqual(root.utf8), !parent.utf8.starts(with: (root + "/").utf8) else { throw ReviewedPrivateExportIssue.destination }
        // Also compare physical ancestry, not just path spelling on a
        // case-insensitive volume. Never publish into app-private storage.
        var protected = stat()
        guard lstat(root, &protected) == 0, protected.st_mode & S_IFMT == S_IFDIR else { throw ReviewedPrivateExportIssue.destination }
        var ancestor = URL(fileURLWithPath: parent, isDirectory: true)
        while true {
            var info = stat()
            guard lstat(ancestor.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
                  info.st_dev != protected.st_dev || info.st_ino != protected.st_ino else { throw ReviewedPrivateExportIssue.destination }
            let next = ancestor.deletingLastPathComponent()
            if next.path == ancestor.path { break }
            ancestor = next
        }
    }

    /// Shared owner-private descriptor gate. A false return from
    /// enforceOwnerOnly means no changes were needed, not a failure.
    private static func makePrivate(_ fd:Int32) throws {
        _ = try PrivateDescriptorACL.enforceOwnerOnly(fd,mode:0o600)
    }

    private static func isPrivate(_ fd:Int32) -> Bool {
        (try? PrivateDescriptorACL.verifyOwnerOnly(fd,mode:0o600)) != nil
    }

    func publish(_ bytes: Data, beforePublish: () throws -> Void = {}, afterPublish: () throws -> Void = {}) throws {
        guard expires > Date(), fingerprint == Self.digest(bytes), bytes.count == byteCount, !bytes.isEmpty, bytes.count <= limit else { throw ReviewedPrivateExportIssue.stale }
        let fd = open(parent, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { throw ReviewedPrivateExportIssue.destination }
        defer { close(fd) }
        func parentStillSelected() -> Bool {
            var descriptor = stat(), named = stat()
            guard fstat(fd, &descriptor) == 0, lstat(parent, &named) == 0,
                  let current = realpath(parent, nil) else { return false }
            defer { free(current) }
            return parent.utf8.elementsEqual(String(cString: current).utf8) && descriptor.st_dev == device && descriptor.st_ino == inode
                && named.st_dev == device && named.st_ino == inode && named.st_mode & S_IFMT == S_IFDIR
        }
        guard parentStillSelected() else { throw ReviewedPrivateExportIssue.destination }
        try Self.checkVacant(fd: fd, name: filename)
        let temp = ".chipmunk-reviewed-export-" + UUID().uuidString
        let file = openat(fd, temp, O_CREAT | O_EXCL | O_NOFOLLOW | O_RDWR | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw ReviewedPrivateExportIssue.publication }
        var original = stat()
        guard fstat(file, &original) == 0 else {
            close(file)
            throw ReviewedPrivateExportIssue.needsInspection(URL(fileURLWithPath: parent).appendingPathComponent(temp).path)
        }
        defer {
            close(file)
            var named = stat()
            if fstatat(fd, temp, &named, AT_SYMLINK_NOFOLLOW) == 0 && named.st_dev == original.st_dev && named.st_ino == original.st_ino && named.st_nlink == 1 {
                _ = unlinkat(fd, temp, 0)
            }
        }
        // Verify private ownership, mode and no inherited extended ACL
        // before writing plaintext, not after.
        do { try Self.makePrivate(file) } catch { throw ReviewedPrivateExportIssue.publication }
        try bytes.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { throw ReviewedPrivateExportIssue.publication }
            var offset = 0
            while offset < buffer.count {
                try Task.checkCancellation()
                let count = write(file, base.advanced(by: offset), buffer.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw ReviewedPrivateExportIssue.publication }
                offset += count
            }
        }
        func expectedFile(_ name: String) -> Bool {
            var named = stat(), descriptor = stat()
            return fstatat(fd, name, &named, AT_SYMLINK_NOFOLLOW) == 0 && fstat(file, &descriptor) == 0
                && named.st_dev == original.st_dev && named.st_ino == original.st_ino && named.st_nlink == 1
                && descriptor.st_dev == original.st_dev && descriptor.st_ino == original.st_ino && descriptor.st_nlink == 1
                && named.st_mode & S_IFMT == S_IFREG && named.st_mode & 0o777 == 0o600 && named.st_size == bytes.count
                && descriptor.st_mode & S_IFMT == S_IFREG && descriptor.st_mode & 0o777 == 0o600 && descriptor.st_size == bytes.count
                && named.st_uid == geteuid() && descriptor.st_uid == geteuid() && Self.isPrivate(file)
        }
        func verify(_ name: String) throws -> Bool {
            guard expectedFile(name) else { return false }
            var readback = Data(count: bytes.count)
            try readback.withUnsafeMutableBytes { buffer in
                guard let base = buffer.baseAddress else { throw ReviewedPrivateExportIssue.publication }
                var offset = 0
                while offset < buffer.count {
                    let count = pread(file, base.advanced(by: offset), buffer.count - offset, off_t(offset))
                    if count < 0 && errno == EINTR { continue }
                    guard count > 0 else { throw ReviewedPrivateExportIssue.publication }
                    offset += count
                }
            }
            // A prefix match alone is not a complete verified export. Check
            // exact EOF and descriptor/name identity/size again after reading.
            var extra: UInt8 = 0
            var tail: Int
            repeat { tail = pread(file, &extra, 1, off_t(bytes.count)) } while tail < 0 && errno == EINTR
            return tail == 0 && expectedFile(name) && readback == bytes
        }
        func unknownStage() -> Bool {
            var named = stat()
            if fstatat(fd, temp, &named, AT_SYMLINK_NOFOLLOW) == 0 {
                return named.st_dev != original.st_dev || named.st_ino != original.st_ino || named.st_nlink != 1
            }
            return errno != ENOENT
        }
        do {
            // Do not repair mode/ACL after writing plaintext: any drift
            // since the initial privacy proof must fail closed.
            guard fsync(file) == 0, try verify(temp) else { throw ReviewedPrivateExportIssue.publication }
            try beforePublish()
            try Task.checkCancellation()
            guard parentStillSelected(), try verify(temp) else { throw ReviewedPrivateExportIssue.destination }
            try Self.checkVacant(fd: fd, name: filename)
        } catch {
            // Never erase a staged replacement or newly linked inode that
            // is not ours. Surface its inspection location instead.
            if unknownStage() {
                let location = parentStillSelected() ? URL(fileURLWithPath: parent).appendingPathComponent(temp).path : parent
                throw ReviewedPrivateExportIssue.needsInspection(location)
            }
            throw error
        }
        guard renameatx_np(fd, temp, fd, filename, UInt32(RENAME_EXCL)) == 0 else {
            if errno == EEXIST { throw ReviewedPrivateExportIssue.exists }
            throw ReviewedPrivateExportIssue.publication
        }
        do {
            try afterPublish()
            guard fsync(fd) == 0, parentStillSelected(), try verify(filename) else { throw ReviewedPrivateExportIssue.needsInspection(url.path) }
        } catch { throw ReviewedPrivateExportIssue.needsInspection(url.path) }
    }
}
