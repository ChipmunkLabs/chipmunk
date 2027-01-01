import CryptoKit
import Darwin
import Foundation

/// A bounded local inspection of three *raw* versions: the current HEAD
/// commit tree, regular index entries, and bytes read through the already
/// authorized physical project folder. No Git status/diff drivers, filters,
/// hooks, index refreshes, remote access, or worktree writes are performed.
/// These snapshots are not a staging API or a claim of Git's exact porcelain
/// status when filters, sparse checkout, or intent-to-add are configured.
struct ProjectGitChanges: Sendable {
    static let maxRows = 1_000
    static let maxBundleRows = 12
    static let maxScanBytes = 64 * 1024 * 1024
    static let maxIndexBytes = 16 * 1024 * 1024

    enum Layer: String, CaseIterable, Identifiable, Sendable {
        case staged = "Index", unstaged = "Working files", candidates = "Untracked candidates", conflicts = "Conflicts"
        var id: String { rawValue }
        var caption: String {
            switch self {
            case .staged: return "HEAD → index"
            case .unstaged: return "Index → disk (raw bytes)"
            case .candidates: return "Not in index; eligible under local Git ignore rules"
            case .conflicts: return "Unmerged index stages"
            }
        }
    }

    struct Blob: Equatable, Sendable {
        let oid: String
        let mode: String
    }

    /// The text itself is never stored in a project-wide working snapshot.
    /// Keep its exact Git blob ID and local file identity/mtime, then reread
    /// the selected file at review time. Metadata-only edits are visible.
    struct WorkingVersion: Equatable, Sendable {
        let oid: String
        let mode: String
        let bytes: Int
        let device: dev_t
        let inode: ino_t
        let fileMode: mode_t
        let modifiedSeconds: Int
        let modifiedNanos: Int

        init(_ file: ProjectFile, sha256: Bool) {
            oid = ProjectIndex.blobID(file.text, sha256: sha256)
            mode = file.mode & 0o100 == 0 ? "100644" : "100755"
            bytes = file.byteCount; device = file.device; inode = file.inode
            fileMode = file.mode; modifiedSeconds = file.modifiedSeconds; modifiedNanos = file.modifiedNanos
        }
    }

    enum Side: Equatable, Sendable {
        case absent
        case object(Blob)
        case working(WorkingVersion)

        var oid: String? {
            switch self { case .absent: return nil; case .object(let blob): return blob.oid; case .working(let file): return file.oid }
        }
        var mode: String? {
            switch self { case .absent: return nil; case .object(let blob): return blob.mode; case .working(let file): return file.mode }
        }
        var isAbsent: Bool { self == .absent }
    }

    struct Conflict: Equatable, Sendable {
        let base: Blob?
        let ours: Blob?
        let theirs: Blob?
        var available: [ConflictComparison] {
            ConflictComparison.allCases.filter { sides($0).0 != nil || sides($0).1 != nil }
        }
        func sides(_ choice: ConflictComparison) -> (Blob?, Blob?) {
            switch choice {
            case .baseToOurs: return (base, ours)
            case .baseToTheirs: return (base, theirs)
            case .oursToTheirs: return (ours, theirs)
            }
        }
    }

    enum ConflictComparison: String, CaseIterable, Identifiable, Sendable {
        case baseToOurs = "Merge base → ours", baseToTheirs = "Merge base → theirs", oursToTheirs = "Ours → theirs"
        var id: String { rawValue }
    }

    struct Row: Identifiable, Equatable, Sendable {
        enum Kind: String, Sendable { case added = "Added", deleted = "Deleted", modified = "Modified", mode = "Mode changed", conflict = "Unmerged" }
        let path: String
        let layer: Layer
        let before: Side
        let after: Side
        let conflict: Conflict?
        var id: String { layer.rawValue + ":" + path }
        var kind: Kind {
            if layer == .conflicts { return .conflict }
            if before.isAbsent { return .added }
            if after.isAbsent { return .deleted }
            return before.oid == after.oid ? .mode : .modified
        }
    }

    struct Snapshot: Sendable {
        let id = UUID()
        let head: String?
        let objectFormat: String
        let captured: Date
        let rows: [Row]
        let excludedEntries: Int
        let unreadPaths: Int
        let partial: Bool
        let includedCandidates: Bool
        fileprivate let root: ProjectFolderScope
        fileprivate let metadata: ProjectGitMetadataIdentity
        fileprivate let stamp: MetadataStamp

        func rows(in layer: Layer) -> [Row] { rows.filter { $0.layer == layer } }

        /// Deliberately excludes source text and private filtered path names.
        /// IDs are exact raw-object fingerprints, not an applicable patch.
        var copySummary: String {
            var text = "Local Git working snapshot\nHEAD: " + (head ?? "Unborn") + "\nObject format: " + objectFormat
            text += "\nRaw HEAD/index/disk comparison; no filters, staging, checkout or fetch."
            if includedCandidates { text += " Untracked candidates follow project .gitignore and local info/exclude rules; global excludes are not consulted." }
            if partial { text += " Partial snapshot (limits, unreadable paths or ambiguous names)." }
            if excludedEntries > 0 { text += " \(excludedEntries) metadata entries outside supported scope; not a change count." }
            if unreadPaths > 0 { text += " \(unreadPaths) working paths could not be evaluated." }
            text += "\n"
            var listed = 0
            for row in rows {
                let line = "\(row.layer.rawValue)\t\(row.kind.rawValue)\t\(row.path)\t\(row.before.oid ?? "absent") → \(row.after.oid ?? "absent")\n"
                guard text.utf8.count + line.utf8.count < 128 * 1024 else { break }
                text += line; listed += 1
            }
            if listed < rows.count { text += "[\(rows.count - listed) displayed rows omitted from bounded summary]\n" }
            return text
        }
    }

    struct Difference {
        let patch: ReviewPatch?
        let note: String?
    }

    struct ReviewBundle: Identifiable {
        let id = UUID()
        let snapshot: UUID
        let rows: [Row]
        let layer: Layer
        let patch: ReviewPatch
        var title: String { "\(layer.rawValue) · \(rows.count) checked files" }
    }

    fileprivate struct MetadataStamp: Equatable, Sendable {
        let headData: Data
        let indexDigest: Data?
    }

    private struct HeadTree {
        var files: [String: Blob] = [:]
        var unsupported = Set<String>()
        var excluded = 0
    }
    private struct IndexEntries {
        var regular: [String: Blob] = [:]
        var conflicts: [String: Conflict] = [:]
        var unsupported = Set<String>()
        /// Both assume-unchanged and skip-worktree are excluded from raw
        /// disk changes so sparse/missing files cannot be called deletions.
        var notScanned = Set<String>()
        var excluded = 0
    }

    let root: ProjectFolderScope
    private let metadata: ProjectGitMetadataIdentity

