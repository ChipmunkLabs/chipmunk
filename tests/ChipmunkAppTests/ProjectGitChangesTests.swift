import Foundation
import Testing
@testable import ChipmunkApp

struct ProjectGitChangesTests {
    private func commit(_ fixture: ScratchProject, parent: String? = nil, message: String = "Fixture") async throws -> String {
        let tree = try await fixture.git(["write-tree"]).trimmingCharacters(in: .whitespacesAndNewlines)
        var args = ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit-tree", tree]
        if let parent { args += ["-p", parent] }
        args += ["-m", message]
        return try await fixture.git(args).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func baseline(_ f: ScratchProject) async throws -> String {
        try f.write("both.txt", "committed\n")
        try f.write("stage-only.txt", "before stage\n")
        try f.write("working-only.txt", "before disk\n")
        try f.write("disk-delete.txt", "disk removal\n")
        try f.write("staged-delete.txt", "staged removal\n")
        try f.write("mode.sh", "echo unchanged\n")
        try f.write(".env", "synthetic private name and source\n")
        try f.write(".gitignore", "ignored.txt\n")
        try f.write("skip-worktree.txt", "sparse example\n")
        try f.write("assume.txt", "assumed unchanged\n")
        _ = try await f.git(["init", "--quiet", "--initial-branch=sample"])
        _ = try await f.git(["add", "--", "both.txt", "stage-only.txt", "working-only.txt", "disk-delete.txt", "staged-delete.txt", "mode.sh", ".env", ".gitignore", "skip-worktree.txt", "assume.txt"])
        let oid = try await commit(f, message: "Initial fixture")
        _ = try await f.git(["update-ref", "refs/heads/sample", oid])
        return oid
    }

    private func indexBytes(_ f: ScratchProject) throws -> Data {
        try Data(contentsOf: f.url.appendingPathComponent(".git/index"))
    }

    @Test func separatesExactIndexAndWorkingByteChangesWithoutMutation() async throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        let head = try await baseline(f)
        try f.write("both.txt", "index proposal\n")
        try f.write("stage-only.txt", "staged content\n")
        try f.write("new-staged.txt", "")
        try f.write(".env", "synthetic hidden staged content\n")
        try FileManager.default.removeItem(at: f.url.appendingPathComponent("staged-delete.txt"))
        _ = try await f.git(["add", "--", "both.txt", "stage-only.txt", "new-staged.txt", "staged-delete.txt", ".env"])
        _ = try await f.git(["update-index", "--chmod=+x", "mode.sh"])
        _ = try await f.git(["update-index", "--skip-worktree", "skip-worktree.txt"])
        _ = try await f.git(["update-index", "--assume-unchanged", "assume.txt"])
        try FileManager.default.removeItem(at: f.url.appendingPathComponent("skip-worktree.txt"))
        try f.write("assume.txt", "do not infer status on hidden assumption\n")
        try f.write("both.txt", "working proposal\n")
        try f.write("working-only.txt", "working content\n")
        try FileManager.default.removeItem(at: f.url.appendingPathComponent("disk-delete.txt"))
        try f.write("new-untracked.txt", "candidate text\n")
        try f.write("ignored.txt", "ignored candidate text\n")
        try f.write("secrets.yml", "synthetic excluded filename\n")
        try FileManager.default.createSymbolicLink(atPath: f.url.appendingPathComponent("linked.txt").path, withDestinationPath: "both.txt")
        try Data([0, 1, 2]).write(to: f.url.appendingPathComponent("binary.dat"))

        let root = try ProjectFolderScope(f.url)
        let service = try ProjectGitChanges(root: root)
        let beforeIndex = try indexBytes(f)
        let snapshot = try await service.capture()
        #expect(snapshot.head == head)
        #expect(snapshot.rows(in: .staged).map(\.path) == ["both.txt", "mode.sh", "new-staged.txt", "stage-only.txt", "staged-delete.txt"])
        #expect(snapshot.rows(in: .unstaged).map(\.path) == ["both.txt", "disk-delete.txt", "mode.sh", "working-only.txt"])
        #expect(snapshot.rows(in: .candidates).isEmpty)
        #expect(snapshot.unreadPaths == 2 && snapshot.partial) // sparse + assume-unchanged
        #expect(!snapshot.rows.contains { $0.path == ".env" || $0.path == "skip-worktree.txt" || $0.path == "assume.txt" })
        let bothStaged = try #require(snapshot.rows(in: .staged).first { $0.path == "both.txt" })
        let bothWorking = try #require(snapshot.rows(in: .unstaged).first { $0.path == "both.txt" })
        #expect(bothStaged.after.oid == bothWorking.before.oid)
        #expect(bothStaged.before.oid != bothStaged.after.oid && bothWorking.before.oid != bothWorking.after.oid)
        let stagedPatch = try #require(try await service.difference(bothStaged, in: snapshot).patch)
        let workingPatch = try #require(try await service.difference(bothWorking, in: snapshot).patch)
        #expect(stagedPatch.text.contains("-committed") && stagedPatch.text.contains("+index proposal"))
        #expect(!stagedPatch.text.contains("working proposal"))
        #expect(workingPatch.text.contains("-index proposal") && workingPatch.text.contains("+working proposal"))
        #expect(!workingPatch.text.contains("committed"))
        let empty = try #require(snapshot.rows(in: .staged).first { $0.path == "new-staged.txt" })
        #expect(try await service.difference(empty, in: snapshot).patch?.text.contains("new file mode 100644") == true)
        let mode = try #require(snapshot.rows(in: .staged).first { $0.path == "mode.sh" })
        #expect(mode.kind == .mode)
        #expect(try await service.difference(mode, in: snapshot).patch?.text.contains("new mode 100755") == true)
        let deleted = try #require(snapshot.rows(in: .unstaged).first { $0.path == "disk-delete.txt" })
        #expect(deleted.kind == .deleted)
        #expect(try await service.difference(deleted, in: snapshot).patch?.text.contains("-disk removal") == true)
        let summary = snapshot.copySummary
        #expect(summary.contains(head) && summary.contains("Index\tModified\tboth.txt") && summary.contains("Working files\tModified\tboth.txt"))
        #expect(!summary.contains("committed\n") && !summary.contains("working proposal") && !summary.contains(".env") && !summary.contains("synthetic hidden"))
        let candidates = try await service.capture(includeCandidates: true)
        #expect(candidates.rows(in: .candidates).map(\.path) == ["new-untracked.txt"])
        #expect(candidates.copySummary.contains("follow project .gitignore"))
        let candidate = try #require(candidates.rows(in: .candidates).first { $0.path == "new-untracked.txt" })
        #expect(try await service.difference(candidate, in: candidates).patch?.text.contains("+candidate text") == true)
        #expect(try indexBytes(f) == beforeIndex)
        #expect(try root.read("both.txt").text == "working proposal\n")
        #expect(try await f.git(["rev-parse", "HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines) == head)
    }

