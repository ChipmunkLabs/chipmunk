import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

@MainActor
struct MiniLiveUtilityTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_TEAM_LIVE"] == "1"))
    func realAppleIndependentReviewAndSynthesis() async throws {
        try #require(AppleOnDevice.available)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("chipmunk-team-live-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let m = ChatViewModel(store: SessionStore(directory: root.appendingPathComponent("chats")),
                              miniChipsDirectory: root.appendingPathComponent("team"),
                              workspaceDirectory: root.appendingPathComponent("workspace"), autoLoad: false)
        await m.applyEndpoint(.onDevice)
        try #require(m.selectedModel == AppleOnDevice.modelID)
        let team = m.miniChips
        var scout = team.members[0], sage = team.members[1]
        scout.role = "Release evidence reviewer"
        scout.instructions = "Calculate how many passed and failed from the brief. Give one concise sentence."
        sage.role = "Release criteria reviewer"
        sage.instructions = "Identify if the release criteria are met and the next step. Give one concise sentence."
        try team.save(scout); try team.save(sage)
        let relay = MiniChip(name: "Relay", role: "Release coordinator", instructions: "Compare the completed reviews; give a clear release or hold decision and next step in under 45 words.", badge: .planner)
        try team.save(relay)
        let plan = MiniTaskPlan(contributors: [scout.id, sage.id], synthesizer: relay.id)
        team.draft = "A software release has 12 tests. 9 passed and 3 failed. The release rule requires all 12 tests to pass. Should we release now, and what is the next action?"
        try team.configurePlan(plan)
        try team.send(using: m, useStructuredPlan: true, reviewedInitial: team.prepareInitialReview(using: m))
        for _ in 0..<600 where m.isGenerating { try await Task.sleep(for: .milliseconds(100)) }
        try #require(!m.isGenerating)
        let outcome = try #require(team.assignments.last)
        #expect(outcome.plan == plan && outcome.turns.map(\.memberID) == plan.orderedIDs)
        #expect(outcome.turns.count == 3 && outcome.turns.allSatisfy { $0.state == .complete && !$0.text.isEmpty })
        #expect(outcome.resultPacket.contains("Completed: 3 of 3"))
        #expect(m.usage.snapshot().day.requests == 3)
        let id = try #require(m.artifacts.create(title: "Release decision review", body: outcome.resultPacket))
        #expect(m.artifacts.selected?.id == id)
        print("LIVE MINI UTILITY REPORT\n\(outcome.resultPacket)\nEND LIVE MINI UTILITY REPORT")
    }
}