    init(root: ProjectFolderScope) throws {
        self.root = root
        metadata = try ProjectGitMetadataIdentity(root: root)
    }

    /// Fixed internal plumbing operations only. No user path or arbitrary
    /// revision expression reaches Git. The only dynamic arguments are
    /// validated full OIDs and one exact symbolic HEAD name read from Git.
    private func git(_ arguments: [String], expected: Set<Int32> = [0], limit: Int = 4 * 1024 * 1024) async throws -> ProjectProcess.Result {
        let fixed = ["--no-pager", "--git-dir=.", "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null",
                     "-c", "core.untrackedCache=false", "-c", "color.ui=false"]
        let output = try await ProjectProcess(executable: "/usr/bin/git", arguments: fixed + arguments, directory: root.url,
                                              git: true, timeout: 15, byteLimit: limit, projectScope: root,
                                              gitMetadataIdentity: metadata).run()
        guard expected.contains(output.status) else {
            throw ProjectProblem("Git could not read the local index or commit. Refresh and check the repository.")
        }
        guard try ProjectGitMetadataIdentity(root: root) == metadata else { throw Self.stale }
        return output
    }

    private static var stale: ProjectProblem { ProjectProblem("HEAD, the Git index, repository metadata, or selected working file changed. Refresh Working Changes.") }

    /// Read metadata with descriptor checks before any Git operation. Reject
    /// symlinks, hardlinks, nonregular entries, oversized index and concurrent
    /// mutation. Missing index is valid for a genuinely empty repository.
    private func stamp() throws -> MetadataStamp {
        let rootFD = try root.openRoot()
        defer { close(rootFD) }
        let fd = try metadata.open(in: rootFD)
        defer { close(fd) }
        var directory = stat()
        guard fstat(fd, &directory) == 0 else { throw Self.stale }

        func read(_ name: String, limit: Int, required: Bool) throws -> Data? {
            let input = openat(fd, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
            if input < 0 {
                if !required && errno == ENOENT { return nil }
                throw ProjectProblem("Git \(name) is missing, linked, or unreadable. Open a standard local repository.")
            }
            let handle = FileHandle(fileDescriptor: input, closeOnDealloc: true)
            defer { try? handle.close() }
            var before = stat(), after = stat(), named = stat()
            guard fstat(input, &before) == 0, before.st_mode & S_IFMT == S_IFREG, before.st_nlink == 1,
                  before.st_dev == directory.st_dev, before.st_size >= 0, before.st_size <= limit else {
                throw ProjectProblem("Git \(name) exceeds the supported regular-file limit or is linked.")
            }
            var bytes = Data()
            repeat {
                try Task.checkCancellation()
                let next = try handle.read(upToCount: min(64 * 1024, limit + 1 - bytes.count)) ?? Data()
                if next.isEmpty { break }
                bytes.append(next)
                guard bytes.count <= limit else { throw Self.stale }
            } while true
            guard bytes.count == before.st_size, fstat(input, &after) == 0,
                  fstatat(fd, name, &named, AT_SYMLINK_NOFOLLOW) == 0,
                  after.st_dev == before.st_dev, after.st_ino == before.st_ino,
                  named.st_dev == before.st_dev, named.st_ino == before.st_ino,
                  after.st_mode == before.st_mode, after.st_nlink == 1, named.st_nlink == 1,
                  after.st_size == before.st_size, named.st_size == before.st_size,
                  after.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec, after.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec,
                  named.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec, named.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec,
                  after.st_ctimespec.tv_sec == before.st_ctimespec.tv_sec, after.st_ctimespec.tv_nsec == before.st_ctimespec.tv_nsec,
                  named.st_ctimespec.tv_sec == before.st_ctimespec.tv_sec, named.st_ctimespec.tv_nsec == before.st_ctimespec.tv_nsec else { throw Self.stale }
            return bytes
        }
        guard let head = try read("HEAD", limit: 4_096, required: true), !head.isEmpty else { throw Self.stale }
        let index = try read("index", limit: Self.maxIndexBytes, required: false)
        guard try ProjectGitMetadataIdentity(root: root) == metadata else { throw Self.stale }
        return MetadataStamp(headData: head, indexDigest: index.map { Data(SHA256.hash(data: $0)) })
    }

    private func format() async throws -> String {
        let output = try await git(["rev-parse", "--show-object-format"], limit: 128)
        let value = output.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ["sha1", "sha256"].contains(value) else { throw ProjectProblem("Unsupported Git object format.") }
        return value
    }

    private func head() async throws -> String? {
        let result = try await git(["rev-parse", "--verify", "-q", "HEAD^{commit}"], expected: [0, 1], limit: 128)
        let value = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if result.status == 0 {
            guard ProjectGitHistory.validOID(value) else { throw Self.stale }
            return value
        }
        // Only an unresolved local symbolic branch can represent an unborn
        // HEAD. A detached or corrupt HEAD must not be treated as empty.
        let symbol = try await git(["symbolic-ref", "--quiet", "HEAD"], limit: 4_096).text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard symbol.hasPrefix("refs/heads/"), symbol.utf8.count < 4_096,
              !symbol.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw ProjectProblem("HEAD does not resolve to a local commit or unborn branch.")
        }
        let exists = try await git(["show-ref", "--verify", "--quiet", "--", symbol], expected: [0, 1], limit: 128)
        guard exists.status == 1 else { throw ProjectProblem("HEAD points to an unreadable commit. Refresh Git or repair the repository externally.") }
        return nil
    }

    private func checkSplitIndex() async throws {
        let before = try ProjectGitIgnorePolicy.indexStamp(root: root, metadata: metadata)
        let result = try await git(["rev-parse", "--shared-index-path"], limit: 4_096)
        guard result.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              try ProjectGitIgnorePolicy.indexStamp(root: root, metadata: metadata) == before else {
            throw ProjectProblem("Working Changes supports unchanged standard local indexes, not split or unsafe indexes.")
        }
    }

    private func verify(_ snapshot: Snapshot) async throws {
        guard snapshot.root == root, snapshot.metadata == metadata, try stamp() == snapshot.stamp,
              try await head() == snapshot.head, try stamp() == snapshot.stamp else { throw Self.stale }
    }

    private static func validBlob(_ blob: Blob, format: String) -> Bool {
        ProjectGitHistory.validOID(blob.oid) && blob.oid.count == (format == "sha256" ? 64 : 40)
            && ["100644", "100755"].contains(blob.mode)
    }

