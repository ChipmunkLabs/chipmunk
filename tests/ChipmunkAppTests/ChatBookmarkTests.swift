import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

@MainActor
struct ChatBookmarkTests {
    @Test func labelsAreScopedPersistentAndNeverCopiedWithNewChatIDs() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let message = UUID()
        let other = UUID()
        let history = ChatHistory(directory: directory)
        #expect(history.toggleBookmark(chatID: "original", messageID: message))
        #expect(history.toggleBookmark(chatID: "original", messageID: other))
        let original = try #require(history.index.bookmark(chatID: "original", messageID: message))
        #expect(history.saveBookmark(chatID: "original", messageID: message, label: "  Key result  ", replacing: original))
        #expect(history.index.bookmarks(in: "original").count == 2)
        #expect(history.index.bookmark(chatID: "original", messageID: message)?.label == "Key result")
        #expect(history.index.bookmarks(in: "branch").isEmpty)
        #expect(!history.saveBookmark(chatID: "original", messageID: message, label: "stale edit", replacing: original))
        #expect(!history.saveBookmark(chatID: "original", messageID: UUID(), label: "line\nbreak", replacing: nil))
        #expect(!history.saveBookmark(chatID: "original", messageID: UUID(), label: String(repeating: "x", count: 81), replacing: nil))
        let reloaded = ChatHistory(directory: directory)
        #expect(reloaded.index.bookmark(chatID: "original", messageID: message)?.label == "Key result")
        #expect(reloaded.toggleBookmark(chatID: "original", messageID: message))
        #expect(reloaded.index.bookmark(chatID: "original", messageID: message) == nil)
        #expect(reloaded.index.bookmark(chatID: "original", messageID: other) != nil)
        reloaded.remove("original")
        #expect(reloaded.index.bookmarks(in: "original").isEmpty)
        #expect(ChatHistory(directory: directory).index.bookmarks(in: "original").isEmpty)
    }

    @Test func legacyIndexDecodesAndInvalidBookmarkDataFailsClosed() throws {
        var legacy = ChatIndex()
        legacy.drafts["chat"] = "draft"
        let encoded = try JSONEncoder().encode(legacy)
        var object = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        object["messageBookmarks"] = nil
        let migrated = try JSONDecoder().decode(ChatIndex.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(migrated.drafts["chat"] == "draft" && migrated.bookmarks(in: "chat").isEmpty)
        object["messageBookmarks"] = ["chat": [["messageID": UUID().uuidString, "createdAt": 0, "label": String(repeating: "x", count: 81)]]]
        #expect(throws: (any Error).self) {
            try JSONDecoder().decode(ChatIndex.self, from: JSONSerialization.data(withJSONObject: object))
        }
    }

    @Test func outlineFiltersPromptsAndBookmarksWithoutChangingMessageOrder() {
        let first = ChatMessage(position: 1, role: .user, content: "Question 🌰", state: .complete)
        let second = ChatMessage(position: 2, role: .assistant, content: "Partial response", state: .interrupted)
        let third = ChatMessage(position: 3, role: .user, content: String(repeating: "x", count: 500), state: .complete)
        let bookmark = ChatBookmark(messageID: second.id, label: "Important")
        let source = [first, second, third]
        let all = TranscriptOutlineEntry.make(messages: source, bookmarks: [bookmark], scope: .all, query: "")
        #expect(all.map(\.id) == [first.id, second.id, third.id])
        #expect(all.map(\.number) == [1, 2, 3])
        #expect(all[1].state == .interrupted && all[1].bookmark?.label == "Important")
        #expect(all[2].preview.count <= 161 && all[2].preview.hasSuffix("…"))
        #expect(TranscriptOutlineEntry.make(messages: source, bookmarks: [bookmark], scope: .prompts, query: "").map(\.id) == [first.id, third.id])
        #expect(TranscriptOutlineEntry.make(messages: source, bookmarks: [bookmark], scope: .bookmarks, query: "IMPORTANT").map(\.id) == [second.id])
        #expect(TranscriptOutlineEntry.make(messages: source, bookmarks: [bookmark], scope: .all, query: "Question").map(\.id) == [first.id])
    }

    @Test func bookmarkLimitDoesNotReplaceExistingMetadata() {
        var index = ChatIndex()
        for _ in 0..<ChatBookmark.maxPerChat {
            let added = index.setBookmark(chatID: "chat", messageID: UUID(), label: nil, replacing: nil)
            #expect(added)
        }
        let refused = index.setBookmark(chatID: "chat", messageID: UUID(), label: nil, replacing: nil)
        #expect(!refused)
        #expect(index.bookmarks(in: "chat").count == ChatBookmark.maxPerChat)
        #expect(index.valid)
    }
}
