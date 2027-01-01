import Foundation
import Testing
@testable import ChipmunkApp

@MainActor struct CodingEntryEligibilityTests {
    @Test func unchangedNewlyIgnoredReferenceRefusesPlannerPreviewNewFileAndMissionHandoff() async throws {
        let disk = ScratchProject(); defer { disk.cleanup() }
        try disk.write("main.py", "value = 1\n")
        try disk.write("reference.py", "# exact reference\n")
        _ = try await disk.git(["init", "-q"])
        let root = try ProjectFolderScope(disk.url), index = try await ProjectIndex.load(root)
        let before = try root.read("reference.py")
        let plan = try await ProjectCodePlanRequest.prepare(goal: "Review project", candidates: ["main.py","reference.py"], initial: ["main.py"], index: index)
        let session = ProjectCodePlanningSession(request: plan, modelName: "synthetic")
        await session.submit(stillCurrent: { true }) { _,_ in
            #"{"kind":"read","files":[2],"reason":"Review the reference"}"#
        }
        #expect(session.phase == .needsRead && session.pending.isEmpty)
        let draft = try await ProjectNewFileDraftRequest.prepare(goal: "Draft example", path: "new_example.py", names: ["reference.py"], index: index, session: nil)
        #expect(draft.sources.first?.sameVersion(as: before) == true)
        let missions = CodingMissionStore(directory: nil)
        let mission = try missions.create(root: root, title: "Reference", objective: "Review", goals: ["Review exact reference"])
        let step = try #require(missions.missions.first?.steps.first?.id)
        try missions.configure(mission, step: step, index: index, goal: "Review exact reference", paths: ["reference.py"])
        #expect(try await missions.handoffFresh(mission, step: step, index: index).names == ["reference.py"])
        // Only Git eligibility changed. The exact selected source/destination
        // bytes did not, so an ordinary version-only fence is insufficient.
        try disk.write(".gitignore", "reference.py\n")
        #expect(try root.read("reference.py").sameVersion(as: before))
        await #expect(throws: ProjectProblem.self) { try await plan.validateEligibility(in: index) }
        await session.prepareRequestedFresh(index: index)
        #expect(session.phase == .needsRead && session.pending.isEmpty && session.issue != nil)
        await #expect(throws: ProjectProblem.self) { try await draft.validateEligibility(in: index) }
        await #expect(throws: ProjectProblem.self) { try await ProjectNewFileDraftRequest.prepare(goal: "Draft", path: "new_example.py", names: ["reference.py"], index: index, session: nil) }
        await #expect(throws: ProjectProblem.self) { try await missions.handoffFresh(mission, step: step, index: index) }
        #expect(!FileManager.default.fileExists(atPath: disk.url.appendingPathComponent("new_example.py").path))
    }

    @Test func canonicalEquivalentButByteDifferentNamesCannotAliasReviewedIndexEntry() throws {
        let disk = ScratchProject(); defer { disk.cleanup() }
        let requested = "caf\u{00e9}.py", indexed = "cafe\u{0301}.py"
        #expect(requested == indexed && !requested.utf8.elementsEqual(indexed.utf8))
        #expect(!CodingSourceEligibility.samePaths([requested], [indexed]))
        #expect(CodingSourceEligibility.samePaths([requested], [requested]))
        try disk.write(indexed, "value = 1\n")
        let root = try ProjectFolderScope(disk.url), index = ProjectIndex(root: root, entries: [ProjectEntry(id: indexed)])
        #expect(throws: ProjectProblem.self) { try CodingWorkflowSelection(question: "Exact", names: [requested], index: index) }
        #expect(throws: ProjectProblem.self) { try CodingProtectedSources(names: [requested], excluding: [], index: index) }
        #expect(throws: ProjectProblem.self) { try ProjectCodePlanRequest(goal: "Exact", candidates: [requested], initial: [requested], index: index) }
        #expect(throws: ProjectProblem.self) { try ProjectCodePlanRequest(goal: "Exact", candidates: [indexed], initial: [requested], index: index) }
        #expect(throws: ProjectProblem.self) { try ProjectNewFileDraftRequest(goal: "Exact", path: "new.py", names: [requested], index: index, session: nil) }
        let actual = try root.read(indexed)
        let handoff = ProjectCodePlanHandoff(goal: "Exact", root: root, indexID: index.snapshot, sources: [.init(id: 1, file: actual)])
        try handoff.validate(in: index)
        // An index whose sole entry is only canonically equivalent is
        // rejected even though the underlying disk may normalize names.
        var aliasIndex = index; aliasIndex.entries = [ProjectEntry(id: requested)]
        #expect(throws: ProjectProblem.self) { try handoff.validate(in: aliasIndex) }
    }
}
