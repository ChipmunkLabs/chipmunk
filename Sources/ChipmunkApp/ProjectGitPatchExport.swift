import CryptoKit
import Darwin
import Foundation

/// Exact, bounded Git-compatible patch export for owner-reviewed regular text
/// versions. Unlike the line-oriented review renderer, this keeps byte-level
/// CRLF and trailing-newline changes. Git runs only fixed commands against
/// private disposable files; the assembled patch is checked *and applied* to
/// a second disposable tree, then every resulting file byte and executable
/// bit is compared with the reviewed after snapshot. Never runs Git apply or
/// diff drivers against the user's project. No patch is returned on mismatch.
struct ProjectGitPatchExport: Sendable {
    static let maximumBytes = 1 << 20
    static let maximumPaths = 12

    struct Version: Equatable, Sendable {
        let bytes: Data
        let mode: String
        init(text: String, mode: String) { self.bytes = Data(text.utf8); self.mode = mode }
        init(bytes: Data, mode: String) { self.bytes = bytes; self.mode = mode }
        var executable: Bool { mode == "100755" }
        var valid: Bool { ["100644", "100755"].contains(mode) && ProjectFolderScope.text(bytes) != nil }
    }
    struct Change: Equatable, Sendable {
        let path: String
        let before: Version?
        let after: Version?
    }
    let data: Data
    let changes: [Change]
    let paths: [String]
    let digest: String
    var text: String { String(decoding: data, as: UTF8.self) }

    private static var invalid: ProjectProblem { ProjectProblem("Only bounded distinct regular text changes can be exported as a verified Git patch.") }
    private static var failed: ProjectProblem { ProjectProblem("The exact patch did not apply cleanly to its disposable reviewed base or reproduce the selected bytes. Nothing was exported.") }

