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
    private func draftAnchor(_ session: Session) throws -> StreamingDraftAnchor {
        let parent = try #require(session.messages.last(where: { $0.role == .user }))
        return try #require(StreamingDraftAnchor(session: session, parentUserID: parent.id))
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
        let withPrompt = try await store.appendUserMessage(to: session, content: "question")
        let anchor = try draftAnchor(withPrompt)
        let draftID = UUID()
        let receipt = InferenceReceipt(provider: "Local API", model: "Haiku 9.9", remote: false)
        try await store.saveStreamingDraft(anchor: anchor, messageID: draftID, content: "partial answer", receipt: receipt)

        let fm = FileManager.default
        let draftsDir = dir.appendingPathComponent(".streaming-drafts", isDirectory: true)
        let draftFile = draftsDir.appendingPathComponent("\(draftID.uuidString).streaming")
        let dirPerms = try fm.attributesOfItem(atPath: draftsDir.path)[.posixPermissions] as? NSNumber
        let filePerms = try fm.attributesOfItem(atPath: draftFile.path)[.posixPermissions] as? NSNumber
        #expect(dirPerms?.intValue == 0o700)
        #expect(filePerms?.intValue == 0o600)

        let reopened = SessionStore(directory: dir)
        let live = await store.recoverStreamingDrafts()
        #expect(live.recovered == 0)
        await reopened.recoverStreamingDrafts()
        var loaded = try await reopened.load(id: session.id)
        #expect(loaded.messages.map(\.role) == [.user, .assistant])
        #expect(loaded.messages.map(\.content) == ["question", "partial answer"])
        #expect(loaded.messages.last?.id == draftID)
        #expect(loaded.messages.last?.state == .interrupted)
        #expect(loaded.messages.last?.receipt == receipt)
        #expect(loaded.messages.map(\.position) == [1, 2])
        #expect(!fm.fileExists(atPath: draftFile.path))

        // A second recovery (next launch) is idempotent.
        await reopened.recoverStreamingDrafts()
        loaded = try await reopened.load(id: session.id)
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
        try await store.saveStreamingDraft(anchor: draftAnchor(withPrompt), messageID: savedID, content: "complete", receipt: nil)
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
        let reopened = SessionStore(directory: dir)
        await reopened.recoverStreamingDrafts()
        let loaded = try await reopened.load(id: session.id)
        #expect(loaded.messages.count == 2)
        #expect(loaded.messages.last?.id == savedID)
        #expect(loaded.messages.last?.state == .complete)
        let draftsDir = dir.appendingPathComponent(".streaming-drafts", isDirectory: true)
        let remaining = (try? FileManager.default.contentsOfDirectory(atPath: draftsDir.path)) ?? []
        #expect(remaining.filter { $0.hasSuffix(".streaming") }.isEmpty)
    }

    /// Journals for deleted sessions are discarded, and an explicit discard
    /// leaves nothing for recovery to append.
    @Test func streamingDraftDiscardAndDeletedSessionCleanup() async throws {
        let (store, dir) = makeStore()
        defer { cleanup(dir) }
        let first = try await store.create(title: "Discard", model: "Haiku 9.9")
        let firstPrompt = try await store.appendUserMessage(to: first, content: "question")
        let discardedID = UUID()
        try await store.saveStreamingDraft(anchor: draftAnchor(firstPrompt), messageID: discardedID, content: "partial", receipt: nil)
        await store.discardStreamingDraft(sessionID: first.id, messageID: discardedID)

        let second = try await store.create(title: "Deleted", model: "Haiku 9.9")
        let secondPrompt = try await store.appendUserMessage(to: second, content: "question")
        try await store.saveStreamingDraft(anchor: draftAnchor(secondPrompt), messageID: UUID(), content: "orphan", receipt: nil)
        try await store.delete(id: second.id)

        let reopened = SessionStore(directory: dir)
        await reopened.recoverStreamingDrafts()
        let firstLoaded = try await reopened.load(id: first.id)
        #expect(firstLoaded.messages.count == 1)
        #expect(firstLoaded.messages.first?.role == .user)
        let draftsDir = dir.appendingPathComponent(".streaming-drafts", isDirectory: true)
        let remaining = (try? FileManager.default.contentsOfDirectory(atPath: draftsDir.path)) ?? []
        #expect(remaining.filter { $0.hasSuffix(".streaming") }.isEmpty)
    }
    @Test func backupRestoresPendingStreamingDraft() async throws {
        let (store, dir) = makeStore()
        let backup = dir.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        let restored = dir.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        defer { cleanup(dir); cleanup(backup); cleanup(restored) }
        let session = try await store.create(title: "Backup", model: "model")
        let prompt = try await store.appendUserMessage(to: session, content: "question")
        let draftID = UUID()
        try await store.saveStreamingDraft(anchor: draftAnchor(prompt), messageID: draftID, content: "partial", receipt: nil)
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
        let prompt = try await store.appendUserMessage(to: session, content: "question")
        let draftID = UUID()
        try await store.saveStreamingDraft(anchor: draftAnchor(prompt), messageID: draftID, content: "private", receipt: nil)
        let journal = dir.appendingPathComponent(".streaming-drafts")
        let temp = journal.appendingPathComponent(".\(draftID.uuidString).tmp")
        let quarantine = journal.appendingPathComponent("\(UUID().uuidString).quarantined")
        let legacy = journal.appendingPathComponent("\(UUID().uuidString).json")
        let unknown = journal.appendingPathComponent("unrelated.txt")
        for file in [temp, quarantine, legacy, unknown] { try Data("torn private bytes".utf8).write(to: file) }
        let link = journal.appendingPathComponent("\(UUID().uuidString).checkpoint")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: unknown)
        try await store.removeAllSessions()
        for file in [temp, quarantine, legacy, journal.appendingPathComponent("\(draftID.uuidString).streaming")] {
            #expect(!FileManager.default.fileExists(atPath: file.path))
        }
        #expect(FileManager.default.fileExists(atPath: unknown.path))
        #expect(FileManager.default.fileExists(atPath: link.path))

    }

    @Test func staleCheckpointDoesNotAttachToNewerPromptOrAcceptLateWrite() async throws {
        let (store, dir) = makeStore()
        defer { cleanup(dir) }
        let first = try await store.create(title: "Stale", model: "synthetic")
        let before = try await store.appendUserMessage(to: first, content: "old prompt")
        let anchor = try draftAnchor(before)
        let id = UUID()
        try await store.saveStreamingDraft(anchor: anchor, messageID: id, content: "old partial", receipt: nil)
        let latest = try await store.appendUserMessage(to: before, content: "new prompt")
        await #expect(throws: SessionStoreError.self) {
            try await store.saveStreamingDraft(anchor: anchor, messageID: id, content: "late partial", receipt: nil)
        }
        let reopened = SessionStore(directory: dir)
        let report = await reopened.recoverStreamingDrafts()
        #expect(report.recovered == 0)
        #expect(report.quarantined == 1)
        let loaded = try await reopened.load(id: latest.id)
        #expect(loaded.messages.map(\.content) == ["old prompt", "new prompt"])
        let journal = dir.appendingPathComponent(".streaming-drafts")
        let quarantine = journal.appendingPathComponent("\(id.uuidString).quarantined")
        let bytes = try Data(contentsOf: quarantine)
        #expect(String(decoding: bytes, as: UTF8.self).contains("old partial"))
        #expect(!String(decoding: bytes, as: UTF8.self).contains("late partial"))
        #expect((await reopened.recoverStreamingDrafts()).recovered == 0)
    }

    @Test func checkpointRejectsSameIDEditedPromptAndQuarantinesLegacyBytes() async throws {
        let (store, dir) = makeStore()
        defer { cleanup(dir) }
        let first = try await store.create(title: "Same identity", model: "synthetic")
        var prompt = try await store.appendUserMessage(to: first, content: "original e\u{301}")
        let anchor = try draftAnchor(prompt)
        let id = UUID(), legacyID = UUID()
        try await store.saveStreamingDraft(anchor: anchor, messageID: id, content: "before edit", receipt: nil)
        let journal = dir.appendingPathComponent(".streaming-drafts")
        let legacy = journal.appendingPathComponent("\(legacyID.uuidString).json")
        let legacyBytes = try JSONSerialization.data(withJSONObject: ["sessionID": prompt.id, "messageID": legacyID.uuidString,
                                                                      "content": "legacy uncertain", "updatedAt": 1.0])
        try legacyBytes.write(to: legacy)
        // The same Swift String equality can consider these canonically
        // equivalent, but the persisted prompt's exact UTF-8 bytes changed.
        prompt.messages[0].content = "original é"
        try await store.save(prompt)
        let recovered = SessionStore(directory: dir)
        let report = await recovered.recoverStreamingDrafts()
        #expect(report.recovered == 0)
        #expect(report.quarantined == 2)
        let loaded = try await recovered.load(id: prompt.id)
        #expect(loaded.messages.count == 1)
        let kept = try Data(contentsOf: journal.appendingPathComponent("\(legacyID.uuidString).quarantined"))
        #expect(kept == legacyBytes)
    }

    @Test func checkpointRecoverySeparatesAmbiguousAttemptsAndRetainsExactRetryReceipt() async throws {
        let (store, dir) = makeStore()
        defer { cleanup(dir) }
        let first = try await store.create(title: "Ambiguous", model: "synthetic")
        let prompt = try await store.appendUserMessage(to: first, content: "question")
        let anchor = try draftAnchor(prompt)
        for _ in 0..<2 {
            try await store.saveStreamingDraft(anchor: anchor, messageID: UUID(), content: "competing partial", receipt: nil)
        }
        let second = try await store.create(title: "Retry", model: "synthetic")
        let original = try await store.appendUserMessage(to: second, content: "retry question")
        let failed = try await store.appendAssistantMessage(to: original, content: "old partial", state: .failed)
        let retry = try draftAnchor(failed)
        let receipt = InferenceReceipt(provider: "Cloud synthetic", model: "synthetic", remote: true, reviewedContext: true)
        let id = UUID()
        try await store.saveStreamingDraft(anchor: retry, messageID: id, content: "new", receipt: receipt)
        try await store.saveStreamingDraft(anchor: retry, messageID: id, content: "new partial", receipt: receipt)
        let recovered = SessionStore(directory: dir)
        let report = await recovered.recoverStreamingDrafts()
        #expect(report.recovered == 1)
        #expect(report.quarantined == 2)
        #expect((try await recovered.load(id: prompt.id)).messages.count == 1)
        let result = try await recovered.load(id: second.id)
        #expect(result.messages.map(\.state) == [.complete, .failed, .interrupted])
        #expect(result.messages.last?.id == id)
        #expect(result.messages.last?.content == "new partial")
        #expect(result.messages.last?.receipt == receipt)
    }

    @Test func framedCheckpointAppendsOnlyDeltaBytesAndRetainsFinalReceipt() async throws {
        let (store, dir) = makeStore()
        defer { cleanup(dir) }
        let session = try await store.create(title: "Framed", model: "synthetic")
        let prompt = try await store.appendUserMessage(to: session, content: String(repeating: "large synthetic context\n", count: 4096))
        let anchor = try draftAnchor(prompt), id = UUID()
        let initialReceipt = InferenceReceipt(provider: "Local API", model: "synthetic", remote: false)
        var cursor = try await store.beginStreamingDraft(anchor: anchor, messageID: id, receipt: initialReceipt)
        let originalCursor = cursor
        let path = dir.appendingPathComponent(".streaming-drafts/\(id.uuidString).streaming")
        let headerBytes = try Data(contentsOf: path).count
        let initialFingerprint = try StreamingDraftFileIO.fingerprint(path)
        let delta = "chunk 한글 🐿️\n", count = 200
        for _ in 0..<count {
            cursor = try await store.appendStreamingDraft(anchor: anchor, messageID: id, cursor: cursor, delta: delta, receipt: initialReceipt)
        }
        let textOnly = try StreamingDraftFileIO.fingerprint(path)
        let expectedIncrease = count * (StreamingDraftFrames.framePrefixBytes + StreamingDraftFrames.digestBytes + delta.utf8.count)
        #expect(initialFingerprint.sameNode(textOnly))
        #expect(textOnly.size - headerBytes == expectedIncrease)
        #expect(cursor.utf8Count == count * delta.utf8.count)
        await #expect(throws: StreamingDraftFrames.Failure.self) {
            _ = try await store.appendStreamingDraft(anchor: anchor, messageID: id, cursor: originalCursor, delta: "stale", receipt: initialReceipt)
        }
        var actualReceipt = initialReceipt
        actualReceipt.outputTokens = 200
        cursor = try await store.appendStreamingDraft(anchor: anchor, messageID: id, cursor: cursor, delta: "", receipt: actualReceipt)
        let data = try Data(contentsOf: path)
        let parsed = try StreamingDraftFrames.decode(data)
        #expect(parsed.cursor == cursor)
        #expect(parsed.content == String(repeating: delta, count: count))
        #expect(parsed.receipt == actualReceipt)
        #expect(!parsed.tornTail)
        #expect(data.count < 40_000) // independent of large prior transcript or sum of all prefixes
        #expect((await store.recoverStreamingDrafts()).recovered == 0)
        let reopened = SessionStore(directory: dir)
        #expect((await reopened.recoverStreamingDrafts()).recovered == 1)
        let result = try await reopened.load(id: session.id)
        #expect(result.messages.last?.content == String(repeating: delta, count: count))
        #expect(result.messages.last?.receipt == actualReceipt)
    }

    @Test func framedCheckpointRecoversValidPrefixOnlyAfterTornFinalFrame() async throws {
        let (store, dir) = makeStore()
        defer { cleanup(dir) }
        let session = try await store.create(title: "Torn tail", model: "synthetic")
        let prompt = try await store.appendUserMessage(to: session, content: "question")
        let anchor = try draftAnchor(prompt), id = UUID()
        var cursor = try await store.beginStreamingDraft(anchor: anchor, messageID: id, receipt: nil)
        let path = dir.appendingPathComponent(".streaming-drafts/\(id.uuidString).streaming")
        cursor = try await store.appendStreamingDraft(anchor: anchor, messageID: id, cursor: cursor, delta: "exact first 🐿️", receipt: nil)
        let firstFrameEnd = try Data(contentsOf: path).count
        cursor = try await store.appendStreamingDraft(anchor: anchor, messageID: id, cursor: cursor, delta: " second uncertain", receipt: nil)
        let fileSize = try Data(contentsOf: path).count
        let file = try FileHandle(forWritingTo: path)
        try file.truncate(atOffset: UInt64(fileSize - 8))
        try file.synchronize(); try file.close()
        let parsed = try StreamingDraftFrames.decode(Data(contentsOf: path))
        #expect(parsed.tornTail)
        #expect(parsed.validFileBytes == firstFrameEnd)
        #expect(parsed.content == "exact first 🐿️")
        let reopened = SessionStore(directory: dir)
        let report = await reopened.recoverStreamingDrafts()
        #expect(report.recovered == 1)
        #expect(report.quarantined == 0)
        let result = try await reopened.load(id: session.id)
        #expect(result.messages.last?.content == "exact first 🐿️")
        #expect(result.messages.last?.state == .interrupted)
    }

    @Test func framedCheckpointQuarantinesCorruptMiddleButStillReadsExactV2() async throws {
        let (store, dir) = makeStore()
        defer { cleanup(dir) }
        let session = try await store.create(title: "Corrupt middle", model: "synthetic")
        let prompt = try await store.appendUserMessage(to: session, content: "question")
        let anchor = try draftAnchor(prompt), id = UUID()
        var cursor = try await store.beginStreamingDraft(anchor: anchor, messageID: id, receipt: nil)
        let path = dir.appendingPathComponent(".streaming-drafts/\(id.uuidString).streaming")
        let headerEnd = try Data(contentsOf: path).count
        cursor = try await store.appendStreamingDraft(anchor: anchor, messageID: id, cursor: cursor, delta: "first", receipt: nil)
        _ = try await store.appendStreamingDraft(anchor: anchor, messageID: id, cursor: cursor, delta: "second", receipt: nil)
        var damaged = try Data(contentsOf: path)
        damaged[headerEnd + StreamingDraftFrames.framePrefixBytes] ^= 1
        try damaged.write(to: path)
        let v2Session = try await store.create(title: "V2", model: "synthetic")
        let v2Prompt = try await store.appendUserMessage(to: v2Session, content: "second question")
        let v2Anchor = try JSONSerialization.jsonObject(with: JSONEncoder().encode(draftAnchor(v2Prompt)))
        let v2ID = UUID()
        let v2File = dir.appendingPathComponent(".streaming-drafts/\(v2ID.uuidString).checkpoint")
        try JSONSerialization.data(withJSONObject: ["sessionID": v2Session.id, "messageID": v2ID.uuidString,
                                                     "content": "exact older checkpoint", "updatedAt": 1.0,
                                                     "anchor": v2Anchor]).write(to: v2File)
        let reopened = SessionStore(directory: dir)
        let report = await reopened.recoverStreamingDrafts()
        #expect(report.quarantined == 1)
        #expect(report.recovered == 1)
        #expect((try await reopened.load(id: session.id)).messages.count == 1)
        #expect((try await reopened.load(id: v2Session.id)).messages.last?.content == "exact older checkpoint")
        let retained = try Data(contentsOf: dir.appendingPathComponent(".streaming-drafts/\(id.uuidString).quarantined"))
        #expect(retained == damaged)
    }

    @Test func framedCheckpointDetectsStaleSessionAndSafeExceptionalSnapshot() async throws {
        let (store, dir) = makeStore()
        defer { cleanup(dir) }
        let session = try await store.create(title: "Stale", model: "synthetic")
        let prompt = try await store.appendUserMessage(to: session, content: "question")
        let anchor = try draftAnchor(prompt), id = UUID()
        var cursor = try await store.beginStreamingDraft(anchor: anchor, messageID: id, receipt: nil)
        cursor = try await store.appendStreamingDraft(anchor: anchor, messageID: id, cursor: cursor, delta: "first", receipt: nil)
        let advanced = try await store.appendUserMessage(to: prompt, content: "different prompt")
        let staleCursor = cursor
        await #expect(throws: SessionStoreError.self) {
            _ = try await store.appendStreamingDraft(anchor: anchor, messageID: id, cursor: staleCursor, delta: "wrong", receipt: nil)
        }
        let second = try await store.create(title: "Snapshot", model: "synthetic")
        let secondPrompt = try await store.appendUserMessage(to: second, content: "question")
        let secondAnchor = try draftAnchor(secondPrompt), secondID = UUID()
        var secondCursor = try await store.beginStreamingDraft(anchor: secondAnchor, messageID: secondID, receipt: nil)
        secondCursor = try await store.appendStreamingDraft(anchor: secondAnchor, messageID: secondID, cursor: secondCursor, delta: "safe prefix", receipt: nil)
        let secondPath = dir.appendingPathComponent(".streaming-drafts/\(secondID.uuidString).streaming")
        let secondPrefix = try Data(contentsOf: secondPath).count
        secondCursor = try await store.appendStreamingDraft(anchor: secondAnchor, messageID: secondID, cursor: secondCursor, delta: " uncertain frame", receipt: nil)
        let file = try FileHandle(forWritingTo: secondPath)
        try file.truncate(atOffset: UInt64(secondPrefix + 17))
        try file.synchronize(); try file.close()
        await #expect(throws: SessionStoreError.self) {
            try await store.saveStreamingDraft(anchor: secondAnchor, messageID: secondID, content: "wrong prefix", receipt: nil)
        }
        try await store.saveStreamingDraft(anchor: secondAnchor, messageID: secondID, content: "safe prefix and full final answer", receipt: nil)
        let reopened = SessionStore(directory: dir)
        let report = await reopened.recoverStreamingDrafts()
        #expect(report.quarantined == 1)
        #expect(report.recovered == 1)
        #expect((try await reopened.load(id: advanced.id)).messages.count == 2)
        #expect((try await reopened.load(id: second.id)).messages.last?.content == "safe prefix and full final answer")
    }

    @Test func checkpointBackupNeverFollowsOwnedLookingLinks() async throws {
        let (store, dir) = makeStore()
        let backup = dir.deletingLastPathComponent().appendingPathComponent("backup-" + UUID().uuidString)
        let outsider = dir.deletingLastPathComponent().appendingPathComponent("unrelated-" + UUID().uuidString)
        defer { cleanup(dir); cleanup(backup); cleanup(outsider) }
        let session = try await store.create(title: "Links", model: "synthetic")
        let prompt = try await store.appendUserMessage(to: session, content: "question")
        let anchor = try draftAnchor(prompt), id = UUID()
        _ = try await store.beginStreamingDraft(anchor: anchor, messageID: id, receipt: nil)
        try Data("outside".utf8).write(to: outsider)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: outsider.path)
        let link = dir.appendingPathComponent(".streaming-drafts/\(UUID().uuidString).streaming")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outsider)
        await #expect(throws: SessionStoreError.self) { try await store.backup(to: backup) }
        let mode = try FileManager.default.attributesOfItem(atPath: outsider.path)[.posixPermissions] as? NSNumber
        #expect(mode?.intValue == 0o644)
        #expect((try Data(contentsOf: outsider)) == Data("outside".utf8))
        #expect(!FileManager.default.fileExists(atPath: backup.path))
    }

    @Test func framedAppendAndRecoveryDoNotTouchHardLinkedContent() async throws {
        let (store, dir) = makeStore()
        let outside = dir.deletingLastPathComponent().appendingPathComponent("outside-" + UUID().uuidString)
        defer { cleanup(dir); cleanup(outside) }
        let session = try await store.create(title: "Hard link", model: "synthetic")
        let prompt = try await store.appendUserMessage(to: session, content: "question")
        let anchor = try draftAnchor(prompt), id = UUID()
        let cursor = try await store.beginStreamingDraft(anchor: anchor, messageID: id, receipt: nil)
        let path = dir.appendingPathComponent(".streaming-drafts/\(id.uuidString).streaming")
        try FileManager.default.linkItem(at: path, to: outside)
        let before = try Data(contentsOf: outside)
        await #expect(throws: StreamingDraftFrames.Failure.self) {
            _ = try await store.appendStreamingDraft(anchor: anchor, messageID: id, cursor: cursor, delta: "must not mutate link", receipt: nil)
        }
        let reopened = SessionStore(directory: dir)
        let report = await reopened.recoverStreamingDrafts()
        #expect(report.pending == 1)
        #expect(report.recovered == 0)
        #expect((try Data(contentsOf: outside)) == before)
        try await reopened.removeAllSessions()
        #expect(!FileManager.default.fileExists(atPath: path.path))
        #expect((try Data(contentsOf: outside)) == before)
    }

}