    private func tree(at oid: String?, format: String) async throws -> HeadTree {
        guard let oid else { return HeadTree() }
        guard ProjectGitHistory.validOID(oid), oid.count == (format == "sha256" ? 64 : 40) else { throw Self.stale }
        let data = try await git(["ls-tree", "-r", "-z", "--full-tree", oid]).data
        var tree = HeadTree(), seen = Set<String>(), count = 0
        for record in data.split(separator: 0) {
            try Task.checkCancellation(); count += 1
            guard count <= ProjectFolderScope.maxFiles, let tab = record.firstIndex(of: 9) else {
                throw ProjectProblem("HEAD tree is too large or malformed. Working Changes is limited to \(ProjectFolderScope.maxFiles) entries.")
            }
            let meta = String(decoding: record[..<tab], as: UTF8.self).split(separator: " ")
            guard meta.count == 3, ProjectGitHistory.validOID(String(meta[2])),
                  meta[2].count == (format == "sha256" ? 64 : 40) else { throw Self.stale }
            guard let path = ProjectFolderScope.exactUTF8(record[record.index(after: tab)...]), ProjectFolderScope.permitted(path) else {
                tree.excluded += 1; continue
            }
            guard seen.insert(path).inserted else { throw ProjectProblem("HEAD contains ambiguous path spellings. Working Changes won't guess.") }
            let blob = Blob(oid: String(meta[2]), mode: String(meta[0]))
            if meta[1] == "blob", Self.validBlob(blob, format: format) { tree.files[path] = blob }
            else { tree.unsupported.insert(path) }
        }
        return tree
    }

    private func index(format: String) async throws -> IndexEntries {
        // -v prefixes each entry with H/S and lowercases assume-unchanged.
        // --stage includes exact object/mode/stage, with NUL-delimited paths.
        let data = try await git(["ls-files", "-v", "--stage", "-z"]).data
        var output = IndexEntries(), stages: [String: [Int: Blob]] = [:], spellings: [String: String] = [:], count = 0
        for record in data.split(separator: 0) {
            try Task.checkCancellation(); count += 1
            guard count <= ProjectFolderScope.maxFiles, let tab = record.firstIndex(of: 9) else {
                throw ProjectProblem("Git index is too large or malformed. Working Changes is limited to \(ProjectFolderScope.maxFiles) entries.")
            }
            let meta = String(decoding: record[..<tab], as: UTF8.self).split(separator: " ")
            guard meta.count == 4, let flag = meta[0].first, meta[0].count == 1,
                  ProjectGitHistory.validOID(String(meta[2])), meta[2].count == (format == "sha256" ? 64 : 40),
                  let stage = Int(meta[3]), (0...3).contains(stage) else { throw Self.stale }
            guard let path = ProjectFolderScope.exactUTF8(record[record.index(after: tab)...]), ProjectFolderScope.permitted(path) else {
                output.excluded += 1; continue
            }
            if let prior = spellings[path], !prior.utf8.elementsEqual(path.utf8) {
                throw ProjectProblem("Git index contains ambiguous path spellings. Working Changes won't guess.")
            }
            spellings[path] = path
            let blob = Blob(oid: String(meta[2]), mode: String(meta[1]))
            guard stages[path]?[stage] == nil else { throw Self.stale }
            stages[path, default: [:]][stage] = blob
            if !Self.validBlob(blob, format: format) { output.unsupported.insert(path) }
            if flag == "S" || flag.isLowercase { output.notScanned.insert(path) }
        }
        for (path, entries) in stages {
            guard !output.unsupported.contains(path) else { continue }
            if let stage0 = entries[0] {
                guard entries.count == 1 else { throw Self.stale }
                output.regular[path] = stage0
            } else {
                output.conflicts[path] = Conflict(base: entries[1], ours: entries[2], theirs: entries[3])
            }
        }
        return output
    }

    /// Detect Git paths that Swift's canonical String equality or a
    /// case-insensitive volume could otherwise accidentally conflate.
    /// Do not expose a questionable alias as a normal editable/diff path.
    private static func ambiguous(_ paths: [String]) -> Set<String> {
        var seen: [String: String] = [:], result = Set<String>()
        for path in paths {
            let folded = path.lowercased()
            if let old = seen[folded], !old.utf8.elementsEqual(path.utf8) {
                result.insert(old); result.insert(path)
            } else { seen[folded] = path }
        }
        return result
    }

