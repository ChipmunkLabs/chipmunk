import ChipmunkCore
import CryptoKit
import Foundation

struct ProjectEntry: Identifiable, Sendable, Equatable {
    enum Change: String, Sendable {
        case modified = "Modified", added = "Added", deleted = "Deleted", untracked = "Untracked"
        case conflicted = "Conflict", staged = "Staged"
    }
    enum GitEligibility: Sendable, Equatable { case tracked, untracked }
    let id: String
    var base: String?
    var change: Change?
    var staged = false
    var missing = false
    var gitEligibility: GitEligibility?
    var name: String { (id as NSString).lastPathComponent }
}

struct ProjectIndex: Sendable {
    struct Match: Identifiable, Sendable {
        var entry: ProjectEntry
        var line: Int?
        var sample: String?
        var id: String { entry.id }
    }
    let root: ProjectFolderScope
    let snapshot = UUID()
    var branch: String?
    var entries: [ProjectEntry]
    var partial = false
    var issue: String?
    /// Distinguishes a fail-closed unsafe source scope from an otherwise
    /// valid partial index (e.g. nested repository exclusions).
    var sourceScopeBlocked = false
    var gitMetadata: ProjectGitMetadataIdentity?
    var gitRevision: Data?
    var gitRef: Data?
    var gitReviewIndex: ProjectGitIgnorePolicy.IndexStamp?
    var changes: [ProjectEntry] { entries.filter { $0.change != nil } }

    static func load(_ directory: ProjectFolderScope) async throws -> Self {
        switch try ProjectGitIgnorePolicy.scope(directory) {
        case .unavailable(let reason):
            return Self(root: directory, entries: [], partial: true, issue: reason, sourceScopeBlocked: true)
        case .plain:
            let files = try directory.list(excludingNestedRepositories: true)
            guard case .plain = try ProjectGitIgnorePolicy.scope(directory) else {
                return Self(root: directory, entries: [], partial: true,
                            issue: "Git ownership changed while indexing. Refresh the selected folder; no unfiltered files were indexed.",
                            sourceScopeBlocked: true)
            }
            let note = files.nestedRepositories > 0
                ? "Excluded \(files.nestedRepositories) nested Git repositories. Open each repository root to index its files with local ignore rules."
                : nil
            return Self(root: directory, entries: files.paths.map { ProjectEntry(id: $0) },
                        partial: files.partial || files.nestedRepositories > 0, issue: note)
        case .repository(let metadata):
            let files = try directory.list(excludingNestedRepositories: true)
            var index = Self(root: directory, entries: files.paths.map { ProjectEntry(id: $0) },
                             partial: files.partial || files.nestedRepositories > 0, gitMetadata: metadata)
            do {
                try await index.inspectGit()
                if files.nestedRepositories > 0 {
                    index.issue = "Excluded \(files.nestedRepositories) nested Git repositories. Open their own repository roots for source indexing."
                }
            } catch is CancellationError { throw CancellationError() }
            catch {
                // Never return the original filesystem listing when Git's
                // ignore-aware inventory or tracked metadata is unavailable.
                index.entries = []; index.branch = nil; index.partial = true; index.sourceScopeBlocked = true
                index.issue = (error as? ProjectProblem)?.errorDescription
                    ?? "Git-aware source indexing unavailable. Open a standard local repository root with Command Line Tools and a readable index. No unfiltered files were indexed."
            }
            return index
        }
    }

    /// Plumbing commands read trees and object IDs only. No checkout, staging,
    /// filters, external diff drivers, hooks, network fetch or working-tree edit.
    private func git(_ args: [String], expected: Set<Int32> = [0], limit: Int = 4_194_304) async throws -> Data {
        guard let metadata = gitMetadata else { throw ProjectProblem("Git-aware indexing is unavailable. Refresh the repository root.") }
        let before = try ProjectGitIgnorePolicy.indexStamp(root: root, metadata: metadata)
        let fixed = ["--no-pager", "--git-dir=.", "--work-tree=" + root.url.path, "-c", "core.fsmonitor=false",
                     "-c", "core.hooksPath=/dev/null", "-c", "core.untrackedCache=false", "-c", "core.excludesFile=/dev/null"]
        let result = try await ProjectProcess(executable: "/usr/bin/git", arguments: fixed + args, directory: root.url,
                                              git: true, timeout: 15, byteLimit: limit, projectScope: root,
                                              gitMetadataIdentity: metadata).run()
        guard expected.contains(result.status), try ProjectGitMetadataIdentity(root: root) == metadata,
              try ProjectGitIgnorePolicy.indexStamp(root: root, metadata: metadata) == before else {
            throw ProjectProblem("Git couldn’t safely read this revision. No unfiltered files were indexed.")
        }
        return result.data
    }

