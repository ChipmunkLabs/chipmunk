import Foundation
import Testing
@testable import ChipmunkApp

@MainActor
struct MiniTaskPlanTests {
    @Test func independentPerspectiveAndSynthesisUseActualSendPathWithoutRoomHistory() async throws {
        let f = await WorkspaceModelFixture()
        defer { f.cleanup() }
        let m = f.model, team = m.miniChips
        let scout = team.members[0], sage = team.members[1]
        let relay = MiniChip(name: "Relay", role: "Coordinator", modelID: "second", badge: .planner)
        try team.save(relay)
        // Historical context must not leak into the independent perspectives.
        team.draft = "@Scout private-plan"
        try team.send(using: m)
        try await f.finish()
        let plan = MiniTaskPlan(contributors: [scout.id, sage.id], synthesizer: relay.id)
        team.draft = "Review a proposed fix @Unknown"
        try team.configurePlan(plan)
        team.flushDrafts()
        let restored = MiniChips(directory: f.directory.appendingPathComponent("team"))
        #expect(restored.taskPlan == plan)
        #expect(restored.draft == team.draft)
        team.select(scout.id)
        #expect(team.taskPlan == nil)
        team.select(MiniChipArchive.teamID)
        #expect(team.taskPlan == plan)
        #expect(!m.isGenerating)
        #expect(throws: MiniChipIssue.self) { try team.send(using: m, requestID: UUID()) }
        #expect(!m.isGenerating && team.taskPlan == plan)
        try team.send(using: m, useStructuredPlan: true, reviewedInitial: team.prepareInitialReview(using: m))
        try await f.finish()
        let result = try #require(team.assignments.last)
        #expect(result.plan == plan)
        #expect(result.turns.map(\.memberID) == plan.orderedIDs)
        #expect(result.turns.map(\.text) == ["first diagnosis", "first verification", "second received-handoff"])
        #expect(result.turns.allSatisfy { $0.state == .complete })
        #expect(team.taskPlan == nil)
        #expect(result.resultPacket.contains("Completed: 3 of 3"))
        #expect(result.resultPacket.contains("@Relay · Synthesis"))
        #expect(result.resultPacket.contains("first verification"))
        #expect(!result.resultPacket.contains("private-plan"))
        let artifactID = try #require(m.artifacts.create(title: "Comparison", body: result.resultPacket))
        #expect(m.artifacts.selected?.id == artifactID)
        #expect(m.artifacts.selected?.body == result.resultPacket)
        let saved = MiniChips(directory: f.directory.appendingPathComponent("team"))
        #expect(saved.assignments.last?.plan == plan && saved.taskPlan == nil)
    }

