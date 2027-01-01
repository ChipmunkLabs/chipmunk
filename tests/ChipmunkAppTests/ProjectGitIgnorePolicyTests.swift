import Foundation
import Testing
@testable import ChipmunkApp

struct ProjectGitIgnorePolicyTests {
    private func commit(_ f: ScratchProject) async throws {
        let tree = try await f.git(["write-tree"]).trimmingCharacters(in: .whitespacesAndNewlines)
        let head = try await f.git(["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit-tree", tree, "-m", "Fixture"]).trimmingCharacters(in: .whitespacesAndNewlines)
        _ = try await f.git(["update-ref", "refs/heads/sample", head])
    }
    private func baseline(_ f: ScratchProject) async throws -> ProjectFolderScope {
        try f.write("tracked.txt", "tracked fixture\n")
        _ = try await f.git(["init", "--quiet", "--initial-branch=sample"])
        _ = try await f.git(["add", "--", "tracked.txt"])
        try await commit(f)
        return try ProjectFolderScope(f.url)
    }
    private func indexBytes(_ f: ScratchProject) throws -> Data {
        try Data(contentsOf: f.url.appendingPathComponent(".git/index"))
    }

    @Test func localIgnoreRulesAndNegationAgreeAcrossSourceIndexAndGitCandidates() async throws {
        let f = ScratchProject(); defer { f.cleanup() }
        let root = try await baseline(f)
        try f.write(".gitignore", "tracked.txt\n/root-only.txt\ncache/*.txt\n!cache/keep.txt\n")
        try f.write("tracked.txt", "tracked remains visible despite ignore\n")
        try f.write("root-only.txt", "ignored root fixture\n")
        try f.write("folder/root-only.txt", "anchored path exception\n")
        try f.write("cache/dropped.txt", "ignored cache fixture\n")
        try f.write("cache/keep.txt", "negated path fixture\n")
        try f.write("sub/.gitignore", "nested-ignore.txt\n")
        try f.write("sub/nested-ignore.txt", "nested ignored fixture\n")
        try f.write("sub/keep.txt", "allowed nested fixture\n")
        try f.write(".git/info/exclude", "local-only.txt\n")
        try f.write("local-only.txt", "ignored local exclude fixture\n")
        try f.write("external-only.txt", "not hidden by external rules\n")
        let external = f.parent.appendingPathComponent("global-ignore")
        try Data("external-only.txt\n".utf8).write(to: external)
        _ = try await f.git(["config", "core.excludesFile", external.path])
        let before = try indexBytes(f)
        let index = try await ProjectIndex.load(root)
        #expect(index.issue == nil)
        let candidates = try await ProjectGitChanges(root: root).capture(includeCandidates: true)
        let expected = ["cache/keep.txt", "external-only.txt", "folder/root-only.txt", "sub/keep.txt"]
        #expect(index.entries.filter { $0.change == .untracked }.map(\.id).sorted() == expected)
        #expect(candidates.rows(in: .candidates).map(\.path).sorted() == expected)
        #expect(index.entries.first { $0.id == "tracked.txt" }?.change == .modified)
        #expect(candidates.rows(in: .unstaged).contains { $0.path == "tracked.txt" })
        #expect(!index.entries.contains { $0.id == "local-only.txt" || $0.id == "root-only.txt" })
        #expect(try indexBytes(f) == before)
        #expect(try Data(contentsOf: external) == Data("external-only.txt\n".utf8))
    }

    @Test func repositoryChildAndGitfileNeverFallBackToUnfilteredSourceIndex() async throws {
        let f = ScratchProject(); defer { f.cleanup() }
        let root = try await baseline(f)
        try f.write(".gitignore", "sub/ignored.txt\n")
        try f.write("sub/ignored.txt", "ignored fixture\n")
        try f.write("sub/allowed.txt", "allowed fixture\n")
        let sub = try ProjectFolderScope(root.url.appendingPathComponent("sub"))
        let index = try await ProjectIndex.load(sub)
        #expect(index.entries.isEmpty && index.partial && index.sourceScopeBlocked)
        #expect(index.issue?.contains("inside a Git repository") == true)
        await #expect(throws: ProjectProblem.self) { try await index.currentEligibleEntries() }
        let parent = try await ProjectIndex.load(root)
        #expect(parent.entries.contains { $0.id == "sub/allowed.txt" })
        #expect(!parent.entries.contains { $0.id == "sub/ignored.txt" })

        let g = ScratchProject(); defer { g.cleanup() }
        try g.write(".git", "gitdir: /not-an-authorized-repository\n")
        try g.write("unsafe.txt", "gitfile fixture\n")
        let unsupported = try await ProjectIndex.load(ProjectFolderScope(g.url))
        #expect(unsupported.entries.isEmpty && unsupported.partial && unsupported.sourceScopeBlocked)
        #expect(unsupported.issue?.contains("gitfile") == true)
    }