    /// Report absence only inside the pinned root, with descriptor traversal
    /// and same-filesystem parent checks. A linked, inaccessible, or mounted
    /// parent is unavailable, never a fabricated working-tree deletion.
    private func definitelyMissing(_ path: String) -> Bool {
        guard ProjectFolderScope.permitted(path), var fd = try? root.openRoot() else { return false }
        defer { close(fd) }
        var rootInfo = stat()
        guard fstat(fd, &rootInfo) == 0 else { return false }
        let parts = ProjectFolderScope.rawPathParts(path)
        for (offset, part) in parts.enumerated() {
            if offset == parts.count - 1 {
                var info = stat()
                return fstatat(fd, String(part), &info, AT_SYMLINK_NOFOLLOW) != 0 && errno == ENOENT
            }
            let child = openat(fd, String(part), O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            if child < 0 { return errno == ENOENT }
            var info = stat()
            guard fstat(child, &info) == 0, info.st_dev == rootInfo.st_dev else { close(child); return false }
            close(fd); fd = child
        }
        return false
    }

    func capture(includeCandidates: Bool = false) async throws -> Snapshot {
        let initial = try stamp()
        let objectFormat = try await format()
        try await checkSplitIndex()
        let base = try await head()
        let committed = try await tree(at: base, format: objectFormat)
        let indexed = try await index(format: objectFormat)
        // Candidate discovery is opt-in and uses the same local ignore
        // eligibility as File Search and the coding source index.
        let listing = includeCandidates ? try root.list(excludingNestedRepositories: true) : nil
        let inventory = includeCandidates ? try await ProjectGitIgnorePolicy.inventory(root: root, metadata: metadata) : nil
        let eligible = listing?.paths.filter { inventory?.contains($0) == true } ?? []
        let allPaths = Array(committed.files.keys) + Array(committed.unsupported) + Array(indexed.regular.keys)
            + Array(indexed.conflicts.keys) + Array(indexed.unsupported) + eligible
        let aliases = Self.ambiguous(allPaths)
        let excluded = committed.unsupported.union(indexed.unsupported).union(aliases)
        var rows: [Row] = [], unread = 0, scannedBytes = 0
        var limited = listing?.partial == true || (listing?.nestedRepositories ?? 0) > 0 || inventory?.partial == true
        func append(_ row: Row) {
            if rows.count < Self.maxRows { rows.append(row) } else { limited = true }
        }
        for path in indexed.conflicts.keys.sorted() where !excluded.contains(path) {
            guard let stages = indexed.conflicts[path] else { continue }
            append(Row(path: path, layer: .conflicts, before: stages.ours.map(Side.object) ?? .absent,
                       after: stages.theirs.map(Side.object) ?? .absent, conflict: stages))
        }
        let paths = Set(committed.files.keys).union(indexed.regular.keys).subtracting(excluded).subtracting(indexed.conflicts.keys)
        for path in paths.sorted() {
            try Task.checkCancellation()
            let before = committed.files[path].map(Side.object) ?? .absent
            let after = indexed.regular[path].map(Side.object) ?? .absent
            if before != after { append(Row(path: path, layer: .staged, before: before, after: after, conflict: nil)) }
        }
        func readWorking(_ path: String) throws -> Side? {
            try Task.checkCancellation()
            guard scannedBytes < Self.maxScanBytes else { limited = true; unread += 1; return nil }
            guard try ProjectGitIgnorePolicy.permitsNestedBoundary(root: root, path: path) else {
                unread += 1; return nil
            }
            if definitelyMissing(path) { return .absent }
            guard let file = try? root.read(path) else { unread += 1; return nil }
            scannedBytes += file.byteCount
            guard scannedBytes <= Self.maxScanBytes else { limited = true; unread += 1; return nil }
            return .working(WorkingVersion(file, sha256: objectFormat == "sha256"))
        }
        for path in indexed.regular.keys.sorted() where !excluded.contains(path) {
            if indexed.notScanned.contains(path) { unread += 1; continue }
            guard let blob = indexed.regular[path], let disk = try readWorking(path) else { continue }
            if blob.oid != disk.oid || blob.mode != disk.mode {
                append(Row(path: path, layer: .unstaged, before: .object(blob), after: disk, conflict: nil))
            }
        }
        if let inventory {
            for path in eligible.sorted() where indexed.regular[path] == nil && indexed.conflicts[path] == nil && !excluded.contains(path) {
                guard let disk = try readWorking(path), !disk.isAbsent else { continue }
                append(Row(path: path, layer: .candidates, before: .absent, after: disk, conflict: nil))
            }
            let refreshed = try await ProjectGitIgnorePolicy.inventory(root: root, metadata: metadata)
            guard refreshed.paths == inventory.paths, refreshed.tracked == inventory.tracked, refreshed.partial == inventory.partial else {
                throw ProjectProblem("Local Git ignore eligibility changed while capturing candidates. Refresh Working Changes.")
            }
        }
        let snapshot = Snapshot(head: base, objectFormat: objectFormat, captured: Date(), rows: rows,
                                excludedEntries: committed.excluded + indexed.excluded + excluded.count,
                                unreadPaths: unread, partial: limited || unread > 0 || !aliases.isEmpty,
                                includedCandidates: includeCandidates, root: root, metadata: metadata, stamp: initial)
        try await verify(snapshot)
        return snapshot
    }

    private func verifyCandidateRows(_ rows: [Row]) async throws {
        let candidates = rows.filter { $0.layer == .candidates }
        guard !candidates.isEmpty else { return }
        let inventory = try await ProjectGitIgnorePolicy.inventory(root: root, metadata: metadata)
        for row in candidates {
            guard inventory.contains(row.path),
                  try ProjectGitIgnorePolicy.permitsNestedBoundary(root: root, path: row.path) else {
                throw ProjectProblem("A selected path is no longer an eligible untracked candidate under local Git ignore rules. Refresh Working Changes.")
            }
        }
    }

    /// Re-read the selected exact sides, then verify the global index/HEAD
    /// stamp again. A file changed after its listing is never silently used.
    func difference(_ row: Row, in snapshot: Snapshot, conflict choice: ConflictComparison = .oursToTheirs) async throws -> Difference {
        guard snapshot.rows.contains(row), ProjectFolderScope.permitted(row.path) else { throw Self.stale }
        try await verify(snapshot)
        try await verifyCandidateRows([row])
        let before: Side, after: Side
        if let conflict = row.conflict {
            guard row.layer == .conflicts, conflict.available.contains(choice) else { throw Self.stale }
            let sides = conflict.sides(choice)
            before = sides.0.map(Side.object) ?? .absent; after = sides.1.map(Side.object) ?? .absent
        } else { before = row.before; after = row.after }
        let old = try await text(before, path: row.path, snapshot: snapshot, checkMissing: false)
        let new = try await text(after, path: row.path, snapshot: snapshot,
                                 checkMissing: row.layer == .unstaged || row.layer == .candidates)
        // Re-read the working side after model-free diff generation to avoid
        // showing stale bytes if the file was edited during a long diff.
        let difference = try Self.patch(old: old, new: new, path: row.path, before: before, after: after)
        if row.layer == .unstaged || row.layer == .candidates { _ = try await text(after, path: row.path, snapshot: snapshot, checkMissing: true) }
        try await verifyCandidateRows([row])
        try await verify(snapshot)
        return difference
    }

    /// Assemble only explicitly checked rows from one layer. Duplicate paths
    /// across index and disk would make a review ambiguous; conflicts require
    /// an individual stage-pair review. No partial bundle is returned if any
    /// chosen file is stale, unsupported, normalized-only or over the cap.
    func prepareBundle(_ selection: [Row], in snapshot: Snapshot) async throws -> ReviewBundle {
        guard (1...Self.maxBundleRows).contains(selection.count), let layer = selection.first?.layer,
              layer != .conflicts, selection.allSatisfy({ $0.layer == layer && snapshot.rows.contains($0) }),
              Set(selection.map(\.id)).count == selection.count else {
            throw ProjectProblem("Check 1–\(Self.maxBundleRows) exact paths from one non-conflict layer.")
        }
        let selectedIDs = Set(selection.map(\.id))
        let ordered = snapshot.rows.filter { selectedIDs.contains($0.id) }
        guard ordered.count == selection.count else { throw Self.stale }
        try await verify(snapshot)
        var patches: [ReviewPatch] = [], total = 0
        for row in ordered {
            try Task.checkCancellation()
            let result = try await difference(row, in: snapshot)
            guard let patch = result.patch else {
                throw ProjectProblem("\(row.path) has no exact supported review patch. Uncheck it or refresh the snapshot.")
            }
            total += patch.text.utf8.count + (patches.isEmpty ? 0 : 1)
            guard total <= ReviewPatch.maxBytes else { throw ProjectProblem("The checked patch exceeds 1 MiB. Choose fewer files.") }
            patches.append(patch)
        }
        // Earlier checked working rows must still be their reviewed version
        // after all later rows were generated. Never deliver a mixed bundle.
        if layer == .unstaged || layer == .candidates {
            for row in ordered { _ = try await text(row.after, path: row.path, snapshot: snapshot, checkMissing: true) }
        }
        try await verifyCandidateRows(ordered)
        try await verify(snapshot)
        let patch = try ProjectGitReviewPatch.combine(patches)
        guard patch.files.count == ordered.count,
              zip(patch.files, ordered).allSatisfy({ $0.path.utf8.elementsEqual($1.path.utf8) }) else {
            throw ProjectProblem("The checked path labels could not be represented without ambiguity.")
        }
        return ReviewBundle(snapshot: snapshot.id, rows: ordered, layer: layer, patch: patch)
    }

    private func text(_ side: Side, path: String, snapshot: Snapshot, checkMissing: Bool) async throws -> String {
        switch side {
        case .absent:
            if checkMissing {
                guard try ProjectGitIgnorePolicy.permitsNestedBoundary(root: root, path: path),
                      definitelyMissing(path) else { throw Self.stale }
            }
            return ""
        case .object(let blob):
            return try await objectText(blob, format: snapshot.objectFormat)
        case .working(let version):
            guard try ProjectGitIgnorePolicy.permitsNestedBoundary(root: root, path: path) else {
                throw ProjectProblem("The selected working path crosses a nested Git repository. Refresh Working Changes.")
            }
            guard let file = try? root.read(path), WorkingVersion(file, sha256: snapshot.objectFormat == "sha256") == version else { throw Self.stale }
            return file.text
        }
    }

    private func objectText(_ blob: Blob, format: String) async throws -> String {
        guard Self.validBlob(blob, format: format) else { throw Self.stale }
        let bytes = try await git(["cat-file", "blob", blob.oid], limit: ProjectFolderScope.maxBytes).data
        guard let text = ProjectFolderScope.text(bytes), ProjectIndex.blobID(text, sha256: format == "sha256") == blob.oid else {
            throw ProjectProblem("The exact object is binary, private, oversized, or unreadable. No text patch was produced.")
        }
        return text
    }

    private static func patch(old: String, new: String, path: String, before: Side, after: Side) throws -> Difference {
        let result = try ProjectGitReviewPatch.make(old: old, new: new, path: path, oldMode: before.mode, newMode: after.mode)
        return Difference(patch: result.patch, note: result.note)
    }
}

extension ProjectGitChanges {
    /// An ephemeral, one-use consent challenge. Copies of the preview share
    /// the same gate, so even a subsequently restored index cannot replay a
    /// previously consumed approval. The consent ID itself is never persisted.
    private final class IndexApproval: @unchecked Sendable {
        let id = UUID()
        let expiresAt = Date().addingTimeInterval(300)
        private let deadline = ContinuousClock().now.advanced(by: .seconds(300))
        private let lock = NSLock()
        private var consumed = false
        var available: Bool {
            lock.lock(); defer { lock.unlock() }
            return !consumed && ContinuousClock().now < deadline
        }
        func consume(_ supplied: UUID) -> Bool {
            lock.lock(); defer { lock.unlock() }
            guard supplied == id, !consumed, ContinuousClock().now < deadline else { return false }
            consumed = true; return true
        }
    }

