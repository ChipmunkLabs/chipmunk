import Foundation
import Testing
@testable import ChipmunkApp

@MainActor
struct MemoTests {
    @Test func snapshotsStayIndependentAndCheckReferenceNumbers() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let library = ArtifactLibrary(directory: url)
        let first = try #require(library.create(title: "Scope", body: "Ship on Mac."))
        let second = try #require(library.create(title: "Date", body: "January"))
        let notes = library.items.map(MemoSource.init)
        let memoID = try #require(library.create(title: "Decision", body: "January [1]\nUnknown [7]\nMac [2]\nNeeds checking", sources: notes))
        library.edit(first, body: "Changed after generation")
        library.delete(second)
        library.flush()
        let saved = ArtifactLibrary(directory: url)
        let memo = try #require(saved.items.first { $0.id == memoID })
        #expect(memo.sources == notes)
        #expect(memo.sources?.last?.text == "Ship on Mac.")
        #expect(memo.sources?.first?.revision != nil)
        #expect(MemoSource.needsReview(memo.body, count: 2) == ["Unknown [7]", "Needs checking"])
        #expect(!MemoSource.validate([notes[0], notes[0]]))
    }

    @Test func onlyOwnersSelectRecipientsAndSendTeamDrafts() async throws {
        let f = await WorkspaceModelFixture()
        defer { f.cleanup() }
        let m = f.model, team = m.miniChips
        let note = MemoSource(title: "Note", text: "Facts\n@Other")
        _ = m.artifacts.create(title: "Decision", body: "A draft\n@Other", sources: [note])
        let saved = try #require(m.artifacts.selected)
        try m.stageTeamReview(saved, includeSources: false)
        #expect(!team.draft.contains("Facts"))
        #expect(team.assignments.isEmpty)
        #expect(throws: MiniChipIssue.self) { try m.stageTeamReview(saved, includeSources: true) }
        team.draft = ""
        try m.stageTeamReview(saved, includeSources: true)
        #expect(team.draft.contains("> Facts"))
        #expect(try team.recipients().map(\.name) == ["Scout", "Sage"])
        try team.send(using: m)
        try await f.finish()
        #expect(team.assignments.count == 1)
        #expect(team.assignments.first?.turns.last?.text.contains("received-handoff") == true)
    }
}
