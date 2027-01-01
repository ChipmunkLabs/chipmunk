import CryptoKit
import Darwin
import Foundation

/// Pin the repository metadata directory itself, not a mutable .git path.
/// Linked worktree gitfiles, symlinked metadata and external alternates are
/// deliberately unsupported in this bounded local history viewer.
struct ProjectGitMetadataIdentity: Sendable, Equatable {
    let device: dev_t
    let inode: ino_t

    init(root: ProjectFolderScope) throws {
        let rootFD = try root.openRoot()
        defer { close(rootFD) }
        let metadata = try Self.open(rootFD: rootFD)
        defer { close(metadata) }
        var info = stat()
        guard fstat(metadata, &info) == 0 else { throw Self.unsupported }
        device = info.st_dev; inode = info.st_ino
    }

    func open(in rootFD: Int32) throws -> Int32 {
        let fd = try Self.open(rootFD: rootFD)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_dev == device, info.st_ino == inode else {
            close(fd); throw ProjectProblem("The repository metadata changed. Reopen Git History.")
        }
        return fd
    }

    /// Complete ancestry claims are unavailable with shallow boundaries or
    /// grafted parent links. Inspect only pinned real metadata, never follow
    /// an info-directory alias or accept an opaque graft file.
    func requireFullAncestry(root: ProjectFolderScope) throws {
        let rootFD = try root.openRoot(); defer { close(rootFD) }
        let directory = try open(in: rootFD); defer { close(directory) }
        guard Self.absent("shallow", in: directory) else {
            throw ProjectProblem("Branch divergence requires complete local history. This shallow repository has an incomplete ancestry boundary; nothing was fetched.")
        }
        let info = openat(directory, "info", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if info >= 0 {
            defer { close(info) }
            guard Self.absent("grafts", in: info) else {
                throw ProjectProblem("Branch divergence does not accept grafted ancestry. Remove or inspect the graft configuration externally.")
            }
        } else if errno != ENOENT {
            throw ProjectProblem("The local Git ancestry metadata could not be safely checked.")
        }
    }

    private static var unsupported: ProjectProblem {
        ProjectProblem("Git History needs a standard local repository with a real .git directory and no external object alternates.")
    }

    private static func open(rootFD: Int32) throws -> Int32 {
        let fd = openat(rootFD, ".git", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw unsupported }
        do {
            // Do not follow a linked common directory or object alternates.
            // Basic metadata entries must not themselves be links.
            guard absent("commondir", in: fd), regular("HEAD", in: fd, required: true),
                  regular("config", in: fd, required: false), regular("packed-refs", in: fd, required: false) else {
                throw unsupported
            }
            let objects = openat(fd, "objects", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard objects >= 0 else { throw unsupported }
            defer { close(objects) }
            let info = openat(objects, "info", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            if info >= 0 {
                defer { close(info) }
                guard absent("alternates", in: info), absent("http-alternates", in: info) else { throw unsupported }
            } else if errno != ENOENT { throw unsupported }
            return fd
        } catch {
            close(fd); throw error
        }
    }

    private static func absent(_ name: String, in fd: Int32) -> Bool {
        var info = stat()
        return fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) != 0 && errno == ENOENT
    }

    private static func regular(_ name: String, in fd: Int32, required: Bool) -> Bool {
        var info = stat()
        let result = fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW)
        if result != 0 { return !required && errno == ENOENT }
        return info.st_mode & S_IFMT == S_IFREG && info.st_nlink == 1
    }
}

struct ProjectGitHistory: Sendable {
    struct Ref: Identifiable, Sendable, Equatable {
        let id: String // Exact locally returned ref name, display only
        let oid: String
        var title: String {
            if id == "HEAD" { return "HEAD" }
            for prefix in ["refs/heads/", "refs/remotes/", "refs/tags/"] where id.hasPrefix(prefix) {
                return String(id.dropFirst(prefix.count))
            }
            return id
        }
        var kind: String {
            if id == "HEAD" { return "Current commit" }
            if id.hasPrefix("refs/heads/") { return "Local branch" }
            if id.hasPrefix("refs/remotes/") { return "Remote-tracking snapshot" }
            return "Local tag"
        }
    }
    struct Commit: Identifiable, Sendable, Equatable {
        let id: String
        let parents: [String]
        let date: Date
        let author: String
        let subject: String
    }
    struct Refs: Sendable {
        let items: [Ref]
        let partial: Bool
    }
    struct Commits: Sendable {
        let items: [Commit]
        let partial: Bool
    }
    struct Blob: Sendable, Equatable {
        let oid: String
        let mode: String
    }
    struct Change: Identifiable, Sendable, Equatable {
        enum Kind: String, Sendable { case added = "Added", deleted = "Deleted", modified = "Modified", mode = "Mode changed" }
        let id: String
        let old: Blob?
        let new: Blob?
        var kind: Kind {
            if old == nil { return .added }
            if new == nil { return .deleted }
            return old?.oid == new?.oid ? .mode : .modified
        }
    }
    struct Comparison: Sendable {
        let base: String
        let target: String
        let changes: [Change]
        let omitted: Int
        let partial: Bool
        fileprivate let root: ProjectFolderScope
        fileprivate let metadata: ProjectGitMetadataIdentity

