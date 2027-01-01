import Foundation
import CryptoKit

/// Local, heuristic test declaration catalog. It reads only bounded text
/// files already in the owner's indexed project. No compiler, model, shell,
/// filesystem write or outside path access is used by discovery.
struct ProjectTestCatalog: Sendable {
    struct Candidate: Identifiable, Equatable, Sendable {
        let path: String
        let line: Int
        let name: String
        let runner: ProjectCheck
        var id: String { path + ":" + String(line) + ":" + runner.rawValue + ":" + name }
        struct Identity: Hashable, Sendable {
            let path: Data
            let line: Int
            let runner: String
            let name: Data
        }
        var identityKey: Identity { .init(path: CodingExactPath.key(path), line: line, runner: runner.rawValue, name: Data(name.utf8)) }
        static func == (lhs: Self, rhs: Self) -> Bool { lhs.identityKey == rhs.identityKey }
    }

    /// Keep source versions keyed by the exact indexed path bytes. Existing
    /// callers may request a String path, but canonical aliases never select
    /// or overwrite a different captured file.
    struct Snapshots: Sendable {
        private var files: [Data: ProjectFile] = [:]
        subscript(path: String) -> ProjectFile? {
            get { files[CodingExactPath.key(path)] }
            set { files[CodingExactPath.key(path)] = newValue }
        }
        var keys: [String] { files.values.map(\.id) }
        var values: [ProjectFile] { Array(files.values) }
        var count: Int { files.count }
    }
    struct Selected {
        let candidate: Candidate
        let file: ProjectFile
        let command: ProjectProcess
    }
    static let maxFiles = 96
    static let maxFileBytes = 64 * 1024
    static let maxSourceBytes = 768 * 1024
    static let maxCandidates = 400
    enum Language: String, CaseIterable, Identifiable, Sendable {
        case swift = "Swift", python = "Python", rust = "Rust", go = "Go", node = "Node", java = "Java", dotnet = ".NET"
        var id: Self { self }
    }
    /// Terms are only ever compared with already-indexed path/name strings.
    /// In particular a typed absolute or relative path is never opened.
    struct Scope: Equatable, Sendable {
        let path: String
        let name: String
        let language: Language?
        init(path: String = "", name: String = "", language: Language? = nil) {
            self.path = path.trimmingCharacters(in: .whitespacesAndNewlines)
            self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            self.language = language
        }
        var valid: Bool { path.utf8.count <= 512 && name.utf8.count <= 512 }
        var filtered: Bool { !path.isEmpty || !name.isEmpty || language != nil }
        fileprivate func includes(path value: String, language kind: Language) -> Bool {
            (language == nil || language == kind) && (path.isEmpty || value.localizedCaseInsensitiveContains(path))
        }
        fileprivate func includes(name value: String) -> Bool {
            name.isEmpty || value.localizedCaseInsensitiveContains(name)
        }
    }
    /// A continued page cannot cross a different root, index or ordered
    /// scope. Resume inside one declaration-heavy file only when its exact
    /// source version is unchanged (a new file version needs a new scan).
    struct Cursor: Equatable, Sendable {
        fileprivate let root: ProjectFolderScope
        fileprivate let indexID: UUID
        fileprivate let scope: Scope
        fileprivate let orderedPathsDigest: Data
        fileprivate let fileOffset: Int
        fileprivate let candidateOffset: Int
        fileprivate let sourceVersion: CodingSourceVersion?
        fileprivate let skippedBefore: Int
    }
    let root: ProjectFolderScope
    let indexID: UUID
    let entries: [Candidate]
    let snapshots: Snapshots
    let inspectedFiles: Int
    let skippedFiles: Int
    let partial: Bool
    let scope: Scope
    let startFile: Int
    let endFile: Int
    let totalFiles: Int
    let attemptedFiles: Int
    let sourceBytes: Int
    let skippedBefore: Int
    let indexPartial: Bool
    let continuation: Cursor?

    var accumulatedSkippedFiles: Int { skippedBefore + skippedFiles }
    var coverageLabel: String {
        guard totalFiles > 0 else { return "No indexed files match this scope" }
        return "Indexed files \(min(totalFiles, startFile + 1))–\(max(startFile + 1, endFile)) of \(totalFiles)"
    }

