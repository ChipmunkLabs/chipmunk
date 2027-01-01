import Foundation
import Combine
import ChipmunkCore
import CryptoKit
import Darwin

/// Bounded owner-selected Python unittest fixture with no dependency installation.
/// Restricted and explicitly trusted local routes remain distinct.
struct ProjectSubagentQualificationFixture {
    static let maxFiles = 24
    static let maxFileBytes = 64 * 1024
    static let maxBytes = 512 * 1024
    static let runTimeout: TimeInterval = 60
    static let runOutputLimit = 64 * 1024
    static let trustWarning = "A private fixture is not a security sandbox. Reviewed Python test and candidate code execute with your normal macOS user permissions and may access the network or other files. Only continue if you have reviewed and trust all code to run locally."

    let root: ProjectFolderScope
    let indexID: UUID
    let scope: ProjectSubagentScope
    let session: String?
    let origin: ProjectSubagentCandidateOrigin
    let sources: [ProjectFile]
    let replacements: [String: String]
    let diffs: [String: ProjectEdit]
    let catalog: ProjectTestCatalog
    let sourceAuthority: ProjectSubagentSourceAuthority

    var names: Set<String> { Set(sources.map(\.id)) }
    var changedPaths: Set<String> { Set(replacements.keys) }
    var tests: [ProjectTestCatalog.Candidate] {
        catalog.entries.filter { $0.runner == .python && CodingExactPath.contains(names, $0.path) && !CodingExactPath.contains(changedPaths, $0.path) }
    }
    static func supportsFixturePath(_ path: String) -> Bool {
        guard ProjectFolderScope.permitted(path), let leaf = ProjectFolderScope.rawPathParts(path).last else { return false }
        return ["py", "txt", "json", "csv", "yaml", "yml", "toml", "ini", "cfg", "md"].contains((leaf as NSString).pathExtension.lowercased())
    }

    /// Read only explicitly selected current indexed files. All exact
    /// original candidate references are mandatory, including unchanged ones.
    @MainActor
    init(context: ProjectSubagentCandidateContext, candidateID: UUID, selected: Set<String>,
         index: ProjectIndex, scope: ProjectSubagentScope, session: String?, stillCurrent: @MainActor () -> Bool = { true }) async throws {
        guard (1...Self.maxFiles).contains(selected.count),
              Set(context.files.map { CodingExactPath.key($0.id) }).isSubset(of: Set(selected.map(CodingExactPath.key))),
              selected.allSatisfy(Self.supportsFixturePath), context.root == index.root, context.indexID == index.snapshot,
              context.scope == scope else {
            throw ProjectProblem("Choose up to 24 supported text files including every original candidate reference in the exact current project.")
        }
        let sourceAuthority = try ProjectSubagentSourceAuthority(index: index, names: selected, maximum: Self.maxFiles)
        try await sourceAuthority.validate()
        try Task.checkCancellation()
        guard stillCurrent() else { throw ProjectProblem("The owner-reviewed fixture selection or context changed before any source read.") }
        let edits = try context.recheck(candidateID, in: index, currentScope: scope)
        let origin = try context.origin(candidateID, in: index, currentScope: scope)
        guard edits.allSatisfy({ ($0.file.id as NSString).pathExtension.lowercased() == "py" }) else {
            throw ProjectProblem("This qualification adapter currently accepts Python code changes only.")
        }
        var reviewedIndex = index
        reviewedIndex.entries = index.entries.filter { entry in
            !entry.missing && selected.contains(where: { $0.utf8.elementsEqual(entry.id.utf8) })
        }
        guard reviewedIndex.entries.count == selected.count else { throw ProjectProblem("Refresh the indexed project before reviewing a fixture.") }
        let sources = try reviewedIndex.entries.map { entry in
            try index.root.read(entry.id, byteLimit: Self.maxFileBytes)
        }
        guard sources.reduce(0, { $0 + $1.byteCount + $1.id.utf8.count }) <= Self.maxBytes,
              context.files.allSatisfy({ prior in sources.contains(where: { $0.sameVersion(as: prior) }) }) else {
            throw ProjectProblem("The selected fixture exceeds 512 KB, or an original candidate source version changed.")
        }
        let replacements = Dictionary(uniqueKeysWithValues: edits.map { ($0.file.id, $0.replacement) })
        let candidateTotal = sources.reduce(0) { sum, file in sum + (replacements[file.id]?.utf8.count ?? file.byteCount) + file.id.utf8.count }
        guard candidateTotal <= Self.maxBytes, replacements.values.allSatisfy({ $0.utf8.count <= Self.maxFileBytes }) else {
            throw ProjectProblem("The exact candidate fixture exceeds the reviewed copy limits.")
        }
        let catalog = try ProjectTestCatalog.load(index: reviewedIndex, scope: .init(language: .python))
        guard catalog.snapshots.values.allSatisfy({ discovered in sources.contains(where: { $0.sameVersion(as: discovered) }) }) else {
            throw ProjectProblem("A selected test source changed during discovery. Review a fresh fixture.")
        }
        root = index.root; indexID = index.snapshot; self.scope = scope; self.session = session
        self.origin = origin; self.sources = sources; self.replacements = replacements
        diffs = Dictionary(uniqueKeysWithValues: edits.map { ($0.file.id, $0) }); self.catalog = catalog; self.sourceAuthority = sourceAuthority
    }

