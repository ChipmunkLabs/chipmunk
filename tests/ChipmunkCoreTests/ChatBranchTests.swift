import Foundation
import Testing
@testable import ChipmunkCore

struct ChatBranchTests {
    @Test func branchPreservesExactlyPrefixAndHistoricalReceiptsWithFreshIDs() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SessionStore(directory: dir)
        var source = try await store.create(title: "Original", model: "offline")
        source = try await store.appendUserMessage(to: source, content: "first")
        let mark = ChatMessage(position: source.nextEvent, role: .assistant, content: "answer", state: .complete,
                               receipt: InferenceReceipt(provider: "Local", model: "offline", remote: false, inputTokens: 11, outputTokens: 3))
        source = try await store.appendMessage(mark, to: source)
        source = try await store.appendUserMessage(to: source, content: "later")
        // Compare original bytes, not just values: branch never rewrites a
        // valid original session file.
        let originalFile = dir.appendingPathComponent(source.id + ".json")
        let before = try Data(contentsOf: originalFile)
        let newID = UUID().uuidString.lowercased()
        let branch = try await store.createBranch(id: newID, source: source, through: mark.id,
                                                  mode: .throughMessage, title: "Alternate")
        #expect(branch.id == newID && branch.title == "Alternate")
        #expect(branch.messages.map(\.content) == ["first", "answer"])
        #expect(branch.messages.map(\.position) == [1, 2] && branch.nextEvent == 3)
        #expect(Set(branch.messages.map(\.id)).isDisjoint(with: Set(source.messages.map(\.id))))
        #expect(branch.messages.last?.receipt == mark.receipt)
        #expect(branch.branchOrigin?.sourceSessionID == source.id)
        #expect(branch.branchOrigin?.sourceMessageID == mark.id)
        #expect(branch.branchOrigin?.copiedMessageCount == 2)
        #expect(branch.branchOrigin?.mode == .throughMessage)
        #expect(try Data(contentsOf: originalFile) == before)
        let reopened = try await store.load(id: newID)
        #expect(reopened.branchOrigin == branch.branchOrigin)
        #expect(reopened.messages.map(\.id) == branch.messages.map(\.id))
        #expect(try await store.load(id: source.id).branchOrigin == nil)
        let snapshot = try await store.portableSnapshot()
        let restoreDir = dir.appendingPathComponent("restored", isDirectory: true)
        let restored = SessionStore(directory: restoreDir)
        try await restored.importSnapshot(snapshot)
        #expect(try await restored.load(id: newID).branchOrigin == branch.branchOrigin)
    }

    @Test func editBranchExcludesPromptAndCopiesReviewedMarkers() throws {
        let reviewed = ReviewedLocalContext(turnIDs: [UUID()], digest: String(repeating: "a", count: 64))
        let first = ChatMessage(position: 1, role: .user, content: "reviewed prompt", state: .complete,
                                reviewedContext: true, reviewedImageCount: 2, reviewedLocalContext: reviewed)
        let answer = ChatMessage(position: 2, role: .assistant, content: "partial", state: .interrupted)
        let next = ChatMessage(position: 3, role: .user, content: "edit this", state: .complete)
        let source = Session(title: "Original", nextEvent: 4, messages: [first, answer, next])
        let branch = try ChatBranch.make(id: "branch", source: source, through: next.id, mode: .editPrompt, title: "Edit")
        #expect(branch.messages.map(\.content) == ["reviewed prompt", "partial"])
        #expect(branch.messages[0].reviewedContext == true)
        #expect(branch.messages[0].reviewedImageCount == 2)
        #expect(branch.messages[0].reviewedLocalContext == reviewed)
        var changed = source
        changed.messages[0].reviewedLocalContext = ReviewedLocalContext(turnIDs: reviewed.turnIDs, digest: String(repeating: "b", count: 64))
        #expect(!ChatBranch.matches(changed, snapshot: source))
        #expect(branch.messages[1].state == .interrupted)
        #expect(branch.branchOrigin?.mode == .editPrompt)
        let firstBranch = try ChatBranch.make(id: "first-branch", source: source, through: first.id, mode: .editPrompt, title: "Edit first")
        #expect(firstBranch.messages.isEmpty && firstBranch.nextEvent == 1)
        #expect(firstBranch.branchOrigin?.copiedMessageCount == 0)
        #expect(throws: SessionStoreError.self) {
            try ChatBranch.make(id: "invalid", source: source, through: answer.id, mode: .editPrompt, title: "Invalid")
        }
    }

    @Test func rejectsCanonicallyEquivalentButByteDifferentReviewedText() {
        let first = ChatMessage(position: 1, role: .user, content: "caf\u{00E9}", state: .complete)
        let source = Session(title: "Reviewed", nextEvent: 2, messages: [first])
        var changed = source
        changed.messages[0].content = "cafe\u{0301}"
        #expect(first.content == changed.messages[0].content)
        #expect(!ChatBranch.matches(changed, snapshot: source))
        changed = source
        changed.model = "Different"
        #expect(!ChatBranch.matches(changed, snapshot: source))
    }

    @Test func refusesStaleOriginalAndDestinationCollision() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SessionStore(directory: dir)
        var original = try await store.create(title: "Original")
        original = try await store.appendUserMessage(to: original, content: "first")
        let promptID = try #require(original.messages.first?.id)
        let newer = try await store.appendAssistantMessage(to: original, content: "new", state: .complete)
        let collision = try await store.create(title: "Already exists")
        await #expect(throws: SessionStoreError.self) {
            try await store.createBranch(id: "new-branch", source: original, through: promptID,
                                         mode: .throughMessage, title: "Stale")
        }
        await #expect(throws: SessionStoreError.self) {
            try await store.createBranch(id: collision.id, source: newer, through: promptID,
                                         mode: .throughMessage, title: "Collision")
        }
        #expect(try await store.listSessions().count == 2)
        #expect(try await store.load(id: collision.id).title == "Already exists")
        #expect(try await store.load(id: original.id).messages.map(\.content) == ["first", "new"])
    }
}
