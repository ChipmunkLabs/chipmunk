import Foundation
import Testing
@testable import ChipmunkApp
import ChipmunkCore

@MainActor
struct MiniChipsTests {
    @Test func mentionsAreOrderedDeduplicatedAndBounded() throws {
        let members = MiniChip.starters + [MiniChip(name: "마루", role: "Writer")]
        let selected = try MiniAssignment.recipients(
            for: "Try a@site.com. @sage, @Scout and @SAGE ask @마루.", in: members
        )
        #expect(selected.map(\.name) == ["Sage", "Scout", "마루"])
        #expect(try MiniAssignment.recipients(for: "Question for everyone", in: members) == members)
        #expect(throws: MiniChipIssue.self) {
            try MiniAssignment.recipients(for: "@Missing please help", in: members)
        }
    }

    @Test func profilesAreValidatedAndPrivateMessagesAreSeparateAcrossLaunches() async throws {
        let fixture = await WorkspaceModelFixture()
        defer { fixture.cleanup() }
        let model = fixture.model
        let team = model.miniChips
        let first = team.members[0]
        var reviewer = team.members[1]
        reviewer.modelID = "second"
        try team.save(reviewer)
        #expect(throws: MiniChipIssue.self) { try team.save(MiniChip(name: "scout", role: "Writer")) }
        #expect(throws: MiniChipIssue.self) { try team.save(MiniChip(name: "two names", role: "Writer")) }

        model.draftPrompt = "regular-task"
        model.chip.draft = "private-plan"
        team.draft = "Team question"
        team.select(first.id)
        team.draft = "private-plan @Sage"
        try team.send(using: model)
        try await fixture.finish()
        #expect(team.assignments[0].turns.map(\.text) == ["first diagnosis saw-private"])
        team.select(MiniChipArchive.teamID)
        #expect(team.draft == "Team question")
        try team.send(using: model)
        #expect(model.workspaceGeneration == .miniChips)
        #expect(!model.canSendToChip && !model.canReset && !model.send("Overlap"))
        #expect(throws: MiniChipIssue.self) { try team.send(using: model) }
        team.select(reviewer.id)
        team.draft = "Other draft"
        try await fixture.finish()
        #expect(team.assignments.isEmpty && team.draft == "Other draft")
        #expect(model.sessions.isEmpty && model.current == nil && model.chip.messages.isEmpty)
        #expect(model.draftPrompt == "regular-task" && model.chip.draft == "private-plan")

        let directory = fixture.directory.appendingPathComponent("team")
        let restored = MiniChips(directory: directory)
        #expect(restored.members == team.members)
        #expect(restored.roomID == reviewer.id && restored.draft == "Other draft")
        restored.select(MiniChipArchive.teamID)
        let task = try #require(restored.assignments.first)
        #expect(task.turns.map(\.text) == ["first diagnosis", "second verification received-handoff"])
        #expect(task.turns.allSatisfy { $0.state == .complete })
        for (path, permissions) in [(directory, 0o700), (directory.appendingPathComponent("team.json"), 0o600)] {
            let attrs = try FileManager.default.attributesOfItem(atPath: path.path)
            #expect(attrs[.posixPermissions] as? Int == permissions)
        }
        restored.select(first.id)
        #expect(restored.assignments.first?.prompt == "private-plan @Sage")
        restored.clearRoom(removeMember: true)
        #expect(restored.assignments.first?.id == task.id)
        #expect(MiniChips(directory: directory).members == [reviewer])
        try await model.fullReset()
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("team.json").path))
        #expect(team.assignments.isEmpty && team.draft.isEmpty)
    }

    @Test func failedHandoffDoesNotRunNextMemberAndRetryReusesCompletedTurns() async throws {
        let fixture = await WorkspaceModelFixture()
        defer { fixture.cleanup() }
        let model = fixture.model
        let team = model.miniChips
        var scout = team.members[0]
        scout.modelID = "second"
        try team.save(scout)
        let writer = MiniChip(name: "Maple", role: "Writer", modelID: "second")
        try team.save(writer)
        team.draft = "break-stream"
        try team.send(using: model)
        try await fixture.finish()
        let original = try #require(team.assignments.first)
        #expect(original.turns.map(\.state) == [.complete, .failed, .stopped])
        #expect(original.turns.last?.text == "")
        var sage = team.members[1]
        sage.modelID = "second"
        try team.save(sage)
        team.draft = "Draft for later"
        try team.send(using: model, retry: true, reviewedRetry: team.prepareRetry(using: model))
        try await fixture.finish()
        #expect(team.assignments.count == 1)
        #expect(team.assignments[0].turns[0].id == original.turns[0].id)
        #expect(team.assignments[0].turns.allSatisfy { $0.state == .complete })
        #expect(team.draft == "Draft for later")
    }

    @Test func stopCancelsTheWholeChainAndDisconnectedDraftSurvives() async throws {
        let fixture = await WorkspaceModelFixture()
        defer { fixture.cleanup() }
        let model = fixture.model
        let team = model.miniChips
        team.draft = "Please coordinate"
        try team.send(using: model)
        model.stopWorkspaceTask(for: .miniChips)
        #expect(!model.canPickModel)
        try await fixture.finish()
        #expect(team.assignments[0].turns.allSatisfy { $0.state == .stopped && $0.text.isEmpty })
        var scout = team.members[0]
        scout.modelID = "missing"
        try team.save(scout)
        team.draft = "Do not lose this"
        #expect(throws: MiniChipIssue.self) { try team.send(using: model) }
        #expect(team.draft == "Do not lose this" && team.assignments.count == 1)
        await model.applyEndpoint(nil)
        #expect(throws: MiniChipIssue.self) { try team.send(using: model) }
        #expect(team.draft == "Do not lose this")
    }

    @Test func explicitHandoffQuotesTheChosenAnswerAndRequiresSend() async throws {
        let fixture = await WorkspaceModelFixture()
        defer { fixture.cleanup() }
        let model = fixture.model
        let team = model.miniChips
        team.draft = "@Scout Find the cause"
        try team.send(using: model)
        try await fixture.finish()
        let turn = try #require(team.assignments.first?.turns.first)
        let sage = team.members[1]
        team.draft = "Check this claim"
        team.followUp(on: turn.id, with: sage)
        #expect(team.draft == "@Sage Check this claim")
        #expect(team.reference?.turnID == turn.id && !model.isGenerating)
        team.select(sage.id)
        team.followUp(on: turn.id, with: sage)
        #expect(team.reference == nil && team.draft.isEmpty)
        team.select(MiniChipArchive.teamID)
        try team.send(using: model)
        try await fixture.finish()
        let followUp = try #require(team.assignments.last)
        #expect(followUp.turns.map(\.text) == ["first verification received-handoff"])
        #expect(followUp.reference?.turnID == turn.id && team.reference == nil)
    }

    @Test func archiveInterruptionAndInvalidDataAreNeverSilentlyResumedOrOverwritten() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        var archive = MiniChipArchive()
        var task = MiniAssignment(prompt: "pending", turns: archive.members.map { .init($0, fallback: "first") })
        task.turns[0].state = .responding
        archive.rooms[MiniChipArchive.teamID] = [task]
        try archive.save(to: dir)
        let reloaded = MiniChips(directory: dir)
        #expect(reloaded.assignments[0].turns.map(\.state) == [.stopped, .stopped])
        #expect(reloaded.workingRoom == nil)
        let file = dir.appendingPathComponent(MiniChipArchive.filename)
        let original = Data("not an archive".utf8)
        try original.write(to: file)
        let broken = MiniChips(directory: dir)
        #expect(broken.loadFailed)
        #expect(throws: MiniChipIssue.self) { try broken.save(MiniChip(name: "Leaf", role: "Tester")) }
        broken.clearRoom()
        #expect(try Data(contentsOf: file) == original)
    }

    @Test func settingsReturnsToTaskPages() {
        let model = ChatViewModel(autoLoad: false)
        let router = WorkspaceRouter()
        for page in [WorkspacePage.miniChips, .review] {
            router.open(page, model: model)
            router.open(.settings, model: model)
            router.back(in: model)
            #expect(router.page == page)
        }
    }
}
