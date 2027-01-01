import Darwin
import Foundation
import Testing
@testable import ChipmunkApp

struct ProjectGitPatchExportTests {
    private func version(_ text: String, mode: String = "100644") -> ProjectGitPatchExport.Version {
        ProjectGitPatchExport.Version(text: text, mode: mode)
    }
    @Test func exactPatchAppliesInDisposableTreeForModesEmptyFilesQuotedPathsAndNewlineBytes() async throws {
        let changes = [
            ProjectGitPatchExport.Change(path: "Sources/é space \"quote\".txt", before: version("old\r\nlast"), after: version("new\nlast\n")),
            .init(path: "only-crlf.txt", before: version("one\r\ntwo\r\n"), after: version("one\ntwo\n")),
            .init(path: "empty-added.txt", before: nil, after: version("")),
            .init(path: "empty-deleted.txt", before: version(""), after: nil),
            .init(path: "executable.sh", before: version("echo yes\n"), after: version("echo yes\n", mode: "100755")),
            .init(path: "added.txt", before: nil, after: version("line without newline")),
            .init(path: "deleted.txt", before: version("old contents\n"), after: nil)
        ]
        let first = try await ProjectGitPatchExport.generate(changes)
        let second = try await ProjectGitPatchExport.generate(changes)
        #expect(first.data == second.data && first.digest == second.digest)
        #expect(first.paths == changes.map(\.path))
        #expect(first.text.contains("new file mode 100644") && first.text.contains("deleted file mode 100644"))
        #expect(first.text.contains("new mode 100755") && first.text.contains("No newline at end of file"))
        #expect(first.text.contains("\\303\\251") && first.text.contains("\\\"quote\\\""))
        #expect(first.data.contains(13)) // exact CRLF removal bytes
    }

