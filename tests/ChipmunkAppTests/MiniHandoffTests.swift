import Foundation
import Testing
@testable import ChipmunkApp

@MainActor struct MiniHandoffTests {
    @Test func pauseRevokeResumeAndDeduplicate() async throws {
        let f = await WorkspaceModelFixture()
        defer { f.cleanup() }
        let m = f.model, team = m.miniChips
        let requestID = UUID()
        team.draft = "@Scout @Sage @Scout check this"
        try team.send(using: m, requestID: requestID)
        team.pauseAfterTurn = true
        try await f.finish()
        let first = try #require(team.assignments.first)
        #expect(first.turns.map(\.state) == [.complete, .stopped])
        #expect(first.turns[0].profile?.role == "Investigator")
        var reviewer = team.members[1]
        reviewer.paused = true
        try team.save(reviewer)
        team.draft = "@Sage please"
        #expect(throws: MiniChipIssue.self) { _ = try team.prepareRetry(using: m) }
        #expect(throws: MiniChipIssue.self) { try team.send(using: m) }
        #expect(team.draft == "@Sage please")
        #expect(try MiniAssignment.recipients(for: "General", in: team.members).map(\.name) == ["Scout"])
        reviewer.paused = nil
        reviewer.role = "QA lead"
        try team.save(reviewer)
        try team.send(using: m, retry: true, reviewedRetry: team.prepareRetry(using: m))
        try await f.finish()
        try team.send(using: m, requestID: requestID)
        #expect(team.assignments.count == 1)
        let final = try #require(team.assignments.first)
        #expect(final.turns[0].id == first.turns[0].id)
        #expect(final.turns[1].profile?.role == "QA lead")
        #expect(final.attempt == 2)
        #expect(final.turns.allSatisfy { $0.state == .complete })
    }
}