    private mutating func inspectGit() async throws {
        guard let metadata = gitMetadata else { throw ProjectProblem("Git metadata is missing.") }
        let initialIndex = try ProjectGitIgnorePolicy.indexStamp(root: root, metadata: metadata)
        let inventory = try await ProjectGitIgnorePolicy.inventory(root: root, metadata: metadata)
        let ref = try await git(["symbolic-ref", "--short", "-q", "HEAD"], expected: [0, 1])
        let rev = try await git(["rev-parse", "-q", "--verify", "HEAD"], expected: [0, 1])
        let name = String(decoding: ref, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        branch = name.isEmpty ? String(decoding: rev.prefix(8), as: UTF8.self) : name
        var head: [String: String] = [:], staged: [String: String] = [:], conflicts = Set<String>()
        var spellings: [String: Data] = [:], ambiguous = Set<String>()
        func checkSpelling(_ path: String) {
            let key = path.lowercased(), raw = Data(path.utf8)
            if let prior = spellings[key], prior != raw { ambiguous.insert(key) }
            else { spellings[key] = raw }
        }
        for entry in entries { checkSpelling(entry.id) }
        func read(_ data: Data, index: Bool) {
            for record in data.split(separator: 0) {
                guard let split = record.firstIndex(of: 9),
                      let path = ProjectFolderScope.exactUTF8(record[record.index(after: split)...]),
                      ProjectFolderScope.permitted(path) else { continue }
                checkSpelling(path)
                let meta = String(decoding: record[..<split], as: UTF8.self).split(separator: " ")
                guard meta.count == 3, ["100644", "100755"].contains(meta[0]) else { continue }
                let oid = String(meta[index ? 1 : 2])
                guard [40, 64].contains(oid.utf8.count), oid.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { continue }
                if index {
                    if meta[2] != "0" { conflicts.insert(path) }
                    staged[path] = oid
                } else { head[path] = oid }
            }
        }
        if !rev.isEmpty { read(try await git(["ls-tree", "-rz", "--full-tree", "HEAD"]), index: false) }
        read(try await git(["ls-files", "--full-name", "-z", "--stage", "--", ":/"]), index: true)
        let visible = Set(entries.map { Data($0.id.utf8) })
        let eligible = entries.map(\.id).filter(inventory.contains)
        let paths = Set(head.keys).union(staged.keys).union(eligible)
        partial = partial || inventory.partial || !ambiguous.isEmpty
        var total = 0, checked = [ProjectEntry]()
        for path in paths.sorted() {
            try Task.checkCancellation()
            guard checked.count < ProjectFolderScope.maxFiles else { partial = true; break }
            guard !ambiguous.contains(path.lowercased()),
                  try ProjectGitIgnorePolicy.permitsNestedBoundary(root: root, path: path) else { partial = true; continue }
            let committed = head[path], indexed = staged[path]
            var entry = ProjectEntry(id: path, base: committed, staged: committed != indexed)
            if inventory.isTracked(path) { entry.gitEligibility = .tracked }
            else if inventory.contains(path) { entry.gitEligibility = .untracked }
            else if visible.contains(Data(path.utf8)) {
                // A HEAD-only path can have a physical file after staged
                // removal. If it is now ignored, don't expose those bytes.
                partial = true; continue
            }
            if conflicts.contains(path) {
                entry.change = .conflicted
            } else if !visible.contains(Data(path.utf8)) {
                // A filtered or oversized file isn't a deletion.
                guard root.missing(path) else { partial = true; continue }
                entry.missing = true
                entry.change = .deleted
            } else if committed == nil {
                entry.change = indexed == nil ? .untracked : .added
            } else if total < 96 * 1024 * 1024, let file = try? root.read(path) {
                total += file.byteCount
                let oid = Self.blobID(file.text, sha256: committed?.count == 64)
                if oid != indexed { entry.change = .modified }
                else if entry.staged { entry.change = .staged }
            } else { partial = true }
            checked.append(entry)
        }
        let refreshed = try await ProjectGitIgnorePolicy.inventory(root: root, metadata: metadata)
        guard refreshed.paths == inventory.paths, refreshed.tracked == inventory.tracked,
              refreshed.partial == inventory.partial,
              try await git(["symbolic-ref", "--short", "-q", "HEAD"], expected: [0, 1]) == ref,
              try await git(["rev-parse", "-q", "--verify", "HEAD"], expected: [0, 1]) == rev,
              try ProjectGitIgnorePolicy.indexStamp(root: root, metadata: metadata) == initialIndex else {
            throw ProjectProblem("Git ignore or HEAD/index metadata changed during source indexing. Refresh the repository; no unfiltered files were indexed.")
        }
        entries = checked; gitRef = ref; gitRevision = rev; gitReviewIndex = initialIndex
    }

    /// Fresh source-eligibility fence for search/navigation and other code
    /// consumers holding an immutable index. Keep only the exact snapshot
    /// entries whose tracked/untracked and nested-repository policy is still
    /// valid. Unsupported or changed repo ownership fails closed.
    func currentEligibleEntries() async throws -> [ProjectEntry] {
        try await currentEligibleEntries(from: entries)
    }

    private func currentEligibleEntries(from candidates: [ProjectEntry]) async throws -> [ProjectEntry] {
        guard !sourceScopeBlocked else {
            throw ProjectProblem(issue ?? "This source scope is unavailable. Refresh or choose a supported repository root.")
        }
        let inventory: ProjectGitIgnorePolicy.Inventory?
        switch try ProjectGitIgnorePolicy.scope(root) {
        case .plain:
            guard gitMetadata == nil else { throw ProjectProblem("Git ownership changed. Refresh the selected folder.") }
            inventory = nil
        case .repository(let metadata):
            guard metadata == gitMetadata else { throw ProjectProblem("Git ownership changed. Refresh the selected folder.") }
            inventory = try await ProjectGitIgnorePolicy.inventory(root: root, metadata: metadata)
        case .unavailable(let reason):
            throw ProjectProblem(reason)
        }
        var eligible = [ProjectEntry]()
        for entry in candidates {
            try Task.checkCancellation()
            guard try ProjectGitIgnorePolicy.permitsNestedBoundary(root: root, path: entry.id) else { continue }
            if entry.missing {
                // Missing metadata is useful for Git changes but must never
                // turn into a readable source path after it reappears.
                guard root.missing(entry.id) else { continue }
            } else if let inventory {
                switch entry.gitEligibility {
                case .tracked?:
                    guard inventory.isTracked(entry.id) else { continue }
                case .untracked?:
                    guard inventory.contains(entry.id), !inventory.isTracked(entry.id) else { continue }
                case nil:
                    // Production repo indexes always record eligibility.
                    continue
                }
            }
            eligible.append(entry)
        }
        return eligible
    }

    func validateCurrentEligibility(_ selection: [ProjectEntry]) async throws {
        var exact: [Data: ProjectEntry] = [:]
        for entry in entries {
            let key = Data(entry.id.utf8)
            guard exact.updateValue(entry, forKey: key) == nil else {
                throw ProjectProblem("The source index contains duplicate entries. Refresh the selected folder.")
            }
        }
        guard selection.allSatisfy({ exact[Data($0.id.utf8)] == $0 }) else {
            throw ProjectProblem("The selected source index entries changed. Refresh the selected folder.")
        }
        let eligible = try await currentEligibleEntries(from: selection)
        guard eligible.count == selection.count else {
            throw ProjectProblem("A selected path is now ignored, crossed a nested Git boundary, or changed tracked/untracked status. Refresh the selected folder.")
        }
    }

    /// Review an owner-selected absent path against the same local Git
    /// source boundary used by index navigation. No source bytes are read.
    func reviewNewDestination(_ path: String) async throws -> ProjectGitIgnorePolicy.NewDestinationReceipt {
        guard !sourceScopeBlocked else { throw ProjectProblem(issue ?? "This source scope is unavailable. Refresh or choose a supported repository root.") }
        return try await ProjectGitIgnorePolicy.reviewNewDestination(root: root, path: path, expectedMetadata: gitMetadata)
    }

    // Match the object format of the repository for byte comparisons.
    static func blobID(_ text: String, sha256: Bool) -> String {
        var bytes = Data("blob \(text.utf8.count)\u{0}".utf8)
        bytes.append(contentsOf: text.utf8)
        let result = sha256 ? Data(SHA256.hash(data: bytes)) : Data(Insecure.SHA1.hash(data: bytes))
        return result.map { String(format: "%02x", $0) }.joined()
    }

    /// The legacy Changes sidebar is a snapshot comparison, not permission
    /// to show an old HEAD object as the current base after Git has changed.
    /// Source-selection eligibility remains independent of this review-only
    /// metadata fence.
    private func validateReviewMetadata() async throws {
        guard let metadata = gitMetadata else { return }
        guard let expectedIndex = gitReviewIndex, let revision = gitRevision, let ref = gitRef,
              try ProjectGitIgnorePolicy.indexStamp(root: root, metadata: metadata) == expectedIndex,
              try await git(["symbolic-ref", "--short", "-q", "HEAD"], expected: [0, 1]) == ref,
              try await git(["rev-parse", "-q", "--verify", "HEAD"], expected: [0, 1]) == revision,
              try ProjectGitIgnorePolicy.indexStamp(root: root, metadata: metadata) == expectedIndex else {
            throw ProjectProblem("HEAD or the Git index changed since this source-index comparison. Refresh before reviewing.")
        }
    }

    func difference(for entry: ProjectEntry, current: ProjectFile?) async throws -> ReviewPatch? {
        guard entry.change != nil, entries.contains(entry),
              entry.missing ? current == nil : current?.id == entry.id else { return nil }
        func validateWorkingBytes() throws {
            if let current {
                guard try root.read(entry.id).sameVersion(as: current) else {
                    throw ProjectProblem("The selected working file changed. Refresh before reviewing.")
                }
            } else if !root.missing(entry.id) {
                throw ProjectProblem("The missing working file reappeared. Refresh before reviewing.")
            }
        }
        try await validateCurrentEligibility([entry])
        try await validateReviewMetadata()
        try validateWorkingBytes()
        var original = ""
        if let oid = entry.base {
            let data = try await git(["cat-file", "blob", oid], limit: ProjectFolderScope.maxBytes)
            guard let text = ProjectFolderScope.text(data) else { throw ProjectProblem("Unable to preview this revision as text.") }
            original = text
        }
        let modified = current?.text ?? ""
        let patch = original.utf8.elementsEqual(modified.utf8) ? nil : try ReviewPatch.compare(original, modified, name: entry.id)
        try await validateReviewMetadata()
        try await validateCurrentEligibility([entry])
        try validateWorkingBytes()
        return patch
    }

    func search(_ query: String, inside: Bool, changedOnly: Bool) async throws -> ([Match], Bool) {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        // Typing into the metadata-only file filter never reads content or
        // launches Git. Actual selected source opens and explicit text search
        // use the fresh eligibility fence.
        let eligible = inside ? try await currentEligibleEntries() : entries
        var hits = [Match](), bytes = 0
        for item in eligible where !changedOnly || item.change != nil {
            try Task.checkCancellation()
            if term.isEmpty || item.id.localizedStandardContains(term) { hits.append(Match(entry: item)); continue }
            guard inside, !item.missing, let file = try? root.read(item.id) else { continue }
            bytes += file.byteCount
            if bytes > 64 * 1024 * 1024 || hits.count >= 500 {
                if inside { try await validateCurrentEligibility(hits.map(\.entry)) }
                return (hits, true)
            }
            if let range = file.text.localizedStandardRange(of: term) {
                let before = file.text[..<range.lowerBound]
                let number = 1 + before.lazy.filter(\.isNewline).count
                let start = before.suffix(40).lastIndex(where: \.isNewline).map { file.text.index(after: $0) } ?? before.suffix(40).startIndex
                let sample = file.text[start...].prefix(140).prefix(while: { !$0.isNewline })
                hits.append(Match(entry: item, line: number, sample: String(sample)))
            }
        }
        if inside { try await validateCurrentEligibility(hits.map(\.entry)) }
        return (hits, false)
    }
}
