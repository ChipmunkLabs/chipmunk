import Foundation
import Testing
@testable import ChipmunkApp

@MainActor
struct ArtifactMetadataTests {
    @Test func tagNormalizationBoundsAndCaseFoldedCollectionFilter() throws {
        let id = UUID(), linked = UUID()
        var metadata = ArtifactMetadata()
        let added = metadata.addTag(" Research ")
        let duplicate = metadata.addTag("research")
        let invalid = metadata.addTag("Bad\nName")
        #expect(added && !duplicate && !invalid && metadata.tags == ["Research"])
        metadata.related = [linked]
        #expect(metadata.valid(for: id))
        var invalidMetadata = metadata
        invalidMetadata.related = [id]
        #expect(!invalidMetadata.valid(for: id))
        invalidMetadata.related = [linked, linked]
        #expect(!invalidMetadata.valid(for: id))
        invalidMetadata.related = []
        invalidMetadata.tags = Array(repeating: "X", count: 13)
        #expect(!invalidMetadata.valid(for: id))

        let first = Artifact(id: id, title: "One", body: "Some text", kind: .document, language: "", metadata: metadata)
        let second = Artifact(id: linked, title: "Two", body: "Another", kind: .document, language: "",
                              metadata: ArtifactMetadata(tags: ["research"], related: []))
        let other = Artifact(id: UUID(), title: "Third", body: "Research words", kind: .document, language: "")
        let filter = ArtifactCollectionQuery(query: "research", tag: "RESEARCH")
        #expect(Set(filter.matching([first, second, other], knownProjects: []).map(\.id)) == Set([id, linked]))
        #expect(ArtifactMetadata.availableTags(in: [first, second, other]).count == 1)
    }

    @Test func directionalLinksPersistRejectStaleUnknownAndRetainRemovedReferences() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = ArtifactLibrary(directory: folder)
        let evidence = MemoSource(title: "Note", text: "Facts")
        let firstID = try #require(library.create(title: "First", body: "Original", sources: [evidence]))
        let secondID = try #require(library.create(title: "Related", body: "Reference"))
        library.select(firstID)
        let original = try #require(library.selected)
        let metadata = ArtifactMetadata(tags: ["Draft"], related: [secondID])
        try library.organize(original, metadata: metadata)
        let changed = try #require(library.selected)
        #expect(changed.tags == ["Draft"] && changed.relatedIDs == [secondID])
        #expect(changed.body == original.body && changed.sources == [evidence] && changed.revisions == original.revisions)
        #expect(changed.revisionNumber != original.revisionNumber)
        #expect(library.items.first { $0.id == secondID }?.relatedIDs.isEmpty == true)
        #expect(throws: (any Error).self) { try library.organize(original, metadata: ArtifactMetadata()) }
        let unknown = UUID()
        #expect(throws: (any Error).self) {
            try library.organize(changed, metadata: ArtifactMetadata(tags: ["Draft"], related: [unknown]))
        }
        library.delete(secondID)
        let reopened = ArtifactLibrary(directory: folder)
        reopened.select(firstID)
        let saved = try #require(reopened.selected)
        #expect(saved.metadata == metadata)
        try reopened.organize(saved, metadata: ArtifactMetadata(tags: ["Done"], related: [secondID]))
        let retained = try #require(reopened.selected)
        try reopened.organize(retained, metadata: ArtifactMetadata(tags: ["Done"]))
        #expect(reopened.selected?.relatedIDs.isEmpty == true)
        let copy = try ArtifactPortableCopy(saved, includeHistory: true, includeSources: true).newArtifact()
        #expect(copy.metadata == nil && copy.id != saved.id && copy.sources?.first?.text == evidence.text)
    }

    @Test func failedOrganizationWriteDoesNotPublishAndLegacyMetadataDefaultsToNone() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = ArtifactLibrary(directory: folder)
        _ = library.create(title: "Legacy", body: "Text")
        let original = try #require(library.selected)
        let encoded = try JSONEncoder().encode(original)
        #expect(!String(decoding: encoded, as: UTF8.self).contains("\"metadata\""))
        let legacy = try JSONDecoder().decode(Artifact.self, from: encoded)
        #expect(legacy.metadata == nil && legacy.validForStorage)
        let path = folder.appendingPathComponent("artifacts.json")
        let bytes = try Data(contentsOf: path)
        try FileManager.default.removeItem(at: path)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
        let metadata = ArtifactMetadata(tags: ["Later"])
        #expect(throws: (any Error).self) { try library.organize(original, metadata: metadata) }
        #expect(library.selected == original)
        try FileManager.default.removeItem(at: path)
        try bytes.write(to: path)
        try library.organize(original, metadata: metadata)
        #expect(library.selected?.metadata == metadata)
        var bad = try #require(library.selected)
        bad.metadata = ArtifactMetadata(tags: ["A", "a"])
        #expect(!bad.validForStorage)
    }
}
