import CryptoKit
import Darwin
import Foundation

/// A portable read-only snapshot of exact reviewed regular source versions.
/// Digests verify accidental damage and reproducible replays, not authorship.
/// No project folder/link, credentials, grants or executable action exists.
struct ProjectGitReviewCheckpoint: Identifiable, Sendable {
    static let fileExtension = "chipgitreview"
    static let byteLimit = 4 * 1024 * 1024
    static let rawLimit = 2 * 1024 * 1024

    struct Version: Codable, Equatable, Sendable {
        let bytes: Data
        let mode: String
        let sha256: String
        init(_ original: ProjectGitPatchExport.Version) {
            bytes = original.bytes; mode = original.mode; sha256 = ProjectGitReviewCheckpoint.digest(original.bytes)
        }
        func verified() throws -> ProjectGitPatchExport.Version {
            let value = ProjectGitPatchExport.Version(bytes: bytes, mode: mode)
            guard value.valid, sha256 == ProjectGitReviewCheckpoint.digest(bytes) else { throw ProjectGitReviewCheckpoint.invalid }
            return value
        }
    }
    struct Entry: Codable, Equatable, Sendable, Identifiable {
        let path: String
        let before: Version?
        let after: Version?
        var id: String { path }
        init(_ change: ProjectGitPatchExport.Change) {
            path = change.path; before = change.before.map(Version.init); after = change.after.map(Version.init)
        }
        func verified() throws -> ProjectGitPatchExport.Change {
            guard ProjectFolderScope.permitted(path) else { throw ProjectGitReviewCheckpoint.invalid }
            return ProjectGitPatchExport.Change(path: path, before: try before?.verified(), after: try after?.verified())
        }
    }
    private struct Payload: Codable, Equatable, Sendable {
        let format: Int
        let title: String
        let context: String
        let sourceSummary: String
        let entries: [Entry]
        let patchBytes: Data
        let patchSHA256: String
    }
    private struct Document: Codable, Sendable {
        let payload: Payload
        let payloadSHA256: String
    }

    let id = UUID()
    private let payload: Payload
    let checksum: String
    let archivedBytes: Data
    let patch: ProjectGitPatchExport
    var title: String { payload.title }
    var context: String { payload.context }
    var sourceSummary: String { payload.sourceSummary }
    var entries: [Entry] { payload.entries }

