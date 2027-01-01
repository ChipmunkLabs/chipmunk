import Darwin
import CryptoKit
import Foundation

/// The coding index and opt-in Git candidate view use one local ignore
/// policy. No fallback from an unsupported or unreadable repository to an
/// unfiltered filesystem scan. Global/system/user exclude files are not
/// consulted; project .gitignore and pinned local info/exclude are used.
enum ProjectGitIgnorePolicy {
    enum Scope {
        case plain
        case repository(ProjectGitMetadataIdentity)
        case unavailable(String)
    }
    struct Inventory {
        /// Raw UTF-8 identity avoids Swift canonical-equivalence widening.
        let paths: Set<Data>
        let tracked: Set<Data>
        let partial: Bool
        func contains(_ path: String) -> Bool { paths.contains(Data(path.utf8)) }
        func isTracked(_ path: String) -> Bool { tracked.contains(Data(path.utf8)) }
    }
    private static let maxOutput = 4 * 1024 * 1024
    private static let maxRules = 1024 * 1024
    private static var invalid: ProjectProblem {
        ProjectProblem("Local Git ignore eligibility could not be safely established. No unfiltered files were indexed; refresh or open a standard repository root.")
    }

    /// Check markers by descriptor rather than discovery commands that might
    /// honor an untrusted gitfile outside the owner-selected folder. Never
    /// read an ancestor's Git metadata or disclose its absolute path.
    static func scope(_ root: ProjectFolderScope) throws -> Scope {
        var fd = try root.openRoot()
        defer { close(fd) }
        for depth in 0..<128 {
            try Task.checkCancellation()
            var marker = stat()
            if fstatat(fd, ".git", &marker, AT_SYMLINK_NOFOLLOW) == 0 {
                guard depth == 0 else {
                    return .unavailable("This folder is inside a Git repository. Open its repository root for consistent ignore-aware indexing; no unfiltered files were indexed.")
                }
                guard marker.st_mode & S_IFMT == S_IFDIR,
                      let metadata = try? ProjectGitMetadataIdentity(root: root) else {
                    return .unavailable("This Git layout is unsupported (linked worktree, gitfile or unsafe metadata). Open a standard repository root; no unfiltered files were indexed.")
                }
                return .repository(metadata)
            }
            guard errno == ENOENT else { return .unavailable("Git ownership could not be safely checked. No unfiltered files were indexed.") }
            var current = stat(), parent = stat()
            guard fstat(fd, &current) == 0 else { throw invalid }
            let next = openat(fd, "..", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard next >= 0 else { return .unavailable("Git repository boundaries could not be safely checked. No unfiltered files were indexed.") }
            guard fstat(next, &parent) == 0 else { close(next); throw invalid }
            if current.st_dev == parent.st_dev && current.st_ino == parent.st_ino {
                close(next)
                let check = try root.openRoot(); close(check)
                return .plain
            }
            close(fd); fd = next
        }
        return .unavailable("The Git repository boundary exceeds the supported ancestor scan. No unfiltered files were indexed.")
    }

    /// Refuse a path crossing a nested repository boundary even when a
    /// previous index snapshot predated the nested .git marker. A missing
    /// parent is safe to classify as absent; unreadable or linked is not.
    static func permitsNestedBoundary(root: ProjectFolderScope, path: String) throws -> Bool {
        guard ProjectFolderScope.permitted(path) else { return false }
        var fd = try root.openRoot(); defer { close(fd) }
        var original = stat()
        guard fstat(fd, &original) == 0 else { return false }
        for component in ProjectFolderScope.rawPathParts(path).dropLast() {
            try Task.checkCancellation()
            let next = openat(fd, String(component), O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            if next < 0 { return errno == ENOENT }
            var info = stat(), marker = stat()
            guard fstat(next, &info) == 0, info.st_dev == original.st_dev else { close(next); return false }
            if fstatat(next, ".git", &marker, AT_SYMLINK_NOFOLLOW) == 0 { close(next); return false }
            guard errno == ENOENT else { close(next); return false }
            close(fd); fd = next
        }
        return true
    }

    /// Git's own exclude grammar (nested rules, negation, wildcard and
    /// anchored patterns), restricted to the selected repository. No
    /// filters, hooks, working-tree writes, index refresh, fetch or shell.
    /// A fixed root pathspec is necessary because the process's physical
    /// working directory is the pinned .git directory.
    static func inventory(root: ProjectFolderScope, metadata: ProjectGitMetadataIdentity) async throws -> Inventory {
        let before = try localExcludeStamp(root: root, metadata: metadata)
        let indexBefore = try indexStamp(root: root, metadata: metadata)
        let fixed = ["--no-pager", "--git-dir=.", "--work-tree=" + root.url.path, "-c", "core.fsmonitor=false",
                     "-c", "core.hooksPath=/dev/null", "-c", "core.untrackedCache=false",
                     "-c", "core.excludesFile=/dev/null", "-c", "color.ui=false"]
        // The two membership inventories distinguish an index-tracked path
        // from an eligible untracked path; a stale tracked/untracked state
        // never silently widens the source selection.
        func run(_ args: [String]) async throws -> Data {
            let result = try await ProjectProcess(executable: "/usr/bin/git",
                arguments: fixed + ["ls-files", "--full-name", "-z"] + args + ["--", ":/"],
                directory: root.url, git: true, timeout: 15, byteLimit: maxOutput,
                projectScope: root, gitMetadataIdentity: metadata).run()
            guard result.status == 0 else { throw invalid }
            return result.data
        }
        let split = try await ProjectProcess(executable: "/usr/bin/git", arguments: fixed + ["rev-parse", "--shared-index-path"],
            directory: root.url, git: true, timeout: 15, byteLimit: 4_096,
            projectScope: root, gitMetadataIdentity: metadata).run()
        guard split.status == 0, split.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ProjectProblem("Git-aware indexing supports standard local indexes, not split indexes. No unfiltered files were indexed.")
        }
        let untracked = try parse(try await run(["--others", "--exclude-standard"]))
        let tracked = try parse(try await run(["--cached"]), allowDuplicates: true)
        guard untracked.paths.isDisjoint(with: tracked.paths),
              try localExcludeStamp(root: root, metadata: metadata) == before,
              try indexStamp(root: root, metadata: metadata) == indexBefore,
              try ProjectGitMetadataIdentity(root: root) == metadata else { throw invalid }
        return Inventory(paths: untracked.paths, tracked: tracked.paths, partial: untracked.partial || tracked.partial)
    }

    static func parse(_ data: Data, allowDuplicates: Bool = false) throws -> Inventory {
        guard data.count <= maxOutput, data.isEmpty || data.last == 0 else { throw invalid }
        if data.isEmpty { return Inventory(paths: [], tracked: [], partial: false) }
        let records = data.dropLast().split(separator: 0, omittingEmptySubsequences: false)
        guard records.count <= ProjectFolderScope.maxFiles else { throw invalid }
        var paths = Set<Data>(), seen = Set<Data>(), partial = false
        for record in records {
            try Task.checkCancellation()
            let raw = Data(record)
            guard !raw.isEmpty else { throw invalid }
            if !seen.insert(raw).inserted {
                guard allowDuplicates else { throw invalid }
                continue
            }
            guard let path = ProjectFolderScope.exactUTF8(raw) else { partial = true; continue }
            // Git summarizes embedded repositories as directory/ records;
            // this boundary is not an editable file or a recursive candidate.
            if path.hasSuffix("/") { partial = true; continue }
            guard ProjectFolderScope.permitted(path) else { continue }
            paths.insert(raw)
        }
        return Inventory(paths: paths, tracked: [], partial: partial)
    }

    /// Exact local exclude metadata must stay regular, singly linked,
    /// bounded and pinned during the command. Git does not follow symlinks
    /// for worktree .gitignore rules; external excludes are overridden.
    struct RuleStamp: Equatable, Sendable {
        let device: dev_t, inode: ino_t, size: off_t, mode: mode_t
        let modifiedSeconds: Int, modifiedNanos: Int, changedSeconds: Int, changedNanos: Int
        init(_ info: stat) {
            device = info.st_dev; inode = info.st_ino; size = info.st_size; mode = info.st_mode
            modifiedSeconds = info.st_mtimespec.tv_sec; modifiedNanos = info.st_mtimespec.tv_nsec
            changedSeconds = info.st_ctimespec.tv_sec; changedNanos = info.st_ctimespec.tv_nsec
        }
    }

    struct IndexStamp: Equatable, Sendable {
        let main: RuleStamp?
        let shared: [String: RuleStamp]
    }

    /// Git's plumbing must never open a linked/unbounded local index or a
    /// linked split-index base. A standard absent index is allowed for an
    /// unborn repo. Check the pinned metadata before and after commands.
    static func indexStamp(root: ProjectFolderScope, metadata: ProjectGitMetadataIdentity) throws -> IndexStamp {
        let rootFD = try root.openRoot(); defer { close(rootFD) }
        let gitFD = try metadata.open(in: rootFD); defer { close(gitFD) }
        func check(_ name: String, required: Bool) throws -> RuleStamp? {
            let fd = openat(gitFD, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            if fd < 0 {
                guard !required && errno == ENOENT else {
                    throw ProjectProblem("The local Git index or shared index is linked, missing or unreadable. No unfiltered files were indexed.")
                }
                return nil
            }
            defer { close(fd) }
            var info = stat(), named = stat()
            guard fstat(fd, &info) == 0, info.st_dev == metadata.device, info.st_mode & S_IFMT == S_IFREG,
                  info.st_nlink == 1, (0...16 * 1024 * 1024).contains(info.st_size),
                  fstatat(gitFD, name, &named, AT_SYMLINK_NOFOLLOW) == 0, named.st_nlink == 1,
                  RuleStamp(info) == RuleStamp(named) else {
                throw ProjectProblem("The local Git index or shared index is linked, oversized or unsafe. No unfiltered files were indexed.")
            }
            return RuleStamp(info)
        }
        let main = try check("index", required: false)
        let duplicate = dup(gitFD)
        guard duplicate >= 0 else { throw invalid }
        guard let directory = fdopendir(duplicate) else { close(duplicate); throw invalid }
        defer { closedir(directory) }
        var shared: [String: RuleStamp] = [:], seen = 0
        while true {
            try Task.checkCancellation()
            errno = 0
            guard let entry = readdir(directory) else { if errno != 0 { throw invalid }; break }
            seen += 1
            guard seen <= 4_096 else { throw invalid }
            let count = Int(entry.pointee.d_namlen)
            guard let name = withUnsafeBytes(of: entry.pointee.d_name, { ProjectFolderScope.exactUTF8($0.prefix(count)) }),
                  name.hasPrefix("sharedindex.") else { continue }
            let oid = String(name.dropFirst("sharedindex.".count))
            guard ProjectGitHistory.validOID(oid), shared.count < 128,
                  let file = try check(name, required: true) else { throw invalid }
            shared[name] = file
        }
        guard try ProjectGitMetadataIdentity(root: root) == metadata else { throw invalid }
        return IndexStamp(main: main, shared: shared)
    }

    private static func localExcludeStamp(root: ProjectFolderScope, metadata: ProjectGitMetadataIdentity) throws -> [RuleStamp] {
        let rootFD = try root.openRoot(); defer { close(rootFD) }
        let gitFD = try metadata.open(in: rootFD); defer { close(gitFD) }
        let infoFD = openat(gitFD, "info", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if infoFD < 0 {
            guard errno == ENOENT else { throw invalid }
            return []
        }
        defer { close(infoFD) }
        var info = stat(), named = stat()
        guard fstat(infoFD, &info) == 0, info.st_dev == metadata.device,
              fstatat(gitFD, "info", &named, AT_SYMLINK_NOFOLLOW) == 0, RuleStamp(info) == RuleStamp(named) else { throw invalid }
        var stamps = [RuleStamp(info)]
        let excludeFD = openat(infoFD, "exclude", O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if excludeFD < 0 {
            guard errno == ENOENT else { throw invalid }
            return stamps
        }
        defer { close(excludeFD) }
        var exclude = stat()
        guard fstat(excludeFD, &exclude) == 0, exclude.st_dev == metadata.device,
              exclude.st_mode & S_IFMT == S_IFREG, exclude.st_nlink == 1,
              (0...Int64(maxRules)).contains(exclude.st_size),
              fstatat(infoFD, "exclude", &named, AT_SYMLINK_NOFOLLOW) == 0, named.st_nlink == 1,
              RuleStamp(exclude) == RuleStamp(named) else { throw invalid }
        stamps.append(RuleStamp(exclude))
        return stamps
    }
    /// Exact owner-selected absent path; no synthesized model path or
    /// project-root widening. The token keeps the approved local rule and
    /// parent identities, not raw ignore file contents.
    struct NewDestinationReceipt: Equatable, Sendable {
        fileprivate let root: ProjectFolderScope
        fileprivate let path: Data
        fileprivate let metadata: ProjectGitMetadataIdentity?
        fileprivate let parents: [DestinationDirectory]
        fileprivate let rules: [DestinationRule?]
        fileprivate let infoDirectory: DestinationDirectory?
        fileprivate let infoExclude: DestinationRule?
        fileprivate let index: IndexStamp?
        fileprivate let localConfig: DestinationRule?

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.root.identity == rhs.root.identity && lhs.path == rhs.path && lhs.metadata == rhs.metadata &&
                lhs.parents == rhs.parents && lhs.rules == rhs.rules && lhs.infoDirectory == rhs.infoDirectory &&
                lhs.infoExclude == rhs.infoExclude && lhs.index == rhs.index && lhs.localConfig == rhs.localConfig
        }

        func validateBeforePublication(root: ProjectFolderScope, path: String) throws {
            try validate(root: root, path: path, requireAbsent: true)
        }
        func validateAfterPublication(root: ProjectFolderScope, path: String) throws {
            try validate(root: root, path: path, requireAbsent: false)
        }
        private func validate(root: ProjectFolderScope, path: String, requireAbsent: Bool) throws {
            guard root.identity == self.root.identity, Data(path.utf8) == self.path,
                  try ProjectGitIgnorePolicy.captureDestination(root: root, path: path, requireAbsent: requireAbsent) == self else {
                throw ProjectProblem("The reviewed new-file destination, Git ownership, local ignore rules or index changed. Review the destination again.")
            }
        }
    }
    fileprivate struct DestinationDirectory: Equatable, Sendable {
        let device: dev_t, inode: ino_t
        init(_ info: stat) { device = info.st_dev; inode = info.st_ino }
    }
    fileprivate struct DestinationRule: Equatable, Sendable {
        let stamp: RuleStamp
        let digest: Data
    }
    private static var destinationInvalid: ProjectProblem {
        ProjectProblem("The new-file destination is not an absent eligible path under the selected project, crossed a nested repository, or its local Git ignore metadata could not be safely checked.")
    }

    private static func destinationRule(_ fd: Int32, _ name: String, device: dev_t, absolute: String, validate: ((Data) throws -> Void)? = nil) throws -> DestinationRule? {
        let opened = openat(fd, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if opened < 0 {
            var missing = stat()
            guard errno == ENOENT, fstatat(fd, name, &missing, AT_SYMLINK_NOFOLLOW) != 0, errno == ENOENT else { throw destinationInvalid }
            return nil
        }
        let handle = FileHandle(fileDescriptor: opened, closeOnDealloc: true)
        defer { try? handle.close() }
        var first = stat(), named = stat(), last = stat()
        guard ProjectFolderScope.descriptorMatchesPath(opened, absolute: absolute),
              fstat(opened, &first) == 0, first.st_dev == device, first.st_mode & S_IFMT == S_IFREG,
              first.st_nlink == 1, (0...Int64(maxRules)).contains(first.st_size),
              fstatat(fd, name, &named, AT_SYMLINK_NOFOLLOW) == 0, named.st_nlink == 1, RuleStamp(named) == RuleStamp(first) else { throw destinationInvalid }
        let data = try handle.read(upToCount: Int(first.st_size) + 1) ?? Data()
        guard data.count == first.st_size, ProjectFolderScope.descriptorMatchesPath(opened, absolute: absolute),
              fstat(opened, &last) == 0,
              RuleStamp(last) == RuleStamp(first), fstatat(fd, name, &named, AT_SYMLINK_NOFOLLOW) == 0,
              RuleStamp(named) == RuleStamp(first) else { throw destinationInvalid }
        try validate?(data)
        return DestinationRule(stamp: RuleStamp(first), digest: Data(SHA256.hash(data: data)))
    }

    private static func validateDestinationConfig(_ bytes: Data) throws {
        guard bytes.count <= (256 * 1024), !bytes.contains(0), ProjectFolderScope.exactUTF8(bytes) != nil else { throw destinationInvalid }
        // Split raw line boundaries, not Swift Characters (CRLF is one
        // grapheme cluster and a String LF split can miss a section).
        for (index, line) in bytes.split(omittingEmptySubsequences: false, whereSeparator: { $0 == 10 || $0 == 13 }).enumerated() {
            guard let decoded = ProjectFolderScope.exactUTF8(line) else { throw destinationInvalid }
            var value = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
            if index == 0, value.hasPrefix("\u{FEFF}") { value = String(value.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines) }
            guard value.hasPrefix("[") else { continue }
            let rest = value.dropFirst().trimmingCharacters(in: .whitespacesAndNewlines)
            let section = rest.prefix { ch in
                ch.isASCII && (ch.isLetter || ch.isNumber || ch == "-" || ch == ".")
            }.lowercased()
            let base = section.split(separator: ".", maxSplits: 1).first.map(String.init) ?? section
            if base == "include" || base == "includeif" { throw ProjectProblem("The local Git configuration uses an external or conditional include. Review this destination in a standard local repository instead.") }
        }
    }

    private static func captureDestination(root: ProjectFolderScope, path: String, requireAbsent: Bool) throws -> NewDestinationReceipt {
        guard ProjectFolderScope.permitted(path), let leaf = ProjectFolderScope.rawPathParts(path).last else { throw destinationInvalid }
        let metadata: ProjectGitMetadataIdentity?
        switch try scope(root) {
        case .plain: metadata = nil
        case .repository(let git): metadata = git
        case .unavailable(let reason): throw ProjectProblem(reason)
        }
        var fd = try root.openRoot(); defer { close(fd) }
        var rootInfo = stat(); guard fstat(fd, &rootInfo) == 0 else { throw destinationInvalid }
        var parents: [DestinationDirectory] = [], rules: [DestinationRule?] = []
        let components = Array(ProjectFolderScope.rawPathParts(path).dropLast())
        for depth in 0...components.count {
            try Task.checkCancellation()
            var current = stat(), marker = stat()
            let absolute = depth == 0 ? root.url.path : root.absoluteSourcePath(components.prefix(depth).joined(separator: "/"))
            guard ProjectFolderScope.descriptorMatchesPath(fd, absolute: absolute),
                  fstat(fd, &current) == 0, current.st_dev == rootInfo.st_dev, current.st_mode & S_IFMT == S_IFDIR else { throw destinationInvalid }
            let hasGit = fstatat(fd, ".git", &marker, AT_SYMLINK_NOFOLLOW) == 0
            if depth == 0, let metadata {
                guard hasGit, marker.st_mode & S_IFMT == S_IFDIR,
                      marker.st_dev == metadata.device, marker.st_ino == metadata.inode else { throw destinationInvalid }
            } else { guard !hasGit, errno == ENOENT else { throw destinationInvalid } }
            parents.append(DestinationDirectory(current))
            if metadata != nil { rules.append(try destinationRule(fd, ".gitignore", device: rootInfo.st_dev, absolute: absolute + "/.gitignore")) }
            if depth < components.count {
                let next = openat(fd, components[depth], O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard next >= 0 else { throw destinationInvalid }
                var child = stat(), named = stat()
                guard fstat(next, &child) == 0, child.st_dev == rootInfo.st_dev,
                      fstatat(fd, components[depth], &named, AT_SYMLINK_NOFOLLOW) == 0,
                      DestinationDirectory(child) == DestinationDirectory(named), named.st_mode & S_IFMT == S_IFDIR else { close(next); throw destinationInvalid }
                close(fd); fd = next
            }
        }
        var target = stat()
        if requireAbsent {
            guard fstatat(fd, String(leaf), &target, AT_SYMLINK_NOFOLLOW) != 0, errno == ENOENT else { throw destinationInvalid }
        } else {
            // ProjectNewFilePlan independently verifies the exact published
            // inode and bytes. Eligibility only checks the selected route.
            let opened = openat(fd, String(leaf), O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard opened >= 0 else { throw destinationInvalid }; defer { close(opened) }
            var actual = stat()
            guard fstatat(fd, String(leaf), &target, AT_SYMLINK_NOFOLLOW) == 0,
                  target.st_mode & S_IFMT == S_IFREG, target.st_nlink == 1,
                  fstat(opened, &actual) == 0, RuleStamp(actual) == RuleStamp(target),
                  ProjectFolderScope.descriptorMatchesPath(opened, absolute: root.absoluteSourcePath(path)) else { throw destinationInvalid }
        }
        var infoIdentity: DestinationDirectory?, infoExclude: DestinationRule?, index: IndexStamp?, localConfig: DestinationRule?
        if let metadata {
            let rootFD = try root.openRoot(); defer { close(rootFD) }
            let gitFD = try metadata.open(in: rootFD); defer { close(gitFD) }
            var worktreeConfig = stat()
            guard fstatat(gitFD, "config.worktree", &worktreeConfig, AT_SYMLINK_NOFOLLOW) != 0, errno == ENOENT else {
                throw ProjectProblem("Per-worktree Git configuration is unsupported for this reviewed new-file destination.")
            }
            localConfig = try destinationRule(gitFD, "config", device: metadata.device,
                absolute: root.url.path + "/.git/config", validate: validateDestinationConfig)
            let infoFD = openat(gitFD, "info", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            if infoFD >= 0 {
                defer { close(infoFD) }
                var info = stat(), named = stat()
                guard fstat(infoFD, &info) == 0, info.st_dev == metadata.device,
                      fstatat(gitFD, "info", &named, AT_SYMLINK_NOFOLLOW) == 0,
                      DestinationDirectory(info) == DestinationDirectory(named), named.st_mode & S_IFMT == S_IFDIR else { throw destinationInvalid }
                infoIdentity = DestinationDirectory(info)
                infoExclude = try destinationRule(infoFD, "exclude", device: metadata.device, absolute: root.url.path + "/.git/info/exclude")
            } else { guard errno == ENOENT else { throw destinationInvalid } }
            index = try indexStamp(root: root, metadata: metadata)
        }
        // A plain root may have acquired an ancestor repository while its
        // destination parents were examined. Recheck root ownership before
        // returning this captured route.
        switch try scope(root) {
        case .plain: guard metadata == nil else { throw destinationInvalid }
        case .repository(let current): guard metadata == current else { throw destinationInvalid }
        case .unavailable: throw destinationInvalid
        }
        return NewDestinationReceipt(root: root, path: Data(path.utf8), metadata: metadata,
                                     parents: parents, rules: rules, infoDirectory: infoIdentity, infoExclude: infoExclude, index: index, localConfig: localConfig)
    }

    static func reviewNewDestination(root: ProjectFolderScope, path: String,
                                     expectedMetadata: ProjectGitMetadataIdentity?) async throws -> NewDestinationReceipt {
        let before = try captureDestination(root: root, path: path, requireAbsent: true)
        guard before.metadata == expectedMetadata else { throw ProjectProblem("Git ownership changed. Refresh the selected project before reviewing a new destination.") }
        if let metadata = before.metadata {
            let inventory = try await inventory(root: root, metadata: metadata)
            // An absent but tracked path is a deleted source, not an
            // untracked new-file capability; reject case/normalization aliases
            // conservatively even on a case-sensitive volume.
            let folded = path.lowercased()
            guard !inventory.tracked.contains(where: { bytes in
                ProjectFolderScope.exactUTF8(bytes)?.lowercased() == folded
            }) else { throw ProjectProblem("The destination is already tracked by Git (possibly a missing file). Use the reviewed Git recovery workflow instead.") }
            let fixed = ["--no-pager", "--git-dir=.", "--work-tree=" + root.url.path,
                         "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null", "-c", "core.untrackedCache=false", "-c", "core.excludesFile=/dev/null"]
            // ProjectProcess's working directory is pinned .git. Relative
            // path arguments here would classify nested .gitignore rules
            // incorrectly. Use the exact absolute path derived by this
            // selected root plus a permitted owner-chosen relative path.
            let literal = root.url.path + "/" + path
            let check = try await ProjectProcess(executable: "/usr/bin/git", arguments: fixed + ["check-ignore", "--no-index", "--", literal],
                directory: root.url, git: true, timeout: 15, byteLimit: 8_192, projectScope: root, gitMetadataIdentity: metadata).run()
            if check.status == 0 { throw ProjectProblem("Git ignores the selected new-file destination. Choose an eligible source path; no file was created.") }
            guard check.status == 1, check.data.isEmpty else { throw destinationInvalid }
        }
        try before.validateBeforePublication(root: root, path: path)
        return before
    }

}