    @Test func plainFolderPrunesNestedRepositoryBeforeTraversalAndSearchRechecksNewBoundary() async throws {
        let f = ScratchProject(); defer { f.cleanup() }
        try f.write("ordinary.txt", "plain fixture\n")
        try f.write("existing/inside.txt", "inside nested fixture\n")
        try f.write("newly-nested/previous.txt", "previously plain fixture\n")
        let existingRepo = f.url.appendingPathComponent("existing")
        let git = try await ProjectProcess(executable: "/usr/bin/git", arguments: ["init", "--quiet"], directory: existingRepo, git: true).run()
        #expect(git.status == 0)
        let root = try ProjectFolderScope(f.url)
        let index = try await ProjectIndex.load(root)
        #expect(Set(index.entries.map(\.id)) == ["ordinary.txt", "newly-nested/previous.txt"])
        #expect(index.partial && !index.sourceScopeBlocked && index.issue?.contains("Excluded 1 nested") == true)
        try f.write("newly-nested/.git", "gitdir: /not-authorized\n")
        let search = try await index.search("previously plain", inside: true, changedOnly: false)
        #expect(search.0.isEmpty)
        let refreshed = try await ProjectIndex.load(root)
        #expect(refreshed.entries.map(\.id) == ["ordinary.txt"])
        #expect(refreshed.issue?.contains("Excluded 2 nested") == true)
    }

    @Test func invalidLocalExcludeOrIndexCannotExposeFallbackCandidates() async throws {
        let f = ScratchProject(); defer { f.cleanup() }
        let root = try await baseline(f)
        try f.write("candidate.txt", "candidate fixture\n")
        let exclude = f.url.appendingPathComponent(".git/info/exclude")
        try FileManager.default.removeItem(at: exclude)
        let external = f.parent.appendingPathComponent("outside-exclude")
        try Data("candidate.txt\n".utf8).write(to: external)
        try FileManager.default.createSymbolicLink(at: exclude, withDestinationURL: external)
        let before = try indexBytes(f)
        let index = try await ProjectIndex.load(root)
        #expect(index.entries.isEmpty && index.partial && index.sourceScopeBlocked && index.issue?.contains("No unfiltered files") == true)
        let service = try ProjectGitChanges(root: root)
        await #expect(throws: ProjectProblem.self) { try await service.capture(includeCandidates: true) }
        #expect(try await service.capture().rows(in: .candidates).isEmpty)
        #expect(try indexBytes(f) == before)
        #expect(try Data(contentsOf: external) == Data("candidate.txt\n".utf8))
        try FileManager.default.removeItem(at: exclude)
        try Data().write(to: exclude)
        try Data("invalid index bytes".utf8).write(to: f.url.appendingPathComponent(".git/index"))
        let invalid = try await ProjectIndex.load(root)
        #expect(invalid.entries.isEmpty && invalid.partial)
        #expect(invalid.issue?.contains("No unfiltered files") == true)
    }

    @Test func ignoreChangedAfterCaptureBlocksReviewExportAndSearch() async throws {
        let f = ScratchProject(); defer { f.cleanup() }
        let root = try await baseline(f)
        try f.write("candidate.txt", "new candidate fixture content\n")
        let service = try ProjectGitChanges(root: root)
        let sourceIndex = try await ProjectIndex.load(root)
        let entry = try #require(sourceIndex.entries.first { $0.id == "candidate.txt" })
        let snapshot = try await service.capture(includeCandidates: true)
        let row = try #require(snapshot.rows(in: .candidates).first)
        let export = try await service.preparePatchExport([row], in: snapshot)
        #expect(try await service.difference(row, in: snapshot).patch?.text.contains("new candidate fixture content") == true)
        try f.write(".gitignore", "candidate.txt\n")
        await #expect(throws: ProjectProblem.self) { try await service.difference(row, in: snapshot) }
        await #expect(throws: ProjectProblem.self) { try await service.prepareBundle([row], in: snapshot) }
        await #expect(throws: ProjectProblem.self) { try await service.preparePatchExport([row], in: snapshot) }
        await #expect(throws: ProjectProblem.self) { try await service.revalidatePatchExport(export, in: snapshot) }
        await #expect(throws: ProjectProblem.self) { try await sourceIndex.difference(for: entry, current: root.read(entry.id)) }
        #expect(try await sourceIndex.search("candidate", inside: true, changedOnly: false).0.isEmpty)
        #expect(try await service.capture(includeCandidates: true).rows(in: .candidates).isEmpty)
        #expect(!((try await ProjectIndex.load(root)).entries.contains { $0.id == "candidate.txt" }))
    }

