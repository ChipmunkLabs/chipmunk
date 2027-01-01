import Foundation
import Darwin

struct ProjectEdit {
    let file: ProjectFile
    let replacement: String
    let patch: ReviewPatch

    init(file: ProjectFile, replacement: String) throws {
        try self.init(file: file, replacement: replacement, preserveUniformCRLF: true)
    }

    /// Recovery is an exact-byte authority, not a fresh editor normalization.
    init(file: ProjectFile, exactReplacement: String) throws {
        try self.init(file: file, replacement: exactReplacement, preserveUniformCRLF: false)
    }

    private init(file: ProjectFile, replacement: String, preserveUniformCRLF: Bool) throws {
        guard ProjectFolderScope.text(Data(replacement.utf8)) != nil else {
            throw ProjectProblem("Use UTF-8 text up to 256 KB, with no private keys.")
        }
        self.file = file
        // Don't silently change newline style when the editor normalizes CRLF.
        let withoutCRLF = file.text.replacingOccurrences(of: "\r\n", with: "")
        let windows = file.text.contains("\r\n") && !withoutCRLF.contains("\n") && !withoutCRLF.contains("\r")
        let normalized = preserveUniformCRLF && windows ? replacement.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\n", with: "\r\n") : replacement
        // Conversion to the original CRLF style can grow a reviewed
        // candidate beyond the file reader's byte boundary. Validate the
        // exact bytes that will actually be previewed and written.
        guard ProjectFolderScope.text(Data(normalized.utf8)) != nil else {
            throw ProjectProblem("The replacement exceeds 256 KB after preserving the original newline style.")
        }
        self.replacement = normalized
        patch = try ReviewPatch.compare(file.text, normalized, name: file.id)
    }
}

/// Narrow transaction seams used solely by disposable source-edit fixtures.
/// Production callers use the default path without callbacks.
enum ProjectEditCheckpoint {
    case beforeSwap, afterSwap, beforeCleanup
}
enum ProjectEditSyncPoint {
    case swapped, rolledBack, cleanedUp
}

/// Distinguish uncertainty after a filesystem exchange from a safe refusal.
/// Keep “sibling” in the message for existing batch recovery callers.
enum ProjectEditTransactionError: LocalizedError {
    case needsInspection(path: String, sibling: String, detail: String)
    var errorDescription: String? {
        switch self {
        case .needsInspection(let path, let sibling, let detail):
            return "Source edit needs inspection. Inspect \(path) and its sibling \(sibling) in the originally opened folder (if present) before retrying. \(detail)"
        }
    }
}

private struct ProjectEditNode: Equatable {
    let device: dev_t
    let inode: ino_t
    let owner: uid_t
    let group: gid_t
    let mode: mode_t
    let flags: UInt32
    init(_ info: stat) {
        device = info.st_dev; inode = info.st_ino; owner = info.st_uid; group = info.st_gid
        mode = info.st_mode; flags = info.st_flags
    }

    static func regular(_ info: stat) -> Bool {
        info.st_mode & S_IFMT == S_IFREG && info.st_nlink == 1 &&
        info.st_uid == geteuid() && info.st_flags & UInt32(UF_IMMUTABLE | UF_APPEND | SF_IMMUTABLE | SF_APPEND) == 0
    }

    func sameIdentity(_ info: stat) -> Bool {
        info.st_dev == device && info.st_ino == inode && info.st_uid == owner && Self.regular(info)
    }
}