    private static func family(_ path: String) -> Language? {
        let parts = ProjectFolderScope.rawPathParts(path).map { $0.lowercased() }
        guard let name = parts.last else { return nil }
        let tests = parts.dropLast().contains { ["test", "tests", "spec", "specs", "__tests__"].contains($0) || $0.hasSuffix("tests") }
        switch (name as NSString).pathExtension {
        case "swift" where tests || name.hasSuffix("tests.swift"): return .swift
        case "py" where tests || name.hasPrefix("test_") || name.hasSuffix("_test.py"): return .python
        case "rs" where tests || parts.first == "src": return .rust
        case "go" where name.hasSuffix("_test.go"): return .go
        case "js", "mjs", "cjs":
            return tests || name.contains(".test.") || name.contains(".spec.") ? .node : nil
        case "java" where tests || name.hasSuffix("test.java") || name.hasSuffix("tests.java"): return .java
        case "cs" where tests || name.hasSuffix("tests.cs") || name.hasSuffix("test.cs"): return .dotnet
        default: return nil
        }
    }
    /// App-facing discovery preflight. Existing pure bounded catalog
    /// parsing stays synchronous for exact local fixture/receipt use.
    static func loadReviewed(index: ProjectIndex, scope: Scope = .init(), cursor: Cursor? = nil) async throws -> Self {
        guard scope.valid else { throw ProjectProblem("Use path and declaration filters up to 512 UTF-8 bytes.") }
        let candidates = index.entries.filter { entry in
            guard !entry.missing, ProjectFolderScope.permitted(entry.id), let kind = family(entry.id) else { return false }
            return scope.includes(path: entry.id, language: kind)
        }
        try await index.validateCurrentEligibility(candidates)
        try Task.checkCancellation()
        let page = try load(index: index, scope: scope, cursor: cursor)
        let selectedPaths = Set(page.entries.map { CodingExactPath.key($0.path) })
        try await index.validateCurrentEligibility(candidates.filter { selectedPaths.contains(CodingExactPath.key($0.id)) })
        try Task.checkCancellation()
        return page
    }