    struct IndexRestorePlan: Identifiable {
        let review: ReviewBundle
        let head: String?
        let isUndo: Bool
        let durableRecordID: UUID?
        fileprivate let root: ProjectFolderScope
        fileprivate let metadata: ProjectGitMetadataIdentity
        fileprivate let objectFormat: String
        fileprivate let headData: Data
        fileprivate let previous: Data
        fileprivate let replacement: Data
        private let approval = IndexApproval()
        var id: UUID { approval.id }
        var expiresAt: Date { approval.expiresAt }
        var available: Bool { approval.available }
        let beforeDigest: String
        let afterDigest: String
        var title: String { isUndo ? "Undo reviewed index restore" : "Restore checked index paths" }
        fileprivate func consume(_ supplied: UUID) -> Bool { approval.consume(supplied) }
        fileprivate init(review: ReviewBundle, head: String?, isUndo: Bool, root: ProjectFolderScope,
                         metadata: ProjectGitMetadataIdentity, objectFormat: String, headData: Data,
                         previous: Data, replacement: Data, durableRecordID: UUID? = nil) {
            self.review = review; self.head = head; self.isUndo = isUndo; self.durableRecordID = durableRecordID
            self.root = root; self.metadata = metadata
            self.objectFormat = objectFormat; self.headData = headData; self.previous = previous; self.replacement = replacement
            beforeDigest = Self.displayDigest(previous); afterDigest = Self.displayDigest(replacement)
        }
        private static func displayDigest(_ bytes: Data) -> String {
            SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        }
    }

    struct IndexRestoreReceipt {
        let id = UUID()
        let plan: IndexRestorePlan
        let warning: String?
        let completed = Date()
    }

    /// Restore the selected standard index entries to exact reviewed HEAD
    /// blobs (or remove newly staged entries). This is exclusively owner
    /// initiated UI, not an exposed model tool; verifying the complete
    /// selected patch is a required preview, not automatic approval.
    func prepareIndexRestore(_ rows: [Row], in snapshot: Snapshot) async throws -> IndexRestorePlan {
        guard rows.allSatisfy({ $0.layer == .staged }) else {
            throw ProjectProblem("Check exact Index-layer rows to restore them to the reviewed HEAD.")
        }
        let review = try await prepareBundle(rows, in: snapshot)
        guard review.layer == .staged, let expected = snapshot.stamp.indexDigest else { throw Self.stale }
        let original = try ProjectGitIndexFile.read(root: root, metadata: metadata)
        guard Data(SHA256.hash(data: original)) == expected else { throw Self.stale }
        func blob(_ side: Side) throws -> Blob? {
            switch side { case .absent: return nil; case .object(let value): return value; case .working: throw Self.stale }
        }
        let selected = try review.rows.map { row in
            ProjectGitIndexV2.Restore(path: row.path, indexed: try blob(row.after), head: try blob(row.before))
        }
        let replacement = try ProjectGitIndexV2(original, format: snapshot.objectFormat).restored(selected)
        try await verify(snapshot)
        return IndexRestorePlan(review: review, head: snapshot.head, isUndo: false, root: root, metadata: metadata,
                                objectFormat: snapshot.objectFormat, headData: snapshot.stamp.headData,
                                previous: original, replacement: replacement)
    }

    /// An undo is a new exact preview; never reapply an inverse over any
    /// subsequent index edit, even a Git refresh of its stat cache.
    func prepareIndexUndo(_ receipt: IndexRestoreReceipt) async throws -> IndexRestorePlan {
        let prior = receipt.plan
        guard !prior.isUndo, prior.root == root, prior.metadata == metadata else { throw Self.stale }
        try await validateIndex(prior, expected: prior.replacement)
        _ = try ProjectGitIndexV2(prior.previous, format: prior.objectFormat)
        return IndexRestorePlan(review: prior.review, head: prior.head, isUndo: true, root: root, metadata: metadata,
                                objectFormat: prior.objectFormat, headData: prior.headData,
                                previous: prior.replacement, replacement: prior.previous)
    }

