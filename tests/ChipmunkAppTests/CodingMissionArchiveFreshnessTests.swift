import Foundation
import Testing
@testable import ChipmunkApp

@MainActor
struct CodingMissionArchiveFreshnessTests {
    @Test func missionExternalArchiveReplacementBlocksRecipeHandoffAndMutationWithoutOverwriting() throws {
        let disk = ScratchProject(), archive = ScratchProject()
        defer { disk.cleanup(); archive.cleanup() }
        try disk.write("main.py", "value = 1\n")
        let root = try ProjectFolderScope(disk.url)
        let index = ProjectIndex(root: root, entries: [ProjectEntry(id: "main.py")])
        let store = CodingMissionStore(directory: archive.url)
        let id = try store.create(root: root, title: "Mission", objective: "Goal", goals: ["Change value"])
        let step = try #require(store.missions.first?.steps.first?.id)
        try store.configure(id, step: step, index: index, goal: "Change value", paths: ["main.py"])
        let handoff = try store.handoff(id, step: step, index: index)
        #expect(handoff.names == ["main.py"])
        let file = archive.url.appendingPathComponent("coding-missions.json"), external = Data("synthetic competing mission archive".utf8)
        try external.write(to: file, options: .atomic)
        #expect(throws: ProjectProblem.self) { try store.handoff(id, step: step, index: index) }
        #expect(store.issue != nil)
        #expect(throws: ProjectProblem.self) { try store.configure(id, step: step, index: index, goal: "New goal", paths: ["main.py"]) }
        #expect(try Data(contentsOf: file) == external)
    }

    @Test func checkpointExternalReplacementBlocksNewActionAndFreshEvidenceLink() throws {
        let disk = ScratchProject(), archive = ScratchProject(), missionArchive = ScratchProject()
        defer { disk.cleanup(); archive.cleanup(); missionArchive.cleanup() }
        try disk.write("main.py", "value = 1\n")
        let root = try ProjectFolderScope(disk.url)
        let index = ProjectIndex(root: root, entries: [ProjectEntry(id: "main.py")])
        let draft = try CodingWorkflowDraft(goal: "Change value", names: ["main.py"], index: index, runner: .python, filter: "test_value")
        let history = CodingWorkflowRecovery(directory: archive.url)
        let closed = CodingWorkflowRecoveryRecord(draft: draft, runner: .python, filter: "test_value", bindPrimaryChecks: true, bindEdits: true)
        try history.begin(closed); try history.close(closed.id, root: root, completed: false)
        #expect(try history.currentReportForEvidence(closed.id, in: root).phase == .paused)
        let active = CodingWorkflowRecoveryRecord(draft: draft, runner: .python, filter: "test_value", bindPrimaryChecks: true, bindEdits: true)
        try history.begin(active)
        #expect(throws: ProjectProblem.self) { try history.currentReportForEvidence(active.id, in: root) }
        #expect(try history.currentReportForEvidence(active.id, in: root, allowActive: true).phase == .active)
        let store = CodingMissionStore(directory: missionArchive.url)
        let mission = try store.create(root: root, title: "Mission", objective: "Goal", goals: ["Change value"])
        let step = try #require(store.missions.first?.steps.first?.id)
        try store.configure(mission, step: step, index: index, goal: "Change value", paths: ["main.py"])
        let file = archive.url.appendingPathComponent("coding-workflows.json"), external = Data("synthetic competing workflow archive".utf8)
        try external.write(to: file, options: .atomic)
        #expect(throws: ProjectProblem.self) {
            try history.checkpoint(active.id, root: root, step: .baselineStarted, requestID: UUID())
        }
        #expect(history.issue != nil)
        #expect(throws: ProjectProblem.self) {
            try store.attachGuided(mission, step: step, checkpointID: closed.id, root: root, history: history)
        }
        #expect(store.missions.first?.steps.first?.evidence.isEmpty == true)
        #expect(history.records.first(where: { $0.id == active.id })?.events.count == 1)
        #expect(try Data(contentsOf: file) == external)
    }

    @Test func missionLargeLocalSourceHandoffsToFreshGuidedButNotFullSourceCandidate() throws {
        let disk = ScratchProject(), archive = ScratchProject()
        defer { disk.cleanup(); archive.cleanup() }
        let source = String(repeating: "# local disposable padding\n", count: 4_000) + "value = 1\n"
        #expect(source.utf8.count > 48 * 1024 && source.utf8.count < 256 * 1024)
        try disk.write("main.py", source)
        let root = try ProjectFolderScope(disk.url), index = ProjectIndex(root: root, entries: [ProjectEntry(id: "main.py")])
        let store = CodingMissionStore(directory: archive.url)
        let id = try store.create(root: root, title: "Large file repair", objective: "Goal", goals: ["Change a value"])
        let step = try #require(store.missions.first?.steps.first?.id)
        try store.configure(id, step: step, index: index, goal: "Change a value", paths: ["main.py"])
        #expect(throws: ProjectProblem.self) { try store.handoff(id, step: step, index: index) }
        let guided = try store.handoff(id, step: step, index: index, allowLargeGuided: true)
        try guided.validate(in: index)
        #expect(guided.sources.first?.file.text.utf8.elementsEqual(source.utf8) == true)
        let draft = try CodingWorkflowDraft(goal: guided.goal, names: guided.names, index: index, runner: .python, filter: "test_value")
        #expect(draft.selection.requiresFocusedSource)
    }
}
