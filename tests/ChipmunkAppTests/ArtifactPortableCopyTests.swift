import CryptoKit
import Foundation
import Testing
@testable import ChipmunkApp

@MainActor
struct ArtifactPortableCopyTests {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)

    @Test func portableCopyRetainsEvidenceAndVersionsButNotLocalIdentity() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = ArtifactLibrary(directory: directory.appendingPathComponent("library"))
        let project = UUID()
        let source = MemoSource(id: UUID(), title: "Evidence", text: "Source text", revision: UUID())
        let original = try #require(library.create(title: "Decision", body: "First", projectID: project, sources: [source]))
        library.pin(original)
        library.edit(original, title: "Decision revised", body: "Second")
        library.checkpoint(original)
        library.edit(original, body: "Unsaved-to-history draft")
        library.flush()
        let item = try #require(library.selected)
        #expect(item.revisions.count == 2 && item.hasChanges)

        let copy = ArtifactPortableCopy(item, includeHistory: true, includeSources: true)
        let file = directory.appendingPathComponent(copy.exportName)
        try copy.write(to: file)
        let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
        #expect(attrs[.posixPermissions] as? Int == 0o600)
        let reopenedCopy = try ArtifactPortableCopy.read(file)
        #expect(reopenedCopy == copy)
        let imported = try library.importPortable(reopenedCopy)
        let restored = try #require(library.selected)
        #expect(imported != original && restored.id == imported)
        #expect(restored.title == item.title && restored.kind == item.kind)
        #expect(restored.body == item.body && restored.hasChanges)
        #expect(restored.projectID == nil && !restored.pinned && restored.revisionNumber == 1)
        #expect(restored.revisions.map(\.title) == item.revisions.map(\.title))
        #expect(restored.revisions.map(\.body) == ["First", "Second"])
        #expect(restored.revisions.map(\.created) == item.revisions.map(\.created))
        #expect(Set(restored.revisions.map(\.id)).isDisjoint(with: item.revisions.map(\.id)))
        #expect(restored.sources?.first?.text == source.text)
        #expect(restored.sources?.first?.id != source.id && restored.sources?.first?.revision == nil)
        #expect(library.items.first(where: { $0.id == original }) == item)
        let another = try library.importPortable(reopenedCopy)
        #expect(another != imported && another != original)
        let reopenedLibrary = ArtifactLibrary(directory: directory.appendingPathComponent("library"))
        #expect(reopenedLibrary.items.count == 3)
        #expect(reopenedLibrary.items.first(where: { $0.id == imported }) == restored)
    }

    @Test func currentTextOnlyOmitsHistoryAndEvidenceAndSanitizesName() throws {
        var item = Artifact(id: UUID(), title: "../memo:private", body: "Historical secret", kind: .code, language: "swift")
        item.snapshot("Historical source")
        item.body = "Current code"
        item.sources = [.init(title: "Private note", text: "Source secret")]
        let copy = ArtifactPortableCopy(item, includeHistory: false, includeSources: false)
        #expect(copy.revisions.isEmpty && copy.sources.isEmpty)
        #expect(copy.exportName == "-memo-private.chipartifact")
        let imported = try copy.newArtifact()
        #expect(imported.body == "Current code" && imported.language == "swift")
        #expect(imported.revisions.map(\.body) == ["Current code"])
        #expect(imported.sources == nil)
    }

    @Test func rejectsCorruptFutureOversizedAndRedirectedFiles() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let item = Artifact(id: UUID(), title: "Memo", body: "Source", kind: .document, language: "")
        let copy = ArtifactPortableCopy(item, includeHistory: false, includeSources: false)
        let file = directory.appendingPathComponent("valid.chipartifact")
        try copy.write(to: file)
        let good = try Data(contentsOf: file)
        var damaged = good
        damaged[damaged.index(before: damaged.endIndex)] ^= 1
        let corrupt = directory.appendingPathComponent("corrupt.chipartifact")
        try damaged.write(to: corrupt)
        #expect(throws: ArtifactPortableCopy.Issue.format) { try ArtifactPortableCopy.read(corrupt) }
        let header = Data("ChipmunkArtifact1\n".utf8)
        let offset = header.count + SHA256.byteCount
        let payload = Data(good.dropFirst(offset))
        var dict = try #require(try PropertyListSerialization.propertyList(from: payload, format: nil) as? [String: Any])
        dict["version"] = 2
        let newer = try PropertyListSerialization.data(fromPropertyList: dict, format: .binary, options: 0)
        var futureBytes = header
        futureBytes.append(contentsOf: SHA256.hash(data: newer))
        futureBytes.append(newer)
        let future = directory.appendingPathComponent("future.chipartifact")
        try futureBytes.write(to: future)
        #expect(throws: ArtifactPortableCopy.Issue.format) { try ArtifactPortableCopy.read(future) }
        let large = directory.appendingPathComponent("large.chipartifact")
        try Data().write(to: large)
        let handle = try FileHandle(forWritingTo: large)
        try handle.truncate(atOffset: UInt64(ArtifactPortableCopy.maximum + 1))
        try handle.close()
        #expect(throws: ArtifactPortableCopy.Issue.size) { try ArtifactPortableCopy.read(large) }
        let link = directory.appendingPathComponent("link.chipartifact")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        #expect(throws: ArtifactPortableCopy.Issue.format) { try ArtifactPortableCopy.read(link) }
        #expect(throws: ArtifactPortableCopy.Issue.format) { try ArtifactPortableCopy.read(directory) }
    }

    @Test func importDoesNotPublishOnStorageFailureOrPendingEdit() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = ArtifactLibrary(directory: directory)
        let original = try #require(library.create(title: "Existing", body: "Original"))
        let copy = ArtifactPortableCopy(Artifact(id: UUID(), title: "New", body: "Portable", kind: .document, language: ""),
                                        includeHistory: false, includeSources: false)
        library.edit(original, body: "Pending draft")
        #expect(throws: ArtifactPortableCopy.Issue.busy) { try library.importPortable(copy) }
        #expect(library.items.count == 1 && library.selected?.body == "Pending draft")
        library.flush()
        let before = library.items
        let archive = directory.appendingPathComponent("artifacts.json")
        let backup = directory.appendingPathComponent("saved-before-import.json")
        try FileManager.default.moveItem(at: archive, to: backup)
        let bytes = try Data(contentsOf: backup)
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: false)
        #expect(throws: ArtifactPortableCopy.Issue.storage) { try library.importPortable(copy) }
        #expect(library.items == before && library.selectedID == original && !library.unsaved)
        #expect(try Data(contentsOf: backup) == bytes)
        try FileManager.default.removeItem(at: archive)
        try FileManager.default.moveItem(at: backup, to: archive)
        #expect(ArtifactLibrary(directory: directory).items == before)
    }
}
