import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

@MainActor
struct ChipPersonalNotesTests {
    @Test func migratedHistoryAndProviderScopedNotesPersistWithoutGrants() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(#"{"version":1,"threads":[],"selected":{}}"#.utf8)
            .write(to: dir.appendingPathComponent(ChipHistoryArchive.filename))
        let chip = ChipConversation(directory: dir)
        #expect(!chip.loadFailed && chip.notesProvider == nil)
        #expect(!chip.savePersonalNotes("Never unscoped", for: "unconfigured"))
        let local = try #require(LocalAPIEndpoint("http://localhost:1234"))
        #expect(chip.switchProvider(local))
        let key = try #require(chip.notesProvider)
        #expect(chip.savePersonalNotes("Prefer examples", for: key))
        chip.setPersonalNotesForNextReply(true)
        #expect(chip.includePersonalNotesNextReply)
        chip.clear()
        #expect(chip.personalNotes == "Prefer examples" && !chip.includePersonalNotesNextReply)
        #expect(chip.switchProvider(.onDevice))
        #expect(chip.personalNotes.isEmpty)
        #expect(!chip.savePersonalNotes("Wrong provider", for: key))
        let apple = try #require(chip.notesProvider)
        #expect(chip.savePersonalNotes("Apple only", for: apple))
        let restarted = ChipConversation(directory: dir)
        #expect(restarted.switchProvider(local))
        #expect(restarted.personalNotes == "Prefer examples")
        #expect(!restarted.includePersonalNotesNextReply)
        #expect(restarted.switchProvider(.onDevice))
        #expect(restarted.personalNotes == "Apple only")
        #expect(restarted.savePersonalNotes("  ", for: apple))
        #expect(restarted.personalNotes.isEmpty)
        #expect(try restarted.backup().personalNotes?[key] == "Prefer examples")
        try restarted.reset()
        #expect(restarted.switchProvider(local))
        #expect(restarted.personalNotes.isEmpty)
    }

    @Test func exactGrantConsumedOnceAndNotAppliedToRemoteOrUnsent() throws {
        let chip = ChipConversation()
        #expect(chip.switchProvider(.onDevice))
        let key = try #require(chip.notesProvider)
        #expect(chip.savePersonalNotes("fixture-note-sentinel", for: key))
        #expect(!chip.systemPrompt.contains("fixture-note-sentinel"))
        #expect(!chip.savePersonalNotes(String(repeating: "é", count: 2049), for: key))
        #expect(chip.personalNotes == "fixture-note-sentinel")
        chip.setPersonalNotesForNextReply(true)
        #expect(chip.begin(retry: false) == nil)
        #expect(chip.includePersonalNotesNextReply)
        chip.draft = "Question"
        let first = try #require(chip.begin(retry: false))
        #expect(!first.contains { $0.content.contains("fixture-note-sentinel") })
        #expect(chip.instructionsForReply(allowPersonalNotes: false) == chip.systemPrompt)
        #expect(!chip.includePersonalNotesNextReply)
        chip.finish(.failed)
        chip.setPersonalNotesForNextReply(true)
        _ = try #require(chip.begin(retry: true))
        #expect(chip.instructionsForReply(allowPersonalNotes: true).contains("> fixture-note-sentinel"))
        #expect(chip.personalNotesUsedInReply)
        #expect(!chip.includePersonalNotesNextReply)
        chip.finish(.complete)
        #expect(!chip.personalNotesUsedInReply)
        chip.draft = "More"
        _ = try #require(chip.begin(retry: false))
        #expect(!chip.instructionsForReply(allowPersonalNotes: true).contains("fixture-note-sentinel"))
        chip.finish(.complete)
        #expect(!chip.messages.contains { $0.content.contains("fixture-note-sentinel") })
        chip.setPersonalNotesForNextReply(true)
        chip.modelID = "another-model"
        #expect(!chip.includePersonalNotesNextReply)
        chip.setPersonalNotesForNextReply(true)
        #expect(chip.startNewConversation())
        #expect(!chip.includePersonalNotesNextReply && chip.personalNotes == "fixture-note-sentinel")
    }

    @Test func actualSendOnlyIncludesNotesInExplicitLocalReply() async throws {
        let fixture = await WorkspaceModelFixture()
        defer { fixture.cleanup() }
        let model = fixture.model
        let chip = model.chip
        let key = try #require(chip.notesProvider)
        #expect(chip.savePersonalNotes("fixture-note-sentinel", for: key))
        chip.draft = "First"
        model.sendToChip()
        try await fixture.finish()
        #expect(chip.messages.last?.content == "first")
        chip.setPersonalNotesForNextReply(true)
        chip.draft = "Second"
        model.sendToChip()
        try await fixture.finish()
        #expect(chip.messages.last?.content == "first saw-notes")
        #expect(!chip.includePersonalNotesNextReply)
        chip.setPersonalNotesForNextReply(true)
        chip.draft = "Third"
        model.sendToChip(linkedDevice: UUID())
        try await fixture.finish()
        #expect(chip.messages.last?.content == "first")
        #expect(!chip.includePersonalNotesNextReply)
    }
}