    static func load(index: ProjectIndex, scope: Scope = .init(), cursor: Cursor? = nil) throws -> Self {
        guard scope.valid else { throw ProjectProblem("Use path and declaration filters up to 512 UTF-8 bytes.") }
        try Task.checkCancellation()
        let descriptor = try index.root.openRoot(); close(descriptor)
        let available = index.entries.filter { !$0.missing && ProjectFolderScope.permitted($0.id) }
            .compactMap { entry -> (ProjectEntry, Language)? in
                family(entry.id).flatMap { kind in scope.includes(path: entry.id, language: kind) ? (entry, kind) : nil }
            }
            // Explicit test folders first; stable order makes every indexed
            // eligible tail path reachable through owner-requested pages.
            .sorted { a, b in
                let aTest = a.0.id.lowercased().contains("test")
                let bTest = b.0.id.lowercased().contains("test")
                if aTest != bTest { return aTest }
                if a.0.id != b.0.id { return a.0.id < b.0.id }
                return a.0.id.utf8.lexicographicallyPrecedes(b.0.id.utf8)
            }
        // Include the indexed runner preference in the exact ordered
        // metadata identity, even when scope excluded the manifests.
        let indexedNames = Set(index.entries.filter { !$0.missing }.map(\.id))
        let preferMaven = indexedNames.contains("pom.xml") && !indexedNames.contains("build.gradle") && !indexedNames.contains("build.gradle.kts")
        var paths = Data([preferMaven ? 1 : 0])
        for (entry, kind) in available {
            paths.append(contentsOf: entry.id.utf8); paths.append(0)
            paths.append(contentsOf: kind.rawValue.utf8); paths.append(0)
        }
        let digest = Data(SHA256.hash(data: paths))
        if let cursor {
            guard cursor.root == index.root, cursor.indexID == index.snapshot,
                  cursor.scope == scope, cursor.orderedPathsDigest == digest,
                  available.indices.contains(cursor.fileOffset), cursor.candidateOffset >= 0,
                  (cursor.candidateOffset == 0) == (cursor.sourceVersion == nil) else {
                throw ProjectProblem("This discovery scope or project index changed. Start a new scan.")
            }
        }
        let startingFile = cursor?.fileOffset ?? 0
        let skippedBefore = cursor?.skippedBefore ?? 0
        var fileOffset = startingFile, candidateOffset = cursor?.candidateOffset ?? 0
        var pinnedSource = cursor?.sourceVersion
        var results: [Candidate] = [], snapshots = Snapshots()
        var consumed = 0, inspected = 0, skipped = 0, attempted = 0
        while fileOffset < available.count, attempted < maxFiles, results.count < maxCandidates,
              maxSourceBytes - consumed >= maxFileBytes {
            try Task.checkCancellation()
            let (entry, kind) = available[fileOffset]
            attempted += 1
            guard let file = try? index.root.read(entry.id, byteLimit: maxFileBytes) else {
                if pinnedSource != nil { throw ProjectProblem("The partially discovered test file changed. Start a new scan.") }
                // A failed text validation may still have read a full file.
                // Charge the maximum to keep the real page budget bounded.
                consumed += maxFileBytes
                skipped += 1; fileOffset += 1; candidateOffset = 0; continue
            }
            if let pinnedSource, CodingSourceVersion(file) != pinnedSource {
                throw ProjectProblem("The partially discovered test file changed. Start a new scan.")
            }
            inspected += 1; consumed += file.byteCount
            let found = declarations(in: file, language: kind, preferMaven: preferMaven)
                .filter { scope.includes(name: $0.name) }
            guard candidateOffset <= found.count else {
                throw ProjectProblem("The declaration scan changed. Start a new scan.")
            }
            let remaining = maxCandidates - results.count
            let taken = min(remaining, found.count - candidateOffset)
            if taken > 0 {
                snapshots[file.id] = file
                results += found.dropFirst(candidateOffset).prefix(taken)
            }
            if candidateOffset + taken < found.count {
                candidateOffset += taken; pinnedSource = CodingSourceVersion(file)
                break
            }
            fileOffset += 1; candidateOffset = 0; pinnedSource = nil
        }
        let next: Cursor? = fileOffset < available.count
            ? Cursor(root: index.root, indexID: index.snapshot, scope: scope, orderedPathsDigest: digest,
                     fileOffset: fileOffset, candidateOffset: candidateOffset, sourceVersion: pinnedSource,
                     skippedBefore: skippedBefore + skipped) : nil
        return .init(root: index.root, indexID: index.snapshot, entries: results, snapshots: snapshots,
                     inspectedFiles: inspected, skippedFiles: skipped,
                     partial: next != nil || skippedBefore + skipped > 0 || index.partial,
                     scope: scope, startFile: startingFile, endFile: min(available.count, fileOffset + (candidateOffset > 0 ? 1 : 0)),
                     totalFiles: available.count, attemptedFiles: attempted, sourceBytes: consumed,
                     skippedBefore: skippedBefore, indexPartial: index.partial, continuation: next)
    }
    func matches(_ index: ProjectIndex) -> Bool { root == index.root && indexID == index.snapshot }
    func duplicates(of candidate: Candidate) -> Int { entries.filter { $0.runner == candidate.runner && $0.name == candidate.name }.count }
    func source(_ candidate: Candidate, index: ProjectIndex) throws -> ProjectFile {
        guard matches(index), entries.contains(candidate), let file = snapshots[candidate.path], CodingExactPath.same(file.id, candidate.path),
              index.entries.contains(where: { CodingExactPath.same($0.id, candidate.path) && !$0.missing }),
              try root.read(candidate.path).sameVersion(as: file) else {
            throw ProjectProblem("The selected test declaration or indexed project changed. Discover tests again.")
        }
        return file
    }
    /// Exact reviewed heuristic declaration before choosing a runner.
    /// This performs freshness and duplicate checks only; it never proves
    /// execution or depends on an installed project toolchain.
    func reviewedDeclaration(_ candidate: Candidate, index: ProjectIndex) throws -> ProjectFile {
        let file = try source(candidate, index: index)
        let sameName = entries.filter { $0.runner == candidate.runner && $0.name == candidate.name }
        guard let language = Self.family(file.id) else {
            throw ProjectProblem("This file is outside supported declaration discovery.")
        }
        let local = Self.declarations(in: file, language: language, preferMaven: candidate.runner == .maven)
            .filter { $0.runner == candidate.runner && $0.name == candidate.name }
        guard local.count == 1, local.first == candidate else {
            throw ProjectProblem("This exact declaration line or unique name cannot be confirmed in the reviewed source. Discover again or choose a broader reviewed check.")
        }
        guard !sameName.contains(where: { other in
            guard other.identityKey != candidate.identityKey else { return false }
            if CodingExactPath.same(other.path, candidate.path) { return true }
            switch candidate.runner {
            // Exact-file runners can distinguish namesakes in another
            // relative path. The local declaration guard above still
            // rejects any ambiguity in the selected file itself.
            case .nodeTest, .pytest, .python: return false
            case .go: return ProjectFolderScope.rawPathParts(other.path).dropLast().map { Data($0.utf8) } ==
                ProjectFolderScope.rawPathParts(candidate.path).dropLast().map { Data($0.utf8) }
            default: return true
            }
        }) else {
            throw ProjectProblem("This runner cannot distinguish the discovered duplicate declarations. Choose a unique test or use a broader reviewed check.")
        }
        return file
    }