    struct CheckPreview {
        let file: ProjectFile
        let executable: String
        let arguments: [String]
        let display: String
        let isolatedSelection: IsolatedPythonSelection?
    }

    @MainActor
    func plan(test: ProjectTestCatalog.Candidate, suite: String?, execution: ProjectSubagentQualificationExecution,
              ownerReviewedFiles: Set<String>, ownerReviewedDiffs: Set<String>, executionAccepted: Bool, index: ProjectIndex,
              stillCurrent: @MainActor () -> Bool = { true }) async throws -> ProjectSubagentQualificationPlan {
        guard executionAccepted, execution.valid,
              Set(ownerReviewedFiles.map(CodingExactPath.key)) == Set(names.map(CodingExactPath.key)),
              Set(ownerReviewedDiffs.map(CodingExactPath.key)) == Set(changedPaths.map(CodingExactPath.key)),
              index.root == root, index.snapshot == indexID, tests.contains(test) else {
            throw ProjectProblem("Review every exact fixture source and candidate diff, choose an untouched unittest, and explicitly approve its execution mode.")
        }
        let checked = try await previewCommand(test: test, suite: suite, execution: execution, index: index, stillCurrent: stillCurrent)
        return .init(id: UUID(), fixture: self, test: test, testSource: checked.file, execution: execution,
                     isolatedSelection: checked.isolatedSelection, commandExecutable: checked.executable,
                     commandArguments: checked.arguments, commandLine: checked.display, expires: Date().addingTimeInterval(300))
    }

    @MainActor
    func previewCommand(test: ProjectTestCatalog.Candidate, suite: String?, execution: ProjectSubagentQualificationExecution,
                        index: ProjectIndex, stillCurrent: @MainActor () -> Bool = { true }) async throws -> CheckPreview {
        guard root == index.root, indexID == index.snapshot, tests.contains(test), execution.valid else {
            throw ProjectProblem("Choose an exact untouched test and supported execution mode in the current reviewed fixture.")
        }
        try await sourceAuthority.validate()
        try Task.checkCancellation()
        guard stillCurrent() else { throw ProjectProblem("The owner-reviewed test or fixture changed before reading it.") }
        try validateSources()
        var reviewedIndex = index
        reviewedIndex.entries = index.entries.filter { entry in names.contains(where: { $0.utf8.elementsEqual(entry.id.utf8) }) && !entry.missing }
        let file = try catalog.reviewedDeclaration(test, index: reviewedIndex)
        guard sources.contains(where: { $0.sameVersion(as: file) }), !CodingExactPath.contains(changedPaths, file.id) else {
            throw ProjectProblem("Choose an unchanged exact unittest declaration in the reviewed fixture.")
        }
        if execution.isIsolated {
            guard let suite, IsolatedPythonLimits.validIdentifier(suite), names.allSatisfy(IsolatedPythonLimits.safePath),
                  IsolatedPythonSuiteSuggestion.isSynchronousDeclaration(source: file, candidate: test) else {
                throw ProjectProblem("Confirm the exact direct unittest class and supported relative paths for the bundled restricted Python worker.")
            }
            let selection = IsolatedPythonSelection(path: file.id, suite: suite, method: test.name)
            let baseline = IsolatedPythonRequest(files: payloadFiles(candidate: false), selection: selection)
            let candidate = IsolatedPythonRequest(files: payloadFiles(candidate: true), selection: selection)
            guard selection.valid, baseline.valid, candidate.valid,
                  (try IsolatedPythonLimits.encode(baseline)).count <= IsolatedPythonLimits.maximumWireBytes,
                  (try IsolatedPythonLimits.encode(candidate)).count <= IsolatedPythonLimits.maximumWireBytes else {
                throw ProjectProblem("The exact relative fixture or selected unittest exceeds the isolated worker's safe request limits.")
            }
            return .init(file: file, executable: "bundled-isolated-python", arguments: [], display: execution.display(selection), isolatedSelection: selection)
        }
        let selected = try catalog.selection(test, index: reviewedIndex)
        guard selected.candidate.runner == .python, selected.file.sameVersion(as: file),
              selected.command.executable == "/usr/bin/python3", selected.command.reviewedCheckName == test.name else {
            throw ProjectProblem("The explicitly selected trusted system Python unittest runner is unavailable. No fallback was selected.")
        }
        return .init(file: file, executable: selected.command.executable, arguments: selected.command.arguments,
                     display: selected.command.commandLine, isolatedSelection: nil)
    }

    func payloadFiles(candidate: Bool) -> [IsolatedPythonFile] {
        sources.map { source in
            let text = candidate ? (replacements[source.id] ?? source.text) : source.text
            return .init(path: source.id, content: Data(text.utf8))
        }
    }

    func validateSources() throws {
        for file in sources {
            guard try root.read(file.id, byteLimit: Self.maxFileBytes).sameVersion(as: file) else {
                throw ProjectProblem("A reviewed original fixture source changed: " + file.id + ". Review it again.")
            }
        }
    }
}

struct ProjectSubagentQualificationPlan: Identifiable {
    let id: UUID
    let fixture: ProjectSubagentQualificationFixture
    let test: ProjectTestCatalog.Candidate
    let testSource: ProjectFile
    let execution: ProjectSubagentQualificationExecution
    let isolatedSelection: IsolatedPythonSelection?
    let commandExecutable: String
    let commandArguments: [String]
    let commandLine: String
    let expires: Date

