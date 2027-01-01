import Foundation
import Testing
@testable import ChipmunkApp

@MainActor
struct ArtifactLibraryEvidenceTests {
    @Test func selectedDurableArtifactReadRefusesUnsavedAndCrossInstanceStaleWithoutFlushingOrOverwrite() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("chipmunk-artifact-evidence-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let owner = ArtifactLibrary(directory: directory)
        let id = try #require(owner.create(title: "Exact title", body: "selected original\r\n"))
        let secondID = try #require(owner.create(title: "Other", body: "NOT_SELECTED"))
        let file = directory.appendingPathComponent("artifacts.json")
        let originalBytes = try Data(contentsOf: file)
        let exact = try owner.currentItemsForEvidence([id])
        #expect(exact.map(\.id) == [id] && exact[0].body.utf8.elementsEqual("selected original\r\n".utf8))
        #expect(try Data(contentsOf: file) == originalBytes)
        let stale = ArtifactLibrary(directory: directory)
        owner.edit(id, body: "selected changed\n")
        #expect(owner.unsaved)
        #expect(throws: ArtifactLibrary.EvidenceIssue.self) { _ = try owner.currentItemsForEvidence([id]) }
        #expect(owner.unsaved)
        #expect(try Data(contentsOf: file) == originalBytes)
        owner.flush()
        let fresh = try owner.currentItemsForEvidence([id])
        #expect(!owner.unsaved && fresh[0].body == "selected changed\n")
        let changedBytes = try Data(contentsOf: file)
        #expect(changedBytes != originalBytes)
        #expect(throws: ArtifactLibrary.EvidenceIssue.self) { _ = try stale.currentItemsForEvidence([id]) }
        #expect(try Data(contentsOf: file) == changedBytes)
        #expect(stale.items.first(where: { $0.id == id })?.body == "selected original\r\n")
        // An unrelated archive update does not make unchanged selected
        // evidence stale; only precisely selected durable items are returned.
        #expect(try stale.currentItemsForEvidence([secondID]).map(\.id) == [secondID])
        let reopened = ArtifactLibrary(directory: directory)
        #expect(try reopened.currentItemsForEvidence([id]).first?.body == fresh.first?.body)
        #expect(throws: ArtifactLibrary.EvidenceIssue.self) { _ = try reopened.currentItemsForEvidence([UUID()]) }
        let memoryOnly = ArtifactLibrary()
        let memoryID = try #require(memoryOnly.create(title: "Memory", body: "No durable record"))
        #expect(throws: ArtifactLibrary.EvidenceIssue.self) { _ = try memoryOnly.currentItemsForEvidence([memoryID]) }
    }
}