extension ProjectFolderScope {
    /// Swap two regular single-link source files only within the pinned
    /// selected parent. Keep both descriptors and advisory locks until
    /// exact bytes and namespace entries have been verified. If a competing
    /// actor changes a displaced or replacement inode, do not blindly swap
    /// it back or delete it; retain the sibling and report needsInspection.
    func replace(_ edit: ProjectEdit,
                 checkpoint: ((ProjectEditCheckpoint, String) throws -> Void)? = nil,
                 synchronizeParent: ((ProjectEditSyncPoint, Int32) -> Bool)? = nil,
                 retainCandidateDescriptorForTest: ((Int32) throws -> Void)? = nil) throws -> ProjectFile {
        let expected = edit.file, replacement = Data(edit.replacement.utf8)
        let stale = ProjectProblem("The file changed after preview. Refresh and review the new version.")
        return try withParent(expected.id) { parent, name in
            try Task.checkCancellation()
            var parentInfo = stat()
            guard fstat(parent, &parentInfo) == 0 else { throw stale }
            func parentStillSelected() -> Bool {
                (try? withParent(expected.id) { live, liveName in
                    var info = stat()
                    return liveName.utf8.elementsEqual(name.utf8) && fstat(live, &info) == 0
                        && info.st_dev == parentInfo.st_dev && info.st_ino == parentInfo.st_ino
                }) == true
            }
            func sync(_ point: ProjectEditSyncPoint) -> Bool {
                synchronizeParent?(point, parent) ?? (fsync(parent) == 0)
            }
            func node(_ fd: Int32) throws -> ProjectEditNode {
                var info = stat()
                guard fstat(fd, &info) == 0, ProjectEditNode.regular(info) else { throw stale }
                return ProjectEditNode(info)
            }
            func named(_ path: String, matches identity: ProjectEditNode) -> Bool {
                var info = stat()
                return fstatat(parent, path, &info, AT_SYMLINK_NOFOLLOW) == 0 && identity.sameIdentity(info)
                    && ProjectEditNode(info) == identity
            }
            /// Descriptor reads verify stable pre/post metadata, not a second
            /// path lookup that could silently open a substituted file.
            func stableData(_ fd: Int32, checkCancellation: Bool = true) throws -> (Data, stat) {
                var before = stat(), after = stat()
                guard fstat(fd, &before) == 0, ProjectEditNode.regular(before),
                      before.st_dev == expected.device, before.st_size >= 0, before.st_size <= Self.maxBytes else { throw stale }
                var bytes = Data(count: Int(before.st_size))
                if !bytes.isEmpty {
                    try bytes.withUnsafeMutableBytes { buffer in
                        guard let base = buffer.baseAddress else { throw stale }
                        var offset = 0
                        while offset < buffer.count {
                            if checkCancellation { try Task.checkCancellation() }
                            let count = pread(fd, base.advanced(by: offset), buffer.count - offset, off_t(offset))
                            if count < 0 && errno == EINTR { continue }
                            guard count > 0 else { throw stale }
                            offset += count
                        }
                    }
                }
                guard fstat(fd, &after) == 0, ProjectEditNode.regular(after), ProjectEditNode(before) == ProjectEditNode(after),
                      before.st_size == after.st_size,
                      before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec, before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec,
                      before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec, before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec else { throw stale }
                return (bytes, after)
            }
            func stable(_ fd: Int32, checkCancellation: Bool = true) throws -> (ProjectFile, Data, ProjectEditNode) {
                let (bytes, after) = try stableData(fd, checkCancellation: checkCancellation)
                guard let text = Self.text(bytes) else { throw stale }
                return (ProjectFile(id: expected.id, text: text, device: after.st_dev, inode: after.st_ino, mode: after.st_mode,
                                    modifiedSeconds: after.st_mtimespec.tv_sec, modifiedNanos: after.st_mtimespec.tv_nsec),
                        bytes, ProjectEditNode(after))
            }

            let source = openat(parent, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard source >= 0 else { throw stale }
            var sourceLocked = false
            // Closing alone can leave an advisory lock on a duplicated or
            // inherited open file description. Explicitly unlock the lease
            // we acquired, even when another descriptor still exists.
            defer {
                if sourceLocked { while flock(source, LOCK_UN) != 0 && errno == EINTR {} }
                close(source)
            }
            let original = try node(source)
            guard original.inode == expected.inode, original.device == expected.device, original.mode == expected.mode,
                  original.mode & 0o7000 == 0, original.mode & 0o200 != 0,
                  named(name, matches: original) else {
                throw ProjectProblem("The file is locked, has changed, or isn’t writable by its owner.")
            }
            guard flock(source, LOCK_EX | LOCK_NB) == 0 else {
                throw ProjectProblem("The file is locked, has changed, or isn’t writable by its owner.")
            }
            sourceLocked = true
            guard try stable(source).0.sameVersion(as: expected), parentStillSelected() else {
                throw ProjectProblem("The file is locked, has changed, or isn’t writable by its owner.")
            }

            let temporary = ".chipmunk-\(UUID().uuidString)"
            func uncertain(_ detail: String) -> ProjectEditTransactionError {
                .needsInspection(path: expected.id, sibling: temporary, detail: detail)
            }
            let fd = openat(parent, temporary, O_CREAT | O_EXCL | O_CLOEXEC | O_RDWR | O_NOFOLLOW, 0o600)
            guard fd >= 0 else { throw ProjectProblem("Couldn’t create a temporary file in this folder.") }
            var candidateLocked = false
            defer {
                if candidateLocked { while flock(fd, LOCK_UN) != 0 && errno == EINTR {} }
                close(fd)
            }
            let created: ProjectEditNode
            do { created = try node(fd) }
            catch { throw uncertain("The newly created temporary file could not be identified.") }
            var mayCleanCandidate = true, writtenCount = 0
            // Only clean a temporary file we created and can still identify,
            // with its exact known bytes. A hostile replacement or same-
            // inode write must not be silently removed, even before swap.
            func cleanCandidate() -> Bool {
                var before = stat(), after = stat()
                guard fstatat(parent, temporary, &before, AT_SYMLINK_NOFOLLOW) == 0,
                      created.sameIdentity(before), let current = try? stableData(fd, checkCancellation: false),
                      current.0 == Data(replacement.prefix(writtenCount)),
                      fstatat(parent, temporary, &after, AT_SYMLINK_NOFOLLOW) == 0, created.sameIdentity(after),
                      unlinkat(parent, temporary, 0) == 0, sync(.cleanedUp) else { return false }
                return true
            }
            defer { if mayCleanCandidate { _ = cleanCandidate() } }
            do {
                guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw stale }
                candidateLocked = true
                if !replacement.isEmpty {
                    try replacement.withUnsafeBytes { buffer in
                        guard let base = buffer.baseAddress else { throw stale }
                        while writtenCount < buffer.count {
                            try Task.checkCancellation()
                            let count = write(fd, base.advanced(by: writtenCount), buffer.count - writtenCount)
                            if count < 0 && errno == EINTR { continue }
                            guard count > 0 else { throw ProjectProblem("Couldn’t write the temporary file. The original was left in place.") }
                            writtenCount += count
                        }
                    }
                }
                guard fcopyfile(source, fd, nil, copyfile_flags_t(COPYFILE_METADATA)) == 0,
                      fchmod(fd, expected.mode & 0o777) == 0 else {
                    throw ProjectProblem("Couldn’t preserve file metadata. The original was left in place.")
                }
                // A fresh mtime protects incremental compilers while preserving
                // other copied metadata and the original access time.
                var stamps = [timespec(tv_sec: 0, tv_nsec: Int(UTIME_OMIT)),
                              timespec(tv_sec: 0, tv_nsec: Int(UTIME_NOW))]
                guard futimens(fd, &stamps) == 0, fsync(fd) == 0 else {
                    throw ProjectProblem("Couldn’t synchronize the temporary edit. The original was left in place.")
                }
                let (stagedFile, stagedBytes, staged) = try stable(fd)
                guard stagedBytes == replacement, named(temporary, matches: staged),
                      staged.device == original.device, staged.owner == original.owner, staged.group == original.group,
                      staged.mode == original.mode, staged.flags == original.flags else { throw stale }
                guard expected.text.utf8.elementsEqual(edit.replacement.utf8) ||
                      (stagedFile.modifiedSeconds, stagedFile.modifiedNanos) != (expected.modifiedSeconds, expected.modifiedNanos) else {
                    throw ProjectProblem("This volume didn’t record a changed modification time. Review the edit again.")
                }

                func exact(_ oldName: String, _ candidateName: String, cancellation: Bool) throws -> Bool {
                    guard parentStillSelected(), named(oldName, matches: original), named(candidateName, matches: staged) else { return false }
                    let previous = try stable(source, checkCancellation: cancellation)
                    let proposed = try stable(fd, checkCancellation: cancellation)
                    return previous.2 == original && previous.0.sameVersion(as: expected) &&
                        proposed.2 == staged && proposed.0.sameVersion(as: stagedFile) && proposed.1 == replacement &&
                        named(oldName, matches: original) && named(candidateName, matches: staged) && parentStillSelected()
                }

                try checkpoint?(.beforeSwap, temporary)
                try Task.checkCancellation()
                guard try exact(name, temporary, cancellation: true) else { throw stale }
                let flags = UInt32(RENAME_SWAP)
                guard renameatx_np(parent, temporary, parent, name, flags) == 0 else {
                    throw ProjectProblem("This volume didn’t allow an atomic swap. No edit was applied.")
                }
                mayCleanCandidate = false

                enum RollbackResult { case restored, restoredWithCleanupIssue, uncertain }
                func rollback() -> RollbackResult {
                    // Both names and both exact versions must still be ours
                    // before *and after* swapping back. An uncertain result
                    // keeps the sibling instead of disposing of unknown data.
                    guard (try? exact(temporary, name, cancellation: false)) == true,
                          renameatx_np(parent, temporary, parent, name, flags) == 0,
                          (try? exact(name, temporary, cancellation: false)) == true,
                          sync(.rolledBack), (try? exact(name, temporary, cancellation: false)) == true else { return .uncertain }
                    // The old version is already durably restored. Verify the
                    // replacement is still ours before explicit sibling cleanup.
                    // Do not conceal a cleanup failure in a defer.
                    guard (try? exact(name, temporary, cancellation: false)) == true,
                          unlinkat(parent, temporary, 0) == 0, sync(.cleanedUp),
                          parentStillSelected(), named(name, matches: original),
                          let restored = try? stable(source, checkCancellation: false),
                          restored.2 == original, restored.0.sameVersion(as: expected),
                          named(name, matches: original), parentStillSelected() else { return .restoredWithCleanupIssue }
                    return .restored
                }

                func recover(_ safeError: Error) throws -> Never {
                    switch rollback() {
                    case .restored: throw safeError
                    case .restoredWithCleanupIssue:
                        throw uncertain("The original was durably restored, but final location or sibling cleanup could not be confirmed. The sibling may already have been removed.")
                    case .uncertain:
                        throw uncertain("The exchanged bytes or parent changed and exact rollback could not be verified. Uncertain data was retained.")
                    }
                }

                do {
                    try checkpoint?(.afterSwap, temporary)
                    try Task.checkCancellation()
                    guard try exact(temporary, name, cancellation: true) else { throw stale }
                    guard sync(.swapped) else {
                        throw ProjectProblem("The exchanged edit could not be synchronized. The original was restored and verified.")
                    }
                    try checkpoint?(.beforeCleanup, temporary)
                    try retainCandidateDescriptorForTest?(fd)
                    try Task.checkCancellation()
                    guard try exact(temporary, name, cancellation: true) else { throw stale }
                } catch { try recover(error) }
                // The original displaced inode remains identified and exact.
                // Only now release it. The previously verified swap is durable.
                guard unlinkat(parent, temporary, 0) == 0 else {
                    try recover(ProjectProblem("Couldn’t remove the temporary sibling; the original edit was rolled back and verified."))
                }
                guard sync(.cleanedUp), parentStillSelected(), named(name, matches: staged),
                      let final = try? stable(fd, checkCancellation: false), final.2 == staged,
                      final.0.sameVersion(as: stagedFile), final.1 == replacement,
                      named(name, matches: staged), parentStillSelected() else {
                    throw uncertain("The edit exchange was verified before releasing the displaced file, but final location or cleanup durability could not be confirmed. The sibling may already have been removed.")
                }
                return final.0
            } catch {
                if mayCleanCandidate {
                    mayCleanCandidate = false
                    guard cleanCandidate() else {
                        throw uncertain("The original was not exchanged, but the private temporary sibling changed or its cleanup could not be confirmed. It may already have been removed.")
                    }
                }
                throw error
            }
        }
    }
}