    fileprivate init(id: UUID, fixture: ProjectSubagentQualificationFixture, test: ProjectTestCatalog.Candidate,
                     testSource: ProjectFile, execution: ProjectSubagentQualificationExecution, isolatedSelection: IsolatedPythonSelection?,
                     commandExecutable: String, commandArguments: [String], commandLine: String, expires: Date) {
        self.id = id; self.fixture = fixture; self.test = test; self.testSource = testSource
        self.execution = execution; self.isolatedSelection = isolatedSelection
        self.commandExecutable = commandExecutable; self.commandArguments = commandArguments; self.commandLine = commandLine
        self.expires = expires
    }

    func isolatedRequest(kind: ProjectSubagentQualificationRun.Kind, id: UUID) throws -> IsolatedPythonRequest {
        guard execution.isIsolated, let selection = isolatedSelection else { throw ProjectProblem("This qualification was not approved for restricted Python.") }
        let request = IsolatedPythonRequest(id: id, files: fixture.payloadFiles(candidate: kind == .candidate), selection: selection)
        let expected = IsolatedPythonLimits.digest(Data(testSource.text.utf8))
        guard request.valid, request.sourceDigest == expected, (try IsolatedPythonLimits.encode(request)).count <= IsolatedPythonLimits.maximumWireBytes else {
            throw ProjectProblem("The bounded isolated payload or exact untouched test bytes changed.")
        }
        return request
    }

    @MainActor
    func validate(history: ProjectSubagentHistory, index: ProjectIndex, scope: ProjectSubagentScope,
                  session: String?, now: Date = Date()) throws {
        guard now < expires, fixture.scope == scope, index.root == fixture.root, index.snapshot == fixture.indexID,
              session == fixture.session, fixture.tests.contains(test), CodingExactPath.contains(fixture.names, testSource.id),
              !CodingExactPath.contains(fixture.changedPaths, testSource.id), execution.valid,
              (execution.isIsolated ? (isolatedSelection?.valid == true && commandExecutable == "bundled-isolated-python" && commandArguments.isEmpty) : (isolatedSelection == nil && commandExecutable == "/usr/bin/python3")) else {
            throw ProjectProblem("The exact reviewed qualification project, source selection, test, provider or preview changed.")
        }
        let retained = try history.currentReportForEvidence(fixture.origin.reviewID, in: scope)
        guard fixture.origin.matches(retained) else { throw ProjectProblem("The exact saved candidate is no longer available.") }
        try fixture.validateSources()
    }
}

/// A local trusted process observation, not a statement that the user's
/// full project passes. Selected original and private copy source versions
/// are rechecked after the actual process and before claiming evidence.
struct ProjectSubagentQualificationRun: Codable, Equatable, Identifiable {
    enum Kind: String, Codable, CaseIterable, Sendable { case baseline, candidate }
    enum Observation: String, Codable { case executedOne, noMatch, unconfirmed, interrupted, notRun }
    let id: UUID
    let kind: Kind
    let started: Date
    let finished: Date
    let actualExit: Int32?
    let observation: Observation
    let observedCount: Int?
    let fixtureUnchanged: Bool
    let originalReviewedSourcesUnchanged: Bool
    let contextUnchanged: Bool
    let outputDigest: Data?
    let outputExcerpt: String
    let outputClipped: Bool
    let issue: String?
    let cleanupIssue: String?
    var isolatedProof: ProjectSubagentIsolatedRunProof? = nil
    var trustedProof: IsolatedPythonTestReceipt? = nil

    var verifiedPass: Bool {
        actualExit == 0 && observation == .executedOne && observedCount == 1 && fixtureUnchanged &&
            originalReviewedSourcesUnchanged && contextUnchanged && issue == nil && cleanupIssue == nil
    }
    var valid: Bool {
        (Date.distantPast...Date.distantFuture).contains(started) && (Date.distantPast...Date.distantFuture).contains(finished) &&
            finished >= started && outputExcerpt.utf8.count <= 12 * 1024 + 4 && (issue?.utf8.count ?? 0) <= 4096 &&
            (cleanupIssue?.utf8.count ?? 0) <= 4096 && ((actualExit != nil || isolatedProof != nil) ? outputDigest?.count == 32 : outputDigest == nil) &&
            (0...1_000_000).contains(observedCount ?? 0) &&
            (observation != .executedOne || (observedCount == 1 && actualExit != nil)) &&
            (observation != .noMatch || (observedCount == 0 && actualExit != nil)) &&
            (actualExit != nil || (observedCount == nil && (outputDigest == nil || isolatedProof != nil))) &&
            (isolatedProof == nil || (isolatedProof?.valid == true && isolatedProof?.id == id && isolatedProof?.exitCode == actualExit)) &&
            (trustedProof.map { actualExit != nil && isolatedProof == nil && $0.qualificationFieldsBounded } ?? true)
    }
    var label: String {
        if verifiedPass { return "Observed one selected unittest pass in this private fixture" }
        if !fixtureUnchanged || !originalReviewedSourcesUnchanged || !contextUnchanged { return "Reviewed evidence changed or could not be revalidated; result not qualified" }
        if let issue { return issue }
        if cleanupIssue != nil { return "Private fixture cleanup needs inspection; qualification not confirmed" }
        switch observation {
        case .executedOne: return "Observed one selected unittest run · exit " + String(actualExit ?? -1)
        case .noMatch: return "No matching test observed"
        case .unconfirmed: return "Exact single test execution not confirmed"
        case .interrupted: return "Interrupted; no successful qualification receipt"
        case .notRun: return "No test process was run"
        }
    }
}

