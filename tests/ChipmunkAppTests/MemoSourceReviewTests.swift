import Foundation
import Testing
@testable import ChipmunkApp

@MainActor
struct MemoSourceReviewTests {
    @Test func chosenBatchKeepsExactOrderAndRequiresExplicitSelectionAndBudget() throws {
        let note = MemoSource(title: "Existing", text: "Existing evidence")
        let first = MemoSourceBatch.Candidate(note: MemoSource(title: "One", text: "First", origin: .text))
        let broken = MemoSourceBatch.Candidate(title: "Broken", problem: "Unreadable")
        let second = MemoSourceBatch.Candidate(note: MemoSource(title: "Two", text: "Second", origin: .pdf))
        let batch = MemoSourceBatch(candidates: [first, broken, second])
        #expect(throws: MemoSourceBatch.Issue.invalid) { try batch.accepted([], existing: [note]) }
        #expect(throws: MemoSourceBatch.Issue.invalid) { try batch.accepted([broken.id], existing: [note]) }
        #expect(throws: MemoSourceBatch.Issue.invalid) { try batch.accepted([UUID()], existing: [note]) }
        let accepted = try batch.accepted([second.id, first.id], existing: [note])
        #expect(accepted.map(\.title) == ["Existing", "One", "Two"])
        #expect(accepted.map(\.origin) == [nil, .text, .pdf])
        let large = MemoSourceBatch.Candidate(note: MemoSource(title: "Large", text: String(repeating: "x", count: 79_999)))
        let oversized = MemoSourceBatch(candidates: [large])
        #expect(throws: MemoSourceBatch.Issue.budget) { try oversized.accepted([large.id], existing: []) }
        let firstNote = try #require(first.note)
        #expect(throws: MemoSourceBatch.Issue.budget) { try batch.accepted([first.id], existing: [firstNote]) }
    }

    @Test func extractsMultipleLocalFilesAndSurfacesEveryFailureWithoutReadingCredentials() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let text = folder.appendingPathComponent("note.txt")
        let pdf = folder.appendingPathComponent("report.pdf")
        let privateFile = folder.appendingPathComponent(".env")
        let invalid = folder.appendingPathComponent("invalid.txt")
        try Data("FACT-ONE\nSecond line".utf8).write(to: text)
        try Data("PRIVATE-SECRET-SHOULD-NOT-BE-READ".utf8).write(to: privateFile)
        try Data([0, 1, 2]).write(to: invalid)
        let report = Artifact(id: UUID(), title: "Research", body: "FACT-TWO", kind: .document, language: "")
        try ArtifactPDFExport.data(for: report).write(to: pdf)
        let batch = try await MemoSourceBatch.load([text, pdf, privateFile, invalid], remaining: 4)
        #expect(batch.candidates.map(\.title) == ["note.txt", "report.pdf", ".env", "invalid.txt"])
        let first = try #require(batch.candidates[0].note)
        let second = try #require(batch.candidates[1].note)
        #expect(first.text == "FACT-ONE\nSecond line" && first.origin == .text)
        #expect(second.text.contains("FACT-TWO") && second.origin == .pdf)
        #expect(batch.candidates[2].note == nil && batch.candidates[2].problem != nil)
        #expect(batch.candidates[3].note == nil && batch.candidates[3].problem != nil)
        await #expect(throws: MemoSourceBatch.Issue.count) { try await MemoSourceBatch.load([text, pdf], remaining: 1) }
        await #expect(throws: MemoSourceBatch.Issue.duplicate) { try await MemoSourceBatch.load([text, text], remaining: 2) }
    }

    @Test func citationReportMapsExactLinesAndRejectsMixedOrOverflowNumbers() throws {
        let body = "# Summary\r\n\r\nClaim one [2] [1] [2]\nMixed [1] [0] [123456789012345678901]\nNo source\nUnknown [3]\n"
        let rows = MemoCitationReport.claims(in: body, count: 2)
        #expect(rows.map(\.line) == [3, 4, 5, 6])
        #expect(rows[0].references == [2, 1] && rows[0].status == .numbered)
        #expect(rows[1].references == [1] && rows[1].invalid == ["0", "123456789012345678901"] && rows[1].status == .invalid)
        #expect(rows[2].status == .missing && rows[3].invalid == ["3"])
        #expect(MemoSource.needsReview(body, count: 2) == [rows[1].text, rows[2].text, rows[3].text])
    }

    @Test func reviewedMemoAtomicallyPersistsOnlyChosenSourcesAndPortableOrigin() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = ArtifactLibrary(directory: folder)
        _ = library.create(title: "Old", body: "Before")
        let before = library.items
        let path = folder.appendingPathComponent("artifacts.json")
        let bytes = try Data(contentsOf: path)
        try FileManager.default.removeItem(at: path)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
        let source = MemoSource(title: "Reviewed text", text: "One fact", origin: .pdf)
        #expect(throws: (any Error).self) {
            try library.createReviewedMemo(title: "Decision", body: "Fact [1]", notes: [source], projectID: nil)
        }
        #expect(library.items == before)
        try FileManager.default.removeItem(at: path)
        try bytes.write(to: path)
        let id = try library.createReviewedMemo(title: "Decision", body: "Fact [1]", notes: [source], projectID: nil)
        let saved = ArtifactLibrary(directory: folder)
        saved.select(id)
        let memo = try #require(saved.selected)
        #expect(memo.sources == [source] && memo.revisions.last?.label == "Memo draft")
        let portable = ArtifactPortableCopy(memo, includeHistory: false, includeSources: true)
        let copy = try portable.newArtifact()
        #expect(copy.sources?.first?.origin == .pdf && copy.sources?.first?.text == source.text)
        #expect(copy.sources?.first?.id != source.id)
        let legacy = try JSONDecoder().decode(MemoSource.self, from:
            Data(#"{"id":"E2AA828B-A44E-4139-B312-100D5CC98863","title":"Legacy","text":"Fact"}"#.utf8))
        #expect(legacy.origin == nil && legacy.revision == nil)
    }
}
