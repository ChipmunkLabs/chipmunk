import Foundation
import Testing
@testable import ChipmunkApp

struct ProjectGitStatusObservationTests {
    private func setup(_ f: ScratchProject) async throws -> (ProjectFolderScope, ProjectGitChanges, ProjectGitChanges.Snapshot, [ProjectGitChanges.Row], Data) {
        try f.write("selected.txt", "committed private fixture source\n")
        try f.write("other.txt", "other fixture\n")
        _ = try await f.git(["init", "--quiet", "--initial-branch=sample"])
        _ = try await f.git(["add", "--", "selected.txt", "other.txt"])
        let tree = try await f.git(["write-tree"]).trimmingCharacters(in: .whitespacesAndNewlines)
        let head = try await f.git(["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit-tree", tree, "-m", "Fixture"]).trimmingCharacters(in: .whitespacesAndNewlines)
        _ = try await f.git(["update-ref", "refs/heads/sample", head])
        try f.write("selected.txt", "staged private fixture source\n")
        _ = try await f.git(["add", "--", "selected.txt"])
        try f.write("selected.txt", "working private fixture source\n")
        try f.write("candidate.txt", "untracked private fixture source\n")
        _ = try await f.git(["update-index", "--skip-worktree", "other.txt"])
        let root = try ProjectFolderScope(f.url)
        let service = try ProjectGitChanges(root: root)
        let before = try Data(contentsOf: f.url.appendingPathComponent(".git/index"))
        let snapshot = try await service.capture(includeCandidates: true)
        return (root, service, snapshot, snapshot.rows.filter { $0.path == "selected.txt" }, before)
    }

