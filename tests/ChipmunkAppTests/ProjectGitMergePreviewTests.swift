import Foundation
import Testing
@testable import ChipmunkApp

struct ProjectGitMergePreviewTests {
    private func commit(_ f: ScratchProject, parent: String? = nil) async throws -> String {
        let tree = try await f.git(["write-tree"]).trimmingCharacters(in: .whitespacesAndNewlines)
        var command = ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit-tree", tree]
        if let parent { command += ["-p", parent] }
        command += ["-m", UUID().uuidString]
        return try await f.git(command).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @Test func overlappingTextWithRawCRLFAndNoFinalNewlineProducesExactMarkedRegion() async throws {
        let base = Data("context\r\nbase without final newline".utf8)
        let ours = Data("context\r\nours without final newline".utf8)
        let theirs = Data("context\r\ntheirs without final newline".utf8)
        let result = try await ProjectGitMergePreview.generate(base: base, ours: ours, theirs: theirs)
        #expect(!result.clean && result.regions.count == 1)
        #expect(result.text.contains("<<<<<<<<<<<<<<<< OURS") && result.text.contains("|||||||||||||||| BASE") &&
                result.text.contains("================") && result.text.contains(">>>>>>>>>>>>>>>> THEIRS"))
        #expect(result.text.contains("base without final newline") && result.text.contains("ours without final newline") && result.text.contains("theirs without final newline"))
        let region = try #require(result.regions.first)
        #expect(region.firstLine < region.baseLine && region.baseLine < region.separatorLine && region.separatorLine < region.lastLine)
        #expect(result.excerpt(region).contains(" OURS"))
        #expect(result == (try await ProjectGitMergePreview.generate(base: base, ours: ours, theirs: theirs)))
    }

    @Test func nonoverlappingEditsProduceCleanCandidateWithoutWritingAnySource() async throws {
        var base = (0..<25).map { "line \($0)" }
        var ours = base, theirs = base
        ours[2] = "ours change"; theirs[21] = "theirs change"
        let result = try await ProjectGitMergePreview.generate(base: Data((base.joined(separator: "\n") + "\n").utf8),
            ours: Data((ours.joined(separator: "\n") + "\n").utf8), theirs: Data((theirs.joined(separator: "\n") + "\n").utf8))
        base[2] = "ours change"; base[21] = "theirs change"
        #expect(result.clean && result.candidate == Data((base.joined(separator: "\n") + "\n").utf8))
    }

    @Test func reservedMarkersOversizedAndBinarySourceAreRefused() async throws {
        let normal = Data("normal\n".utf8)
        for invalid in [Data("<<<<<<<<<<<<<<<< deceptive marker\n".utf8), Data([0, 1, 2]), Data(repeating: 65, count: ProjectFolderScope.maxBytes + 1)] {
            await #expect(throws: ProjectProblem.self) { try await ProjectGitMergePreview.generate(base: normal, ours: invalid, theirs: normal) }
        }
    }

    @Test func conflictCountRemainsExactBeyondGitExitStatusSaturation() async throws {
        var base: [String] = [], ours: [String] = [], theirs: [String] = []
        for i in 0..<130 {
            base.append("base \(i)"); ours.append("ours \(i)"); theirs.append("theirs \(i)")
            for j in 0..<8 {
                let context = "unique context \(i).\(j)"
                base.append(context); ours.append(context); theirs.append(context)
            }
        }
        func data(_ lines: [String]) -> Data { Data((lines.joined(separator: "\n") + "\n").utf8) }
        let result = try await ProjectGitMergePreview.generate(base: data(base), ours: data(ours), theirs: data(theirs))
        #expect(result.regions.count == 130)
    }

    @Test func actualUnmergedIndexPreviewPinsThreeStagesAndNeverTouchesManualWorkingResolution() async throws {
        let f = ScratchProject(); defer { f.cleanup() }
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
        try f.write("conflict.txt", "owner's manual working resolution\n")
        let indexURL = f.url.appendingPathComponent(".git/index"), index = try Data(contentsOf: indexURL)
        let head = try Data(contentsOf: f.url.appendingPathComponent(".git/HEAD"))
        let service = try ProjectGitChanges(root: ProjectFolderScope(f.url))
        let snapshot = try await service.capture()
        let row = try #require(snapshot.rows(in: .conflicts).first)
        #expect(row.conflict?.permitsTextSimulation == true)
        let plan = try await service.analyzeConflict(row, in: snapshot)
        #expect(plan.base == Data("base\n".utf8) && plan.ours == Data("ours\n".utf8) && plan.theirs == Data("theirs\n".utf8))
        #expect(plan.preview.regions.count == 1 && !plan.preview.text.contains("manual working"))
        #expect(try Data(contentsOf: indexURL) == index)
        try f.write("conflict.txt", "owner continued editing manual resolution\n")
        let fresh = try await service.revalidateConflictAnalysis(plan, in: snapshot)
        #expect(fresh == plan.preview && !fresh.text.contains("owner continued"))
        #expect(try Data(contentsOf: indexURL) == index)
        #expect(try Data(contentsOf: f.url.appendingPathComponent(".git/HEAD")) == head)
        #expect(try service.root.read("conflict.txt").text == "owner continued editing manual resolution\n")
        _ = try await f.git(["add", "--", "conflict.txt"])
        let changed = try Data(contentsOf: indexURL)
        await #expect(throws: ProjectProblem.self) { try await service.revalidateConflictAnalysis(plan, in: snapshot) }
        #expect(try Data(contentsOf: indexURL) == changed)
    }

    @Test func deleteModifyConflictRemainsPairwiseAndIsNotInventedAsAThreeWayTextCandidate() async throws {
        let f = ScratchProject(); defer { f.cleanup() }
        try f.write("file.txt", "base\n")
        _ = try await f.git(["init", "--quiet", "--initial-branch=sample"])
        _ = try await f.git(["add", "--", "file.txt"])
        let base = try await commit(f)
        _ = try await f.git(["update-ref", "refs/heads/sample", base])
        try FileManager.default.removeItem(at: f.url.appendingPathComponent("file.txt"))
        _ = try await f.git(["add", "-A"])
        let ours = try await commit(f, parent: base)
        try f.write("file.txt", "edited on theirs\n")
        _ = try await f.git(["add", "-A"])
        let theirs = try await commit(f, parent: base)
        _ = try await f.git(["update-ref", "refs/heads/sample", ours])
        _ = try await f.git(["read-tree", ours])
        _ = try await f.git(["read-tree", "-i", "-m", base, ours, theirs])
        let service = try ProjectGitChanges(root: ProjectFolderScope(f.url))
        let snapshot = try await service.capture()
        let row = try #require(snapshot.rows(in: .conflicts).first)
        #expect(row.conflict?.ours == nil && row.conflict?.permitsTextSimulation == false)
        await #expect(throws: ProjectProblem.self) { try await service.analyzeConflict(row, in: snapshot) }
        #expect(try await service.difference(row, in: snapshot, conflict: .baseToTheirs).patch?.text.contains("+edited on theirs") == true)
    }
}