    func selection(_ candidate: Candidate, index: ProjectIndex) throws -> Selected {
        let file = try reviewedDeclaration(candidate, index: index)
        guard let command = candidate.runner.catalogProcess(in: root, filter: candidate.name, source: file) else {
            if candidate.runner == .swift, CatalogSwiftIdentity.suite(in: file, method: candidate.name) == nil {
                throw ProjectProblem("This Swift declaration cannot be bound to a supported exact XCTest suite. Open its source or choose a broader reviewed check; that is not proof this declaration ran.")
            }
            if candidate.runner == .cargo, CatalogRustIdentity.target(in: root, source: file, method: candidate.name) == nil {
                throw ProjectProblem("This Rust declaration cannot be bound to a supported exact package, target and test name. Open its source or choose a broader reviewed check; that is not proof this declaration ran.")
            }
            throw ProjectProblem(candidate.runner.prerequisiteHint)
        }
        return Selected(candidate: candidate, file: file, command: command)
    }

    /// Use only the read-only snapshot selected for review. No additional
    /// project discovery is needed for a two-file proposal check.
    static func unitTestMethods(in file: ProjectFile) -> [Candidate] {
        guard file.id.hasSuffix(".py") else { return [] }
        return declarations(in: file, language: .python, preferMaven: false).filter { $0.runner == .python }
    }

    private static func declarations(in file: ProjectFile, language: Language, preferMaven: Bool) -> [Candidate] {
        let pattern: String
        let runner: ProjectCheck
        switch language {
        case .swift:
            pattern = #"\bfunc\s+([A-Za-z_][A-Za-z0-9_]*)\s*\("#; runner = .swift
        case .python:
            pattern = #"^\s*(?:async\s+)?def\s+(test_[A-Za-z0-9_]+)\s*\("#
            runner = file.text.contains("unittest") && file.text.contains("TestCase") ? .python : .pytest
        case .rust:
            pattern = #"\b(?:async\s+)?fn\s+([A-Za-z_][A-Za-z0-9_]*)\s*\("#; runner = .cargo
        case .go:
            pattern = #"^\s*func\s+(Test[A-Za-z0-9_]+)\s*\("#; runner = .go
        case .node:
            // Jest/Vitest 'test' declarations are not necessarily runnable
            // with the native Node test runner, so require explicit node:test.
            guard file.text.contains("node:test") else { return [] }
            pattern = #"\b(?:test|it)\s*\(\s*['\"]([A-Za-z_][A-Za-z0-9_]*)['\"]"#; runner = .nodeTest
        case .java:
            pattern = #"\b(?:void|[A-Za-z_][A-Za-z0-9_<>]*)\s+([A-Za-z_][A-Za-z0-9_]*)\s*\("#; runner = preferMaven ? .maven : .gradle
        case .dotnet:
            pattern = #"\b(?:void|Task|[A-Za-z_][A-Za-z0-9_<>]*)\s+([A-Za-z_][A-Za-z0-9_]*)\s*\("#; runner = .dotnet
        }
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        var pendingAttribute = 0, results: [Candidate] = []
        for (offset, substring) in file.text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            var line = String(substring)
            // Preserve the reviewed source's exact BOM/version; only lexical
            // declaration matching ignores a first-line UTF-8 BOM.
            if offset == 0, line.unicodeScalars.first?.value == 0xFEFF { line.unicodeScalars.removeFirst() }
            let clean = line.trimmingCharacters(in: .whitespaces)
            guard !clean.hasPrefix("//"), !clean.hasPrefix("/*"), !clean.hasPrefix("*") else { continue }
            switch language {
            case .swift: if clean.hasPrefix("@Test") { pendingAttribute = 5 }
            case .rust: if clean.hasPrefix("#[test]") || clean.hasPrefix("#[tokio::test") { pendingAttribute = 5 }
            case .java: if clean.hasPrefix("@Test") || clean.hasPrefix("@ParameterizedTest") { pendingAttribute = 5 }
            case .dotnet: if clean.hasPrefix("[Fact") || clean.hasPrefix("[Theory") || clean.hasPrefix("[Test") { pendingAttribute = 5 }
            default: break
            }
            if let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..<line.endIndex, in: line)),
               let span = Range(match.range(at: 1), in: line) {
                let name = String(line[span])
                let qualifies: Bool
                switch language {
                case .swift: qualifies = pendingAttribute > 0 || name.hasPrefix("test")
                case .rust, .java, .dotnet: qualifies = pendingAttribute > 0
                default: qualifies = true
                }
                if qualifies && (1...128).contains(name.utf8.count) {
                    results.append(.init(path: file.id, line: offset + 1, name: name, runner: runner))
                    pendingAttribute = 0
                }
            }
            if pendingAttribute > 0 { pendingAttribute -= 1 }
        }
        return results
    }
}