    func applyIndexRestore(_ plan: IndexRestorePlan, approved id: UUID,
                           recovery store: ProjectGitIndexRecoveryStore? = nil) async throws -> IndexRestoreReceipt {
        guard plan.root == root, plan.metadata == metadata, plan.consume(id) else {
            throw ProjectProblem("Index approval was missing, stale, expired, or already used. Prepare a fresh reviewed preview.")
        }
        // Once consumed, a lock failure or stale recheck requires an entirely
        // new explicit approval. No automatic retry can reuse this token.
        try await validateIndex(plan, expected: plan.previous)
        let transaction: ProjectGitIndexRecoveryStore.Transaction?
        if let store {
            if plan.isUndo {
                guard let durableID = plan.durableRecordID, let record = try store.record(for: root.identity),
                      record.id == durableID, record.previous == plan.replacement, record.replacement == plan.previous,
                      record.head == plan.head, record.headData == plan.headData, record.objectFormat == plan.objectFormat else {
                    throw ProjectProblem("The exact saved undo record changed. Prepare a fresh reviewed undo.")
                }
                transaction = try store.beginUndo(record)
            } else { transaction = try store.beginRestore(recoveryRecord(for: plan)) }
        } else {
            guard plan.durableRecordID == nil else { throw ProjectProblem("A durable undo must consume its saved recovery record.") }
            transaction = nil
        }
        // Any cancellation or failure after the prewritten intent leaves a
        // private recovery record. Never retry from it automatically.
        try Task.checkCancellation()
        let result = try await ProjectGitIndexFile.replace(root: root, metadata: metadata, expected: plan.previous,
                                                          replacement: plan.replacement) { bytes in
            try await validateIndex(plan, expected: bytes)
        }
        if let transaction {
            do { try transaction.complete(undo: plan.isUndo) }
            catch {
                throw ProjectProblem("The index exchange was verified, but final durable recovery status could not be saved. Inspect the prewritten saved record before continuing; do not repeat this approval.")
            }
        }
        return IndexRestoreReceipt(plan: plan, warning: result.warning)
    }

    struct IndexRecoveryStatus {
        enum State: Equatable { case available, interruptedAvailable, notApplied, undoConsumed, completed, blocked, stale }
        let record: ProjectGitIndexRecoveryRecord
        let state: State
        let message: String
        var canUndo: Bool { state == .available || state == .interruptedAvailable }
    }

    /// App-private receipt creation is possible only from an exact reviewed
    /// restore plan; it contains no source text or ephemeral consent ID.
    func recoveryRecord(for plan: IndexRestorePlan) throws -> ProjectGitIndexRecoveryRecord {
        guard !plan.isUndo, plan.root == root, plan.metadata == metadata else { throw Self.stale }
        func value(_ side: Side) throws -> ProjectGitIndexRecoveryRecord.StoredBlob? {
            switch side {
            case .absent: return nil
            case .object(let blob): return .init(blob)
            case .working: throw Self.stale
            }
        }
        let selections = try plan.review.rows.map {
            ProjectGitIndexRecoveryRecord.Selection(path: $0.path, head: try value($0.before), staged: try value($0.after))
        }
        let record = ProjectGitIndexRecoveryRecord(projectIdentity: root.identity, metadataDevice: Int64(metadata.device),
            metadataInode: metadata.inode, objectFormat: plan.objectFormat, head: plan.head, headData: plan.headData,
            selections: selections, previous: plan.previous, replacement: plan.replacement)
        try record.validate()
        return record
    }

    /// Assess saved recovery without changing it or creating approval.
    /// An undo-pending receipt is never replayable, even if its old expected
    /// bytes return later. Restore-pending may be inspected after a crash,
    /// only when exact newly restored bytes and unchanged metadata are proven.
    func indexRecoveryStatus(_ record: ProjectGitIndexRecoveryRecord) async throws -> IndexRecoveryStatus {
        try record.validate()
        guard record.projectIdentity == root.identity, record.metadataDevice == Int64(metadata.device),
              record.metadataInode == metadata.inode else {
            return IndexRecoveryStatus(record: record, state: .stale, message: "The saved receipt belongs to a different physical project or Git metadata directory.")
        }
        if record.phase == .undone {
            return IndexRecoveryStatus(record: record, state: .completed, message: "The saved index undo was completed and consumed. Raw recovery bytes were released.")
        }
        if record.phase == .undoPending {
            return IndexRecoveryStatus(record: record, state: .undoConsumed, message: "An undo approval was already consumed. Inspect Git before discarding this record; it cannot be replayed.")
        }
        let stamp = try stamp()
        guard stamp.headData == record.headData, try await head() == record.head,
              try await format() == record.objectFormat else {
            return IndexRecoveryStatus(record: record, state: .stale, message: "HEAD or the local Git object format changed since the reviewed restore.")
        }
        guard let currentDigest = stamp.indexDigest else {
            return IndexRecoveryStatus(record: record, state: .stale, message: "The saved regular index is no longer available.")
        }
        let current = try ProjectGitIndexFile.read(root: root, metadata: metadata)
        guard Data(SHA256.hash(data: current)) == currentDigest, try self.stamp() == stamp else { throw Self.stale }
        if current == record.previous, record.phase == .restorePending {
            return IndexRecoveryStatus(record: record, state: .notApplied, message: "The exact prior index is present. No undo is needed; inspect Git and discard the pending record when ready.")
        }
        guard current == record.replacement else {
            return IndexRecoveryStatus(record: record, state: .stale, message: "The current index bytes differ from the saved restored version. No undo is available.")
        }
        if try hasIndexWriterLock() {
            return IndexRecoveryStatus(record: record, state: .blocked, message: "An index.lock path exists. Inspect running Git or recovery metadata externally; Chipmunk never removes an uncertain writer lock.")
        }
        if record.phase == .restorePending {
            return IndexRecoveryStatus(record: record, state: .interruptedAvailable, message: "An interrupted saved restore matches the exact resulting index bytes and HEAD. You may prepare a new explicit undo; no action is automatic.")
        }
        return IndexRecoveryStatus(record: record, state: .available, message: "Saved recovery matches the exact restored index and HEAD. Undo requires a new reviewed approval.")
    }