    @Test func selectedStatusPayloadIsRedactedBoundedAndBranchIsExplicit() async throws {
        let f = ScratchProject(); defer { f.cleanup() }
        let (root, service, snapshot, chosen, before) = try await setup(f)
        #expect(chosen.count == 2 && snapshot.partial)
        let noBranch = try await service.observedStatus(chosen, in: snapshot, includeBranch: false)
        #expect(noBranch.snapshotID == snapshot.id && noBranch.observedAt == snapshot.captured)
        #expect(noBranch.partial && noBranch.branch == nil)
        #expect(noBranch.rows.map(\.path) == ["selected.txt", "selected.txt"])
        #expect(noBranch.rows.map(\.layer) == [.staged, .unstaged])
        #expect(noBranch.rows.allSatisfy { $0.kind == .modified })
        let withBranch = try await service.observedStatus(chosen, in: snapshot, includeBranch: true)
        #expect(withBranch.branch == "sample")
        try await service.revalidateObservedStatus(withBranch, selection: chosen, in: snapshot, includeBranch: true)
        await #expect(throws: ProjectProblem.self) {
            try await service.revalidateObservedStatus(withBranch, selection: chosen, in: snapshot, includeBranch: false)
        }
        let data = try JSONEncoder().encode(withBranch)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(json.keys) == ["snapshotID", "observedAt", "branch", "rows", "partial"])
        let rows = try #require(json["rows"] as? [[String: Any]])
        #expect(rows.allSatisfy { Set($0.keys) == ["path", "layer", "kind"] })
        let display = try #require(String(data: data, encoding: .utf8))
        #expect(!display.contains(root.url.path) && !display.contains("private fixture source") && !display.contains("candidate.txt"))
        for row in chosen {
            if let oid = row.before.oid { #expect(!display.contains(oid)) }
            if let oid = row.after.oid { #expect(!display.contains(oid)) }
        }
        #expect(try Data(contentsOf: f.url.appendingPathComponent(".git/index")) == before)
    }

    @Test func candidateDuplicateForgedAndForeignSelectionsCannotCreateObservation() async throws {
        let f = ScratchProject(), other = ScratchProject(); defer { f.cleanup(); other.cleanup() }
        let (_, service, snapshot, chosen, before) = try await setup(f)
        let (_, foreign, _, _, _) = try await setup(other)
        let candidate = try #require(snapshot.rows(in: .candidates).first)
        await #expect(throws: ProjectProblem.self) { try await service.observedStatus([candidate], in: snapshot, includeBranch: false) }
        await #expect(throws: ProjectProblem.self) { try await service.observedStatus([], in: snapshot, includeBranch: false) }
        await #expect(throws: ProjectProblem.self) { try await service.observedStatus(Array(repeating: chosen[0], count: 13), in: snapshot, includeBranch: false) }
        await #expect(throws: ProjectProblem.self) { try await service.observedStatus([chosen[0], chosen[0]], in: snapshot, includeBranch: false) }
        let forged = ProjectGitChanges.Row(path: "forged.txt", layer: chosen[0].layer, before: chosen[0].before, after: chosen[0].after, conflict: nil)
        await #expect(throws: ProjectProblem.self) { try await service.observedStatus([forged], in: snapshot, includeBranch: false) }
        await #expect(throws: ProjectProblem.self) { try await foreign.observedStatus(chosen, in: snapshot, includeBranch: false) }
        #expect(try Data(contentsOf: f.url.appendingPathComponent(".git/index")) == before)
    }

    @Test func selectedWorkingChangeRevokesObservationEvenWhenStatusKindStaysModified() async throws {
        let f = ScratchProject(); defer { f.cleanup() }
        let (_, service, snapshot, chosen, before) = try await setup(f)
        let observed = try await service.observedStatus(chosen, in: snapshot, includeBranch: false)
        try f.write("selected.txt", "new working source, still modified\n")
        await #expect(throws: ProjectProblem.self) {
            try await service.revalidateObservedStatus(observed, selection: chosen, in: snapshot, includeBranch: false)
        }
        let refreshed = try await service.capture()
        let current = refreshed.rows.filter { $0.path == "selected.txt" }
        let freshObservation = try await service.observedStatus(current, in: refreshed, includeBranch: false)
        #expect(freshObservation.rows == observed.rows && freshObservation.snapshotID != observed.snapshotID)
        // Same redacted labels are not enough to turn an old grant into a
        // newly observed status without another explicit owner selection.
        await #expect(throws: ProjectProblem.self) {
            try await service.revalidateObservedStatus(observed, selection: current, in: refreshed, includeBranch: false)
        }
        #expect(try Data(contentsOf: f.url.appendingPathComponent(".git/index")) == before)
    }

    @Test func unrelatedIndexAndBranchChangesInvalidateHistoricalObservation() async throws {
        let f = ScratchProject(); defer { f.cleanup() }
        let (_, service, snapshot, chosen, _) = try await setup(f)
        let observed = try await service.observedStatus(chosen, in: snapshot, includeBranch: true)
        try f.write("other.txt", "changed unrelated fixture\n")
        _ = try await f.git(["update-index", "--no-skip-worktree", "other.txt"])
        _ = try await f.git(["add", "--", "other.txt"])
        let intervening = try Data(contentsOf: f.url.appendingPathComponent(".git/index"))
        await #expect(throws: ProjectProblem.self) {
            try await service.revalidateObservedStatus(observed, selection: chosen, in: snapshot, includeBranch: true)
        }
        #expect(try Data(contentsOf: f.url.appendingPathComponent(".git/index")) == intervening)
        let refreshed = try await service.capture()
        let current = refreshed.rows.filter { $0.path == "selected.txt" }
        let fresh = try await service.observedStatus(current, in: refreshed, includeBranch: true)
        let head = try #require(refreshed.head)
        _ = try await f.git(["update-ref", "refs/heads/other", head])
        _ = try await f.git(["symbolic-ref", "HEAD", "refs/heads/other"])
        await #expect(throws: ProjectProblem.self) {
            try await service.revalidateObservedStatus(fresh, selection: current, in: refreshed, includeBranch: true)
        }
        #expect(try Data(contentsOf: f.url.appendingPathComponent(".git/index")) == intervening)
    }

    @Test func newNestedBoundaryRevokesEvenStagedOnlyHistoricalRow() async throws {
        let f = ScratchProject(); defer { f.cleanup() }
        try f.write("sub/selected.txt", "base\n")
        _ = try await f.git(["init", "--quiet", "--initial-branch=sample"])
        _ = try await f.git(["add", "--", "sub/selected.txt"])
        let tree = try await f.git(["write-tree"]).trimmingCharacters(in: .whitespacesAndNewlines)
        let head = try await f.git(["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit-tree", tree, "-m", "Fixture"]).trimmingCharacters(in: .whitespacesAndNewlines)
        _ = try await f.git(["update-ref", "refs/heads/sample", head])
        try f.write("sub/selected.txt", "changed\n")
        _ = try await f.git(["add", "--", "sub/selected.txt"])
        let service = try ProjectGitChanges(root: ProjectFolderScope(f.url))
        let snapshot = try await service.capture()
        let row = try #require(snapshot.rows(in: .staged).first)
        let observation = try await service.observedStatus([row], in: snapshot, includeBranch: false)
        try f.write("sub/.git", "gitdir: /outside\n")
        await #expect(throws: ProjectProblem.self) {
            try await service.revalidateObservedStatus(observation, selection: [row], in: snapshot, includeBranch: false)
        }
    }

    @Test func canonicallyEquivalentButByteDifferentRedactedLabelsAreNotExactReceipts() {
        let id = UUID(), date = Date()
        let first = ProjectGitChanges.StatusObservation(snapshotID: id, observedAt: date, branch: "caf\u{00E9}",
            rows: [.init(path: "caf\u{00E9}.txt", layer: .staged, kind: .modified)], partial: false)
        let otherBranch = ProjectGitChanges.StatusObservation(snapshotID: id, observedAt: date, branch: "cafe\u{0301}",
            rows: first.rows, partial: false)
        let otherPath = ProjectGitChanges.StatusObservation(snapshotID: id, observedAt: date, branch: first.branch,
            rows: [.init(path: "cafe\u{0301}.txt", layer: .staged, kind: .modified)], partial: false)
        #expect(first != otherBranch && first != otherPath)
    }

    @Test func conflictStatusShowsOnlyPathAndConflictKindNotStageObjects() async throws {
        let f = ScratchProject(); defer { f.cleanup() }
        try f.write("conflict.txt", "fixture base\n")
        _ = try await f.git(["init", "--quiet", "--initial-branch=sample"])
        _ = try await f.git(["add", "--", "conflict.txt"])
        func commit() async throws -> String {
            let tree = try await f.git(["write-tree"]).trimmingCharacters(in: .whitespacesAndNewlines)
            return try await f.git(["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit-tree", tree, "-m", "Fixture"]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let base = try await commit()
        try f.write("conflict.txt", "fixture ours\n")
        _ = try await f.git(["add", "--", "conflict.txt"])
        let ours = try await commit()
        try f.write("conflict.txt", "fixture theirs\n")
        _ = try await f.git(["add", "--", "conflict.txt"])
        let theirs = try await commit()
        _ = try await f.git(["update-ref", "refs/heads/sample", ours])
        _ = try await f.git(["read-tree", ours])
        _ = try await f.git(["read-tree", "-i", "-m", base, ours, theirs])
        let root = try ProjectFolderScope(f.url)
        let service = try ProjectGitChanges(root: root)
        let snapshot = try await service.capture()
        let row = try #require(snapshot.rows(in: .conflicts).first)
        let observed = try await service.observedStatus([row], in: snapshot, includeBranch: false)
        #expect(observed.rows.count == 1 && observed.rows[0].path == "conflict.txt")
        #expect(observed.rows[0].layer == .conflict && observed.rows[0].kind == .conflict)
        let json = try #require(String(data: JSONEncoder().encode(observed), encoding: .utf8))
        #expect(!json.contains(base) && !json.contains(ours) && !json.contains(theirs) && !json.contains("fixture ours"))
    }
}
