import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

@MainActor
struct MiniArchiveLeaseTests {
    @Test func staleDraftAndRosterCannotReplaceNewerHistory() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let owner = MiniChips(directory: dir)
        owner.draft = "Original draft"
        owner.flushDrafts()
        let stale = MiniChips(directory: dir)
        let writer = MiniChip(name: "TestWriter", role: "Editor")
        try owner.save(writer)
        owner.draft = "Current owner draft"
        owner.flushDrafts()
        let bytes = try Data(contentsOf: dir.appendingPathComponent("team.json"))
        stale.draft = "Stale unsaved draft"
        stale.flushDrafts()
        #expect(stale.storageIssue?.contains("changed in another instance") == true)
        #expect(stale.draft == "Stale unsaved draft")
        #expect(throws: MiniChipIssue.self) { try stale.save(MiniChip(name: "InvalidWriter", role: "Editor")) }
        stale.clearRoom()
        #expect(try Data(contentsOf: dir.appendingPathComponent("team.json")) == bytes)
        let fresh = MiniChips(directory: dir)
        #expect(fresh.members.contains(where: { $0.id == writer.id }))
        #expect(fresh.draft == "Current owner draft")
    }

    @Test func activeRequestLeaseRejectsSecondWriterResetAndDispatch() async throws {
        let f = await WorkspaceModelFixture()
        defer { f.cleanup() }
        let m = f.model, team = m.miniChips
        let dir = f.directory.appendingPathComponent("team")
        team.draft = "Review local work"
        team.flushDrafts()
        let peer = MiniChips(directory: dir)
        let before = m.usage.snapshot().day.requests
        try team.send(using: m)
        let accepted = try Data(contentsOf: dir.appendingPathComponent("team.json"))
        #expect(throws: MiniChipIssue.self) { try peer.save(MiniChip(name: "Peer", role: "Other")) }
        #expect(throws: (any Error).self) { try peer.reset() }
        peer.clearRoom()
        #expect(MiniChips(directory: dir).loadFailed)
        #expect(try Data(contentsOf: dir.appendingPathComponent("team.json")) == accepted)
        try await f.finish()
        #expect(m.usage.snapshot().day.requests == before + 2)
        let reopened = MiniChips(directory: dir)
        #expect(!reopened.loadFailed)
        #expect(reopened.assignments.last?.turns.allSatisfy { $0.state == .complete } == true)
        peer.draft = "Stale second request"
        #expect(throws: MiniChipIssue.self) { try peer.send(using: m) }
        #expect(!m.isGenerating)
        #expect(m.usage.snapshot().day.requests == before + 2)
        #expect(peer.draft == "Stale second request")
        #expect(MiniChips(directory: dir).assignments.last?.id == reopened.assignments.last?.id)
    }
}