    func prepareDurableIndexUndo(_ record: ProjectGitIndexRecoveryRecord) async throws -> IndexRestorePlan {
        let status = try await indexRecoveryStatus(record)
        guard status.canUndo else { throw ProjectProblem(status.message) }
        try await checkSplitIndex()
        let committed = try await tree(at: record.head, format: record.objectFormat)
        let indexed = try await index(format: record.objectFormat)
        let aliases = Self.ambiguous(Array(committed.files.keys) + Array(committed.unsupported) + Array(indexed.regular.keys)
                                    + Array(indexed.unsupported) + Array(indexed.conflicts.keys) + record.selections.map(\.path))
        var rows: [Row] = [], patches: [ReviewPatch] = [], total = 0
        for selection in record.selections.sorted(by: { $0.path < $1.path }) {
            try Task.checkCancellation()
            let path = selection.path
            guard !aliases.contains(path), !committed.unsupported.contains(path), !indexed.unsupported.contains(path),
                  indexed.conflicts[path] == nil, committed.files[path] == selection.head?.blob,
                  indexed.regular[path] == selection.head?.blob else { throw Self.stale }
            let before: Side = selection.head.map { .object($0.blob) } ?? .absent
            let after: Side = selection.staged.map { .object($0.blob) } ?? .absent
            let old: String, new: String
            if let head = selection.head { old = try await objectText(head.blob, format: record.objectFormat) } else { old = "" }
            if let staged = selection.staged { new = try await objectText(staged.blob, format: record.objectFormat) } else { new = "" }
            let result = try Self.patch(old: old, new: new, path: path, before: before, after: after)
            guard let patch = result.patch else { throw ProjectProblem("A saved exact source version no longer has a supported review patch. No undo was prepared.") }
            total += patch.text.utf8.count + (patches.isEmpty ? 0 : 1)
            guard total <= ReviewPatch.maxBytes else { throw ProjectProblem("The reconstructed review exceeds its bounded patch size.") }
            patches.append(patch)
            rows.append(Row(path: path, layer: .staged, before: before, after: after, conflict: nil))
        }
        let patch = try ProjectGitReviewPatch.combine(patches)
        guard patch.files.count == rows.count,
              zip(patch.files, rows).allSatisfy({ $0.path.utf8.elementsEqual($1.path.utf8) }),
              try await indexRecoveryStatus(record).canUndo else { throw Self.stale }
        let review = ReviewBundle(snapshot: UUID(), rows: rows, layer: .staged, patch: patch)
        // Fresh ephemeral approval, bound to the exact saved record. No
        // persisted approval token is restored from disk.
        return IndexRestorePlan(review: review, head: record.head, isUndo: true, root: root, metadata: metadata,
            objectFormat: record.objectFormat, headData: record.headData, previous: record.replacement,
            replacement: record.previous, durableRecordID: record.id)
    }

    private func hasIndexWriterLock() throws -> Bool {
        let rootFD = try root.openRoot(); defer { close(rootFD) }
        let directory = try metadata.open(in: rootFD); defer { close(directory) }
        var info = stat()
        if fstatat(directory, "index.lock", &info, AT_SYMLINK_NOFOLLOW) == 0 { return true }
        return errno != ENOENT
    }

    private func validateIndex(_ plan: IndexRestorePlan, expected bytes: Data) async throws {
        let expected = MetadataStamp(headData: plan.headData, indexDigest: Data(SHA256.hash(data: bytes)))
        guard plan.root == root, plan.metadata == metadata, try stamp() == expected,
              try await head() == plan.head, try await format() == plan.objectFormat, try stamp() == expected else { throw Self.stale }
    }
}

extension ProjectGitChanges {
    struct ExportPlan: Identifiable, Sendable {
        let snapshot: UUID
        let rows: [Row]
        let layer: Layer
        let review: ProjectGitPatchReview
        var id: UUID { review.id }
    }

    /// Exact patch export uses raw reviewed bytes, independent of the native
    /// line renderer's normalization limits. The resulting patch has been
    /// applied only to a disposable local tree and checked byte-for-byte.
    func preparePatchExport(_ selection: [Row], in snapshot: Snapshot) async throws -> ExportPlan {
        guard (1...ProjectGitPatchExport.maximumPaths).contains(selection.count), let layer = selection.first?.layer,
              layer != .conflicts, selection.allSatisfy({ $0.layer == layer && snapshot.rows.contains($0) }),
              Set(selection.map(\.id)).count == selection.count else {
            throw ProjectProblem("Choose up to \(ProjectGitPatchExport.maximumPaths) exact paths from one non-conflict layer.")
        }
        let ids = Set(selection.map(\.id)), ordered = snapshot.rows.filter { ids.contains($0.id) }
        guard ordered.count == selection.count else { throw Self.stale }
        try await verify(snapshot)
        try await verifyCandidateRows(ordered)
        var inputs: [ProjectGitPatchExport.Change] = []
        for row in ordered {
            try Task.checkCancellation()
            let beforeText = try await text(row.before, path: row.path, snapshot: snapshot, checkMissing: false)
            let afterText = try await text(row.after, path: row.path, snapshot: snapshot,
                                           checkMissing: layer == .unstaged || layer == .candidates)
            let before = row.before.mode.map { ProjectGitPatchExport.Version(text: beforeText, mode: $0) }
            let after = row.after.mode.map { ProjectGitPatchExport.Version(text: afterText, mode: $0) }
            inputs.append(ProjectGitPatchExport.Change(path: row.path, before: before, after: after))
        }
        let patch = try await ProjectGitPatchExport.generate(inputs)
        if layer == .unstaged || layer == .candidates {
            for row in ordered { _ = try await text(row.after, path: row.path, snapshot: snapshot, checkMissing: true) }
        }
        try await verifyCandidateRows(ordered)
        try await verify(snapshot)
        let context = layer.caption + " · HEAD " + (snapshot.head ?? "unborn branch")
        var manifest = "Verified local Git patch · \(layer.rawValue)\n\(context)\nObject format: \(snapshot.objectFormat)\nPatch SHA-256: \(patch.digest)\nPatch bytes: \(patch.data.count)\nVerified with git apply --check and actual apply to an isolated raw base; exact resulting bytes and mode checked. Never applied to the real project.\n"
        if layer == .candidates { manifest += "Untracked candidates follow project .gitignore and local info/exclude rules; global excludes are not consulted.\n" }
        for row in ordered {
            manifest += "\n\(row.path)\n  Before: \(row.before.oid ?? "absent") · \(row.before.mode ?? "—")\n  After:  \(row.after.oid ?? "absent") · \(row.after.mode ?? "—")\n"
        }
        let review = ProjectGitPatchReview(title: "Working Changes · \(layer.rawValue)", context: context, patch: patch, manifest: manifest)
        return ExportPlan(snapshot: snapshot.id, rows: ordered, layer: layer, review: review)
    }

    func revalidatePatchExport(_ plan: ExportPlan, in snapshot: Snapshot) async throws -> ProjectGitPatchExport {
        guard snapshot.id == plan.snapshot, plan.rows.allSatisfy({ $0.layer == plan.layer }) else { throw Self.stale }
        let fresh = try await preparePatchExport(plan.rows, in: snapshot)
        guard fresh.review.patch.changes == plan.review.patch.changes, fresh.review.patch.data == plan.review.patch.data && fresh.review.manifest == plan.review.manifest else { throw Self.stale }
        return fresh.review.patch
    }
}

extension ProjectGitChanges {
    struct ConflictAnalysis: Identifiable, Sendable {
        let id = UUID()
        let snapshot: UUID
        let row: Row
        let base: Data
        let ours: Data
        let theirs: Data
        let preview: ProjectGitMergePreview
    }