/// App-owned scratch filesystem. Never copies original paths wholesale,
/// follows source symlinks, or creates files in the user's active project.
/// Every copied node is created exclusively under a newly owned private root.
private struct ProjectSubagentQualificationCopy {
    let root: ProjectFolderScope
    let snapshots: [ProjectFile]
    let test: ProjectFile
    let command: ProjectProcess

    static func make(_ plan: ProjectSubagentQualificationPlan, kind: ProjectSubagentQualificationRun.Kind) throws -> Self {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("chipmunk-qualification-XXXXXX")
        var template = Array(base.path.utf8CString)
        let created = template.withUnsafeMutableBufferPointer { buffer -> String? in
            guard let pointer = buffer.baseAddress, let made = mkdtemp(pointer) else { return nil }
            return String(cString: made)
        }
        guard let created else { throw ProjectProblem("Could not create a private qualification fixture.") }
        let url = URL(fileURLWithPath: created, isDirectory: true)
        let root: ProjectFolderScope
        do { root = try ProjectFolderScope(url) }
        catch { throw ProjectProblem("Private fixture root could not be verified. Inspect retained path: " + url.path) }
        do {
        var snapshots: [ProjectFile] = []
        for source in plan.fixture.sources {
            try Task.checkCancellation()
            try parents(for: source.id, in: root)
            let expected = kind == .candidate ? (plan.fixture.replacements[source.id] ?? source.text) : source.text
            let create = try ProjectNewFilePlan(root: root, session: nil, source: plan.id, path: source.id, text: expected)
            let outcome = create.apply()
            guard case .created(let copied) = outcome, copied.text.utf8.elementsEqual(expected.utf8) else {
                throw ProjectProblem("Could not exclusively create and verify private fixture file: " + source.id + ". " + outcome.message)
            }
            snapshots.append(copied)
        }
        guard let test = snapshots.first(where: { $0.id.utf8.elementsEqual(plan.testSource.id.utf8) }),
              test.text.utf8.elementsEqual(plan.testSource.text.utf8),
              var command = ProjectCheck.python.catalogProcess(in: root, filter: plan.test.name, source: test),
              command.executable == plan.commandExecutable, command.arguments == plan.commandArguments,
              command.commandLine == plan.commandLine, command.projectScope == root else {
            throw ProjectProblem("The private fixture cannot reproduce the exact reviewed named unittest command.")
        }
        command.timeout = ProjectSubagentQualificationFixture.runTimeout
        command.byteLimit = ProjectSubagentQualificationFixture.runOutputLimit
        let copy = Self(root: root, snapshots: snapshots, test: test, command: command)
        guard copy.unchanged else { throw ProjectProblem("The private fixture changed before launch.") }
        return copy
        } catch {
            let cleanupIssue = cleanup(root)
            throw ProjectProblem(error.localizedDescription + (cleanupIssue.map { " " + $0 } ?? ""))
        }
    }

    var unchanged: Bool {
        snapshots.allSatisfy { file in (try? root.read(file.id, byteLimit: ProjectSubagentQualificationFixture.maxFileBytes).sameVersion(as: file)) == true }
    }