        /// A shareable, bounded summary of the immutable committed snapshots,
        /// not a working-tree status or a patch. Never include blob contents.
        var copySummary: String {
            var output = "Local committed comparison\nBase: " + base + "\nTarget: " + target
                + "\n\(changes.count) displayed regular-path changes."
            if partial { output += " Comparison list is truncated." }
            if omitted > 0 { output += " \(omitted) tree entries were filtered or unsupported; this is not a changed-file count." }
            output += "\nRename detection is not performed; renames appear as additions and deletions.\n"
            var included = 0
            for change in changes {
                let line = change.kind.rawValue + "\t" + change.id + "\n"
                guard output.utf8.count + line.utf8.count < 128 * 1024 else { break }
                output += line; included += 1
            }
            if included < changes.count { output += "[\(changes.count - included) displayed path rows omitted from bounded clipboard summary]\n" }
            return output
        }
    }
    struct Difference {
        let patch: ReviewPatch?
        let note: String?
    }

    static let maxRefs = 150
    static let maxCommits = 120
    static let maxChanges = 1000
    let root: ProjectFolderScope
    private let metadata: ProjectGitMetadataIdentity

    init(root: ProjectFolderScope) throws {
        self.root = root
        metadata = try ProjectGitMetadataIdentity(root: root)
    }

    func validateCurrent() throws {
        guard try ProjectGitMetadataIdentity(root: root) == metadata else {
            throw ProjectProblem("Repository metadata changed. Reopen Git History.")
        }
    }