enum ProjectCheck: String, CaseIterable, Identifiable, Sendable {
    case swift = "Swift", npm = "Node", nodeTest = "Node (native tests)", python = "Python", cargo = "Rust", go = "Go"
    case gradle = "Gradle", maven = "Maven", pytest = "pytest", dotnet = ".NET (VSTest)", dotnetBuild = ".NET Build"
    case swiftBuild = "Swift Build", cargoCheck = "Rust Check", goVet = "Go Vet", cargoClippy = "Rust Clippy"
    var id: Self { self }

    private var command: (paths: [String], arguments: [String]) {
        switch self {
        case .swift: return (["/usr/bin/swift"], ["test"])
        case .npm: return (["/opt/homebrew/bin/npm", "/usr/local/bin/npm"], ["test"])
        case .nodeTest: return (["/opt/homebrew/bin/node", "/usr/local/bin/node"], ["--test", "--test-reporter=tap"])
        case .python: return (["/usr/bin/python3"], ["-m", "unittest", "discover"])
        case .cargo: return (["/opt/homebrew/bin/cargo", "/usr/local/bin/cargo", NSHomeDirectory() + "/.cargo/bin/cargo"], ["test", "--offline"])
        case .go: return (["/opt/homebrew/bin/go", "/usr/local/bin/go", "/usr/local/go/bin/go"], ["test", "-count=1", "-v", "./..."])
        case .gradle: return (["/opt/homebrew/bin/gradle", "/usr/local/bin/gradle"], ["--offline", "--no-daemon", "test"])
        case .maven: return (["/opt/homebrew/bin/mvn", "/usr/local/bin/mvn"], ["--offline", "--batch-mode", "test"])
        case .pytest: return (["/opt/homebrew/bin/python3", "/usr/local/bin/python3", "/usr/bin/python3"], ["-m", "pytest", "-p", "no:cacheprovider"])
        case .dotnet: return (["/usr/local/share/dotnet/dotnet", "/opt/homebrew/bin/dotnet", "/usr/local/bin/dotnet"], ["test", "--no-restore"])
        case .dotnetBuild: return (["/usr/local/share/dotnet/dotnet", "/opt/homebrew/bin/dotnet", "/usr/local/bin/dotnet"], ["build", "--no-restore"])
        case .swiftBuild: return (["/usr/bin/swift"], ["build", "--disable-automatic-resolution"])
        case .cargoCheck: return (["/opt/homebrew/bin/cargo", "/usr/local/bin/cargo", NSHomeDirectory() + "/.cargo/bin/cargo"], ["check", "--offline", "--all-targets"])
        case .cargoClippy: return (["/opt/homebrew/bin/cargo", "/usr/local/bin/cargo", NSHomeDirectory() + "/.cargo/bin/cargo"], ["clippy", "--offline", "--all-targets", "--", "-D", "warnings"])
        case .goVet: return (["/opt/homebrew/bin/go", "/usr/local/bin/go", "/usr/local/go/bin/go"], ["vet", "./..."])
        }
    }
    var isQualityCheck: Bool { self == .dotnetBuild || self == .swiftBuild || self == .cargoCheck || self == .goVet || self == .cargoClippy }
    var supportsFilter: Bool { self != .npm && !isQualityCheck }
    private var wrapperName: String? { self == .gradle ? "gradlew" : self == .maven ? "mvnw" : nil }
    private var manifests: [String] {
        switch self {
        case .swift, .swiftBuild: return ["Package.swift"]
        case .npm, .nodeTest: return ["package.json"]
        case .python: return ["pyproject.toml", "requirements.txt", "setup.py"]
        case .cargo, .cargoCheck, .cargoClippy: return ["Cargo.toml"]
        case .go, .goVet: return ["go.mod"]
        case .gradle: return ["build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts"]
        case .maven: return ["pom.xml"]
        case .pytest: return ["pytest.ini", "pyproject.toml", "setup.cfg"]
        case .dotnet, .dotnetBuild: return []
        }
    }
    func hasManifest(in root: ProjectFolderScope) -> Bool {
        if self == .dotnet || self == .dotnetBuild { return Self.dotnetManifest(in: root) != nil }
        if self == .pytest {
            if (try? root.read("pytest.ini")) != nil { return true }
            return ["pyproject.toml", "setup.cfg"].contains { path in
                guard let text = try? root.read(path).text else { return false }
                return text.contains("[tool.pytest") || text.contains("[pytest]")
            }
        }
        return manifests.contains { (try? root.read($0)) != nil }
    }