    @Test func planPauseRetryAndInvalidRecipientFailClosed() async throws {
        let f = await WorkspaceModelFixture()
        defer { f.cleanup() }
        let m = f.model, team = m.miniChips
        let scout = team.members[0], sage = team.members[1]
        let relay = MiniChip(name: "Relay", role: "Coordinator", modelID: "second")
        try team.save(relay)
        #expect(throws: MiniChipIssue.self) {
            try team.configurePlan(MiniTaskPlan(contributors: [scout.id, scout.id], synthesizer: relay.id))
        }
        let plan = MiniTaskPlan(contributors: [scout.id, sage.id], synthesizer: relay.id)
        try team.configurePlan(plan)
        var paused = sage; paused.paused = true
        try team.save(paused)
        team.draft = "Do the review"
        #expect(throws: MiniChipIssue.self) { _ = try team.prepareInitialReview(using: m) }
        #expect(throws: MiniChipIssue.self) { try team.send(using: m, useStructuredPlan: true) }
        #expect(team.taskPlan == plan && team.draft == "Do the review" && !m.isGenerating)
        try team.save(sage)
        try team.send(using: m, useStructuredPlan: true, reviewedInitial: team.prepareInitialReview(using: m))
        team.pauseAfterTurn = true
        try await f.finish()
        let partial = try #require(team.assignments.last)
        #expect(partial.turns.map(\.state) == [.complete, .stopped, .stopped])
        #expect(partial.resultPacket.contains("Completed: 1 of 3"))
        try team.send(using: m, retry: true, reviewedRetry: team.prepareRetry(using: m))
        try await f.finish()
        let result = try #require(team.assignments.last)
        #expect(result.plan == plan && result.turns.first?.id == partial.turns.first?.id)
        #expect(result.turns.map(\.text) == ["first diagnosis", "first verification", "second received-handoff"])
    }

    @Test func structuredRetryRequiresOriginalUnfinishedRoleInstructionsAndModel() async throws {
        let f = await WorkspaceModelFixture()
        defer { f.cleanup() }
        let m = f.model, team = m.miniChips
        let scout = team.members[0], sage = team.members[1]
        let originalModel = m.selectedModel
        let plan = MiniTaskPlan(contributors: [scout.id, sage.id], synthesizer: nil)
        try team.configurePlan(plan)
        team.draft = "Review a proposed change independently"
        try team.send(using: m, useStructuredPlan: true, reviewedInitial: team.prepareInitialReview(using: m))
        team.pauseAfterTurn = true
        try await f.finish()
        let partial = try #require(team.assignments.last)
        #expect(partial.turns.map(\.state) == [.complete, .stopped])

        // Changes must not rewrite the saved assignment, erase evidence or
        // reserve a model slot before the owner restores the reviewed choices.
        var changed = sage
        changed.role = "Changed role"
        try team.save(changed)
        #expect(throws: MiniChipIssue.self) { _ = try team.prepareRetry(using: m) }
        changed = sage
        changed.instructions += " Changed instructions."
        try team.save(changed)
        #expect(throws: MiniChipIssue.self) { _ = try team.prepareRetry(using: m) }
        changed = sage
        changed.modelID = originalModel == "second" ? "first" : "second"
        try team.save(changed)
        #expect(throws: MiniChipIssue.self) { _ = try team.prepareRetry(using: m) }
        try team.save(sage)
        m.selectedModel = originalModel == "second" ? "first" : "second"
        #expect(throws: MiniChipIssue.self) { _ = try team.prepareRetry(using: m) }
        #expect(!m.isGenerating)
        let unchanged = try #require(team.assignments.last)
        #expect(unchanged.id == partial.id && unchanged.attempt == partial.attempt)
        #expect(unchanged.resultPacket == partial.resultPacket)
        #expect(unchanged.turns.map(\.id) == partial.turns.map(\.id))
        let persisted = MiniChips(directory: f.directory.appendingPathComponent("team"))
        #expect(persisted.assignments.last?.resultPacket == partial.resultPacket)

        // A pause/resume toggle is allowed; nil and false both mean active.
        var restored = sage
        restored.paused = false
        try team.save(restored)
        var completedEdited = scout
        completedEdited.role = "New role after finished turn"
        try team.save(completedEdited)
        m.selectedModel = originalModel
        try team.send(using: m, retry: true, reviewedRetry: team.prepareRetry(using: m))
        try await f.finish()
        let result = try #require(team.assignments.last)
        #expect(result.id == partial.id)
        #expect(result.attempt == (partial.attempt ?? 1) + 1)
        #expect(result.turns.map(\.id) == partial.turns.map(\.id))
        #expect(result.turns.map(\.state) == [.complete, .complete])
        #expect(result.turns.map(\.text) == ["first diagnosis", "first verification"])
        #expect(result.turns[0].profile == partial.turns[0].profile)
        #expect(result.turns[0].text == partial.turns[0].text)
        #expect(result.turns[1].profile == partial.turns[1].profile)
        #expect(result.turns.map(\.model) == partial.turns.map(\.model))
    }

    @Test func synthesizerUsesOnlyCompletedReportsAndCapsEachExcerpt() throws {
        let roster = MiniChip.starters + [MiniChip(name: "Relay", role: "Coordinator")]
        let plan = MiniTaskPlan(contributors: roster.prefix(2).map(\.id), synthesizer: roster[2].id)
        var task = MiniAssignment(prompt: "Goal", turns: roster.map { .init($0, fallback: "first") }, plan: plan)
        task.turns[0].state = .complete
        task.turns[0].text = "Unique evidence " + String(repeating: "é", count: 20_000)
        task.turns[1].state = .failed; task.turns[1].text = "Incomplete claim"
        let independent = try #require(task.context(previous: [], memberID: roster[1].id).last?.content)
        #expect(!independent.contains("Unique evidence"))
        let synthesis = try #require(task.context(previous: [], memberID: roster[2].id).last?.content)
        #expect(synthesis.contains("Unique evidence") && synthesis.contains("Report excerpt truncated"))
        #expect(!synthesis.contains("Incomplete claim"))
        #expect(task.resultPacket.contains("Excerpt truncated") && task.resultPacket.contains("Status: failed"))
        var member = MiniChip(name: "Custom", modelID: "custom")
        member.applyPreset(MiniChip.rolePresets[2])
        #expect(member.name == "Custom" && member.modelID == "custom" && member.badge == .builder)
        #expect(member.role == "Implementation planner")
    }
}
