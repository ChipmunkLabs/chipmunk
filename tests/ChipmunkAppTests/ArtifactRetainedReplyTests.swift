import Foundation
import Testing
@testable import ChipmunkApp

@MainActor
struct ArtifactRetainedReplyTests {
    @Test func staleFullArchiveCannotOverwriteExternalRecordsAndFreshSaveReadsBackExactUnrelatedBytes() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("chipmunk-retained-reply-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = ArtifactLibrary(directory: directory)
        let oldID = try #require(original.create(title: "Cafe\u{301}", body: "original unrelated\r\n"))
        original.checkpoint(oldID)
        let stale = ArtifactLibrary(directory: directory)
        // Exact Unicode-alias drift without revision increment is still a
        // different durable logical archive, despite ordinary String equality.
        var external = original.items
        external[0].title = "Café"
        let archive = WorkspaceArchive(directory: directory, filename: "artifacts.json")
        try archive.save(ArtifactLibrary.Archive(items: external))
        let path = directory.appendingPathComponent("artifacts.json")
        let externalBytes = try Data(contentsOf: path)
        let staleSelection = stale.selectedID
        #expect(throws: ArtifactLibrary.RetainedReplyArtifactIssue.self) {
            _ = try stale.createRetainedReplyArtifact(title: "Retained reply", body: "exact reply 🐿️\r\n")
        }
        #expect(try Data(contentsOf: path) == externalBytes)
        #expect(stale.items.count == 1 && stale.selectedID == staleSelection)
        #expect(stale.items[0].title.utf8.elementsEqual("Cafe\u{301}".utf8))
        let fresh = ArtifactLibrary(directory: directory)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let previous = try encoder.encode(fresh.items)
        let exactBody = "Cafe\u{301} 🐿️ retained\r\nsecond exact line\n"
        let id = try fresh.createRetainedReplyArtifact(title: "Retained reply", body: exactBody)
        #expect(fresh.selectedID == id && fresh.items.first?.id == id && fresh.items.count == 2)
        let readback = try fresh.currentItemsForEvidence([id])
        #expect(readback.count == 1 && readback[0].id == id && readback[0].body.utf8.elementsEqual(exactBody.utf8))
        let reopened = ArtifactLibrary(directory: directory)
        let priorAfter = try encoder.encode(Array(reopened.items.dropFirst()))
        #expect(previous == priorAfter && reopened.items.first?.id == id)
        #expect(reopened.items.last?.id == oldID && reopened.items.last?.title.utf8.elementsEqual("Café".utf8) == true)
        #expect(reopened.items.first?.sources == nil && reopened.items.first?.metadata == nil)
    }

    @Test func retainedReplyCopyRefusesUnsavedDraftAndCompetingWriterWithoutPublication() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("chipmunk-retained-reply-lock-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let owner = ArtifactLibrary(directory: directory)
        let id = try #require(owner.create(title: "Original", body: "saved one"))
        let path = directory.appendingPathComponent("artifacts.json")
        let saved = try Data(contentsOf: path)
        owner.edit(id, body: "unsaved edit")
        #expect(owner.unsaved)
        #expect(throws: ArtifactLibrary.RetainedReplyArtifactIssue.self) { _ = try owner.createRetainedReplyArtifact(title: "Reply", body: "candidate") }
        #expect(owner.unsaved && owner.items.count == 1 && owner.items[0].body == "unsaved edit")
        #expect(try Data(contentsOf: path) == saved)
        owner.flush()
        let durable = try Data(contentsOf: path)
        let external = WorkspaceArchive(directory: directory, filename: "artifacts.json")
        let writer = try external.acquireWriter()
        defer { WorkspaceArchiveStamp.releaseWriter(writer) }
        #expect(throws: ArtifactLibrary.RetainedReplyArtifactIssue.self) { _ = try owner.createRetainedReplyArtifact(title: "Reply", body: "candidate") }
        #expect(try Data(contentsOf: path) == durable)
        #expect(owner.items.count == 1 && owner.selectedID == id)
    }
}