    static func dotnetManifest(in root: ProjectFolderScope) -> String? {
        guard let names = try? root.topLevelTextCandidates(extensions: ["sln", "slnx", "csproj", "fsproj", "vbproj"]) else { return nil }
        let solutions = names.filter { ["sln", "slnx"].contains(($0 as NSString).pathExtension.lowercased()) }
        if solutions.count == 1 { return solutions[0] }
        if !solutions.isEmpty { return nil }
        return names.count == 1 ? names[0] : nil
    }
    static func recommended(in root: ProjectFolderScope, named: Bool = false) -> Self? {
        let candidates: [Self] = [.gradle, .maven, .swift, .dotnet, .npm, .nodeTest, .cargo, .go, .pytest, .python]
        let eligible = candidates.filter { !named || $0.supportsFilter }
        if let detected = eligible.first(where: { $0.hasManifest(in: root) }) { return detected }
        return eligible.first(where: { $0.process(in: root) != nil })
    }

    /// Discover a locally installed JDK from standard Mac / Homebrew / WPILib
    /// locations only. No shell, downloads, inherited JAVA_HOME or private config.
    static func installedJavaHome() -> String? {
        let fm = FileManager.default
        let candidates = ["/Library/Java/JavaVirtualMachines", NSHomeDirectory() + "/Library/Java/JavaVirtualMachines"]
            .flatMap { base in
                ((try? fm.contentsOfDirectory(atPath: base)) ?? []).filter { $0.hasSuffix(".jdk") }.sorted(by: >)
                    .map { base + "/" + $0 + "/Contents/Home" }
            }
        let homebrew = ["/opt/homebrew/opt", "/usr/local/opt"].flatMap { base in
            ((try? fm.contentsOfDirectory(atPath: base)) ?? []).filter { $0 == "openjdk" || $0.hasPrefix("openjdk@") }.sorted(by: >)
                .map { base + "/" + $0 + "/libexec/openjdk.jdk/Contents/Home" }
        }
        let lib = NSHomeDirectory() + "/wpilib"
        let robotics = ((try? fm.contentsOfDirectory(atPath: lib)) ?? []).filter { $0.count == 4 && $0.allSatisfy(\.isNumber) }
            .sorted(by: >).map { lib + "/" + $0 + "/jdk" }
        return (candidates + homebrew + robotics).first {
            fm.isExecutableFile(atPath: $0 + "/bin/java") && fm.isExecutableFile(atPath: $0 + "/bin/javac")
        }
    }

