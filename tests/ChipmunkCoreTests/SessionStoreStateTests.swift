import Foundation
import Testing
@testable import ChipmunkCore

// Checkpoint 2 (part 2): the persistence half of the completion rule. The
// client and parser decide *whether* a stream completed; this verifies the
// store then *preserves* whatever state it is handed — an interrupted or
// failed reply round-trips with its state and partial content intact, and is
// never silently promoted to complete.
//
// Note on scope: the decision of which state to save (complete vs interrupted
// vs failed) lives in ChatViewModel.streamReply and is covered by
// ChipmunkAppTests. These tests verify the store's persistence contract.

struct SessionStoreStateTests {
    private func makeStore() -> (SessionStore, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("chipmunk-state-tests-\(UUID().uuidString)", isDirectory: true)
        return (SessionStore(directory: dir), dir)
    }
    private func cleanup(_ dir: URL) {
        try? FileManager.default.removeItem(at: dir)
    }

    /// An interrupted reply — the state a truncated or cancelled stream leaves
    /// behind — persists with its partial content and state intact, and a fresh
    /// store instance reads it back exactly the same. It is never complete.
    @Test func interruptedReplyPersistsWithStateIntact() async throws {
        let (store, dir) = makeStore()
        defer { cleanup(dir) }
        let session = try await store.create(title: "Interrupted", model: "Haiku 9.9")
        let partial = "Hello wor" // a reply cut off mid-word
        var updated = try await store.appendUserMessage(to: session, content: "hi")
        updated = try await store.appendAssistantMessage(to: updated, content: partial, state: .interrupted)

        // The in-memory copy reports interrupted, never complete.
        #expect(updated.messages.last?.state == .interrupted)
        #expect(updated.messages.last?.content == partial)

        // A fresh store instance (simulating an app relaunch) reads it back the
        // same way: interrupted with the partial text preserved.
        let reopened = SessionStore(directory: dir)
        let loaded = try await reopened.load(id: session.id)
        let assistant = loaded.messages.last
        #expect(assistant?.role == .assistant)
        #expect(assistant?.state == .interrupted)
        #expect(assistant?.content == partial)
    }

    /// A failed reply (e.g. a transport error after partial output) persists the
    /// same way: state and content intact across a reload.
    @Test func failedReplyPersistsWithStateIntact() async throws {
        let (store, dir) = makeStore()
        defer { cleanup(dir) }
        let session = try await store.create(title: "Failed", model: "Haiku 9.9")
        var updated = try await store.appendUserMessage(to: session, content: "hi")
        updated = try await store.appendAssistantMessage(to: updated, content: "partial", state: .failed)

        let reopened = SessionStore(directory: dir)
        let loaded = try await reopened.load(id: session.id)
        #expect(loaded.messages.last?.state == .failed)
        #expect(loaded.messages.last?.content == "partial")
    }

    /// A complete reply persists as complete. Included so the three states are
    /// verified side by side and a future regression that conflates them is
    /// caught.
    @Test func completeReplyPersistsAsComplete() async throws {
        let (store, dir) = makeStore()
        defer { cleanup(dir) }
        let session = try await store.create(title: "Complete", model: "Haiku 9.9")
        var updated = try await store.appendUserMessage(to: session, content: "hi")
        updated = try await store.appendAssistantMessage(to: updated, content: "hello world", state: .complete)

        let reopened = SessionStore(directory: dir)
        let loaded = try await reopened.load(id: session.id)
        #expect(loaded.messages.last?.state == .complete)
        #expect(loaded.messages.last?.content == "hello world")
    }

    /// Every message state survives a JSON round-trip through the store's
    /// encoder/decoder. Guards against a state being dropped or mistranslated
    /// during serialization.
    @Test func allMessageStatesRoundTrip() async throws {
        let (store, dir) = makeStore()
        defer { cleanup(dir) }
        let session = try await store.create(title: "States", model: "Haiku 9.9")
        let states: [MessageState] = [.complete, .interrupted, .failed, .canceled, .streaming]
        var updated = session
        for (i, state) in states.enumerated() {
            updated = try await store.appendAssistantMessage(
                to: updated, content: "msg \(i)", state: state
            )
        }
        let reopened = SessionStore(directory: dir)
        let loaded = try await reopened.load(id: session.id)
        // Positions are monotonic and each state survives in order.
        #expect(loaded.messages.map(\.state) == states)
        #expect(loaded.messages.map(\.position) == [1, 2, 3, 4, 5])
    }