    @Test func linkedAndSplitIndexNeverFallBackToPhysicalSources() async throws {
        let f = ScratchProject(); defer { f.cleanup() }
        let root = try await baseline(f)
        try f.write("candidate.txt", "fixture candidate\n")
        let actual = f.url.appendingPathComponent(".git/index")
        let displaced = f.parent.appendingPathComponent("real-index")
        let bytes = try indexBytes(f)
        try FileManager.default.moveItem(at: actual, to: displaced)
        try FileManager.default.createSymbolicLink(at: actual, withDestinationURL: displaced)
        let linked = try await ProjectIndex.load(root)
        #expect(linked.entries.isEmpty && linked.partial && linked.issue?.contains("linked") == true)
        #expect(try Data(contentsOf: displaced) == bytes)
        try FileManager.default.removeItem(at: actual)
        try FileManager.default.moveItem(at: displaced, to: actual)
        _ = try await f.git(["update-index", "--split-index"])
        let split = try await ProjectIndex.load(root)
        #expect(split.entries.isEmpty && split.partial && split.sourceScopeBlocked && split.issue?.contains("split") == true)
        let before = try indexBytes(f)
        await #expect(throws: ProjectProblem.self) { try await ProjectGitChanges(root: root).capture(includeCandidates: true) }
        #expect(try indexBytes(f) == before)
    }

    @Test func sourceEligibilityFencesExternalStagingAndIgnoredHeadOnlyPhysicalFiles() async throws {
        let f = ScratchProject(); defer { f.cleanup() }
        let root = try await baseline(f)
        try f.write("new.txt", "untracked candidate fixture\n")
        let index = try await ProjectIndex.load(root)
        let tracked = try #require(index.entries.first { $0.id == "tracked.txt" })
        let candidate = try #require(index.entries.first { $0.id == "new.txt" })
        #expect(tracked.gitEligibility == .tracked && candidate.gitEligibility == .untracked)
        try await index.validateCurrentEligibility([tracked, candidate])
        _ = try await f.git(["add", "--", "new.txt"])
        await #expect(throws: ProjectProblem.self) { try await index.validateCurrentEligibility([candidate]) }
        #expect(try await index.currentEligibleEntries().map(\.id) == ["tracked.txt"])
        try f.write(".gitignore", "tracked.txt\n")
        // Disposable fixture only: remove tracked index entry, retaining the
        // physical file. A committed HEAD version still exists, but the now
        // ignored physical version must never fall back into source indexing.
        _ = try await f.git(["rm", "--cached", "--", "tracked.txt"])
        await #expect(throws: ProjectProblem.self) { try await index.validateCurrentEligibility([tracked]) }
        let refreshed = try await ProjectIndex.load(root)
        #expect(!refreshed.entries.contains { $0.id == "tracked.txt" })
        #expect(refreshed.entries.first { $0.id == "new.txt" }?.gitEligibility == .tracked)
        #expect(try root.read("tracked.txt").text == "tracked fixture\n")
    }

    @Test func legacySourceDifferenceRefusesStaleIndexAndHeadEvenWithSameEligiblePaths() async throws {
        let f = ScratchProject(); defer { f.cleanup() }
        let root = try await baseline(f)
        try f.write("tracked.txt", "working change\n")
        let index = try await ProjectIndex.load(root)
        let entry = try #require(index.entries.first { $0.id == "tracked.txt" })
        let reviewed = try root.read(entry.id)
        #expect(try await index.difference(for: entry, current: reviewed)?.files.first?.text.contains("+working change") == true)
        try f.write("tracked.txt", "later working bytes\n")
        await #expect(throws: ProjectProblem.self) { try await index.difference(for: entry, current: reviewed) }
        _ = try await f.git(["add", "--", "tracked.txt"])
        // Source remains physically and Git-eligible, but this exact review
        // needs a refreshed index comparison.
        try await index.validateCurrentEligibility([entry])
        await #expect(throws: ProjectProblem.self) {
            try await index.difference(for: entry, current: root.read(entry.id))
        }
        let staged = try await ProjectIndex.load(root)
        let stagedEntry = try #require(staged.entries.first { $0.id == "tracked.txt" })
        try await commit(f)
        try await staged.validateCurrentEligibility([stagedEntry])
        await #expect(throws: ProjectProblem.self) {
            try await staged.difference(for: stagedEntry, current: root.read(stagedEntry.id))
        }
    }

    @Test func strictNULInventoryRejectsMalformedOrDuplicateRecordsAndSkipsProtected() throws {
        #expect(throws: ProjectProblem.self) { try ProjectGitIgnorePolicy.parse(Data("unterminated".utf8)) }
        #expect(throws: ProjectProblem.self) { try ProjectGitIgnorePolicy.parse(Data("same.txt\u{0}same.txt\u{0}".utf8)) }
        #expect(throws: ProjectProblem.self) { try ProjectGitIgnorePolicy.parse(Data("same.txt\u{0}\u{0}".utf8)) }
        let result = try ProjectGitIgnorePolicy.parse(Data("normal.txt\u{0}.env\u{0}nested/\u{0}../outside.txt\u{0}".utf8))
        #expect(result.contains("normal.txt") && !result.contains(".env") && !result.contains("../outside.txt"))
        #expect(result.partial && result.paths.count == 1)
    }
}
