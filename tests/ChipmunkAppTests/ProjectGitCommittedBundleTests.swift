import Darwin
import Foundation
import Testing
@testable import ChipmunkApp

struct ProjectGitCommittedBundleTests {
    private func commit(_ f: ScratchProject, parent: String? = nil) async throws -> String {
        let tree = try await f.git(["write-tree"]).trimmingCharacters(in: .whitespacesAndNewlines)
        var command = ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit-tree", tree]
        if let parent { command += ["-p", parent] }
        command += ["-m", "Fixture"]
        let oid = try await f.git(command).trimmingCharacters(in: .whitespacesAndNewlines)
        _ = try await f.git(["update-ref", "refs/heads/sample", oid])
        return oid
    }

    @Test func checkedCommittedPathsUseExactLabelsOrderModesAndIgnoreWorkingFiles() async throws {
        let f = ScratchProject(), foreign = ScratchProject()
        defer { f.cleanup(); foreign.cleanup() }
        let longPath = "src/" + String(repeating: "long-file-", count: 15) + "é quote.txt"
        try f.write(longPath, "base\n")
        try f.write("remove.txt", "old deleted\n")
        try f.write("runner.sh", "echo before\n")
        _ = try await f.git(["init", "--quiet", "--initial-branch=sample"])
        _ = try await f.git(["add", "-A"])
        let base = try await commit(f)
        try f.write(longPath, "target\n")
        try FileManager.default.removeItem(at: f.url.appendingPathComponent("remove.txt"))
        try f.write("added.txt", "")
        try f.write("runner.sh", "echo after\n")
        _ = chmod(f.url.appendingPathComponent("runner.sh").path, 0o755)
        _ = try await f.git(["add", "-A"])
        let target = try await commit(f, parent: base)
        let index = try Data(contentsOf: f.url.appendingPathComponent(".git/index"))
        let history = try ProjectGitHistory(root: ProjectFolderScope(f.url))
        let comparison = try await history.compare(base: base, target: target)
        let plan = try await history.prepareReviewBundle(Array(comparison.changes.reversed()), in: comparison)
        #expect(plan.base == base && plan.target == target)
        #expect(plan.changes.map(\.id) == comparison.changes.map(\.id))
        #expect(plan.patch.files.map(\.path) == comparison.changes.map(\.id))
        #expect(plan.patch.files.contains { $0.path.utf8.elementsEqual(longPath.utf8) })
        #expect(plan.patch.text.contains("new file mode 100644") && plan.patch.text.contains("deleted file mode 100644"))
        #expect(plan.patch.text.contains("new mode 100755") && plan.patch.text.contains("+echo after"))
        try f.write(longPath, "unrelated live working contents\n")
        let fresh = try await history.prepareReviewBundle(comparison.changes, in: comparison)
        #expect(fresh.patch.text.utf8.elementsEqual(plan.patch.text.utf8))
        #expect(!fresh.patch.text.contains("unrelated live"))
        #expect(try Data(contentsOf: f.url.appendingPathComponent(".git/index")) == index)
        let first = try #require(comparison.changes.first)
        await #expect(throws: ProjectProblem.self) { try await history.prepareReviewBundle([first, first], in: comparison) }
        try foreign.write("foreign.txt", "unrelated repository\n")
        _ = try await foreign.git(["init", "--quiet", "--initial-branch=sample"])
        let other = try ProjectGitHistory(root: ProjectFolderScope(foreign.url))
        await #expect(throws: ProjectProblem.self) { try await other.prepareReviewBundle([first], in: comparison) }
        let exact = try await history.preparePatchExport(comparison.changes, in: comparison)
        #expect(exact.review.patch.paths == plan.patch.files.map(\.path))
        let replay = try await ProjectGitReviewCheckpoint.reopen(ProjectGitReviewCheckpoint.capture(exact.review).archivedBytes)
        #expect(replay.patch.data == exact.review.patch.data)
    }

    @Test func exactSeparatorsAndLineEndingsRemainReviewableInCommittedBundle() async throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        try f.write("normal.txt", "before\n")
        try f.write("newline.txt", "same\r\n")
        try f.write("separator.txt", "old\u{2028}diff -- git\n")
        _ = try await f.git(["init", "--quiet", "--initial-branch=sample"])
        _ = try await f.git(["add", "-A"])
        let base = try await commit(f)
        try f.write("normal.txt", "after\n")
        try f.write("newline.txt", "same\n")
        try f.write("separator.txt", "new\u{2028}diff --git\n")
        _ = try await f.git(["add", "-A"])
        let target = try await commit(f, parent: base)
        let history = try ProjectGitHistory(root: ProjectFolderScope(f.url))
        let comparison = try await history.compare(base: base, target: target)
        #expect(comparison.changes.count == 3)
        let line = try #require(comparison.changes.first { $0.id == "newline.txt" })
        let separator = try #require(comparison.changes.first { $0.id == "separator.txt" })
        let normal = try #require(comparison.changes.first { $0.id == "normal.txt" })
        let lineReview = try #require(try await history.difference(line, in: comparison).patch)
        #expect(lineReview.files[0].exactLines.values.contains { $0.bytes == Data("same\r\n".utf8) })
        #expect(lineReview.files[0].exactLines.values.contains { $0.bytes == Data("same\n".utf8) })
        let separatorReview = try #require(try await history.difference(separator, in: comparison).patch)
        #expect(separatorReview.files[0].exactLines.values.contains { $0.bytes == Data("new\u{2028}diff --git\n".utf8) })
        let supported = try await history.prepareReviewBundle([normal, separator, line], in: comparison)
        #expect(supported.patch.files.map(\.path) == comparison.changes.map(\.id))
        #expect(supported.patch.files.allSatisfy { !$0.exactLines.isEmpty })
        let exact = try await history.preparePatchExport(comparison.changes, in: comparison)
        #expect(exact.review.patch.paths.count == 3 && exact.review.patch.data.contains(13))
    }

    @Test func sharedLinePreviewDeclinesAmbiguousPathAndPreservesModeWithTextChange() throws {
        let ambiguous = try ProjectGitReviewPatch.make(old: "a", new: "b", path: "bad\u{2028}name.txt", oldMode: "100644", newMode: "100644")
        #expect(ambiguous.patch == nil)
        let combined = try ProjectGitReviewPatch.make(old: "x\n", new: "y\n", path: "quoted b/filename.txt", oldMode: "100644", newMode: "100755")
        let patch = try #require(combined.patch)
        #expect(patch.files.map(\.path) == ["quoted b/filename.txt"])
        #expect(patch.text.contains("old mode 100644") && patch.text.contains("new mode 100755") && patch.text.contains("+y"))
        let rows = LineDiff(file: patch.files[0]).unified.map(\.line)
        #expect(rows.first { $0.kind == .deletion }?.exactSource?.bytes == Data("x\n".utf8))
        #expect(rows.first { $0.kind == .insertion }?.exactSource?.bytes == Data("y\n".utf8))
    }
}