    static func generate(_ changes: [Change]) async throws -> Self {
        guard (1...maximumPaths).contains(changes.count), Set(changes.map(\.path)).count == changes.count,
              changes.allSatisfy({ ProjectFolderScope.permitted($0.path) && $0.before != $0.after
                  && ($0.before?.valid ?? true) && ($0.after?.valid ?? true) }) else { throw invalid }
        // A path pair that aliases under Unicode/case folding cannot be
        // represented as two independent physical files on this Mac.
        guard Set(changes.map { $0.path.lowercased() }).count == changes.count else { throw invalid }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("chipmunk-git-patch-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        var patch = Data()
        for change in changes {
            try Task.checkCancellation()
            let generated = try await filePatch(change, inside: root)
            guard generated.count + patch.count <= maximumBytes else { throw ProjectProblem("The exact export exceeds 1 MiB. Check fewer or smaller changed paths.") }
            patch.append(generated)
        }
        guard !patch.isEmpty, String(data: patch, encoding: .utf8) != nil else { throw failed }
        try await validate(patch, changes: changes, inside: root)
        try Task.checkCancellation()
        return Self(data: patch, changes: changes, paths: changes.map(\.path), digest: SHA256.hash(data: patch).map { String(format: "%02x", $0) }.joined())
    }

    private static func makeFile(_ version: Version, at url: URL) throws {
        guard version.valid else { throw invalid }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        guard FileManager.default.createFile(atPath: url.path, contents: version.bytes,
                                             attributes: [.posixPermissions: version.executable ? 0o700 : 0o600]) else { throw failed }
    }

    /// Explicit disposable metadata prevents Git repository discovery from
    /// accidentally treating an ancestor of the system temporary directory
    /// as the worktree. The empty template imports no hooks or config.
    private static func isolatedScope(_ directory: URL) async throws -> ProjectFolderScope {
        let scope = try ProjectFolderScope(directory)
        let result = try await ProjectProcess(executable: "/usr/bin/git",
                                               arguments: ["init", "--quiet", "--initial-branch=fixture", "--template="],
                                               directory: scope.url, git: true, timeout: 15, byteLimit: 32 * 1024, projectScope: scope).run()
        guard result.status == 0 else { throw failed }
        _ = try ProjectGitMetadataIdentity(root: scope)
        return scope
    }

    /// Always C-quote labels, escaping high UTF-8 bytes with three octal
    /// digits. Git's path quoting is byte-based and handles whitespace;
    /// no user-controlled label enters the diff subprocess argv.
    private static func quote(_ path: String) -> String {
        var answer = "\""
        for byte in path.utf8 {
            if byte == 34 { answer += "\\\"" }
            else if byte == 92 { answer += "\\\\" }
            else if byte < 32 || byte >= 127 { answer += String(format: "\\%03o", Int(byte)) }
            else { answer.append(Character(UnicodeScalar(byte))) }
        }
        answer += "\""
        return answer
    }

    private static func filePatch(_ change: Change, inside scratch: URL) async throws -> Data {
        let directory = scratch.appendingPathComponent("diff-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        if let before = change.before { try makeFile(before, at: directory.appendingPathComponent("before")) }
        if let after = change.after { try makeFile(after, at: directory.appendingPathComponent("after")) }
        var header = ["diff --git \(quote("a/" + change.path)) \(quote("b/" + change.path))"]
        if change.before == nil, let end = change.after { header.append("new file mode " + end.mode) }
        else if let start = change.before, change.after == nil { header.append("deleted file mode " + start.mode) }
        else if let start = change.before, let end = change.after, start.mode != end.mode { header += ["old mode " + start.mode, "new mode " + end.mode] }
        let old = change.before?.bytes ?? Data(), new = change.after?.bytes ?? Data()
        if old == new {
            guard header.count > 1 else { throw invalid }
            return Data((header.joined(separator: "\n") + "\n").utf8)
        }
        let scope = try await isolatedScope(directory)
        let result = try await ProjectProcess(executable: "/usr/bin/git",
            arguments: ["--no-pager", "--git-dir=.git", "--work-tree=.", "-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false", "diff", "--no-index",
                        "--no-ext-diff", "--no-textconv", "--no-renames", "--no-color", "--text", "--diff-algorithm=myers", "--no-indent-heuristic", "--unified=3", "--",
                        change.before == nil ? "/dev/null" : "before", change.after == nil ? "/dev/null" : "after"],
            directory: scope.url, git: true, timeout: 15, byteLimit: maximumBytes, projectScope: scope).run()
        guard result.status == 1 else { throw failed }
        // Extract only real hunk lines on LF byte boundaries. Never perform
        // newline or Unicode normalization on the patch content.
        var offset = 0, hunk: Int?
        let prefix = Data([64, 64, 32])
        while offset < result.data.count {
            let end = result.data[offset...].firstIndex(of: 10) ?? result.data.count
            if result.data[offset..<end].starts(with: prefix) { hunk = offset; break }
            offset = end + 1
        }
        guard let start = hunk, result.data.last == 10 else { throw failed }
        header += ["--- " + (change.before == nil ? "/dev/null" : quote("a/" + change.path)),
                   "+++ " + (change.after == nil ? "/dev/null" : quote("b/" + change.path))]
        var bytes = Data((header.joined(separator: "\n") + "\n").utf8)
        bytes.append(result.data.suffix(from: start))
        return bytes
    }

    private static func validate(_ patch: Data, changes: [Change], inside scratch: URL) async throws {
        let patchURL = scratch.appendingPathComponent("review.patch")
        guard FileManager.default.createFile(atPath: patchURL.path, contents: patch, attributes: [.posixPermissions: 0o600]) else { throw failed }
        let base = scratch.appendingPathComponent("verify", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        for change in changes {
            try Task.checkCancellation()
            if let before = change.before { try makeFile(before, at: base.appendingPathComponent(change.path)) }
        }
        let scope = try await isolatedScope(base)
        let common = ["--no-pager", "--git-dir=.git", "--work-tree=.", "-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false", "apply", "--whitespace=nowarn"]
        let check = try await ProjectProcess(executable: "/usr/bin/git", arguments: common + ["--check", "--", "../review.patch"],
                                             directory: scope.url, git: true, timeout: 15, byteLimit: 32 * 1024, projectScope: scope).run()
        guard check.status == 0 else { throw failed }
        let applied = try await ProjectProcess(executable: "/usr/bin/git", arguments: common + ["--", "../review.patch"],
                                               directory: scope.url, git: true, timeout: 15, byteLimit: 32 * 1024, projectScope: scope).run()
        guard applied.status == 0 else { throw failed }
        let expectedPaths = Set(changes.filter { $0.after != nil }.map(\.path))
        let listing = try scope.list()
        guard !listing.partial, Set(listing.paths) == expectedPaths else { throw failed }
        for change in changes {
            try Task.checkCancellation()
            guard let after = change.after else { continue }
            let file = try scope.read(change.path)
            guard Data(file.text.utf8) == after.bytes, (file.mode & 0o100 != 0) == after.executable else { throw failed }
        }
    }

    /// Owner chooses an unused patch pathname. Publish atomically and
    /// exclusively (0600) through the pinned existing parent; never replace
    /// an existing file, symlink, or project/library metadata destination.
    func writeNew(to url: URL) throws {
        try ProjectGitPrivateExport.publish(data, to: url, fileExtension: "patch", limit: Self.maximumBytes)
    }
}

/// Exclusive private publication for the owner-selected portable Git formats.
enum ProjectGitPrivateExport {
    private static var failed: ProjectProblem { ProjectProblem("The exact private export could not be synchronized.") }

    static func publish(_ data: Data, to url: URL, fileExtension: String, limit: Int) throws {
        guard url.isFileURL, url.pathExtension.lowercased() == fileExtension,
              !data.isEmpty, data.count <= limit else { throw ProjectProblem("Choose a new regular ." + fileExtension + " filename within the export size limit.") }
        let name = url.lastPathComponent
        guard !name.hasPrefix("."), !name.contains("/"), !name.contains("\\"), !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              name.utf8.count < 256 else { throw ProjectProblem("Choose a new regular export filename.") }
        let parentURL = url.deletingLastPathComponent()
        guard let resolved = realpath(parentURL.path, nil) else { throw ProjectProblem("The export folder no longer exists.") }
        defer { free(resolved) }
        let physical = String(cString: resolved)
        let components = URL(fileURLWithPath: physical).pathComponents.map { $0.lowercased() }
        guard !components.contains(where: { [".git", ".ssh", ".aws", ".gnupg", ".kube", ".azure", ".config", "keychains"].contains($0) }) else {
            throw ProjectProblem("Choose an export location outside private or Git metadata directories.")
        }
        let directory = open(physical, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard directory >= 0 else { throw ProjectProblem("Could not open the selected export folder.") }
        defer { close(directory) }
        var directoryInfo = stat()
        guard fstat(directory, &directoryInfo) == 0 else { throw Self.failed }
        func stillSelected() -> Bool {
            guard let now = realpath(parentURL.path, nil) else { return false }
            defer { free(now) }
            var info = stat()
            return String(cString: now).utf8.elementsEqual(physical.utf8) && lstat(physical, &info) == 0
                && info.st_dev == directoryInfo.st_dev && info.st_ino == directoryInfo.st_ino
        }
        let temp = ".chipmunk-git-export-" + UUID().uuidString
        let fd = openat(directory, temp, O_CREAT | O_EXCL | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw ProjectProblem("Could not create a private temporary file beside the selected destination.") }
        var original = stat()
        guard fstat(fd, &original) == 0 else { close(fd); throw Self.failed }
        defer {
            close(fd)
            var named = stat()
            if fstatat(directory, temp, &named, AT_SYMLINK_NOFOLLOW) == 0, named.st_dev == original.st_dev, named.st_ino == original.st_ino {
                _ = unlinkat(directory, temp, 0)
            }
        }
        try data.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { throw Self.failed }
            var offset = 0
            while offset < buffer.count {
                try Task.checkCancellation()
                let count = write(fd, base.advanced(by: offset), buffer.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw Self.failed }
                offset += count
            }
        }
        func exactWrittenBytes() throws -> Bool {
            var readback = Data(count: data.count)
            try readback.withUnsafeMutableBytes { buffer in
                guard let base = buffer.baseAddress else { throw Self.failed }
                var offset = 0
                while offset < buffer.count {
                    let count = pread(fd, base.advanced(by: offset), buffer.count - offset, off_t(offset))
                    if count < 0 && errno == EINTR { continue }
                    guard count > 0 else { throw Self.failed }
                    offset += count
                }
            }
            return readback == data
        }
        guard fchmod(fd, 0o600) == 0, fsync(fd) == 0, stillSelected(), try exactWrittenBytes() else {
            throw ProjectProblem("The destination changed or the exact private bytes could not be synchronized. Nothing was exported.")
        }
        try Task.checkCancellation()
        var named = stat()
        guard fstatat(directory, temp, &named, AT_SYMLINK_NOFOLLOW) == 0,
              named.st_dev == original.st_dev, named.st_ino == original.st_ino, named.st_nlink == 1,
              named.st_mode & S_IFMT == S_IFREG, named.st_mode & 0o777 == 0o600, named.st_size == data.count else { throw Self.failed }
        guard renameatx_np(directory, temp, directory, name, UInt32(RENAME_EXCL)) == 0 else {
            throw ProjectProblem("Choose an unused export filename. Chipmunk never overwrites an existing export or symbolic link.")
        }
        var published = stat()
        guard fstatat(directory, name, &published, AT_SYMLINK_NOFOLLOW) == 0, published.st_dev == original.st_dev,
              published.st_ino == original.st_ino, published.st_nlink == 1, published.st_mode & 0o777 == 0o600,
              published.st_size == data.count, stillSelected(), try exactWrittenBytes() else {
            throw ProjectProblem("The file was published to the selected directory descriptor, but its location changed during verification. Inspect the destination externally.")
        }
        _ = fsync(directory)
    }
}

/// Immutable preview of a byte-verified local patch and its source manifest.
/// The caller must revalidate the owning Git snapshot after the save panel
/// and compare the complete prepared bytes before publishing the file.
struct ProjectGitPatchReview: Identifiable, Sendable {
    let id = UUID()
    let title: String
    let context: String
    let patch: ProjectGitPatchExport
    let manifest: String
}