    @Test func exactPatchRefusesHiddenAliasUnchangedAndOversizedSelections() async throws {
        let original = version("a"), changed = version("b")
        await #expect(throws: ProjectProblem.self) { try await ProjectGitPatchExport.generate([.init(path: ".env", before: original, after: changed)]) }
        await #expect(throws: ProjectProblem.self) { try await ProjectGitPatchExport.generate([.init(path: "../private", before: original, after: changed)]) }
        await #expect(throws: ProjectProblem.self) { try await ProjectGitPatchExport.generate([.init(path: "same.txt", before: original, after: original)]) }
        await #expect(throws: ProjectProblem.self) {
            try await ProjectGitPatchExport.generate([.init(path: "Foo.txt", before: original, after: changed), .init(path: "foo.txt", before: original, after: changed)])
        }
        let tooMany = (0...ProjectGitPatchExport.maximumPaths).map { ProjectGitPatchExport.Change(path: "\($0).txt", before: original, after: changed) }
        await #expect(throws: ProjectProblem.self) { try await ProjectGitPatchExport.generate(tooMany) }
    }

    @Test func newPatchFileExportIsPrivateExclusiveAndDoesNotFollowExistingSymlinks() async throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        try f.write("sentinel.txt", "untouched")
        let patch = try await ProjectGitPatchExport.generate([.init(path: "file.txt", before: nil, after: version("new text\n"))])
        let destination = f.url.appendingPathComponent("review.patch")
        try patch.writeNew(to: destination)
        #expect(try Data(contentsOf: destination) == patch.data)
        var info = stat()
        #expect(lstat(destination.path, &info) == 0 && info.st_mode & 0o777 == 0o600 && info.st_nlink == 1)
        #expect(throws: ProjectProblem.self) { try patch.writeNew(to: destination) }
        #expect(try Data(contentsOf: destination) == patch.data)
        let link = f.url.appendingPathComponent("linked.patch")
        let target = f.url.appendingPathComponent("sentinel.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        #expect(throws: ProjectProblem.self) { try patch.writeNew(to: link) }
        #expect(try String(contentsOf: target, encoding: .utf8) == "untouched")
        try FileManager.default.createDirectory(at: f.url.appendingPathComponent(".git"), withIntermediateDirectories: false)
        #expect(throws: ProjectProblem.self) { try patch.writeNew(to: f.url.appendingPathComponent(".git/export.patch")) }
        #expect(!FileManager.default.fileExists(atPath: f.url.appendingPathComponent(".git/export.patch").path))
    }

    private func commit(_ f: ScratchProject, parent: String? = nil) async throws -> String {
        let tree = try await f.git(["write-tree"]).trimmingCharacters(in: .whitespacesAndNewlines)
        var command = ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit-tree", tree]
        if let parent { command += ["-p", parent] }
        command += ["-m", "Fixture"]
        let oid = try await f.git(command).trimmingCharacters(in: .whitespacesAndNewlines)
        _ = try await f.git(["update-ref", "refs/heads/sample", oid])
        return oid
    }

    @Test func workingExportIsExplicitLayerBoundByteExactAndRevalidatedAfterSnapshot() async throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        try f.write("both.txt", "head\n")
        try f.write("line.txt", "line\n")
        _ = try await f.git(["init", "--quiet", "--initial-branch=sample"])
        _ = try await f.git(["add", "--", "both.txt", "line.txt"])
        let head = try await commit(f)
        try f.write("both.txt", "index version\n")
        _ = try await f.git(["add", "--", "both.txt"])
        try f.write("both.txt", "working version\n")
        try f.write("line.txt", "line\r\n")
        let indexURL = f.url.appendingPathComponent(".git/index"), index = try Data(contentsOf: indexURL)
        let service = try ProjectGitChanges(root: ProjectFolderScope(f.url))
        let snapshot = try await service.capture()
        let staged = try #require(snapshot.rows(in: .staged).first { $0.path == "both.txt" })
        let working = try #require(snapshot.rows(in: .unstaged).first { $0.path == "both.txt" })
        let line = try #require(snapshot.rows(in: .unstaged).first { $0.path == "line.txt" })
        let native = try #require(try await service.difference(line, in: snapshot).patch)
        #expect(native.files[0].exactLines.values.contains { $0.bytes == Data("line\n".utf8) })
        #expect(native.files[0].exactLines.values.contains { $0.bytes == Data("line\r\n".utf8) })
        let reviewed = try await service.preparePatchExport([line, working], in: snapshot)
        #expect(reviewed.review.patch.paths == ["both.txt", "line.txt"])
        #expect(reviewed.review.patch.text.contains("+working version") && reviewed.review.patch.data.contains(13))
        #expect(reviewed.review.manifest.contains(head) && reviewed.review.manifest.contains("actual apply to an isolated raw base"))
        #expect(try await service.revalidatePatchExport(reviewed, in: snapshot).data == reviewed.review.patch.data)
        await #expect(throws: ProjectProblem.self) { try await service.preparePatchExport([staged, working], in: snapshot) }
        let stagedPreview = try await service.preparePatchExport([staged], in: snapshot)
        try f.write("both.txt", "changed after export prompt\n")
        await #expect(throws: ProjectProblem.self) { try await service.revalidatePatchExport(reviewed, in: snapshot) }
        let stagedAgain = try await service.revalidatePatchExport(stagedPreview, in: snapshot)
        #expect(stagedAgain.text.contains("+index version") && !stagedAgain.text.contains("changed after"))
        #expect(try Data(contentsOf: indexURL) == index)
    }

    @Test func committedExportRemainsPinnedDespiteUnrelatedWorkingChanges() async throws {
        let f = ScratchProject(), foreign = ScratchProject()
        defer { f.cleanup(); foreign.cleanup() }
        try f.write("file.txt", "before\r\nlast")
        _ = try await f.git(["init", "--quiet", "--initial-branch=sample"])
        _ = try await f.git(["add", "--", "file.txt"])
        let base = try await commit(f)
        try f.write("file.txt", "after\nlast\n")
        _ = try await f.git(["add", "--", "file.txt"])
        let target = try await commit(f, parent: base)
        let index = try Data(contentsOf: f.url.appendingPathComponent(".git/index"))
        let history = try ProjectGitHistory(root: ProjectFolderScope(f.url))
        let comparison = try await history.compare(base: base, target: target)
        let change = try #require(comparison.changes.first)
        let plan = try await history.preparePatchExport([change], in: comparison)
        try f.write("file.txt", "unrelated user working content\n")
        let fresh = try await history.revalidatePatchExport(plan, in: comparison)
        #expect(fresh.data == plan.review.patch.data && fresh.text.contains("+after") && !fresh.text.contains("unrelated"))
        #expect(plan.review.manifest.contains(base) && plan.review.manifest.contains(target))
        #expect(try Data(contentsOf: f.url.appendingPathComponent(".git/index")) == index)
        try foreign.write("file.txt", "foreign\n")
        _ = try await foreign.git(["init", "--quiet", "--initial-branch=sample"])
        let other = try ProjectGitHistory(root: ProjectFolderScope(foreign.url))
        await #expect(throws: ProjectProblem.self) { try await other.revalidatePatchExport(plan, in: comparison) }
    }

}