    @Test func selectedWorkingBytesAndGlobalIndexCannotBeSilentlyReplaced() async throws {
        let f = ScratchProject(), other = ScratchProject()
        defer { f.cleanup(); other.cleanup() }
        _ = try await baseline(f)
        _ = try await baseline(other)
        try f.write("both.txt", "staged\n")
        _ = try await f.git(["add", "--", "both.txt"])
        try f.write("both.txt", "working review\n")
        let service = try ProjectGitChanges(root: ProjectFolderScope(f.url))
        let foreign = try ProjectGitChanges(root: ProjectFolderScope(other.url))
        let snapshot = try await service.capture()
        let working = try #require(snapshot.rows(in: .unstaged).first { $0.path == "both.txt" })
        let staged = try #require(snapshot.rows(in: .staged).first { $0.path == "both.txt" })
        await #expect(throws: ProjectProblem.self) { try await foreign.difference(working, in: snapshot) }
        let invented = ProjectGitChanges.Row(path: "../private", layer: .unstaged, before: working.before, after: working.after, conflict: nil)
        await #expect(throws: ProjectProblem.self) { try await service.difference(invented, in: snapshot) }
        try f.write("both.txt", "different working bytes\n")
        await #expect(throws: ProjectProblem.self) { try await service.difference(working, in: snapshot) }
        #expect(try await service.difference(staged, in: snapshot).patch?.text.contains("+staged") == true)
        try f.write("stage-only.txt", "unrelated index change\n")
        _ = try await f.git(["add", "--", "stage-only.txt"])
        await #expect(throws: ProjectProblem.self) { try await service.difference(staged, in: snapshot) }
    }

