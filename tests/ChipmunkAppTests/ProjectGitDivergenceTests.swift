import Foundation
import Testing
@testable import ChipmunkApp

struct ProjectGitDivergenceTests {
    private func initialize(_ f: ScratchProject, format: String = "sha1") async throws -> String {
        try f.write("file.txt", "fixture source\n")
        _ = try await f.git(["init", "--quiet", "--initial-branch=sample", "--object-format=\(format)"])
        _ = try await f.git(["add", "--", "file.txt"])
        return try await f.git(["write-tree"]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func commit(_ f: ScratchProject, tree: String, parents: [String] = [], message: String) async throws -> String {
        var command = ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit-tree", tree]
        for parent in parents { command += ["-p", parent] }
        command += ["-m", message]
        return try await f.git(command).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func set(_ f: ScratchProject, _ name: String, _ oid: String) async throws {
        _ = try await f.git(["update-ref", "refs/heads/" + name, oid])
    }

    private func pair(_ history: ProjectGitHistory, left: String, right: String) async throws -> (ProjectGitHistory.Ref, ProjectGitHistory.Ref) {
        let refs = try await history.refs().items
        let l = try #require(refs.first { $0.id == "refs/heads/" + left })
        let r = try #require(refs.first { $0.id == "refs/heads/" + right })
        return (l, r)
    }

    @Test(arguments: ["sha1", "sha256"])
    func pinnedGraphClassifiesSameFastForwardReverseAndDivergedWithoutRepoMutation(format: String) async throws {
        let f = ScratchProject(); defer { f.cleanup() }
        let tree = try await initialize(f, format: format)
        let base = try await commit(f, tree: tree, message: "Base")
        let left = try await commit(f, tree: tree, parents: [base], message: "Left one")
        let leftTip = try await commit(f, tree: tree, parents: [left], message: "Left two")
        let right = try await commit(f, tree: tree, parents: [base], message: "Right one")
        for (name, oid) in [("sample", base), ("left", leftTip), ("right", right), ("root", base)] {
            try await set(f, name, oid)
        }
        let index = try Data(contentsOf: f.url.appendingPathComponent(".git/index"))
        let head = try Data(contentsOf: f.url.appendingPathComponent(".git/HEAD"))
        let beforeRefs = try await f.git(["for-each-ref", "--format=%(refname) %(objectname)"])
        let history = try ProjectGitHistory(root: ProjectFolderScope(f.url))
        let (l, r) = try await pair(history, left: "left", right: "right")
        let graph = try await history.divergence(left: l, right: r)
        #expect(graph.relationship == .diverged && graph.mergeBases == [base])
        #expect(graph.leftOnlyCount == 2 && graph.rightOnlyCount == 1)
        #expect(Set(graph.leftOnly.map(\.id)) == Set([left, leftTip]))
        #expect(graph.rightOnly.map(\.id) == [right])
        #expect(graph.leftOnly.contains { $0.subject == "Left two" })
        #expect(graph.copySummary.contains(l.oid) && graph.copySummary.contains(r.oid) && graph.copySummary.contains(base))
        try await history.revalidateDivergence(graph)

        let (root, _) = try await pair(history, left: "root", right: "root")
        let forward = try await history.divergence(left: root, right: l)
        #expect(forward.relationship == .rightDescends && forward.mergeBases == [base] && forward.leftOnlyCount == 0 && forward.rightOnlyCount == 2)
        let reverse = try await history.divergence(left: l, right: root)
        #expect(reverse.relationship == .leftDescends && reverse.leftOnlyCount == 2 && reverse.rightOnlyCount == 0)
        let same = try await history.divergence(left: root, right: root)
        #expect(same.relationship == .same && same.mergeBases == [base] && same.leftOnly.isEmpty && same.rightOnly.isEmpty)
        #expect(try Data(contentsOf: f.url.appendingPathComponent(".git/index")) == index)
        #expect(try Data(contentsOf: f.url.appendingPathComponent(".git/HEAD")) == head)
        #expect(try await f.git(["for-each-ref", "--format=%(refname) %(objectname)"]) == beforeRefs)
    }

    @Test func crissCrossMergeReportsAllBestBasesAndUnrelatedGraphDoesNotInventAnAncestor() async throws {
        let f = ScratchProject(); defer { f.cleanup() }
        let tree = try await initialize(f)
        let root = try await commit(f, tree: tree, message: "Root")
        let x = try await commit(f, tree: tree, parents: [root], message: "X")
        let y = try await commit(f, tree: tree, parents: [root], message: "Y")
        let mergeA = try await commit(f, tree: tree, parents: [x, y], message: "Merge A")
        let mergeB = try await commit(f, tree: tree, parents: [y, x], message: "Merge B")
        let foreignRoot = try await commit(f, tree: tree, message: "Unrelated root")
        for (name, oid) in [("sample", root), ("a", mergeA), ("b", mergeB), ("unrelated", foreignRoot)] {
            try await set(f, name, oid)
        }
        let history = try ProjectGitHistory(root: ProjectFolderScope(f.url))
        let (a, b) = try await pair(history, left: "a", right: "b")
        let crissCross = try await history.divergence(left: a, right: b)
        #expect(crissCross.relationship == .diverged)
        #expect(crissCross.mergeBases == [x, y].sorted())
        #expect(crissCross.leftOnly.map(\.id) == [mergeA] && crissCross.rightOnly.map(\.id) == [mergeB])
        let (_, unrelated) = try await pair(history, left: "a", right: "unrelated")
        let disconnected = try await history.divergence(left: a, right: unrelated)
        #expect(disconnected.relationship == .unrelated && disconnected.mergeBases.isEmpty)
        #expect(disconnected.leftOnlyCount == 4 && disconnected.rightOnlyCount == 1)
    }

    @Test func staleRefTipsForeignComparisonAndIncompleteAncestryAreRefused() async throws {
        let f = ScratchProject(), foreign = ScratchProject()
        defer { f.cleanup(); foreign.cleanup() }
        let tree = try await initialize(f)
        let base = try await commit(f, tree: tree, message: "Base")
        let target = try await commit(f, tree: tree, parents: [base], message: "Target")
        try await set(f, "sample", base); try await set(f, "target", target)
        let history = try ProjectGitHistory(root: ProjectFolderScope(f.url))
        let (left, right) = try await pair(history, left: "sample", right: "target")
        let graph = try await history.divergence(left: left, right: right)
        try await set(f, "target", base)
        await #expect(throws: ProjectProblem.self) { try await history.revalidateDivergence(graph) }
        await #expect(throws: ProjectProblem.self) { try await history.divergence(left: left, right: right) }
        try await set(f, "target", target)

        _ = try await initialize(foreign)
        let another = try ProjectGitHistory(root: ProjectFolderScope(foreign.url))
        await #expect(throws: ProjectProblem.self) { try await another.revalidateDivergence(graph) }

        let shallow = f.url.appendingPathComponent(".git/shallow")
        try (target + "\n").write(to: shallow, atomically: true, encoding: .utf8)
        await #expect(throws: ProjectProblem.self) { try await history.divergence(left: left, right: right) }
        await #expect(throws: ProjectProblem.self) { try await history.revalidateDivergence(graph) }
        try FileManager.default.removeItem(at: shallow)
        let graft = f.url.appendingPathComponent(".git/info/grafts")
        try (target + "\n").write(to: graft, atomically: true, encoding: .utf8)
        await #expect(throws: ProjectProblem.self) { try await history.divergence(left: left, right: right) }
        await #expect(throws: ProjectProblem.self) { try await history.revalidateDivergence(graph) }
        try FileManager.default.removeItem(at: graft)
        try await history.revalidateDivergence(graph)
    }
    @Test func sideListIsBoundedButReportsExactLargerCount() async throws {
        let f = ScratchProject(); defer { f.cleanup() }
        let tree = try await initialize(f)
        let base = try await commit(f, tree: tree, message: "Base")
        var tip = base
        let total = ProjectGitHistory.maxCommits + 2
        for i in 0..<total {
            tip = try await commit(f, tree: tree, parents: [tip], message: "Fixture commit \(i)")
        }
        try await set(f, "sample", base); try await set(f, "long", tip)
        let history = try ProjectGitHistory(root: ProjectFolderScope(f.url))
        let (left, right) = try await pair(history, left: "sample", right: "long")
        let graph = try await history.divergence(left: left, right: right)
        #expect(graph.relationship == .rightDescends)
        #expect(graph.rightOnlyCount == UInt64(total))
        #expect(graph.rightOnly.count == ProjectGitHistory.maxCommits)
        #expect(graph.rightOnly.first?.id == tip && graph.mergeBases == [base])
        #expect(graph.leftOnlyCount == 0 && graph.leftOnly.isEmpty)
    }

    @Test func localReplaceRefsCannotAlterPinnedActualCommitAncestry() async throws {
        let f = ScratchProject(); defer { f.cleanup() }
        let tree = try await initialize(f)
        let root = try await commit(f, tree: tree, message: "Root")
        let tip = try await commit(f, tree: tree, parents: [root], message: "Actual descendant")
        let unrelated = try await commit(f, tree: tree, message: "Unrelated replacement")
        try await set(f, "sample", root); try await set(f, "tip", tip)
        _ = try await f.git(["replace", tip, unrelated])
        let history = try ProjectGitHistory(root: ProjectFolderScope(f.url))
        let (left, right) = try await pair(history, left: "sample", right: "tip")
        let graph = try await history.divergence(left: left, right: right)
        #expect(graph.relationship == .rightDescends && graph.mergeBases == [root])
        #expect(graph.rightOnly.map(\.id) == [tip] && graph.rightOnly.first?.subject == "Actual descendant")
    }

}
