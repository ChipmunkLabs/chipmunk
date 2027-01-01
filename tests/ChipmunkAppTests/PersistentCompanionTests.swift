import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

@MainActor
struct PersistentCompanionTests {
    @Test func chipMultipleConversationsAndProviderDraftsRecoverWithoutCrossingRoutes() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let local = try #require(LocalAPIEndpoint("http://127.0.0.1:1234/v1"))
        let chip = ChipConversation(directory: dir)
        #expect(chip.switchProvider(local))
        chip.modelID = "first"
        chip.mode = .coach
        chip.draft = "Original"
        #expect(chip.attach(title: "Fixture", text: "private excerpt"))
        let context = try #require(chip.begin(retry: false))
        let firstID = chip.activeThreadID
        chip.receive("Partial")
        #expect(chip.flush())
        let reopened = ChipConversation(directory: dir)
        #expect(reopened.switchProvider(local))
        #expect(reopened.messages.last?.state == .interrupted)
        #expect(reopened.messages.last?.content == "Partial")
        #expect(reopened.displayText(try #require(context.first)) == "Original")
        reopened.draft = "Next draft"
        #expect(reopened.startNewConversation())
        #expect(reopened.modelID == "first" && reopened.messages.isEmpty)
        reopened.draft = "Second thread"
        #expect(reopened.flush())
        let secondID = reopened.activeThreadID
        #expect(reopened.switchProvider(.onDevice))
        #expect(reopened.draft.isEmpty && reopened.history.isEmpty && reopened.messages.isEmpty)
        reopened.draft = "Apple-only draft"
        #expect(reopened.flush())
        #expect(reopened.switchProvider(local))
        #expect(reopened.activeThreadID == secondID && reopened.draft == "Second thread")
        #expect(reopened.openHistory(firstID))
        #expect(reopened.draft == "Next draft" && reopened.messages.last?.content == "Partial")
        #expect(reopened.history.count == 2)
        let restart = ChipConversation(directory: dir)
        #expect(restart.switchProvider(local))
        #expect(restart.activeThreadID == firstID)
        #expect(restart.switchProvider(.onDevice))
        #expect(restart.draft == "Apple-only draft")
        #expect(!restart.openHistory(firstID))
    }

    @Test func corruptChipHistoryIsNotSilentlyReplaced() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent(ChipHistoryArchive.filename)
        let original = Data("damaged record".utf8)
        try original.write(to: file)
        let chip = ChipConversation(directory: dir)
        #expect(chip.loadFailed && chip.storageIssue != nil)
        chip.draft = "must not overwrite"
        #expect(chip.begin(retry: false) == nil)
        #expect(!chip.flush())
        #expect(try Data(contentsOf: file) == original)
    }

    @Test func miniChipsPreservesRoomsDraftsAndInterruptedReplies() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        var prior = MiniChipArchive()
        let member = try #require(prior.members.first)
        var turn = MiniAssignment.Turn(member, fallback: "first")
        turn.state = .responding
        turn.text = "Partial draft"
        let assignment = MiniAssignment(prompt: "Fixture", turns: [turn])
        prior.rooms[member.id] = [assignment]
        try prior.save(to: dir)
        let team = MiniChips(directory: dir)
        team.select(member.id)
        team.draft = "Direct draft"
        team.select(MiniChipArchive.teamID)
        team.draft = "Team draft"
        team.select(member.id)
        team.flushDrafts()
        let reloaded = MiniChips(directory: dir)
        #expect(reloaded.roomID == member.id && reloaded.draft == "Direct draft")
        #expect(reloaded.assignments.last?.turns.first?.state == .stopped)
        #expect(reloaded.assignments.last?.turns.first?.text == "Partial draft")
        reloaded.select(MiniChipArchive.teamID)
        #expect(reloaded.draft == "Team draft")
    }

    @Test func fullBackupRestoresChipHistoryAndMiniDraftsWithoutConnectingProvider() async throws {
        let fixture = await WorkspaceModelFixture(persistWorkspace: true)
        let prefsName = UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: prefsName))
        defer { fixture.cleanup(); prefs.removePersistentDomain(forName: prefsName) }
        let model = fixture.model
        let endpoint = try #require(model.endpoint)
        model.chip.draft = "Private chip draft"
        model.miniChips.draft = "Team draft"
        let backup = try await model.librarySnapshot()
        #expect(backup.chip?.threads.first(where: { $0.draft == "Private chip draft" }) != nil)
        let url = fixture.directory.appendingPathComponent("copy.chipbackup")
        try await backup.write(to: url)
        let copy = try await LibraryBackup.read(url)
        let base = fixture.directory.appendingPathComponent("copies")
        try await LibraryLocations(base: base, preferences: prefs).restore(copy)
        let restored = LibraryLocations(base: base, preferences: prefs).makeModel(autoLoad: false)
        #expect(restored.endpoint == nil)
        #expect(restored.chip.switchProvider(endpoint))
        #expect(restored.chip.draft == "Private chip draft")
        #expect(restored.miniChips.draft == "Team draft")
    }
}
