import Foundation
import Testing
@testable import ChipmunkApp

struct ProjectGitHistoryTests {
    private func commit(_ fixture: ScratchProject, parent: String? = nil, message: String) async throws -> String {
        let tree = try await fixture.git(["write-tree"]).trimmingCharacters(in: .whitespacesAndNewlines)
        var args = ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit-tree", tree]
        if let parent { args += ["-p", parent] }
        args += ["-m", message]
        return try await fixture.git(args).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func setup(_ fixture: ScratchProject) async throws -> (String, String) {
        try fixture.write("Sources/Main.swift", "old\n")
        try fixture.write("gone.txt", "delete\n")
        try fixture.write("empty.txt", "")
        try fixture.write("mode.sh", "echo unchanged\n")
        try fixture.write(".env", "not a real secret")
        _ = try await fixture.git(["init", "--quiet", "--initial-branch=sample"])
        _ = try await fixture.git(["add", "--", "Sources/Main.swift", "gone.txt", "empty.txt", "mode.sh", ".env"])
        let before = try await commit(fixture, message: "Initial fixture")
        _ = try await fixture.git(["update-ref", "refs/heads/sample", before])
        _ = try await fixture.git(["update-ref", "refs/heads/older", before])
        try fixture.write("Sources/Main.swift", "new\n")
        try fixture.write("added.txt", "addition\n")
        try fixture.write(".env", "hidden changed")
        try FileManager.default.removeItem(at: fixture.url.appendingPathComponent("gone.txt"))
        try Data([0, 1, 2]).write(to: fixture.url.appendingPathComponent("binary.dat"))
        try FileManager.default.createSymbolicLink(atPath: fixture.url.appendingPathComponent("linked.txt").path,
                                                   withDestinationPath: "Sources/Main.swift")
        _ = try await fixture.git(["add", "--", "Sources/Main.swift", "gone.txt", "added.txt", "binary.dat", "linked.txt", ".env"])
        _ = try await fixture.git(["update-index", "--chmod=+x", "mode.sh"])
        let after = try await commit(fixture, parent: before, message: "Change fixture")
        _ = try await fixture.git(["update-ref", "refs/heads/sample", after])
        _ = try await fixture.git(["update-ref", "refs/remotes/origin/sample", before])
        _ = try await fixture.git(["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
                                   "tag", "-a", "v1", before, "-m", "Fixture release"])
        return (before, after)
    }

    @Test func readsLocalRefsExactCommitsAndHistoricalDiffWithoutChangingWorktree() async throws {
        let fixture = ScratchProject()
        defer { fixture.cleanup() }
        let (before, after) = try await setup(fixture)
        try fixture.write("Sources/Main.swift", "uncommitted user edit\n")
        let root = try ProjectFolderScope(fixture.url)
        let history = try ProjectGitHistory(root: root)
        let indexBytes = try Data(contentsOf: fixture.url.appendingPathComponent(".git/index"))
        let refs = try await history.refs()
        #expect(refs.items.first?.id == "HEAD" && refs.items.first?.oid == after)
        #expect(refs.items.first { $0.id == "refs/heads/older" }?.oid == before)
        #expect(refs.items.first { $0.id == "refs/remotes/origin/sample" }?.oid == before)
        #expect(refs.items.first { $0.id == "refs/tags/v1" }?.oid == before)

        let log = try await history.commits(at: after)
        #expect(log.items.map(\.id) == [after, before])
        #expect(log.items.first?.parents == [before] && log.items.last?.parents == [])
        #expect(log.items.first?.subject == "Change fixture")

        let comparison = try await history.compare(base: before, target: after)
        #expect(comparison.changes.map(\.id) == ["Sources/Main.swift", "added.txt", "binary.dat", "gone.txt", "mode.sh"])
        #expect(comparison.omitted >= 3)
        let summary = comparison.copySummary
        #expect(summary.contains("Base: " + before) && summary.contains("Target: " + after))
        #expect(summary.contains("Modified\tSources/Main.swift") && summary.contains("Deleted\tgone.txt"))
        #expect(summary.contains("Added\tadded.txt") && !summary.contains(".env"))
        #expect(!summary.contains("uncommitted user edit") && !summary.contains("hidden changed"))
        #expect(summary.contains("not a changed-file count") && summary.utf8.count < 128 * 1024)
        let main = try #require(comparison.changes.first { $0.id == "Sources/Main.swift" })
        let patch = try #require(try await history.difference(main, in: comparison).patch)
        #expect(patch.text.contains("-old") && patch.text.contains("+new"))
        #expect(!patch.text.contains("uncommitted user edit"))
        let added = try #require(comparison.changes.first { $0.id == "added.txt" })
        let deleted = try #require(comparison.changes.first { $0.id == "gone.txt" })
        #expect(added.kind == .added && deleted.kind == .deleted)
        #expect(try await history.difference(added, in: comparison).patch?.text.contains("+addition") == true)
        #expect(try await history.difference(deleted, in: comparison).patch?.text.contains("-delete") == true)
        let mode = try #require(comparison.changes.first { $0.id == "mode.sh" })
        #expect(mode.kind == .mode)
        #expect(try await history.difference(mode, in: comparison).patch?.text.contains("new mode 100755") == true)
        let binary = try #require(comparison.changes.first { $0.id == "binary.dat" })
        await #expect(throws: ProjectProblem.self) { try await history.difference(binary, in: comparison) }

        #expect(try Data(contentsOf: fixture.url.appendingPathComponent(".git/index")) == indexBytes)
        #expect(try root.read("Sources/Main.swift").text == "uncommitted user edit\n")
        #expect(try await fixture.git(["rev-parse", "HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines) == after)
    }

    @Test func refusesRefExpressionsAndForeignComparison() async throws {
        let fixture = ScratchProject()
        let other = ScratchProject()
        defer { fixture.cleanup(); other.cleanup() }
        let (before, after) = try await setup(fixture)
        _ = try await setup(other)
        let history = try ProjectGitHistory(root: ProjectFolderScope(fixture.url))
        let otherHistory = try ProjectGitHistory(root: ProjectFolderScope(other.url))
        await #expect(throws: ProjectProblem.self) { try await history.commits(at: "--all") }
        await #expect(throws: ProjectProblem.self) { try await history.compare(base: "HEAD", target: after) }
        let comparison = try await history.compare(base: before, target: after)
        let change = try #require(comparison.changes.first)
        await #expect(throws: ProjectProblem.self) { try await otherHistory.difference(change, in: comparison) }
        let invented = ProjectGitHistory.Change(id: "../private", old: change.old, new: change.new)
        await #expect(throws: ProjectProblem.self) { try await history.difference(invented, in: comparison) }
    }

    @Test func rejectsReplacedMetadataSymlinkAndExternalAlternates() async throws {
        let fixture = ScratchProject()
        defer { fixture.cleanup() }
        _ = try await setup(fixture)
        let root = try ProjectFolderScope(fixture.url)
        let history = try ProjectGitHistory(root: root)
        try fixture.write(".git/objects/info/alternates", fixture.parent.appendingPathComponent("external-objects").path + "\n")
        await #expect(throws: ProjectProblem.self) { try await history.refs() }
        #expect(throws: ProjectProblem.self) { try ProjectGitHistory(root: root) }
        try FileManager.default.removeItem(at: fixture.url.appendingPathComponent(".git/objects/info/alternates"))
        let metadata = fixture.url.appendingPathComponent(".git", isDirectory: true)
        let moved = fixture.parent.appendingPathComponent("old-metadata", isDirectory: true)
        try FileManager.default.moveItem(at: metadata, to: moved)
        try FileManager.default.createSymbolicLink(at: metadata, withDestinationURL: moved)
        await #expect(throws: ProjectProblem.self) { try await history.refs() }
        #expect(throws: ProjectProblem.self) { try ProjectGitHistory(root: root) }
        try FileManager.default.removeItem(at: metadata)
        try fixture.write(".git", "gitdir: \(moved.path)\n")
        #expect(throws: ProjectProblem.self) { try ProjectGitHistory(root: root) }
    }
}