    static func validOID(_ value: String) -> Bool {
        [40, 64].contains(value.utf8.count) && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    /// Read commands are internal fixed templates only. No ref names, paths,
    /// Git aliases, external diff drivers, textconv, or shell strings reach
    /// argv. Object IDs returned by Git are validated before reuse.
    private func git(_ args: [String], expected: Set<Int32> = [0], limit: Int = 4 * 1024 * 1024) async throws -> Data {
        try await gitResult(args, expected: expected, limit: limit).data
    }

    private func gitResult(_ args: [String], expected: Set<Int32> = [0], limit: Int = 4 * 1024 * 1024) async throws -> ProjectProcess.Result {
        let fixed = ["--no-pager", "--git-dir=.", "-c", "core.fsmonitor=false",
                     "-c", "core.hooksPath=/dev/null", "-c", "core.untrackedCache=false",
                     "-c", "log.showSignature=false", "-c", "color.ui=false", "-c", "core.commitGraph=false"]
        let result = try await ProjectProcess(executable: "/usr/bin/git", arguments: fixed + args, directory: root.url,
                                             git: true, timeout: 15, byteLimit: limit, projectScope: root,
                                             gitMetadataIdentity: metadata).run()
        guard expected.contains(result.status) else { throw ProjectProblem("Git could not read these local objects. Refresh history and check the repository.") }
        // Refuse results from a metadata directory replaced during the command.
        guard try ProjectGitMetadataIdentity(root: root) == metadata else {
            throw ProjectProblem("Repository metadata changed. Reopen Git History.")
        }
        return result
    }

    func refs() async throws -> Refs {
        var items: [Ref] = []
        let head = try await git(["rev-parse", "--verify", "-q", "HEAD^{commit}"], expected: [0, 1, 128], limit: 128)
        if let text = String(data: head, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines), Self.validOID(text) {
            items.append(Ref(id: "HEAD", oid: text))
        }
        let data = try await git(["for-each-ref", "--count=\(Self.maxRefs + 1)", "--sort=refname",
                                  "--format=%(refname)%00%(objectname)%00%(objecttype)%00%(*objectname)%00%(*objecttype)",
                                  "refs/heads", "refs/remotes", "refs/tags"], limit: 512 * 1024)
        var count = 0
        for line in data.split(separator: 10) {
            count += 1
            if count > Self.maxRefs { break }
            let fields = line.split(separator: 0, omittingEmptySubsequences: false)
            guard fields.count == 5,
                  let name = String(bytes: fields[0], encoding: .utf8),
                  let direct = String(bytes: fields[1], encoding: .utf8),
                  let type = String(bytes: fields[2], encoding: .utf8),
                  let peeled = String(bytes: fields[3], encoding: .utf8),
                  let peeledType = String(bytes: fields[4], encoding: .utf8),
                  ["refs/heads/", "refs/remotes/", "refs/tags/"].contains(where: { name.hasPrefix($0) }),
                  name.utf8.count <= 4096, !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
            else { throw ProjectProblem("Git returned an invalid local ref listing.") }
            let oid = type == "commit" ? direct : peeledType == "commit" ? peeled : ""
            if Self.validOID(oid) { items.append(Ref(id: name, oid: oid)) }
        }
        return Refs(items: items, partial: count > Self.maxRefs)
    }

    func commits(at oid: String) async throws -> Commits {
        guard Self.validOID(oid) else { throw ProjectProblem("Choose a full locally listed commit ID.") }
        let data = try await git(["log", "--max-count=\(Self.maxCommits + 1)", "--no-patch", "--no-notes", "--no-decorate",
                                  "--no-show-signature", "--no-use-mailmap", "-z",
                                  "--format=%H%x00%P%x00%ct%x00%an%x00%s", oid, "--"], limit: 1 * 1024 * 1024)
        return try Self.parseCommits(data)
    }

    private static func parseCommits(_ data: Data) throws -> Commits {
        var fields = data.split(separator: 0, omittingEmptySubsequences: false)
        if fields.last?.isEmpty == true { fields.removeLast() }
        guard fields.count.isMultiple(of: 5) else { throw ProjectProblem("Git returned an invalid commit history.") }
        var items: [Commit] = []
        for offset in stride(from: 0, to: fields.count, by: 5) {
            guard items.count < Self.maxCommits else { break }
            guard let id = String(bytes: fields[offset], encoding: .utf8), Self.validOID(id),
                  let rawParents = String(bytes: fields[offset + 1], encoding: .utf8),
                  let seconds = Double(String(decoding: fields[offset + 2], as: UTF8.self)), seconds.isFinite,
                  let author = String(bytes: fields[offset + 3], encoding: .utf8),
                  let subject = String(bytes: fields[offset + 4], encoding: .utf8) else {
                throw ProjectProblem("Git returned an invalid commit record.")
            }
            let parents = rawParents.split(separator: " ").map(String.init)
            let date = Date(timeIntervalSince1970: seconds)
            guard parents.count <= 128, parents.allSatisfy(Self.validOID),
                  (Date.distantPast...Date.distantFuture).contains(date) else {
                throw ProjectProblem("Git history contains an unsupported commit record.")
            }
            items.append(Commit(id: id, parents: parents, date: date,
                                author: String(author.prefix(200)), subject: String(subject.prefix(500))))
        }
        return Commits(items: items, partial: fields.count / 5 > Self.maxCommits)
    }

    private struct Tree {
        var files: [String: Blob] = [:]
        var unavailable: Set<String> = []
        var excluded = 0
    }

    private func tree(at oid: String) async throws -> Tree {
        guard Self.validOID(oid) else { throw ProjectProblem("Choose a full locally listed commit ID.") }
        // Require a commit, not an arbitrary object or a rev:path expression.
        let kind = try await git(["cat-file", "-t", oid], limit: 64)
        guard String(decoding: kind, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == "commit" else {
            throw ProjectProblem("Only local commit objects can be compared.")
        }
        let bytes = try await git(["ls-tree", "-r", "-z", "--full-tree", oid], limit: 4 * 1024 * 1024)
        var tree = Tree()
        var count = 0
        for record in bytes.split(separator: 0) {
            count += 1
            guard count <= ProjectFolderScope.maxFiles, let tab = record.firstIndex(of: 9) else {
                throw ProjectProblem("The commit tree is too large or malformed. Compare a smaller repository.")
            }
            let meta = String(decoding: record[..<tab], as: UTF8.self).split(separator: " ")
            guard meta.count == 3, Self.validOID(String(meta[2])) else { throw ProjectProblem("Git returned an invalid tree entry.") }
            guard let path = ProjectFolderScope.exactUTF8(record[record.index(after: tab)...]),
                  ProjectFolderScope.permitted(path) else { tree.excluded += 1; continue }
            guard tree.files[path] == nil, !tree.unavailable.contains(path) else {
                throw ProjectProblem("The commit tree contains ambiguous file paths.")
            }
            guard ["100644", "100755"].contains(meta[0]), meta[1] == "blob" else {
                tree.unavailable.insert(path); continue
            }
            tree.files[path] = Blob(oid: String(meta[2]), mode: String(meta[0]))
        }
        return tree
    }

    func compare(base: String, target: String) async throws -> Comparison {
        let before = try await tree(at: base)
        let after = try await tree(at: target)
        let excluded = before.unavailable.union(after.unavailable)
        let paths = Set(before.files.keys).union(after.files.keys).subtracting(excluded)
        let changes = paths.sorted().compactMap { path -> Change? in
            let old = before.files[path], new = after.files[path]
            return old == new ? nil : Change(id: path, old: old, new: new)
        }
        return Comparison(base: base, target: target, changes: Array(changes.prefix(Self.maxChanges)),
                          omitted: before.excluded + after.excluded + excluded.count,
                          partial: changes.count > Self.maxChanges, root: root, metadata: metadata)
    }

    func difference(_ change: Change, in comparison: Comparison) async throws -> Difference {
        guard comparison.root == root, comparison.metadata == metadata, comparison.changes.contains(change),
              ProjectFolderScope.permitted(change.id) else { throw ProjectProblem("Choose an exact file from the current local commit comparison.") }
        let old = try await text(for: change.old)
        let new = try await text(for: change.new)
        let result = try ProjectGitReviewPatch.make(old: old, new: new, path: change.id, oldMode: change.old?.mode, newMode: change.new?.mode)
        try validateCurrent()
        return Difference(patch: result.patch, note: result.note)
    }

    private func text(for blob: Blob?) async throws -> String {
        guard let blob else { return "" }
        guard Self.validOID(blob.oid), ["100644", "100755"].contains(blob.mode) else {
            throw ProjectProblem("This historical object is not a supported regular source file.")
        }
        let bytes = try await git(["cat-file", "blob", blob.oid], limit: ProjectFolderScope.maxBytes)
        guard let text = ProjectFolderScope.text(bytes),
              ProjectIndex.blobID(text, sha256: blob.oid.count == 64) == blob.oid else {
            throw ProjectProblem("The historical object is binary, private, or does not match its exact object ID.")
        }
        return text
    }
}

extension ProjectGitHistory {
    struct ReviewBundle: Identifiable {
        let id = UUID()
        let base: String
        let target: String
        let changes: [Change]
        let patch: ReviewPatch
        var title: String { "Committed comparison · " + changes.count.formatted() + (changes.count == 1 ? " path" : " paths") }
    }

    /// Bind every selected file to the exact committed comparison, in its
    /// deterministic displayed path order. Nothing is sent to Code Review
    /// when any selected blob or review label cannot be represented.
    func prepareReviewBundle(_ selection: [Change], in comparison: Comparison) async throws -> ReviewBundle {
        guard comparison.root == root, comparison.metadata == metadata,
              (1...ProjectGitChanges.maxBundleRows).contains(selection.count),
              Set(selection.map(\.id)).count == selection.count,
              selection.allSatisfy({ comparison.changes.contains($0) && ProjectFolderScope.permitted($0.id) }) else {
            throw ProjectProblem("Choose 1–\(ProjectGitChanges.maxBundleRows) exact paths from the same committed comparison.")
        }
        try validateCurrent()
        let ids = Set(selection.map(\.id)), ordered = comparison.changes.filter { ids.contains($0.id) }
        guard ordered.count == selection.count else { throw ProjectProblem("The exact committed selection changed.") }
        var patches: [ReviewPatch] = [], total = 0
        for change in ordered {
            try Task.checkCancellation()
            let difference = try await difference(change, in: comparison)
            guard let patch = difference.patch else {
                throw ProjectProblem(change.id + " has no supported line review patch. Uncheck it or use exact verified patch export.")
            }
            total += patch.text.utf8.count + (patches.isEmpty ? 0 : 1)
            guard total <= ReviewPatch.maxBytes else { throw ProjectProblem("The checked patch exceeds 1 MiB. Choose fewer files.") }
            patches.append(patch)
        }
        try Task.checkCancellation()
        try validateCurrent()
        let patch = try ProjectGitReviewPatch.combine(patches)
        guard patch.files.count == ordered.count,
              zip(patch.files, ordered).allSatisfy({ $0.path.utf8.elementsEqual($1.id.utf8) }) else {
            throw ProjectProblem("The exact committed labels could not be represented without ambiguity.")
        }
        return ReviewBundle(base: comparison.base, target: comparison.target, changes: ordered, patch: patch)
    }

    struct ExportPlan: Identifiable, Sendable {
        let base: String
        let target: String
        let changes: [Change]
        let review: ProjectGitPatchReview
        var id: UUID { review.id }
    }

    func preparePatchExport(_ selection: [Change], in comparison: Comparison) async throws -> ExportPlan {
        guard comparison.root == root, comparison.metadata == metadata,
              (1...ProjectGitPatchExport.maximumPaths).contains(selection.count),
              Set(selection.map(\.id)).count == selection.count,
              selection.allSatisfy({ comparison.changes.contains($0) && ProjectFolderScope.permitted($0.id) }) else {
            throw ProjectProblem("Choose exact displayed changes from this local commit comparison.")
        }
        try validateCurrent()
        let ids = Set(selection.map(\.id)), ordered = comparison.changes.filter { ids.contains($0.id) }
        var inputs: [ProjectGitPatchExport.Change] = []
        for change in ordered {
            try Task.checkCancellation()
            let old = try await text(for: change.old), new = try await text(for: change.new)
            let before = change.old.map { ProjectGitPatchExport.Version(text: old, mode: $0.mode) }
            let after = change.new.map { ProjectGitPatchExport.Version(text: new, mode: $0.mode) }
            inputs.append(ProjectGitPatchExport.Change(path: change.id, before: before, after: after))
        }
        let patch = try await ProjectGitPatchExport.generate(inputs)
        try validateCurrent()
        let context = String(comparison.base.prefix(12)) + " → " + String(comparison.target.prefix(12))
        var manifest = "Verified local committed Git patch\nBase: \(comparison.base)\nTarget: \(comparison.target)\nPatch SHA-256: \(patch.digest)\nPatch bytes: \(patch.data.count)\nVerified with git apply --check and actual apply to an isolated raw base; exact resulting bytes and mode checked. Never applied to the real project.\n"
        for change in ordered {
            manifest += "\n\(change.id)\n  Before: \(change.old?.oid ?? "absent") · \(change.old?.mode ?? "—")\n  After:  \(change.new?.oid ?? "absent") · \(change.new?.mode ?? "—")\n"
        }
        let review = ProjectGitPatchReview(title: "Committed comparison", context: context, patch: patch, manifest: manifest)
        return ExportPlan(base: comparison.base, target: comparison.target, changes: ordered, review: review)
    }

    func revalidatePatchExport(_ plan: ExportPlan, in comparison: Comparison) async throws -> ProjectGitPatchExport {
        guard comparison.base == plan.base, comparison.target == plan.target else {
            throw ProjectProblem("The committed comparison changed. Prepare a fresh export.")
        }
        let fresh = try await preparePatchExport(plan.changes, in: comparison)
        guard fresh.review.patch.changes == plan.review.patch.changes, fresh.review.patch.data == plan.review.patch.data, fresh.review.manifest == plan.review.manifest else {
            throw ProjectProblem("The exact patch changed. Nothing was exported.")
        }
        return fresh.review.patch
    }
}

extension ProjectGitHistory {
    enum GraphRelationship: String, Sendable {
        case same = "Same commit"
        case rightDescends = "Right descends from left"
        case leftDescends = "Left descends from right"
        case diverged = "Diverged"
        case unrelated = "No common ancestor"
        var detail: String {
            switch self {
            case .same: return "Both pinned tips identify the same commit."
            case .rightDescends: return "The left tip is an ancestor of the right. This is a fast-forward relationship in history, not an instruction or approval to update either ref."
            case .leftDescends: return "The right tip is an ancestor of the left. The reverse direction is the fast-forward relationship."
            case .diverged: return "Both sides have unique commits and at least one best common ancestor. Merge results are not predicted."
            case .unrelated: return "The complete local ancestry graphs have no common ancestor. Nothing was fetched or merged."
            }
        }
    }

    struct Divergence: Identifiable, Sendable {
        let id = UUID()
        let left: Ref
        let right: Ref
        let leftOnlyCount: UInt64
        let rightOnlyCount: UInt64
        let leftOnly: [Commit]
        let rightOnly: [Commit]
        let mergeBases: [String]
        let relationship: GraphRelationship
        let captured: Date
        fileprivate let root: ProjectFolderScope
        fileprivate let metadata: ProjectGitMetadataIdentity

        var copySummary: String {
            var value = "Local pinned branch comparison\nLeft: " + left.id + " · " + left.oid + "\nRight: " + right.id + " · " + right.oid
            value += "\nRelationship: " + relationship.rawValue + "\nLeft-only commits: " + String(leftOnlyCount)
            value += "\nRight-only commits: " + String(rightOnlyCount) + "\nBest common ancestors: "
            value += mergeBases.isEmpty ? "none" : mergeBases.joined(separator: ", ")
            value += "\nRemote-tracking refs are locally stored snapshots, not live server state. Counts use commit identity, not patch equivalence.\n"
            return value
        }
    }

    /// All subprocess arguments are fixed templates containing only
    /// validated full hexadecimal object IDs. Ref names never enter argv;
    /// the bounded local ref inventory is re-read before and after analysis.
    func divergence(left: Ref, right: Ref) async throws -> Divergence {
        guard Self.validOID(left.oid), Self.validOID(right.oid), left.oid.utf8.count == right.oid.utf8.count else {
            throw ProjectProblem("Choose two exact locally displayed ref tips.")
        }
        try await verifyGraphRefs(left, right)
        let revision = left.oid + "..." + right.oid
        let baseResult = try await gitResult(["merge-base", "--all", left.oid, right.oid], expected: [0, 1], limit: 64 * 1024)
        let ids = try Self.graphIDs(baseResult.data, length: left.oid.utf8.count)
        guard (baseResult.status == 1 && ids.isEmpty || baseResult.status == 0 && !ids.isEmpty), ids.count <= Self.maxCommits else {
            throw ProjectProblem("Git returned an unsupported or inconsistent common-ancestor result.")
        }
        let bases = ids.sorted()
        let counts = try await git(["rev-list", "--left-right", "--count", revision, "--"], limit: 128)
        let (leftCount, rightCount) = try Self.graphCounts(counts)
        let relation: GraphRelationship
        if left.oid == right.oid, bases == [left.oid], leftCount == 0, rightCount == 0 { relation = .same }
        else if bases == [left.oid], leftCount == 0, rightCount > 0 { relation = .rightDescends }
        else if bases == [right.oid], leftCount > 0, rightCount == 0 { relation = .leftDescends }
        else if leftCount > 0, rightCount > 0, bases.isEmpty { relation = .unrelated }
        else if leftCount > 0, rightCount > 0, !bases.isEmpty, !bases.contains(left.oid), !bases.contains(right.oid) { relation = .diverged }
        else { throw ProjectProblem("The returned local graph counts and common ancestors disagree. Refresh the snapshot.") }
        let leftCommits = try await graphCommits(revision, left: true)
        let rightCommits = try await graphCommits(revision, left: false)
        let leftIDs = Set(leftCommits.map(\.id)), rightIDs = Set(rightCommits.map(\.id))
        guard leftCommits.count == Int(min(leftCount, UInt64(Self.maxCommits))),
              rightCommits.count == Int(min(rightCount, UInt64(Self.maxCommits))),
              leftIDs.count == leftCommits.count, rightIDs.count == rightCommits.count, leftIDs.isDisjoint(with: rightIDs),
              leftIDs.union(rightIDs).allSatisfy({ $0.utf8.count == left.oid.utf8.count }) else {
            throw ProjectProblem("The bounded side histories did not match the exact counts. Refresh the snapshot.")
        }
        try await verifyGraphRefs(left, right)
        return Divergence(left: left, right: right, leftOnlyCount: leftCount, rightOnlyCount: rightCount,
                          leftOnly: leftCommits, rightOnly: rightCommits, mergeBases: bases,
                          relationship: relation, captured: Date(), root: root, metadata: metadata)
    }

    /// Owner may inspect file differences from the immutable graph only while
    /// the originally selected ref identities are still current. A moved
    /// ref leaves the old graph a historical snapshot, not a live result.
    func revalidateDivergence(_ graph: Divergence) async throws {
        guard graph.root == root, graph.metadata == metadata else {
            throw ProjectProblem("This branch comparison belongs to a different local repository.")
        }
        try await verifyGraphRefs(graph.left, graph.right)
    }

    private func verifyGraphRefs(_ left: Ref, _ right: Ref) async throws {
        try Task.checkCancellation()
        try metadata.requireFullAncestry(root: root)
        let shallow = try await git(["rev-parse", "--is-shallow-repository"], limit: 32)
        guard shallow == Data("false\n".utf8) else {
            throw ProjectProblem("Complete local ancestry could not be confirmed. Nothing was fetched.")
        }
        let current = try await refs()
        func contains(_ selected: Ref) -> Bool {
            current.items.contains { $0.id.utf8.elementsEqual(selected.id.utf8) && $0.oid == selected.oid }
        }
        guard contains(left), contains(right) else {
            throw ProjectProblem("A selected ref tip moved or is no longer in the bounded local listing. Refresh refs and choose the new exact tips.")
        }
        try metadata.requireFullAncestry(root: root)
        try validateCurrent()
    }

    private func graphCommits(_ revision: String, left: Bool) async throws -> [Commit] {
        let data = try await git(["log", "--max-count=\(Self.maxCommits)", left ? "--left-only" : "--right-only",
                                  "--topo-order", "--no-patch", "--no-notes", "--no-decorate", "--no-show-signature",
                                  "--no-use-mailmap", "-z", "--format=%H%x00%P%x00%ct%x00%an%x00%s", revision, "--"], limit: 1 << 20)
        return try Self.parseCommits(data).items
    }

    private static func graphIDs(_ bytes: Data, length: Int) throws -> [String] {
        if bytes.isEmpty { return [] }
        guard bytes.last == 10, let text = String(data: bytes, encoding: .utf8) else {
            throw ProjectProblem("Git returned malformed local ancestry IDs.")
        }
        let ids = text.dropLast().split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard Set(ids).count == ids.count, ids.allSatisfy({ $0.utf8.count == length && validOID($0) }) else {
            throw ProjectProblem("Git returned malformed local ancestry IDs.")
        }
        return ids
    }

    private static func graphCounts(_ bytes: Data) throws -> (UInt64, UInt64) {
        guard bytes.last == 10, let text = String(data: bytes, encoding: .utf8) else {
            throw ProjectProblem("Git returned malformed local graph counts.")
        }
        let parts = text.dropLast().split(separator: "\t", omittingEmptySubsequences: false)
        guard parts.count == 2, parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }),
              let left = UInt64(parts[0]), let right = UInt64(parts[1]) else {
            throw ProjectProblem("Git returned malformed local graph counts.")
        }
        return (left, right)
    }
}