    func process(in root: ProjectFolderScope, filter: String? = nil) -> ProjectProcess? {
        var wrapper: ProjectFile?
        var javaHome: String?
        let executable: String
        if let name = wrapperName {
            guard hasManifest(in: root), let jdk = Self.installedJavaHome() else { return nil }
            javaHome = jdk
            // Prefer the selected project's wrapper, but never follow a link,
            // run an unreadable file, or silently substitute another runner.
            if !root.missing(name) {
                guard let file = try? root.read(name), file.mode & (S_IXUSR | S_IXGRP | S_IXOTH) != 0,
                      ProjectProcess.wrapperInterpreter(file) != nil,
                      FileManager.default.isExecutableFile(atPath: root.url.appendingPathComponent(name).path) else { return nil }
                wrapper = file
                executable = root.url.appendingPathComponent(name).path
            } else {
                guard let installed = command.paths.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { return nil }
                executable = installed
            }
        } else {
            guard let installed = command.paths.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { return nil }
            executable = installed
        }
        var args = command.arguments
        if self == .dotnet || self == .dotnetBuild {
            guard let name = Self.dotnetManifest(in: root) else { return nil }
            args = [self == .dotnet ? "test" : "build", "./" + name, "--no-restore"]
        }
        if (self == .pytest || self == .nodeTest || isQualityCheck) && !hasManifest(in: root) { return nil }
        if let filter {
            guard Self.validFilter(filter) else { return nil }
            switch self {
            case .swift: args += ["--filter", filter]
            case .nodeTest: args += ["--test-name-pattern", "^" + filter + "$"]
            case .python, .pytest: args += ["-k", filter]
            case .cargo: args += [filter]
            case .go: args = ["test", "-count=1", "-v", "-run", filter, "./..."]
            case .gradle: args += ["--tests", "*" + filter + "*"]
            case .maven: args += ["-Dtest=*" + filter + "*"]
            case .dotnet: args += ["--filter", "FullyQualifiedName~" + filter]
            case .npm, .dotnetBuild, .swiftBuild, .cargoCheck, .goVet, .cargoClippy: return nil
            }
        }
        return ProjectProcess(executable: executable, arguments: args, directory: root.url,
                              reviewedWrapper: wrapper, projectScope: root, javaHome: javaHome, offlineGo: self == .go || self == .goVet)
    }