    private static var invalid: ProjectProblem { ProjectProblem("This review checkpoint is invalid, damaged, unsupported or exceeds safe size limits. No project was opened or changed.") }
    private static var mismatch: ProjectProblem { ProjectProblem("This checkpoint does not reproduce the exact stored patch using local Git. No project was opened or changed.") }
    private static func digest(_ bytes: Data) -> String { SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() }
    private static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }
    private static func validatedChanges(_ payload: Payload) throws -> [ProjectGitPatchExport.Change] {
        guard payload.format == 1, !payload.title.isEmpty, payload.title.utf8.count <= 256,
              payload.context.utf8.count <= 2048, payload.sourceSummary.utf8.count <= 32 * 1024,
              (1...ProjectGitPatchExport.maximumPaths).contains(payload.entries.count),
              !payload.patchBytes.isEmpty, payload.patchBytes.count <= ProjectGitPatchExport.maximumBytes,
              payload.patchSHA256 == digest(payload.patchBytes) else { throw invalid }
        let total = payload.entries.reduce(0) { $0 + ($1.before?.bytes.count ?? 0) + ($1.after?.bytes.count ?? 0) }
        guard total <= rawLimit else { throw invalid }
        return try payload.entries.map { try $0.verified() }
    }

    static func capture(_ review: ProjectGitPatchReview) throws -> Self {
        let payload = Payload(format: 1, title: review.title, context: review.context,
                              sourceSummary: review.manifest, entries: review.patch.changes.map(Entry.init),
                              patchBytes: review.patch.data, patchSHA256: review.patch.digest)
        let changes = try validatedChanges(payload)
        guard changes == review.patch.changes, changes.map(\.path) == review.patch.paths else { throw invalid }
        let checksum = digest(try encode(payload))
        let bytes = try encode(Document(payload: payload, payloadSHA256: checksum))
        guard !bytes.isEmpty, bytes.count <= byteLimit else { throw invalid }
        return Self(payload: payload, checksum: checksum, archivedBytes: bytes, patch: review.patch)
    }

    /// Rebuild using only validated source versions, not the packet's raw
    /// patch command/text. The generated patch must match bytes exactly and
    /// has already reproduced the target bytes in a disposable local tree.
    static func reopen(_ bytes: Data) async throws -> Self {
        guard (1...byteLimit).contains(bytes.count) else { throw invalid }
        let doc: Document
        do { doc = try JSONDecoder().decode(Document.self, from: bytes) } catch { throw invalid }
        // Canonical round-trip rejects duplicate/unknown fields, trailing data
        // and alternate interpretations of the purported digest envelope.
        guard try encode(doc) == bytes, doc.payloadSHA256 == digest(try encode(doc.payload)) else { throw invalid }
        let changes = try validatedChanges(doc.payload)
        let replay = try await ProjectGitPatchExport.generate(changes)
        guard replay.data == doc.payload.patchBytes, replay.digest == doc.payload.patchSHA256 else { throw mismatch }
        return Self(payload: doc.payload, checksum: doc.payloadSHA256, archivedBytes: bytes, patch: replay)
    }

    /// Only open an explicit user-selected regular single-link file, bounded
    /// to the format cap. Compare the descriptor and named identity before
    /// and after reading. Resolve and pin the explicitly selected parent,
    /// accepting normal macOS volume aliases but never a linked leaf.
    static func read(from url: URL) throws -> Data {
        guard url.isFileURL, url.pathExtension.lowercased() == fileExtension else { throw invalid }
        let name = url.lastPathComponent, parentURL = url.deletingLastPathComponent()
        guard !name.hasPrefix("."), name.utf8.count < 256,
              let resolved = realpath(parentURL.path, nil) else { throw invalid }
        defer { free(resolved) }
        let physical = String(cString: resolved)
        let components = URL(fileURLWithPath: physical).pathComponents.map { $0.lowercased() }
        guard !components.contains(where: { [".git", ".ssh", ".aws", ".gnupg", ".kube", ".azure", ".config", "keychains"].contains($0) }) else { throw invalid }
        let parent = open(physical, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard parent >= 0 else { throw invalid }
        defer { close(parent) }
        var parentInfo = stat()
        guard fstat(parent, &parentInfo) == 0 else { throw invalid }
        func stillSelected() -> Bool {
            guard let now = realpath(parentURL.path, nil) else { return false }
            defer { free(now) }
            var info = stat()
            return String(cString: now).utf8.elementsEqual(physical.utf8) && lstat(physical, &info) == 0
                && info.st_dev == parentInfo.st_dev && info.st_ino == parentInfo.st_ino
        }
        let fd = openat(parent, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw invalid }
        defer { close(fd) }
        var original = stat()
        guard fstat(fd, &original) == 0, original.st_mode & S_IFMT == S_IFREG, original.st_nlink == 1,
              original.st_size > 0, original.st_size <= byteLimit else { throw invalid }
        var bytes = Data(count: Int(original.st_size))
        try bytes.withUnsafeMutableBytes { buffer in
            guard let base = buffer.baseAddress else { throw invalid }
            var offset = 0
            while offset < buffer.count {
                try Task.checkCancellation()
                let count = pread(fd, base.advanced(by: offset), buffer.count - offset, off_t(offset))
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw invalid }
                offset += count
            }
        }
        var final = stat(), named = stat()
        func same(_ value: stat) -> Bool {
            value.st_dev == original.st_dev && value.st_ino == original.st_ino && value.st_nlink == 1 &&
            value.st_mode == original.st_mode && value.st_size == original.st_size &&
            value.st_mtimespec.tv_sec == original.st_mtimespec.tv_sec && value.st_mtimespec.tv_nsec == original.st_mtimespec.tv_nsec &&
            value.st_ctimespec.tv_sec == original.st_ctimespec.tv_sec && value.st_ctimespec.tv_nsec == original.st_ctimespec.tv_nsec
        }
        guard fstat(fd, &final) == 0, fstatat(parent, name, &named, AT_SYMLINK_NOFOLLOW) == 0,
              same(final), same(named), stillSelected() else { throw invalid }
        return bytes
    }

    func writeNew(to url: URL) throws {
        try ProjectGitPrivateExport.publish(archivedBytes, to: url, fileExtension: Self.fileExtension, limit: Self.byteLimit)
    }
}