    /// This deliberately excludes add/delete/type/mode conflicts and never
    /// reads the physical working file. Existing editor resolutions remain
    /// untouched: simulation derives solely from three exact index objects.
    func analyzeConflict(_ row: Row, in snapshot: Snapshot) async throws -> ConflictAnalysis {
        guard row.layer == .conflicts, snapshot.rows.contains(row), let conflict = row.conflict,
              conflict.permitsTextSimulation, let base = conflict.base, let ours = conflict.ours, let theirs = conflict.theirs else {
            throw ProjectProblem("This three-way preview requires base, ours and theirs regular text stages of the same mode. Use the individual stage comparisons for other conflicts.")
        }
        try await verify(snapshot)
        let baseData = Data(try await text(.object(base), path: row.path, snapshot: snapshot, checkMissing: false).utf8)
        let oursData = Data(try await text(.object(ours), path: row.path, snapshot: snapshot, checkMissing: false).utf8)
        let theirsData = Data(try await text(.object(theirs), path: row.path, snapshot: snapshot, checkMissing: false).utf8)
        let preview = try await ProjectGitMergePreview.generate(base: baseData, ours: oursData, theirs: theirsData)
        try await verify(snapshot)
        return ConflictAnalysis(snapshot: snapshot.id, row: row, base: baseData, ours: oursData, theirs: theirsData, preview: preview)
    }

    func revalidateConflictAnalysis(_ plan: ConflictAnalysis, in snapshot: Snapshot) async throws -> ProjectGitMergePreview {
        guard snapshot.id == plan.snapshot else { throw Self.stale }
        let fresh = try await analyzeConflict(plan.row, in: snapshot)
        guard fresh.base == plan.base, fresh.ours == plan.ours, fresh.theirs == plan.theirs, fresh.preview == plan.preview else {
            throw Self.stale
        }
        return fresh.preview
    }
}

extension ProjectGitChanges {
    /// Explicitly selected read-only status metadata for a local device
    /// grant. The Codable surface cannot include a source version, object
    /// ID, absolute project path, command, or root capability. The caller
    /// retains the exact local snapshot/selection for revalidation.
    struct StatusObservation: Codable, Equatable, Sendable {
        struct Item: Codable, Equatable, Sendable {
            enum Layer: String, Codable, Equatable, Sendable { case staged, unstaged, conflict }
            enum Kind: String, Codable, Equatable, Sendable { case added, deleted, modified, modeChanged, conflict }
            let path: String
            let layer: Layer
            let kind: Kind
            static func == (lhs: Self, rhs: Self) -> Bool {
                lhs.layer == rhs.layer && lhs.kind == rhs.kind && lhs.path.utf8.elementsEqual(rhs.path.utf8)
            }
        }
        let snapshotID: UUID
        let observedAt: Date
        let branch: String?
        let rows: [Item]
        let partial: Bool
        static func == (lhs: Self, rhs: Self) -> Bool {
            let branchMatches: Bool
            switch (lhs.branch, rhs.branch) {
            case let (a?, b?): branchMatches = a.utf8.elementsEqual(b.utf8)
            case (nil, nil): branchMatches = true
            default: branchMatches = false
            }
            return lhs.snapshotID == rhs.snapshotID && lhs.observedAt == rhs.observedAt &&
                lhs.rows == rhs.rows && lhs.partial == rhs.partial && branchMatches
        }
    }

    /// Reconstruct only owner-selected staged/working/conflict status rows
    /// from the exact local snapshot. No untracked candidate is ever
    /// eligible, even if its local ignore policy currently permits it.
    func observedStatus(_ selection: [Row], in snapshot: Snapshot, includeBranch: Bool) async throws -> StatusObservation {
        guard (1...Self.maxBundleRows).contains(selection.count),
              Set(selection.map(\.id)).count == selection.count,
              selection.allSatisfy({ row in
                  row.layer != .candidates && ProjectFolderScope.permitted(row.path) &&
                      snapshot.rows.contains(where: { $0 == row && $0.path.utf8.elementsEqual(row.path.utf8) })
              }) else {
            throw ProjectProblem("Choose one to \(Self.maxBundleRows) exact staged, working or conflict status rows. Untracked candidates cannot be shared in this status observation.")
        }
        let ids = Set(selection.map(\.id))
        let ordered = snapshot.rows.filter { ids.contains($0.id) }
        guard ordered.count == selection.count else { throw Self.stale }

        func verifyWorkingRows() async throws {
            for row in ordered {
                guard try ProjectGitIgnorePolicy.permitsNestedBoundary(root: root, path: row.path) else { throw Self.stale }
            }
            for row in ordered where row.layer == .unstaged {
                try Task.checkCancellation()
                // Read only already-authorized local working bytes to
                // verify their exact snapshot fingerprint. No source bytes
                // or hashes are returned in the status observation.
                switch row.after {
                case .working, .absent:
                    _ = try await text(row.after, path: row.path, snapshot: snapshot, checkMissing: true)
                case .object: throw Self.stale
                }
            }
        }

        try await verify(snapshot)
        guard try await format() == snapshot.objectFormat else { throw Self.stale }
        try await verifyWorkingRows()
        var branch: String?
        if includeBranch {
            let named = try await git(["symbolic-ref", "--short", "-q", "HEAD"], expected: [0, 1], limit: 512)
            if named.status == 0 {
                guard named.data.last == 10,
                      let label = ProjectFolderScope.exactUTF8(named.data.dropLast()),
                      (1...256).contains(label.utf8.count),
                      !label.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
                    throw ProjectProblem("The selected Git branch label cannot be safely represented. Refresh or omit the branch label.")
                }
                branch = label
            }
        }
        try await verifyWorkingRows()
        guard try await format() == snapshot.objectFormat else { throw Self.stale }
        try await verify(snapshot)

        let rows = try ordered.map { row -> StatusObservation.Item in
            let layer: StatusObservation.Item.Layer
            switch row.layer {
            case .staged: layer = .staged
            case .unstaged: layer = .unstaged
            case .conflicts: layer = .conflict
            case .candidates: throw Self.stale
            }
            let kind: StatusObservation.Item.Kind
            switch row.kind {
            case .added: kind = .added
            case .deleted: kind = .deleted
            case .modified: kind = .modified
            case .mode: kind = .modeChanged
            case .conflict: kind = .conflict
            }
            return StatusObservation.Item(path: row.path, layer: layer, kind: kind)
        }
        return StatusObservation(snapshotID: snapshot.id, observedAt: snapshot.captured,
                                 branch: branch, rows: rows, partial: snapshot.partial)
    }

    /// Historical grants never auto-refresh into a new observed status.
    /// Revalidate the same exact selected rows and captured identity before
    /// disclosure; any stale result must revoke or request a fresh owner
    /// selection, not silently substitute current status.
    func revalidateObservedStatus(_ observed: StatusObservation, selection: [Row],
                                  in snapshot: Snapshot, includeBranch: Bool) async throws {
        guard observed == (try await observedStatus(selection, in: snapshot, includeBranch: includeBranch)) else {
            throw ProjectProblem("The selected historical Git status observation changed. Prepare a fresh owner review.")
        }
    }
}