    /// A streaming checkpoint survives a crash/quit as an interrupted partial
    /// reply on the next launch, using the same message ID, and is removed so
    /// later launches do not duplicate it.
    @Test func streamingDraftRecoversAsInterruptedWithoutDuplicating() async throws {
        let (store, dir) = makeStore()
        defer { cleanup(dir) }
        let session = try await store.create(title: "Crash", model: "Haiku 9.9")
        _ = try await store.appendUserMessage(to: session, content: "question")
        let draftID = UUID()
        try await store.saveStreamingDraft(
            sessionID: session.id, messageID: draftID, content: "partial answer"
        )

        let fm = FileManager.default
        let draftsDir = dir.appendingPathComponent(".streaming-drafts", isDirectory: true)
        let draftFile = draftsDir.appendingPathComponent("\(draftID.uuidString).json")
        let dirPerms = try fm.attributesOfItem(atPath: draftsDir.path)[.posixPermissions] as? NSNumber
        let filePerms = try fm.attributesOfItem(atPath: draftFile.path)[.posixPermissions] as? NSNumber
        #expect(dirPerms?.intValue == 0o700)
        #expect(filePerms?.intValue == 0o600)

        await store.recoverStreamingDrafts()
        var loaded = try await store.load(id: session.id)
        #expect(loaded.messages.map(\.role) == [.user, .assistant])
        #expect(loaded.messages.map(\.content) == ["question", "partial answer"])
        #expect(loaded.messages.last?.id == draftID)
        #expect(loaded.messages.last?.state == .interrupted)
        #expect(loaded.messages.map(\.position) == [1, 2])
        #expect(!fm.fileExists(atPath: draftFile.path))

        // A second recovery (next launch) is idempotent.
        await store.recoverStreamingDrafts()
        loaded = try await store.load(id: session.id)
        #expect(loaded.messages.count == 2)
        #expect(loaded.messages.last?.id == draftID)
    }

    /// If the final reply save succeeded but the app died before deleting the
    /// journal, recovery recognizes the saved message ID and does not append a
    /// duplicate interrupted copy over a complete reply.
    @Test func streamingDraftDoesNotDuplicateAlreadySavedReply() async throws {
        let (store, dir) = makeStore()
        defer { cleanup(dir) }
        let session = try await store.create(title: "Saved", model: "Haiku 9.9")
        let withPrompt = try await store.appendUserMessage(to: session, content: "question")
        let savedID = UUID()
        _ = try await store.appendMessage(
            ChatMessage(
                id: savedID,
                position: withPrompt.nextEvent,
                role: .assistant,
                content: "complete answer",
                state: .complete
            ),
            to: withPrompt
        )
        try await store.saveStreamingDraft(
            sessionID: session.id, messageID: savedID, content: "complete answer"
        )

        await store.recoverStreamingDrafts()
        let loaded = try await store.load(id: session.id)
        #expect(loaded.messages.count == 2)
        #expect(loaded.messages.last?.id == savedID)
        #expect(loaded.messages.last?.state == .complete)
        let draftsDir = dir.appendingPathComponent(".streaming-drafts", isDirectory: true)
        let remaining = (try? FileManager.default.contentsOfDirectory(atPath: draftsDir.path)) ?? []
        #expect(remaining.filter { $0.hasSuffix(".json") }.isEmpty)
    }

    /// Journals for deleted sessions are discarded, and an explicit discard
    /// leaves nothing for recovery to append.
    @Test func streamingDraftDiscardAndDeletedSessionCleanup() async throws {
        let (store, dir) = makeStore()
        defer { cleanup(dir) }
        let first = try await store.create(title: "Discard", model: "Haiku 9.9")
        _ = try await store.appendUserMessage(to: first, content: "question")
        let discardedID = UUID()
        try await store.saveStreamingDraft(
            sessionID: first.id, messageID: discardedID, content: "partial"
        )
        await store.discardStreamingDraft(sessionID: first.id, messageID: discardedID)

        let second = try await store.create(title: "Deleted", model: "Haiku 9.9")
        _ = try await store.appendUserMessage(to: second, content: "question")
        try await store.saveStreamingDraft(
            sessionID: second.id, messageID: UUID(), content: "orphan"
        )
        try await store.delete(id: second.id)

        await store.recoverStreamingDrafts()
        let firstLoaded = try await store.load(id: first.id)
        #expect(firstLoaded.messages.count == 1)
        #expect(firstLoaded.messages.first?.role == .user)
        let draftsDir = dir.appendingPathComponent(".streaming-drafts", isDirectory: true)
        let remaining = (try? FileManager.default.contentsOfDirectory(atPath: draftsDir.path)) ?? []
        #expect(remaining.filter { $0.hasSuffix(".json") }.isEmpty)
    }
    @Test func backupRestoresPendingStreamingDraft() async throws {
        let (store, dir) = makeStore()
        let backup = dir.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        let restored = dir.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        defer { cleanup(dir); cleanup(backup); cleanup(restored) }
        let session = try await store.create(title: "Backup", model: "model")
        _ = try await store.appendUserMessage(to: session, content: "question")
        let draftID = UUID()
        try await store.saveStreamingDraft(sessionID: session.id, messageID: draftID, content: "partial")
        try await store.backup(to: backup)
        _ = try SessionStore.restore(from: backup, to: restored)
        let recovered = SessionStore(directory: restored)
        await recovered.recoverStreamingDrafts()
        let result = try await recovered.load(id: session.id)
        #expect(result.messages.last?.id == draftID)
        #expect(result.messages.last?.content == "partial")
        #expect(result.messages.last?.state == .interrupted)
    }

    @Test func resetRemovesStreamingDrafts() async throws {
        let (store, dir) = makeStore()
        defer { cleanup(dir) }
        let session = try await store.create(title: "Reset", model: "model")
        let draftID = UUID()
        try await store.saveStreamingDraft(sessionID: session.id, messageID: draftID, content: "private")
        try await store.removeAllSessions()
        let path = dir.appendingPathComponent(".streaming-drafts").appendingPathComponent("\(draftID.uuidString).json")
        #expect(!FileManager.default.fileExists(atPath: path.path))
    }

}