    /// The root is a newly owned 0700 directory. Existing nested components
    /// must be private same-device directories, not links or aliases.
    private static func parents(for path: String, in root: ProjectFolderScope) throws {
        guard ProjectSubagentQualificationFixture.supportsFixturePath(path) else { throw ProjectProblem("Unsupported fixture path.") }
        var descriptor = try root.openRoot()
        defer { close(descriptor) }
        var rootInfo = stat()
        guard fstat(descriptor, &rootInfo) == 0, rootInfo.st_uid == geteuid(), rootInfo.st_mode & 0o777 == 0o700 else {
            throw ProjectProblem("The private fixture root permissions changed.")
        }
        // Filesystem delimiters are UTF-8 bytes, not Swift graphemes. A
        // combining starter immediately after '/' must not hide a parent.
        for name in ProjectFolderScope.rawPathParts(path).dropLast() {
            if mkdirat(descriptor, name, 0o700) != 0 && errno != EEXIST { throw ProjectProblem("Could not create a private fixture parent.") }
            let child = openat(descriptor, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard child >= 0 else { throw ProjectProblem("The private fixture parent is no longer a directory.") }
            var info = stat()
            guard fstat(child, &info) == 0, info.st_dev == rootInfo.st_dev, info.st_uid == geteuid(),
                  info.st_mode & 0o777 == 0o700 else { close(child); throw ProjectProblem("The private fixture parent changed.") }
            close(descriptor); descriptor = child
        }
    }

    /// Only remove the same owned, reachable root. Never clean an unrelated
    /// replacement path if a trusted process moved or substituted its folder.
    static func cleanup(_ root: ProjectFolderScope) -> String? {
        do {
            let descriptor = try root.openRoot()
            defer { close(descriptor) }
            var identity = stat()
            guard fstat(descriptor, &identity) == 0, identity.st_uid == geteuid(), identity.st_mode & 0o777 == 0o700 else {
                throw ProjectProblem("The private fixture root identity or permissions changed.")
            }
            let parentURL = root.url.deletingLastPathComponent(), leaf = root.url.lastPathComponent
            let parent = open(parentURL.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
            guard parent >= 0 else { throw ProjectProblem("Could not reopen the private fixture parent.") }
            defer { close(parent) }
            func stillNamed() -> Bool {
                var current = stat()
                return fstatat(parent, leaf, &current, AT_SYMLINK_NOFOLLOW) == 0 && sameNode(current, identity)
            }
            guard stillNamed() else { throw ProjectProblem("The private fixture path was substituted.") }
            var removed = 0
            try clear(descriptor, device: identity.st_dev, depth: 0, removed: &removed)
            guard stillNamed(), unlinkat(parent, leaf, AT_REMOVEDIR) == 0 else {
                throw ProjectProblem("The private fixture root changed during cleanup.")
            }
            return nil
        } catch { return "Could not safely remove the private fixture. Inspect: " + root.url.path }
    }

    private static func sameNode(_ left: stat, _ right: stat) -> Bool {
        left.st_dev == right.st_dev && left.st_ino == right.st_ino && left.st_mode == right.st_mode && left.st_uid == right.st_uid
    }
    /// Bounded descriptor-relative cleanup after the trusted process has
    /// finished. Never traverse symbolic links, alien-device mounts, private
    /// hardlinks, special devices or an unknown substituted directory.
    private static func clear(_ descriptor: Int32, device: dev_t, depth: Int, removed: inout Int) throws {
        guard depth <= 32, removed < 4096 else { throw ProjectProblem("Private fixture cleanup reached its bounded inspection limit.") }
        let duplicate = fcntl(descriptor, F_DUPFD_CLOEXEC, 3)
        guard duplicate >= 0 else { throw ProjectProblem("Could not inspect the private fixture for cleanup.") }
        guard let stream = fdopendir(duplicate) else { close(duplicate); throw ProjectProblem("Could not inspect the private fixture directory.") }
        defer { closedir(stream) }
        var names: [String] = []
        while true {
            errno = 0
            guard let entry = readdir(stream) else {
                guard errno == 0 else { throw ProjectProblem("Could not inspect all private fixture paths.") }
                break
            }
            let size = Int(entry.pointee.d_namlen)
            guard size > 0, size <= 255 else { throw ProjectProblem("A private fixture path has an unsupported name.") }
            let raw = withUnsafeBytes(of: &entry.pointee.d_name) { Data($0.prefix(size)) }
            // Foundation's UTF-8 initializer can strip a leading BOM. A
            // trusted process may create such a disposable entry; cleanup
            // must address the exact raw name or refuse, never an alias.
            guard let name = ProjectFolderScope.exactUTF8(raw), !raw.contains(0), !raw.contains(0x2f) else {
                throw ProjectProblem("A non-text path remains in the private fixture.")
            }
            if name == "." || name == ".." { continue }
            names.append(name)
            guard removed + names.count <= 4096 else { throw ProjectProblem("Private fixture cleanup reached its bounded inspection limit.") }
        }
        // Snapshot directory entries before removing anything; do not mutate
        // the directory while iterating its readdir cursor.
        for name in names {
            removed += 1
            guard removed <= 4096 else { throw ProjectProblem("Private fixture cleanup reached its bounded inspection limit.") }
            var node = stat()
            guard fstatat(descriptor, name, &node, AT_SYMLINK_NOFOLLOW) == 0, node.st_dev == device, node.st_uid == geteuid() else {
                throw ProjectProblem("An unknown or outside-device node remains in the private fixture.")
            }
            func stillNamed() -> Bool {
                var current = stat()
                return fstatat(descriptor, name, &current, AT_SYMLINK_NOFOLLOW) == 0 && sameNode(current, node)
            }
            let mode = node.st_mode & S_IFMT
            if mode == S_IFDIR {
                let child = openat(descriptor, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard child >= 0 else { throw ProjectProblem("A private fixture child directory changed.") }
                defer { close(child) }
                var opened = stat()
                guard fstat(child, &opened) == 0, sameNode(opened, node) else { throw ProjectProblem("A private fixture child was substituted.") }
                try clear(child, device: device, depth: depth + 1, removed: &removed)
                guard stillNamed(), unlinkat(descriptor, name, AT_REMOVEDIR) == 0 else { throw ProjectProblem("A fixture child changed before cleanup.") }
            } else if (mode == S_IFREG || mode == S_IFLNK) && node.st_nlink == 1 {
                guard stillNamed(), unlinkat(descriptor, name, 0) == 0 else { throw ProjectProblem("A fixture file changed before cleanup.") }
            } else { throw ProjectProblem("A special or multiply linked node remains in the private fixture.") }
        }
    }
}

/// This helper can only be reached with an exact, explicitly trusted plan.
/// The durable coordinator will claim each run before calling it and will
/// never replay a started run after a crash.
@MainActor
enum ProjectSubagentQualificationExecutor {
    static func run(_ plan: ProjectSubagentQualificationPlan, claim: ProjectSubagentQualificationReceipt.Claim,
                    history: ProjectSubagentHistory, isolatedRoute: ProjectSubagentIsolatedQualificationRoute? = nil,
                    stillCurrent: @escaping @MainActor () -> Bool,
                    progress: @escaping @Sendable (Data) -> Void = { _ in }) async -> ProjectSubagentQualificationRun {
        do { try history.beginQualificationInvocation(plan, claim: claim) }
        catch {
            // A refused duplicate is not a result for the active claim and
            // therefore cannot complete or stop its original invocation.
            let time = max(claim.claimedAt, Date())
            return .init(id: UUID(), kind: claim.kind, started: time, finished: time, actualExit: nil,
                         observation: .notRun, observedCount: nil, fixtureUnchanged: false,
                         originalReviewedSourcesUnchanged: false, contextUnchanged: false, outputDigest: nil,
                         outputExcerpt: "", outputClipped: false, issue: error.localizedDescription, cleanupIssue: nil)
        }
        if plan.execution.isIsolated {
            return await runIsolated(plan, id: claim.id, kind: claim.kind, claimedAt: claim.claimedAt, route: isolatedRoute,
                confirmClaim: { try history.confirmQualificationClaim(plan, claim: claim) }, stillCurrent: stillCurrent)
        }
        let started = max(claim.claimedAt, Date()), kind = claim.kind, runID = claim.id
        var copy: ProjectSubagentQualificationCopy?
        var result: ProjectProcess.Result?
        var observation = ProjectSubagentQualificationRun.Observation.notRun
        var count: Int?
        var problem: String?
        var processInvoked = false
        var trustedProof: IsolatedPythonTestReceipt?
        do {
            try Task.checkCancellation()
            try history.confirmQualificationClaim(plan, claim: claim)
            guard stillCurrent() else { throw ProjectProblem("The exact qualification context changed before launch.") }
            try await plan.fixture.sourceAuthority.validate()
            guard stillCurrent() else { throw ProjectProblem("The exact qualification context changed while checking source eligibility.") }
            try plan.fixture.validateSources()
            let prepared = try ProjectSubagentQualificationCopy.make(plan, kind: kind)
            copy = prepared
            try Task.checkCancellation()
            guard stillCurrent(), prepared.unchanged else { throw ProjectProblem("The reviewed fixture or context changed before launch.") }
            try await plan.fixture.sourceAuthority.validate()
            guard stillCurrent(), prepared.unchanged else { throw ProjectProblem("The reviewed fixture or context changed while checking source eligibility.") }
            try plan.fixture.validateSources()
            try history.confirmQualificationClaim(plan, claim: claim)
            processInvoked = true
            let actual = try await prepared.command.run(progress: progress)
            result = actual
            let observed = ProjectTestObservation.examine(requestID: runID, commandLine: prepared.command.commandLine, runner: .python,
                actualExit: actual.status, output: actual.text, reviewedSource: prepared.test, reviewedName: plan.test.name)
            let digest = CatalogPythonIdentity.sourceDigest(prepared.test)
            let suite = CatalogPythonIdentity.suite(in: prepared.test, method: plan.test.name)
            trustedProof = IsolatedPythonTestReceipt.qualificationTrustedProof(output: actual.text, path: prepared.test.id,
                suite: suite, method: plan.test.name, digest: digest)
            switch observed.execution {
            case .positive(let matched):
                // Root's exact fixed trusted harness directly loads one
                // reviewed class/method. Preserve its typed marker as well
                // as the corroborating one-test runner observation.
                count = matched
                observation = matched == 1 && trustedProof?.qualificationVerified(exit: actual.status) == true &&
                    CatalogPythonIdentity.exactExecution(output: actual.text, sourcePath: prepared.test.id, method: plan.test.name,
                                                         suite: suite, digest: digest, exit: actual.status) ? .executedOne : .unconfirmed
            case .noTests: count = 0; observation = .noMatch
            case .unconfirmed: observation = .unconfirmed
            }
            if actual.reviewedSourceUnchanged != true { problem = "The selected test source changed during the private fixture run." }
        } catch is CancellationError {
            observation = processInvoked ? .interrupted : .notRun
            problem = "Qualification stopped; no successful result inferred."
        } catch {
            if processInvoked { observation = .interrupted }
            problem = String(decoding: error.localizedDescription.utf8.prefix(4093), as: UTF8.self)
        }
        let unchanged = copy?.unchanged ?? false
        let originalUnchanged = await originalEvidenceUnchanged(plan, stillCurrent: stillCurrent)
        let context = stillCurrent()
        let cleanupIssue = copy.flatMap { ProjectSubagentQualificationCopy.cleanup($0.root) }
        let output = result?.data ?? Data()
        let decoded = String(decoding: output, as: UTF8.self)
        let excerpt = String(decoding: decoded.utf8.prefix(12 * 1024 - 3), as: UTF8.self)
        return .init(id: runID, kind: kind, started: started, finished: max(started, Date()), actualExit: result?.status,
                     observation: observation, observedCount: count, fixtureUnchanged: unchanged,
                     originalReviewedSourcesUnchanged: originalUnchanged, contextUnchanged: context,
                     outputDigest: result.map { Data(SHA256.hash(data: $0.data)) }, outputExcerpt: excerpt,
                     outputClipped: decoded.utf8.count > excerpt.utf8.count, issue: problem, cleanupIssue: cleanupIssue, trustedProof: trustedProof)
    }

    private static func originalEvidenceUnchanged(_ plan: ProjectSubagentQualificationPlan,
                                                  stillCurrent: @MainActor () -> Bool) async -> Bool {
        do {
            guard stillCurrent() else { return false }
            try await plan.fixture.sourceAuthority.validate()
            guard stillCurrent() else { return false }
            try plan.fixture.validateSources()
            return true
        } catch { return false }
    }

    static func runMatrix(_ matrix: ProjectSubagentQualificationMatrixPlan, claim: ProjectSubagentQualificationMatrixReceipt.Claim,
                          history: ProjectSubagentHistory, route: ProjectSubagentIsolatedQualificationRoute,
                          stillCurrent: @escaping @MainActor () -> Bool) async throws -> ProjectSubagentQualificationRun {
        guard let plan = matrix.plan(at: claim.step), plan.execution.isIsolated else {
            throw ProjectProblem("The exact matrix claim has no approved restricted payload.")
        }
        try history.beginMatrixInvocation(matrix, claim: claim)
        return await runIsolated(plan, id: claim.id, kind: claim.kind, claimedAt: claim.claimedAt, route: route,
            confirmClaim: { try history.confirmMatrixClaim(matrix, claim: claim) }, stillCurrent: stillCurrent)
    }

    private static func runIsolated(_ plan: ProjectSubagentQualificationPlan, id: UUID,
                                    kind: ProjectSubagentQualificationRun.Kind, claimedAt: Date,
                                    route: ProjectSubagentIsolatedQualificationRoute?, confirmClaim: @MainActor () throws -> Void,
                                    stillCurrent: @escaping @MainActor () -> Bool) async -> ProjectSubagentQualificationRun {
        let started = max(claimedAt, Date())
        var returned: IsolatedPythonObservation?
        var proof: ProjectSubagentIsolatedRunProof?
        var observation = ProjectSubagentQualificationRun.Observation.notRun
        var count: Int?
        var problem: String?
        var invoked = false
        do {
            try Task.checkCancellation()
            guard let route else { throw ProjectProblem("The reviewed restricted Python service is unavailable. No trusted fallback was attempted.") }
            try confirmClaim()
            guard stillCurrent() else { throw ProjectProblem("The exact qualification context changed before dispatch.") }
            try await route.validate(plan.execution)
            try Task.checkCancellation()
            guard stillCurrent() else { throw ProjectProblem("The exact qualification context changed while verifying the worker.") }
            try await plan.fixture.sourceAuthority.validate()
            guard stillCurrent() else { throw ProjectProblem("The exact qualification context changed while checking source eligibility.") }
            try plan.fixture.validateSources()
            try confirmClaim()
            let request = try plan.isolatedRequest(kind: kind, id: id)
            invoked = true
            let actual = try await withTaskCancellationHandler(operation: { try await route.run(request) },
                onCancel: { Task { _ = await route.cancel(request.id) } })
            let retained = ProjectSubagentIsolatedRunProof(actual)
            let requestedPaths = Set(request.files.map { Data($0.path.utf8) })
            guard plan.execution.matches(actual), retained.matches(execution: plan.execution, claimID: id),
                  actual.output.utf8.count <= IsolatedPythonLimits.maximumOutputBytes,
                  actual.changedPaths.allSatisfy({ requestedPaths.contains(Data($0.utf8)) }),
                  actual.receipt.map({ $0.matches(request) }) ?? true else {
                throw ProjectProblem("The restricted worker response did not match the exact approved runtime or fixture request. No successful test evidence was accepted.")
            }
            returned = actual; proof = retained
            if actual.verifiedNamedExecution(request) && retained.verified(selection: request.selection, sourceDigest: request.sourceDigest ?? "") {
                observation = .executedOne; count = 1
            } else if actual.outcome == .cancelled || actual.outcome == .timeout || actual.outcome == .outputLimit || actual.outcome == .resourceLimit || actual.outcome == .cleanupUncertain {
                observation = .interrupted
            } else if actual.outcome == .rejected || actual.outcome == .launchFailed {
                observation = actual.exitCode == nil ? .notRun : .unconfirmed
            } else if actual.exitCode != nil && actual.receipt?.matches(request) == true && actual.receipt?.testsRun == 0 {
                observation = .noMatch; count = 0
            } else { observation = .unconfirmed }
            if let issue = actual.issue { problem = String(decoding: issue.utf8.prefix(4093), as: UTF8.self) }
        } catch is CancellationError {
            observation = invoked ? .interrupted : .notRun; problem = "Restricted qualification stopped; no successful result inferred."
        } catch {
            observation = invoked ? .interrupted : .notRun
            problem = String(decoding: error.localizedDescription.utf8.prefix(4093), as: UTF8.self)
        }
        let output = returned?.output ?? ""
        let excerpt = String(decoding: output.utf8.prefix(12 * 1024 - 3), as: UTF8.self)
        let unchanged = returned?.outcome == .exited && returned?.changedPaths.isEmpty == true
        let cleanupIssue: String? = returned.map { $0.cleanupConfirmed ? nil : "Restricted worker cleanup was not confirmed." } ?? (invoked ? "No exact restricted worker cleanup receipt was received." : nil)
        return .init(id: id, kind: kind, started: started, finished: max(started, Date()), actualExit: returned?.exitCode,
            observation: observation, observedCount: count, fixtureUnchanged: unchanged,
            originalReviewedSourcesUnchanged: await originalEvidenceUnchanged(plan, stillCurrent: stillCurrent), contextUnchanged: stillCurrent(),
            outputDigest: returned.map { Data(SHA256.hash(data: Data($0.output.utf8))) }, outputExcerpt: excerpt,
            outputClipped: output.utf8.count > excerpt.utf8.count, issue: problem, cleanupIssue: cleanupIssue, isolatedProof: proof)
    }

}


/// Explicit two-process orchestration. A durable claim exists before every
/// copy/launch. A failed or unconfirmed baseline stops the sequence; no
/// retry or additional check is ever inferred from model text or output.
@MainActor
final class ProjectSubagentQualificationCoordinator: ObservableObject {
    @Published private(set) var receipt: ProjectSubagentQualificationReceipt?
    @Published private(set) var issue: String?
    @Published private(set) var running = false
    @Published private(set) var progress = ""
    @Published private(set) var currentKind: ProjectSubagentQualificationRun.Kind?
    private var task: Task<Void, Never>?
    private var currentClaimID: UUID?

    func start(_ plan: ProjectSubagentQualificationPlan, history: ProjectSubagentHistory, index: ProjectIndex,
               scope: ProjectSubagentScope, session: String?, isolatedRoute: ProjectSubagentIsolatedQualificationRoute? = nil,
               stillCurrent: @escaping @MainActor () -> Bool) {
        guard !running, task == nil else { return }
        running = true; receipt = nil; issue = nil; progress = ""
        task = Task { [weak self] in
            guard let self else { return }
            await self.run(plan, history: history, index: index, scope: scope, session: session, isolatedRoute: isolatedRoute, stillCurrent: stillCurrent)
            self.task = nil
        }
    }
    func stop() { task?.cancel() }

    func run(_ plan: ProjectSubagentQualificationPlan, history: ProjectSubagentHistory, index: ProjectIndex,
             scope: ProjectSubagentScope, session: String?, isolatedRoute: ProjectSubagentIsolatedQualificationRoute? = nil,
             stillCurrent: @escaping @MainActor () -> Bool) async {
        running = true; receipt = nil; issue = nil; progress = ""
        var acquired = false
        defer {
            currentClaimID = nil; currentKind = nil; running = false
            if acquired { history.finishQualificationLease(plan.id) }
        }
        do {
            try Task.checkCancellation()
            guard stillCurrent() else { throw ProjectProblem("The exact qualification context changed before approval.") }
            if plan.execution.isIsolated {
                guard let isolatedRoute else { throw ProjectProblem("The exact restricted Python route is unavailable. No fallback was selected.") }
                try await isolatedRoute.validate(plan.execution)
                try Task.checkCancellation()
                guard stillCurrent() else { throw ProjectProblem("The qualification context changed before approval.") }
            }
            try await plan.fixture.sourceAuthority.validate()
            guard stillCurrent() else { throw ProjectProblem("The exact qualification context changed before recording approval.") }
            try history.beginQualification(plan, index: index, scope: scope, session: session)
            acquired = true
            receipt = history.qualification(plan.id, in: scope)
            for kind in ProjectSubagentQualificationRun.Kind.allCases {
                try Task.checkCancellation()
                guard stillCurrent() else { throw ProjectProblem("The qualification context changed; no further fixture process was sent.") }
                if plan.execution.isIsolated {
                    guard let isolatedRoute else { throw ProjectProblem("The exact restricted Python route is unavailable. No fallback ran.") }
                    try await isolatedRoute.validate(plan.execution)
                    try Task.checkCancellation()
                    guard stillCurrent() else { throw ProjectProblem("The qualification context changed; no additional fixture process was dispatched.") }
                }
                try await plan.fixture.sourceAuthority.validate()
                guard stillCurrent() else { throw ProjectProblem("The qualification context changed before the next process.") }
                try plan.fixture.validateSources()
                let claim = try history.claimQualification(plan, kind: kind)
                currentClaimID = claim.id; currentKind = kind; progress = ""
                receipt = history.qualification(plan.id, in: scope)
                let result = await ProjectSubagentQualificationExecutor.run(plan, claim: claim, history: history, isolatedRoute: isolatedRoute, stillCurrent: stillCurrent) { [weak self] bytes in
                    Task { @MainActor in
                        guard let self, self.currentClaimID == claim.id else { return }
                        let chunk = String(decoding: bytes, as: UTF8.self)
                        let available = max(0, 12 * 1024 - self.progress.utf8.count - 3)
                        if available > 0 { self.progress += String(decoding: chunk.utf8.prefix(available), as: UTF8.self) }
                    }
                }
                currentClaimID = nil
                // Even a canceled process gets its exact actual observation
                // saved, before considering any additional dispatch.
                try history.completeQualification(plan, claim: claim, result: result)
                receipt = history.qualification(plan.id, in: scope)
                if kind == .baseline && receipt?.phase != .baselineComplete { break }
            }
        } catch {
            let reason = Task.isCancelled ? "Qualification stopped; no further private fixture process was dispatched." : error.localizedDescription
            issue = reason
            // A refused competing invocation never owns this plan's
            // writer. Only the invocation that acquired the durable lease
            // can stop or release the active receipt.
            if acquired {
                do { try history.stopQualification(plan, reason: reason, interrupted: Task.isCancelled) }
                catch { issue = reason + " The local terminal receipt could not be saved; inspect history before retrying." }
                receipt = history.qualification(plan.id, in: scope)
            }
        }
    }
}
