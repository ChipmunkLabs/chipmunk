import Foundation
import AppKit
import SwiftUI
import Testing
@testable import ChipmunkApp

@MainActor
struct ArtifactQATests {
    @Test func tableInsertionRejectsOpenFenceAndDiscoveryLimit() throws {
        let library = ArtifactLibrary()
        _ = library.create(title: "Unclosed", body: "Intro\n```md\ncode")
        let fenced = try #require(library.selected)
        #expect(throws: ArtifactTableGrid.Issue.insertion) {
            try library.applyTable(.blank, snapshot: nil, original: fenced)
        }
        #expect(library.selected == fenced)
        let table = try ArtifactTableGrid.blank.markdown()
        let body = Array(repeating: table, count: 24).joined(separator: "\n\n")
        _ = library.create(title: "At discovery cap", body: body)
        let capped = try #require(library.selected)
        #expect(ArtifactTableSnapshot.tables(in: capped).count == 24)
        #expect(throws: ArtifactTableGrid.Issue.insertion) {
            try library.applyTable(.blank, snapshot: nil, original: capped)
        }
        #expect(library.selected == capped)
    }

    @Test func nativeEditorReportsOversizeInsteadOfSilentlyDroppingInput() throws {
        var reported = false
        var selection: NSRange? = NSRange(location: 0, length: 1)
        let native = ArtifactNativeEditor(text: .constant("x"), selection: Binding(get: { selection }, set: { selection = $0 }),
                                          jump: nil, editable: true, code: false,
                                          reportLimit: { reported = true })
        let delegate = native.makeCoordinator()
        let view = NSTextView(frame: .zero)
        view.string = "x"
        let allowed = delegate.textView(view, shouldChangeTextIn: NSRange(location: 1, length: 0),
                                        replacementString: String(repeating: "x", count: Artifact.textLimit))
        #expect(!allowed && reported && selection == nil && view.string == "x")
        selection = NSRange(location: 0, length: 1)
        view.string = "Rejected binding"
        delegate.textDidChange(Notification(name: NSText.didChangeNotification, object: view))
        #expect(selection == nil)
    }

    @Test func linkedEditPreservesCanonicallyEquivalentButByteDistinctRevision() throws {
        let library = ArtifactLibrary()
        let composed = "é", decomposed = "e\u{301}", change = UUID()
        _ = library.create(title: "Linked", body: composed)
        let before = try #require(library.selected)
        try library.acceptLinkedEdit(before, body: decomposed, change: change)
        let after = try #require(library.selected)
        #expect(Data(after.body.utf8) == Data(decomposed.utf8))
        #expect(after.revisions.map { Data($0.body.utf8) } == [Data(composed.utf8), Data(decomposed.utf8)])
        #expect(after.revisions.last?.id == change && after.revisionNumber != before.revisionNumber)
        #expect(throws: (any Error).self) { try library.acceptLinkedEdit(before, body: "Stale", change: UUID()) }
    }

    @Test func restoreRejectsStalePreviewAndAtomicallyPreservesExactDraftAndMetadata() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = ArtifactLibrary(directory: folder)
        let composed = "é", decomposed = "e\u{301}"
        #expect(composed == decomposed && Data(composed.utf8) != Data(decomposed.utf8))
        let note = MemoSource(title: "Source", text: "Evidence")
        let id = try #require(library.create(title: "Draft", body: composed, sources: [note]))
        let initial = try #require(library.selected)
        try library.organize(initial, metadata: ArtifactMetadata(tags: ["Research"]))
        let preview = try #require(library.selected)
        let revision = try #require(preview.revisions.first?.id)
        library.edit(id, body: decomposed)
        let unsaved = try #require(library.selected)
        #expect(unsaved.hasChanges && Data(unsaved.body.utf8) == Data(decomposed.utf8))
        #expect(!library.restore(id, revision: revision, expected: preview))

        let path = folder.appendingPathComponent("artifacts.json")
        let oldBytes = try Data(contentsOf: path)
        try FileManager.default.removeItem(at: path)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
        #expect(!library.restore(id, revision: revision, expected: unsaved))
        #expect(library.selected == unsaved)
        #expect(library.unsaved)
        try FileManager.default.removeItem(at: path)
        try oldBytes.write(to: path)
        #expect(library.restore(id, revision: revision, expected: unsaved))
        let reopened = ArtifactLibrary(directory: folder)
        reopened.select(id)
        let restored = try #require(reopened.selected)
        #expect(restored.revisions.map { Data($0.body.utf8) } == [Data(composed.utf8), Data(decomposed.utf8), Data(composed.utf8)])
        #expect(restored.metadata == preview.metadata && restored.sources == [note])
        #expect(!restored.hasChanges)
    }

    @Test func cleanupRetainsMetadataAndRejectsMalformedMetadataArchives() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let now = Date()
        let note = MemoSource(title: "Evidence", text: "Facts")
        let metadata = ArtifactMetadata(tags: ["Research"], related: [UUID()])
        var item = Artifact(id: UUID(), title: "Memo", body: "Current", kind: .document, language: "",
                            sources: [note], metadata: metadata)
        for index in 0..<9 {
            item.revisions.append(.init(title: "Old", body: "Version \(index)", label: "Saved",
                                        created: now.addingTimeInterval(Double(-400 * 86400 + index))))
        }
        let storage = WorkspaceArchive(directory: folder, filename: "artifacts.json")
        try storage.save(ArtifactLibrary.Archive(items: [item]))
        let library = ArtifactLibrary(directory: folder)
        let plan = try ArtifactRevisionCleanupPlan(artifacts: library.items, keepDays: 90, now: now)
        #expect(plan.count == 3)
        #expect(plan.after[0].metadata == metadata && plan.after[0].sources == [note])
        #expect(library.applyRevisionCleanup(plan))
        #expect(ArtifactLibrary(directory: folder).items.first?.metadata == metadata)
        item.metadata = ArtifactMetadata(tags: ["Data", "data"])
        try storage.save(ArtifactLibrary.Archive(items: [item]))
        let bytes = try Data(contentsOf: folder.appendingPathComponent("artifacts.json"))
        let failed = ArtifactLibrary(directory: folder)
        #expect(failed.loadFailed)
        #expect(!failed.applyRevisionCleanup(plan))
        #expect(try Data(contentsOf: folder.appendingPathComponent("artifacts.json")) == bytes)
    }
}
