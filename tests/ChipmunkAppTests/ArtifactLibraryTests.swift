import Foundation
import Testing
@testable import ChipmunkApp

@MainActor
struct ArtifactLibraryTests {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var file: URL { directory.appendingPathComponent("artifacts.json") }

    @Test func macLinkRevisionsSurviveUnchangedAndBackwardClocksAndLegacyData() throws {
        let now = Date()
        var item = Artifact(id: UUID(), title: "Memo", body: "One", kind: .document, language: "")
        let old = try JSONEncoder().encode(item)
        #expect(!String(decoding: old, as: UTF8.self).contains("editNumber"))
        item = try JSONDecoder().decode(Artifact.self, from: old)
        #expect(item.revisionNumber == 1 && item.validForStorage)
        item.markEdited(at: now)
        item.markEdited(at: now)
        item.markEdited(at: now.addingTimeInterval(-300))
        #expect(item.revisionNumber == 4)
        let saved = try JSONDecoder().decode(Artifact.self, from: JSONEncoder().encode(item))
        #expect(saved.revisionNumber == 4 && saved.validForStorage)
    }

    @Test func malformedRevisionsCannotEnterThroughAFileOrBackup() async throws {
        let f = await WorkspaceModelFixture(persistWorkspace: true)
        defer { f.cleanup() }
        var backup = try await f.model.librarySnapshot()
        let library = f.directory.appendingPathComponent("Rejected")
        var item = Artifact(id: UUID(), title: "Memo", body: "small", kind: .document, language: "")
        item.modified = Date(timeIntervalSince1970: 1e20)
        #expect(!item.validForStorage)
        item.modified = Date()
        item.revisions = [.init(title: "Large", body: String(repeating: "x", count: Artifact.textLimit + 1), label: "Old")]
        #expect(!item.validForStorage)
        backup.artifacts = [item]
        #expect(throws: LibraryBackup.Issue.format) { try backup.validate() }
        try WorkspaceArchive(directory: library, filename: "artifacts.json")
            .save(ArtifactLibrary.Archive(items: [item]))
        #expect(ArtifactLibrary(directory: library).loadFailed)
    }

    @Test func autosavesAcrossRelaunchAndPreservesAnUncommittedEditOnRestore() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = ArtifactLibrary(directory: directory)
        let project = UUID()
        let id = try #require(library.create(title: "Notes", body: "First", projectID: project))
        library.pin(id)
        library.edit(id, title: "Plan", body: "Second")
        library.checkpoint(id)
        library.checkpoint(id)
        library.edit(id, body: "Draft")
        for _ in 0..<100 where library.unsaved { try await Task.sleep(nanoseconds: 15_000_000) }
        #expect(!library.unsaved)
        let reopened = ArtifactLibrary(directory: directory)
        reopened.select(id)
        let item = try #require(reopened.selected)
        #expect(item.pinned && item.projectID == project && item.title == "Plan")
        #expect(item.body == "Draft" && item.revisions.count == 2)
        reopened.restore(id, revision: item.revisions[0].id)
        #expect(reopened.selected?.title == "Notes")
        #expect(reopened.selected?.revisions.map(\.body) == ["First", "Second", "Draft", "First"])
        let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
        #expect(attrs[.posixPermissions] as? Int == 0o600)
        reopened.delete(id)
        #expect(ArtifactLibrary(directory: directory).items.isEmpty)
        try reopened.reset()
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func retainsPreviousArchiveOnWriteFailureAndProtectsFutureFormats() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let disk = WorkspaceArchive(directory: directory, filename: file.lastPathComponent, limit: 40)
        try disk.save(["version": 2])
        let before = try Data(contentsOf: file)
        #expect(throws: (any Error).self) { try disk.save(String(repeating: "x", count: 80)) }
        let library = ArtifactLibrary(directory: directory)
        #expect(library.loadFailed && library.issue != nil)
        #expect(library.create(title: "New") == nil)
        library.flush()
        let after = try Data(contentsOf: file)
        #expect(after == before)
        try library.reset()
        #expect(library.create(title: "New") != nil)
    }

    @Test func enforcesSizeAndVersionLimitsAndSanitizesExportNames() throws {
        let library = ArtifactLibrary()
        let id = try #require(library.create(title: "../a:b", body: "a", kind: .code, language: "Rust"))
        for i in 0...30 {
            library.edit(id, body: String(i))
            library.checkpoint(id)
        }
        library.edit(id, body: String(repeating: "𝕏", count: ArtifactLibrary.sizeLimit / 4 + 1))
        let item = try #require(library.selected)
        #expect(item.revisions.count == 25)
        #expect(item.body == "30" && library.issue != nil)
        #expect(item.exportName == "-a-b.rs")
        let text = "Next\n  - [ ] Ship\n- [X] Read\n"
        let checked = Artifact.togglingItem(1, in: text)
        #expect(checked == "Next\n  - [x] Ship\n- [X] Read\n")
        #expect(Artifact.togglingItem(1, in: checked) == text)
        #expect(Artifact.togglingItem(5, in: text) == text)
    }

    @Test func modelEditsRequireApprovalAndNeverOverwriteAChangedDocument() async throws {
        let fixture = await WorkspaceModelFixture()
        defer { fixture.cleanup() }
        let library = fixture.model.artifacts
        let id = try #require(library.create(title: "Draft", body: "Original"))
        library.revise("Simplify", model: fixture.model)
        try await fixture.finish()
        #expect(library.selected?.body == "Original")
        #expect(library.proposal?.revised == "first")
        library.edit(id, body: "Other change")
        library.finishProposal(apply: true)
        #expect(library.selected?.body == "Other change" && library.issue != nil)
        library.revise("Simplify", model: fixture.model)
        try await fixture.finish()
        library.finishProposal(apply: true)
        #expect(library.selected?.body == "first")
        #expect(library.selected?.revisions.map(\.body) == ["Original", "Other change", "first"])
    }
}
