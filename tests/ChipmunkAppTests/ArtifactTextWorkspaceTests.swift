import Foundation
import Testing
@testable import ChipmunkApp

@MainActor
struct ArtifactTextWorkspaceTests {
    @Test func selectedReplacementPreservesExactDuplicateOccurrenceAndSurroundingBytes() throws {
        let body = "한국어 🐿️\r\nselect me\r\nselect me\nEND e\u{301}"
        let item = Artifact(id: UUID(), title: "Plan", body: body, kind: .document, language: "")
        let source = body as NSString
        let range = source.range(of: "select me", options: .backwards)
        let selection = try ArtifactSelection(artifact: item, range: range)
        #expect(selection.text == "select me")
        let result = try selection.replacing(in: item, with: "edited")
        let expected = "한국어 🐿️\r\nselect me\r\nedited\nEND e\u{301}"
        #expect(Data(result.utf8) == Data(expected.utf8))
        #expect(throws: (any Error).self) {
            try selection.replacing(in: item, with: String(repeating: "X", count: Artifact.textLimit))
        }
        var changed = item
        changed.markEdited()
        #expect(!selection.matches(changed))
        #expect(throws: (any Error).self) { try selection.replacing(in: changed, with: "edited") }

        let emoji = source.range(of: "🐿️")
        #expect(emoji.length > 1)
        #expect(throws: (any Error).self) {
            try ArtifactSelection(artifact: item, range: NSRange(location: emoji.location + 1, length: 1))
        }
        #expect(throws: (any Error).self) {
            try ArtifactSelection(artifact: item, range: NSRange(location: NSNotFound, length: 1))
        }
        #expect(throws: (any Error).self) {
            try ArtifactSelection(artifact: item, range: NSRange(location: 0, length: Int.max))
        }
    }

    @Test func outlineSkipsFencesAndSearchNavigatesExactRanges() throws {
        let body = "# Alpha\n\n   ## Beta ###\n\n```md\n# Not heading\n``\n## Still code\n```\n~~~\n# Skip this too\n~~~\n    # Indented code\n> # Quote\n### Gamma\n\n🐿️ A alpha ALPHA\n"
        let headings = ArtifactOutline.headings(in: body)
        #expect(headings.map(\.title) == ["Alpha", "Beta", "Gamma"])
        #expect(headings.map(\.level) == [1, 2, 3])
        #expect((body as NSString).substring(with: headings[1].range) == "   ## Beta ###")
        let insensitive = ArtifactOutline.matches("alpha", in: body)
        #expect(insensitive.count == 3)
        #expect(insensitive.map { (body as NSString).substring(with: $0) } == ["Alpha", "alpha", "ALPHA"])
        #expect(ArtifactOutline.matches("alpha", in: body, caseSensitive: true).count == 1)
        #expect(ArtifactOutline.matches("", in: body).isEmpty)
        #expect(ArtifactOutline.matches("literal .*", in: body).isEmpty)
        #expect(ArtifactOutline.matches("x", in: String(repeating: "x", count: 1100)).count == 1000)
    }

    @Test func modelGetsOnlySelectedSpanAndAppliesAfterReviewWithSources() async throws {
        let fixture = await WorkspaceModelFixture(persistWorkspace: true)
        defer { fixture.cleanup() }
        let library = fixture.model.artifacts
        let original = "private-plan secret\nEdit target\nKeep trailing 🐿️"
        let evidence = [MemoSource(title: "Source", text: "private-plan evidence")]
        let id = try #require(library.create(title: "Decision note", body: original, sources: evidence))
        let item = try #require(library.selected)
        let selection = try ArtifactSelection(artifact: item, range: (original as NSString).range(of: "Edit target"))
        library.revise("Improve just this", model: fixture.model, selection: selection)
        try await fixture.finish()
        #expect(library.selected?.body == original)
        #expect(library.proposal?.selection == selection)
        // Workspace fixture would include "saw-private" if it received
        // the unselected private-plan text. Only the selected span is sent.
        #expect(library.proposal?.revised == "private-plan secret\nfirst\nKeep trailing 🐿️")
        #expect(library.finishProposal(apply: true))
        #expect(library.selected?.body == "private-plan secret\nfirst\nKeep trailing 🐿️")
        let reopened = ArtifactLibrary(directory: fixture.directory.appendingPathComponent("workspace"))
        reopened.select(id)
        #expect(reopened.selected?.body == library.selected?.body)
        #expect(reopened.selected?.revisions.map(\.label) == ["Created", "Selected-text revision"])
        #expect(reopened.selected?.sources == evidence)

        library.revise("Repeat stale selection", model: fixture.model, selection: selection)
        #expect(!fixture.model.isGenerating && library.proposal == nil && library.issue != nil)
    }

    @Test func failedApplyLeavesProposalAndOriginalThenRetryPersistsExactRevision() async throws {
        let fixture = await WorkspaceModelFixture(persistWorkspace: true)
        defer { fixture.cleanup() }
        let library = fixture.model.artifacts
        let id = try #require(library.create(title: "Draft", body: "Before\nEdit this\nAfter"))
        library.edit(id, body: "Unsaved context\nEdit this\nAfter")
        let base = try #require(library.selected)
        let selection = try ArtifactSelection(artifact: base, range: (base.body as NSString).range(of: "Edit this"))
        library.revise("Improve", model: fixture.model, selection: selection)
        try await fixture.finish()
        library.flush()
        let path = fixture.directory.appendingPathComponent("workspace/artifacts.json")
        let bytes = try Data(contentsOf: path)
        try FileManager.default.removeItem(at: path)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
        #expect(!library.finishProposal(apply: true))
        #expect(library.selected == base && library.proposal != nil)
        try FileManager.default.removeItem(at: path)
        try bytes.write(to: path)
        #expect(library.finishProposal(apply: true))
        #expect(library.selected?.revisions.map(\.body) == ["Before\nEdit this\nAfter", base.body, "Unsaved context\nfirst\nAfter"])
        #expect(library.proposal == nil)
    }
}
