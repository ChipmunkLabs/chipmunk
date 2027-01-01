import Foundation
import Testing
@testable import ChipmunkCore

struct ReplyRecoveryTests {
    private func root() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("reply-recovery-" + UUID().uuidString) }
    private func cleanup(_ url: URL) { try? FileManager.default.removeItem(at: url) }

    @Test func exactSelectedQuarantineCanBeCopiedExportedDeletedButNeverAttached() async throws {
        let dir = root(), output = root()
        defer { cleanup(dir); cleanup(output) }
        let store = SessionStore(directory: dir)
        let session = try await store.create(title: "Synthetic", model: "fixture")
        let original = try await store.appendUserMessage(to: session, content: "old prompt")
        let anchor = try #require(StreamingDraftAnchor(session: original, parentUserID: original.messages[0].id))
        let id = UUID()
        let cursor = try await store.beginStreamingDraft(anchor: anchor, messageID: id, receipt: nil)
        _ = try await store.appendStreamingDraft(anchor: anchor, messageID: id, cursor: cursor, delta: "retained partial 🐿️", receipt: nil)
        let newer = try await store.appendUserMessage(to: original, content: "new prompt")
        let reopened = SessionStore(directory: dir)
        let uiStore: any SessionStoring = reopened
        #expect((await reopened.recoverStreamingDrafts()).quarantined == 1)
        let journal = dir.appendingPathComponent(".streaming-drafts")
        let quarantine = journal.appendingPathComponent("\(id.uuidString).quarantined")
        let exactBytes = try Data(contentsOf: quarantine)
        let inventory = try await uiStore.replyRecoveryInventory()
        #expect(inventory.total == 1)
        let item = try #require(inventory.items.first)
        #expect(item.id == id && item.bytes == exactBytes.count)
        let preview = try await uiStore.previewReplyRecovery(item)
        #expect(preview.format == .framed)
        #expect(preview.text == "retained partial 🐿️")
        #expect(!preview.truncated)
        #expect((try await uiStore.copyReplyRecoveryPreview(preview)) == "retained partial 🐿️")
        try await uiStore.exportReplyRecovery(item, to: output)
        #expect((try Data(contentsOf: output)) == exactBytes)
        let permissions = try FileManager.default.attributesOfItem(atPath: output.path)[.posixPermissions] as? NSNumber
        #expect(permissions?.intValue == 0o600)
        // No replacement, nor export into the active session library.
        await #expect(throws: ReplyRecoveryError.self) { try await uiStore.exportReplyRecovery(item, to: output) }
        let internalFile = dir.appendingPathComponent("no-output.checkpoint")
        await #expect(throws: ReplyRecoveryError.self) { try await uiStore.exportReplyRecovery(item, to: internalFile) }
        #expect(!FileManager.default.fileExists(atPath: internalFile.path))
        let sibling = journal.appendingPathComponent("\(UUID().uuidString).quarantined")
        try Data("untouched".utf8).write(to: sibling)
        let live = try await reopened.create(title: "Live", model: "fixture")
        let prompt = try await reopened.appendUserMessage(to: live, content: "live prompt")
        let liveAnchor = try #require(StreamingDraftAnchor(session: prompt, parentUserID: prompt.messages[0].id))
        let liveID = UUID()
        _ = try await reopened.beginStreamingDraft(anchor: liveAnchor, messageID: liveID, receipt: nil)
        let refreshed = try await uiStore.replyRecoveryInventory()
        #expect(refreshed.total == 2)
        #expect(refreshed.items.allSatisfy { $0.id != liveID })
        // Listing again keeps an unchanged exact selection valid.
        try await uiStore.deleteReplyRecovery(item)
        #expect(!FileManager.default.fileExists(atPath: quarantine.path))
        #expect(FileManager.default.fileExists(atPath: sibling.path))
        #expect(FileManager.default.fileExists(atPath: journal.appendingPathComponent("\(liveID.uuidString).streaming").path))
        let result = try await reopened.load(id: newer.id)
        #expect(result.messages.map(\.id) == newer.messages.map(\.id))
        #expect(result.messages.map(\.role) == [.user, .user])
    }

    @Test func changedSelectedQuarantineBlocksPreviewCopyExportAndDelete() async throws {
        let dir = root(), output = root()
        defer { cleanup(dir); cleanup(output) }
        let store = SessionStore(directory: dir)
        let journal = dir.appendingPathComponent(".streaming-drafts")
        try FileManager.default.createDirectory(at: journal, withIntermediateDirectories: true)
        let id = UUID(), path = journal.appendingPathComponent("\(id.uuidString).quarantined")
        let first = try JSONSerialization.data(withJSONObject: ["sessionID": "synthetic", "messageID": id.uuidString,
                                                                  "content": "first private text", "updatedAt": 1.0])
        try first.write(to: path)
        let inventory = try await store.replyRecoveryInventory()
        let item = try #require(inventory.items.first)
        let preview = try await store.previewReplyRecovery(item)
        #expect(preview.format == .unboundLegacy)
        #expect(preview.text == "first private text")
        let changed = try JSONSerialization.data(withJSONObject: ["sessionID": "synthetic", "messageID": id.uuidString,
                                                                    "content": "different private text", "updatedAt": 1.0])
        try changed.write(to: path, options: .atomic)
        await #expect(throws: ReplyRecoveryError.self) { _ = try await store.previewReplyRecovery(item) }
        await #expect(throws: ReplyRecoveryError.self) { _ = try await store.copyReplyRecoveryPreview(preview) }
        await #expect(throws: ReplyRecoveryError.self) { try await store.exportReplyRecovery(item, to: output) }
        await #expect(throws: ReplyRecoveryError.self) { try await store.deleteReplyRecovery(item) }
        #expect(!FileManager.default.fileExists(atPath: output.path))
        #expect((try Data(contentsOf: path)) == changed)
        let fresh = try await store.replyRecoveryInventory()
        let replacement = try #require(fresh.items.first)
        #expect(replacement.revision != item.revision)
        #expect((try await store.previewReplyRecovery(replacement)).text == "different private text")
        let reopened = SessionStore(directory: dir)
        await #expect(throws: ReplyRecoveryError.self) { _ = try await reopened.previewReplyRecovery(replacement) }
    }

    @Test func unreadableQuarantineExportsExactBytesAndBoundedUnicodePreviewStaysValid() async throws {
        let dir = root(), output = root(), outside = root()
        defer { cleanup(dir); cleanup(output); cleanup(outside) }
        let store = SessionStore(directory: dir)
        let journal = dir.appendingPathComponent(".streaming-drafts")
        try FileManager.default.createDirectory(at: journal, withIntermediateDirectories: true)
        let unreadableID = UUID(), longID = UUID()
        let unreadable = journal.appendingPathComponent("\(unreadableID.uuidString).quarantined")
        let invalid = Data([0xff, 0x00, 0x31])
        try invalid.write(to: unreadable)
        let long = String(repeating: "🐿️한", count: 100_000)
        let longPath = journal.appendingPathComponent("\(longID.uuidString).quarantined")
        try JSONSerialization.data(withJSONObject: ["sessionID": "synthetic", "messageID": longID.uuidString,
                                                     "content": long, "updatedAt": 1.0]).write(to: longPath)
        try Data("original external text".utf8).write(to: outside)
        let link = journal.appendingPathComponent("\(UUID().uuidString).quarantined")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        let inventory = try await store.replyRecoveryInventory()
        #expect(inventory.total == 2 && inventory.skippedUnsafe == 1)
        let invalidItem = try #require(inventory.items.first(where: { $0.id == unreadableID }))
        let invalidPreview = try await store.previewReplyRecovery(invalidItem)
        #expect(invalidPreview.format == .unreadable && invalidPreview.text == nil)
        await #expect(throws: ReplyRecoveryError.self) { _ = try await store.copyReplyRecoveryPreview(invalidPreview) }
        try await store.exportReplyRecovery(invalidItem, to: output)
        #expect((try Data(contentsOf: output)) == invalid)
        let longItem = try #require(inventory.items.first(where: { $0.id == longID }))
        let longPreview = try await store.previewReplyRecovery(longItem)
        let visible = try #require(longPreview.text)
        #expect(longPreview.truncated)
        #expect(visible.utf8.count <= 512 * 1024)
        #expect(long.utf8.starts(with: visible.utf8))
        #expect((try await store.copyReplyRecoveryPreview(longPreview)) == visible)
        #expect((try Data(contentsOf: outside)) == Data("original external text".utf8))
    }
}