    /// Catalog-selected declaration: fixed supported runner plus exact
    /// source snapshot. Where the runner supports it, constrain the path and
    /// enable conventional terminal receipts. Manual filters are unchanged.
    func catalogProcess(in root: ProjectFolderScope, filter: String, source: ProjectFile) -> ProjectProcess? {
        guard supportsFilter, Self.validFilter(filter), ProjectFolderScope.permitted(source.id),
              (try? root.read(source.id).sameVersion(as: source)) == true,
              let standard = process(in: root, filter: filter) else { return nil }
        var args = standard.arguments
        switch self {
        case .swift:
            guard let suite = CatalogSwiftIdentity.suite(in: source, method: filter) else { return nil }
            let qualified = NSRegularExpression.escapedPattern(for: suite + "/" + filter)
            args = ["test", "--filter", "^" + qualified + "$"]
        case .cargo:
            guard let target = CatalogRustIdentity.target(in: root, source: source, method: filter) else { return nil }
            args = ["test", "--offline", "--package", target.package] + target.targetArguments + ["--", target.qualifiedTest, "--exact"]
        case .nodeTest: args += ["--", "./" + source.id]
        case .python:
            guard let exact = CatalogPythonIdentity.arguments(source: source, method: filter) else { return nil }
            args = exact
        case .pytest: args += ["-v", "./" + source.id]
        case .go:
            let parent = (source.id as NSString).deletingLastPathComponent
            args = ["test", "-count=1", "-v", "-run", "^" + filter + "$", parent.isEmpty ? "." : "./" + parent]
        case .gradle, .maven:
            guard let type = CatalogJavaType.qualifiedClass(in: source) else { return nil }
            if self == .gradle { args = command.arguments + ["--tests", type + "." + filter] }
            else { args = command.arguments + ["-Dtest=" + type + "#" + filter] }
        case .dotnet:
            guard let type = CatalogCSharpType.qualifiedClass(in: source) else { return nil }
            args = Array(standard.arguments.dropLast(2)) + ["--filter", "FullyQualifiedName=" + type + "." + filter,
                                                           "--logger", "console;verbosity=detailed"]
        default: break
        }
        var bound = ProjectProcess(executable: standard.executable, arguments: args, directory: standard.directory,
            git: standard.git, timeout: standard.timeout, byteLimit: standard.byteLimit,
            reviewedWrapper: standard.reviewedWrapper, projectScope: standard.projectScope,
            javaHome: standard.javaHome, gitMetadataIdentity: standard.gitMetadataIdentity, offlineGo: standard.offlineGo)
        bound.reviewedCheckSource = source
        bound.reviewedCheckName = filter
        return bound
    }

