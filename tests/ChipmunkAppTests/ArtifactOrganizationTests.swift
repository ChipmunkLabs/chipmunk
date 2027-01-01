import Foundation
import Testing
import PDFKit
@testable import ChipmunkApp

@MainActor
struct ArtifactOrganizationTests {
    @Test func projectPinKindAndTextFiltersComposeWithStableOrdering() throws {
        let project = UUID()
        let orphan = UUID()
        let first = Artifact(id: UUID(), title: "Alpha", body: "plan notes", kind: .document, language: "",
                             projectID: project, modified: Date(timeIntervalSince1970: 20))
        let pinned = Artifact(id: UUID(), title: "Zulu", body: "Plan", kind: .document, language: "",
                              projectID: project, pinned: true, modified: Date(timeIntervalSince1970: 10))
        let unfiled = Artifact(id: UUID(), title: "Beta", body: "plan", kind: .checklist, language: "",
                               modified: Date(timeIntervalSince1970: 30))
        let removed = Artifact(id: UUID(), title: "Gamma", body: "plan", kind: .code, language: "Swift", projectID: orphan)
        let items = [first, pinned, unfiled, removed]
        let known = Set([project])
        var filter = ArtifactCollectionQuery(query: "plan", kind: .document, project: .project(project),
                                              pinnedOnly: false, order: .name)
        #expect(filter.matching(items, knownProjects: known).map(\.id) == [pinned.id, first.id])
        filter.pinnedOnly = true
        #expect(filter.matching(items, knownProjects: known).map(\.id) == [pinned.id])
        filter.pinnedOnly = false
        filter.kind = nil
        filter.project = .unfiled
        #expect(filter.matching(items, knownProjects: known).map(\.id) == [unfiled.id, removed.id])
        filter.query = "Swift"
        #expect(filter.matching(items, knownProjects: known).map(\.id) == [removed.id])
        filter.project = .project(orphan)
        #expect(filter.matching(items, knownProjects: known).isEmpty)
    }

    @Test func movePreservesContentVersionsAndNotesAndRejectsStaleOrUnknownProjects() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = ArtifactLibrary(directory: folder)
        let home = UUID(), destination = UUID()
        let notes = [MemoSource(title: "Source", text: "Observed facts")]
        let id = try #require(library.create(title: "Draft", body: "Original", projectID: home, sources: notes))
        library.edit(id, body: "New unsaved draft")
        let before = try #require(library.selected)
        let known = Set([home, destination])
        #expect(!library.move(before, to: UUID(), knownProjects: known))
        #expect(library.move(before, to: destination, knownProjects: known))
        let changed = try #require(library.selected)
        #expect(changed.projectID == destination && changed.revisionNumber == before.revisionNumber + 1)
        #expect(changed.body == before.body && changed.revisions == before.revisions && changed.sources == notes)
        #expect(!library.move(before, to: nil, knownProjects: known))

        let path = folder.appendingPathComponent("artifacts.json")
        let bytes = try Data(contentsOf: path)
        try FileManager.default.removeItem(at: path)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
        #expect(!library.move(changed, to: nil, knownProjects: known))
        #expect(library.selected == changed)
        try FileManager.default.removeItem(at: path)
        try bytes.write(to: path)
        #expect(library.move(changed, to: nil, knownProjects: known))
        let reopened = ArtifactLibrary(directory: folder)
        reopened.select(id)
        #expect(reopened.selected?.projectID == nil && reopened.selected?.sources == notes)
        #expect(reopened.selected?.body == before.body)
    }

    @Test func nativePDFPaginatesEntireTextAndSourceInclusionIsExplicit() throws {
        let lines = (1...120).map { "Line \($0): a report entry." }.joined(separator: "\n")
        var item = Artifact(id: UUID(), title: "../Decision:Note", body: "# Findings\n" + lines + "\nTAIL-BODY-42",
                            kind: .document, language: "")
        item.sources = [MemoSource(title: "Observation", text: "SOURCE-SECRET-99")]
        #expect(ArtifactPDFExport.filename(for: item) == "-Decision-Note.pdf")
        let current = try ArtifactPDFExport.data(for: item)
        let pdf = try #require(PDFDocument(data: current))
        #expect(pdf.pageCount > 1)
        let text = (0..<pdf.pageCount).compactMap { pdf.page(at: $0)?.string }.joined(separator: "\n")
        #expect(text.contains("Findings") && text.contains("Line 1:") && text.contains("TAIL-BODY-42"))
        #expect(!text.contains("SOURCE-SECRET-99"))
        let full = try #require(PDFDocument(data: ArtifactPDFExport.data(for: item, includeSources: true)))
        let fullText = (0..<full.pageCount).compactMap { full.page(at: $0)?.string }.joined(separator: "\n")
        #expect(fullText.contains("TAIL-BODY-42") && fullText.contains("SOURCE-SECRET-99"))
        #expect(fullText.contains("Copied source notes"))
        item.body = String(repeating: "x", count: Artifact.textLimit + 1)
        #expect(throws: (any Error).self) { try ArtifactPDFExport.data(for: item) }
    }
}