    @Test func unmergedIndexStagesAreReadAsSeparateConflictReviewNotWorkingEdits() async throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        try f.write("conflict.txt", "base\n")
        _ = try await f.git(["init", "--quiet", "--initial-branch=sample"])
        _ = try await f.git(["add", "--", "conflict.txt"])
        let base = try await commit(f)
        _ = try await f.git(["update-ref", "refs/heads/sample", base])
        try f.write("conflict.txt", "ours\n")
        _ = try await f.git(["add", "--", "conflict.txt"])
        let ours = try await commit(f, parent: base)
        try f.write("conflict.txt", "theirs\n")
        _ = try await f.git(["add", "--", "conflict.txt"])
        let theirs = try await commit(f, parent: base)
        _ = try await f.git(["update-ref", "refs/heads/sample", ours])
        _ = try await f.git(["read-tree", ours])
        _ = try await f.git(["read-tree", "-i", "-m", base, ours, theirs])
        try f.write("conflict.txt", "physical working version\n")
        let service = try ProjectGitChanges(root: ProjectFolderScope(f.url))
        let index = try indexBytes(f)
        let snapshot = try await service.capture(includeCandidates: true)
        #expect(snapshot.rows.count == 1 && snapshot.rows(in: .conflicts).first?.path == "conflict.txt")
        let row = try #require(snapshot.rows(in: .conflicts).first)
        let stages = try #require(row.conflict)
        #expect(stages.base != nil && stages.ours != nil && stages.theirs != nil)
        #expect(stages.available.count == 3)
        let patch = try #require(try await service.difference(row, in: snapshot, conflict: .oursToTheirs).patch)
        #expect(patch.text.contains("-ours") && patch.text.contains("+theirs"))
        #expect(!patch.text.contains("physical working version"))
        let basePatch = try #require(try await service.difference(row, in: snapshot, conflict: .baseToOurs).patch)
        #expect(basePatch.text.contains("-base") && basePatch.text.contains("+ours"))
        #expect(try indexBytes(f) == index)
    }

    @Test func supportsUnbornHeadAndRejectsLinkedIndexAndSplitIndex() async throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        try f.write("first.txt", "first\n")
        _ = try await f.git(["init", "--quiet", "--initial-branch=sample"])
        _ = try await f.git(["add", "--", "first.txt"])
        let root = try ProjectFolderScope(f.url)
        let service = try ProjectGitChanges(root: root)
        let snapshot = try await service.capture()
        #expect(snapshot.head == nil && snapshot.rows(in: .staged).first?.path == "first.txt")
        let row = try #require(snapshot.rows(in: .staged).first)
        #expect(try await service.difference(row, in: snapshot).patch?.text.contains("+first") == true)
        _ = try await f.git(["update-index", "--split-index"])
        await #expect(throws: ProjectProblem.self) { try await service.capture() }
        let indexURL = f.url.appendingPathComponent(".git/index")
        let moved = f.parent.appendingPathComponent("index-copy")
        try FileManager.default.moveItem(at: indexURL, to: moved)
        try FileManager.default.createSymbolicLink(at: indexURL, withDestinationURL: moved)
        await #expect(throws: ProjectProblem.self) { try await service.capture() }
    }

    @Test func checkedBundleIsLayerBoundDeterministicAndRejectsAnyStalePath() async throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        let long = String(repeating: "long", count: 40) + ".txt"
        try f.write("both.txt", "base both\n")
        try f.write(long, "base long\n")
        try f.write("line endings.txt", "line\n")
        _ = try await f.git(["init", "--quiet", "--initial-branch=sample", "--object-format=sha256"])
        _ = try await f.git(["add", "--", "both.txt", long, "line endings.txt"])
        let head = try await commit(f)
        _ = try await f.git(["update-ref", "refs/heads/sample", head])
        try f.write("both.txt", "staged both\n")
        try f.write(long, "staged long\n")
        try f.write("line endings.txt", "line\r\n")
        _ = try await f.git(["add", "--", "both.txt", long, "line endings.txt"])
        try f.write("both.txt", "working both\n")
        try f.write(long, "working long\n")
        let beforeIndex = try indexBytes(f)
        let service = try ProjectGitChanges(root: ProjectFolderScope(f.url))
        let snapshot = try await service.capture()
        #expect(snapshot.objectFormat == "sha256" && snapshot.head?.count == 64)
        let stagedBoth = try #require(snapshot.rows(in: .staged).first { $0.path == "both.txt" })
        let stagedLong = try #require(snapshot.rows(in: .staged).first { $0.path == long })
        let workingBoth = try #require(snapshot.rows(in: .unstaged).first { $0.path == "both.txt" })
        let workingLong = try #require(snapshot.rows(in: .unstaged).first { $0.path == long })
        let normalized = try #require(snapshot.rows(in: .staged).first { $0.path == "line endings.txt" })
        let reviewed = try await service.prepareBundle([stagedLong, stagedBoth], in: snapshot)
        #expect(reviewed.layer == .staged && reviewed.rows.map(\.path) == ["both.txt", long])
        #expect(reviewed.patch.files.map(\.path) == ["both.txt", long])
        #expect(reviewed.patch.files.map(\.id) == [0, 1])
        #expect(reviewed.patch.files.allSatisfy { !$0.exactLines.isEmpty })
        #expect(reviewed.patch.text.contains("+staged both") && reviewed.patch.text.contains("+staged long"))
        #expect(!reviewed.patch.text.contains("working both") && !reviewed.patch.text.contains("working long"))
        let rereview = try await service.prepareBundle([stagedBoth, stagedLong], in: snapshot)
        #expect(rereview.patch.text.utf8.elementsEqual(reviewed.patch.text.utf8))
        await #expect(throws: ProjectProblem.self) { try await service.prepareBundle([stagedBoth, workingBoth], in: snapshot) }
        await #expect(throws: ProjectProblem.self) { try await service.prepareBundle([stagedBoth, stagedBoth], in: snapshot) }
        let normal = try #require(try await service.difference(normalized, in: snapshot).patch)
        let normalFile = try #require(normal.files.first)
        #expect(normalFile.exactLines.values.contains { $0.bytes == Data("line\n".utf8) })
        #expect(normalFile.exactLines.values.contains { $0.bytes == Data("line\r\n".utf8) })
        let crlfBundle = try await service.prepareBundle([stagedBoth, normalized], in: snapshot)
        #expect(crlfBundle.patch.files.map(\.path) == ["both.txt", "line endings.txt"])
        #expect(crlfBundle.patch.files[1].exactLines == normalFile.exactLines)
        let working = try await service.prepareBundle([workingLong, workingBoth], in: snapshot)
        #expect(working.patch.text.contains("-staged long") && working.patch.text.contains("+working long"))
        try f.write(long, "later content\n")
        await #expect(throws: ProjectProblem.self) { try await service.prepareBundle([workingBoth, workingLong], in: snapshot) }
        #expect(try indexBytes(f) == beforeIndex)
    }

    @Test func escapedLineSeparatorsHaveExactBytesWithoutForgedReviewSections() async throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        try f.write("example.txt", "original\n")
        _ = try await f.git(["init", "--quiet", "--initial-branch=sample"])
        _ = try await f.git(["add", "--", "example.txt"])
        let head = try await commit(f)
        _ = try await f.git(["update-ref", "refs/heads/sample", head])
        try f.write("example.txt", "new\u{2028}diff --git a/forged b/forged\n")
        let service = try ProjectGitChanges(root: ProjectFolderScope(f.url))
        let snapshot = try await service.capture()
        let row = try #require(snapshot.rows(in: .unstaged).first)
        let preview = try #require(try await service.difference(row, in: snapshot).patch)
        #expect(preview.files.map(\.path) == ["example.txt"])
        let file = try #require(preview.files.first)
        #expect(file.text.contains("\\u{2028}"))
        #expect(file.exactLines.values.contains { $0.bytes == Data("new\u{2028}diff --git a/forged b/forged\n".utf8) })
        let bundle = try await service.prepareBundle([row], in: snapshot)
        #expect(bundle.patch.files.map(\.path) == ["example.txt"])
        #expect(bundle.patch.files[0].exactLines == file.exactLines)
    }

}