    private static func validFilter(_ filter: String) -> Bool {
        (1...128).contains(filter.utf8.count) && filter.utf8.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 95
        }
    }
    private func filter(from args: [String]) -> String? {
        if self == .go { return args.firstIndex(of: "-run").flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil } }
        guard let last = args.last else { return nil }
        if self == .nodeTest {
            guard last.hasPrefix("^"), last.hasSuffix("$"), last.count > 2 else { return nil }
            return String(last.dropFirst().dropLast())
        }
        if self == .dotnet { return last.hasPrefix("FullyQualifiedName~") ? String(last.dropFirst("FullyQualifiedName~".count)) : nil }
        if self == .gradle || self == .maven {
            let prefix = self == .gradle ? "*" : "-Dtest=*"
            guard last.hasPrefix(prefix), last.hasSuffix("*"), last.count > prefix.count + 1 else { return nil }
            return String(last.dropFirst(prefix.count).dropLast())
        }
        return last
    }
    static func permits(_ process: ProjectProcess, in root: ProjectFolderScope) -> Bool {
        matchingPreset(process, in: root) != nil
    }

    static func matchingPreset(_ process: ProjectProcess, in root: ProjectFolderScope) -> Self? {
        guard !process.git, process.gitMetadataIdentity == nil, process.directory == root.url else { return nil }
        func sameFixedProcess(_ candidate: ProjectProcess) -> Bool {
            process.executable == candidate.executable && process.timeout == candidate.timeout
                && process.byteLimit == candidate.byteLimit && process.javaHome == candidate.javaHome
                && process.offlineGo == candidate.offlineGo && process.sameWrapper(as: candidate)
                && process.projectScope == candidate.projectScope && process.directory == candidate.directory
        }
        if let source = process.reviewedCheckSource, let name = process.reviewedCheckName {
            return allCases.first { preset in
                guard let bound = preset.catalogProcess(in: root, filter: name, source: source), sameFixedProcess(bound) else { return false }
                return process.arguments.elementsEqual(bound.arguments, by: { $0.utf8.elementsEqual($1.utf8) })
            }
        }
        guard process.reviewedCheckSource == nil, process.reviewedCheckName == nil else { return nil }
        return allCases.first { preset in
            guard let standard = preset.process(in: root), sameFixedProcess(standard) else { return false }
            if process.arguments.elementsEqual(standard.arguments, by: { $0.utf8.elementsEqual($1.utf8) }) { return true }
            guard let pattern = preset.filter(from: process.arguments),
                  let filtered = preset.process(in: root, filter: pattern) else { return false }
            return filtered.arguments.elementsEqual(process.arguments, by: { $0.utf8.elementsEqual($1.utf8) })
        }
    }
    var prerequisiteHint: String {
        if self == .gradle || self == .maven {
            return "Install a compatible JDK and an executable project wrapper or local Gradle/Maven runner. Cached dependencies are needed for offline mode."
        }
        if self == .dotnet || self == .dotnetBuild { return "Install a local .NET SDK, select one root solution/project and restore its dependencies yourself first. Build checks do not run tests." }
        if self == .nodeTest { return "Install a compatible local Node.js runtime and a root package.json. Native named checks use exact simple test names, not npm scripts." }
        if self == .pytest { return "Install pytest in a supported local Python. A root pytest configuration is required." }
        if self == .swiftBuild { return "Use a compatible local SwiftPM toolchain and resolved/cached dependencies. Build checks do not run tests." }
        if self == .cargoClippy { return "Install Rust with the compatible Clippy component and prepare cached dependencies. The fixed offline lint treats warnings as errors; it does not run tests or auto-fix source. Project build tools can execute trusted project code." }
        if self == .cargoCheck || self == .goVet { return "Use the installed local toolchain with prepared cached dependencies. Static checks do not run tests; project build tools can still execute project code." }
        if self == .cargo || self == .go { return "Install the selected local toolchain and prepare its cached dependencies. Checks use offline dependency settings." }
        return "Install the selected test runner to use this check."
    }
    var display: String {
        let name = wrapperName.map { $0 + " / " + (command.paths.first! as NSString).lastPathComponent } ?? (command.paths.first! as NSString).lastPathComponent
        return ([name] + command.arguments).joined(separator: " ")
    }
}
