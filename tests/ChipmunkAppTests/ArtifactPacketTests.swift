import Foundation
import CryptoKit
import Testing
@testable import ChipmunkApp

@MainActor
struct ArtifactPacketTests {
    private func documents() -> [Artifact] {
        let id = UUID(), other = UUID(), outside = UUID(), project = UUID()
        var first = Artifact(id: id, title: "Memo", body: "Unsaved current [1]", kind: .document, language: "",
                             projectID: project, pinned: true, sources: [MemoSource(title: "Evidence", text: "Source fact", origin: .pdf)],
                             metadata: ArtifactMetadata(tags: ["Private tag"], related: [other, outside]))
        first.revisions = [.init(title: "Memo", body: "Saved version", label: "Saved")]
        var second = Artifact(id: other, title: "Checklist", body: "- [ ] Task", kind: .checklist, language: "",
                              projectID: project, metadata: ArtifactMetadata(related: [id]))
        second.snapshot("Created")
        return [first, second]
    }

    @Test func reviewedOptionsAndFreshPacketLocalRelationshipsNeverExportLocalIDs() throws {
        let items = documents()
        let currentOnly = try ArtifactPacket(items: items, includeHistory: false, includeSources: false, includeLinks: false)
        #expect(currentOnly.revisionCount == 0 && currentOnly.sourceCount == 0 && currentOnly.linkCount == 0)
        #expect(currentOnly.entries.map(\.number) == [1, 2])
        let full = try ArtifactPacket(items: items, includeHistory: true, includeSources: true, includeLinks: true)
        #expect(full.revisionCount == 2 && full.sourceCount == 1 && full.linkCount == 2)
        #expect(full.entries.map(\.related) == [[2], [1]])
        let data = try JSONEncoder().encode(full)
        let json = String(decoding: data, as: UTF8.self)
        #expect(!json.contains("Private tag"))
        for item in items {
            #expect(!json.contains(item.id.uuidString))
            if let project = item.projectID { #expect(!json.contains(project.uuidString)) }
            for note in item.sources ?? [] { #expect(!json.contains(note.id.uuidString)) }
            for revision in item.revisions { #expect(!json.contains(revision.id.uuidString)) }
        }
        let copies = try full.newArtifacts()
        let repeated = try full.newArtifacts()
        #expect(Set(copies.map(\.id)).isDisjoint(with: items.map(\.id)))
        #expect(Set(copies.map(\.id)).isDisjoint(with: repeated.map(\.id)))
        #expect(copies[0].relatedIDs == [copies[1].id] && copies[1].relatedIDs == [copies[0].id])
        #expect(copies.allSatisfy { $0.projectID == nil && !$0.pinned && $0.tags.isEmpty })
        #expect(copies[0].body == items[0].body && copies[0].revisions.first?.body == items[0].revisions.first?.body)
        #expect(copies[0].sources?.first?.text == "Source fact" && copies[0].sources?.first?.origin == .pdf)
        #expect(copies[0].sources?.first?.id != items[0].sources?.first?.id)
        #expect(copies[0].revisions.first?.id != items[0].revisions.first?.id)
    }

    @Test func integrityMalformedAliasesAndOversizedFilesAreRejected() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("review.chippacket")
        let packet = try ArtifactPacket(items: documents(), includeHistory: true, includeSources: true, includeLinks: true)
        try packet.write(to: file)
        #expect(try ArtifactPacket.read(file) == packet)
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        #expect(attributes[.posixPermissions] as? Int == 0o600)
        var bytes = try Data(contentsOf: file)
        bytes[bytes.index(before: bytes.endIndex)] ^= 0x01
        try bytes.write(to: file)
        #expect(throws: ArtifactPacket.Issue.format) { try ArtifactPacket.read(file) }

        // Recompute digest so malformed relationships must be rejected by
        // schema validation, not merely integrity checking.
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let encodedData = try encoder.encode(packet)
        let plist = try PropertyListSerialization.propertyList(from: encodedData, options: [], format: nil)
        var encoded = try #require(plist as? [String: Any])
        var entries = try #require(encoded["entries"] as? [[String: Any]])
        entries[0]["related"] = [99]
        encoded["entries"] = entries
        let payload = try PropertyListSerialization.data(fromPropertyList: encoded, format: .binary, options: 0)
        var invalid = Data("ChipmunkPacket1\n".utf8)
        invalid.append(contentsOf: SHA256.hash(data: payload))
        invalid.append(payload)
        try invalid.write(to: file)
        #expect(throws: ArtifactPacket.Issue.format) { try ArtifactPacket.read(file) }

        let sparse = folder.appendingPathComponent("large.chippacket")
        try Data().write(to: sparse)
        let handle = try FileHandle(forWritingTo: sparse)
        try handle.truncate(atOffset: UInt64(ArtifactPacket.maximum + 1))
        try handle.close()
        #expect(throws: ArtifactPacket.Issue.size) { try ArtifactPacket.read(sparse) }
        let link = folder.appendingPathComponent("link.chippacket")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        #expect(throws: ArtifactPacket.Issue.format) { try ArtifactPacket.read(link) }
    }

    @Test func aggregatePayloadAndSelectionLimitsAreEnforcedBeforeEncoding() throws {
        let items = documents()
        #expect(throws: ArtifactPacket.Issue.count) {
            try ArtifactPacket(items: [items[0]], includeHistory: false, includeSources: false, includeLinks: false)
        }
        #expect(throws: ArtifactPacket.Issue.count) {
            try ArtifactPacket(items: [items[0], items[0]], includeHistory: false, includeSources: false, includeLinks: false)
        }
        let body = String(repeating: "x", count: Artifact.textLimit)
        let large = (0..<3).map { i -> Artifact in
            var item = Artifact(id: UUID(), title: "Large \(i)", body: body, kind: .document, language: "")
            item.revisions = (0..<25).map { n in .init(title: "Version \(n)", body: body, label: "Saved") }
            return item
        }
        #expect(throws: ArtifactPacket.Issue.size) {
            try ArtifactPacket(items: large, includeHistory: true, includeSources: false, includeLinks: false)
        }
    }

    @Test func atomicImportPreservesExistingItemsAndNeverPartiallyPublishesOnFailure() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = ArtifactLibrary(directory: folder)
        let existing = try #require(library.create(title: "Keep", body: "Existing"))
        let before = library.items
        let packet = try ArtifactPacket(items: documents(), includeHistory: true, includeSources: true, includeLinks: true)
        library.edit(existing, body: "Pending edit")
        #expect(throws: ArtifactPacket.Issue.busy) { try library.importPacket(packet) }
        library.flush()
        let existingItem = try #require(library.selected)
        let ids = try library.importPacket(packet)
        #expect(ids.count == 2 && !ids.contains(existing))
        #expect(library.selectedID == existing && library.items.last == existingItem)
        #expect(library.items.first?.relatedIDs == [ids[1]])
        let reopened = ArtifactLibrary(directory: folder)
        #expect(reopened.items == library.items)
        let prior = library.items
        let path = folder.appendingPathComponent("artifacts.json")
        let bytes = try Data(contentsOf: path)
        try FileManager.default.removeItem(at: path)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
        #expect(throws: ArtifactPacket.Issue.storage) { try library.importPacket(packet) }
        #expect(library.items == prior && library.selectedID == existing)
        try FileManager.default.removeItem(at: path)
        try bytes.write(to: path)
        let more = try library.importPacket(packet)
        #expect(Set(ids).isDisjoint(with: more) && library.items.count == 5)
        #expect(ArtifactLibrary(directory: folder).items == library.items)
        #expect(before.count == 1)
    }
}
