import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

@MainActor
struct MiniTaskPresetTests {
    @Test func reusablePlanPreservesDraftAndQuoteAndRequiresFreshCallsApproval() async throws {
        let f = await WorkspaceModelFixture(persistWorkspace: true)
        defer { f.cleanup() }
        let model = f.model, team = model.miniChips
        team.draft = "@Scout quote source"
        try team.send(using: model)
        try await f.finish()
        let prior = try #require(team.assignments.last?.turns.first)
        team.followUp(on: prior.id, with: team.members[1])
        let plan = MiniTaskPlan(contributors: team.members.map(\.id), synthesizer: nil)
        try team.configurePlan(plan)
        let oldDraft = team.draft, oldQuote = team.reference, usage = model.usage.snapshot().day.requests
        try team.saveTaskPreset(title: "Independent evidence", using: model)
        let saved = try #require(team.taskPresets.first)
        #expect(saved.valid && saved.plan == plan && saved.recipients.map(\.member.id) == plan.orderedIDs)
        #expect(saved.unavailableReason(members: team.members, endpoint: model.endpoint, fallback: model.selectedModel,
                                       available: model.models.map(\.name)) == nil)
        let encoded = try JSONEncoder().encode(saved)
        #expect(!String(decoding: encoded, as: UTF8.self).contains("quote source"))
        #expect(throws: MiniChipIssue.self) { try team.saveTaskPreset(title: "independent evidence", using: model) }
        try team.configurePlan(nil)
        try team.useTaskPreset(saved.id, using: model)
        #expect(team.loadedTaskPreset == saved)
        #expect(team.taskPlan == plan && team.draft == oldDraft && team.reference?.turnID == oldQuote?.turnID)
        #expect(team.reference?.excerpt == oldQuote?.excerpt && team.assignments.count == 1 && model.usage.snapshot().day.requests == usage && !model.isGenerating)
        #expect(throws: MiniChipIssue.self) { try team.send(using: model, useStructuredPlan: true) }
        let preview = try team.prepareInitialReview(using: model)
        #expect(preview.plan == plan && preview.reference?.turnID == oldQuote?.turnID)
        try team.send(using: model, useStructuredPlan: true, reviewedInitial: preview)
        try await f.finish()
        #expect(team.assignments.last?.turns.count == 2 && model.usage.snapshot().day.requests == usage + 2 && team.loadedTaskPreset == nil)
        let reopened = MiniChips(directory: f.directory.appendingPathComponent("team"))
        #expect(reopened.taskPresets == [saved])
        try reopened.removeTaskPreset(saved.id)
        #expect(reopened.taskPresets.isEmpty && reopened.assignments.count == 2)
        #expect(throws: MiniChipIssue.self) { try team.removeTaskPreset(saved.id) }
        #expect(team.taskPresets == [saved] && team.storageIssue != nil)
    }

    @Test func changedMemberRouteOrFallbackNeverLoadsStalePlanOrSends() async throws {
        let f = await WorkspaceModelFixture()
        defer { f.cleanup() }
        let model = f.model, team = model.miniChips
        let plan = MiniTaskPlan(contributors: team.members.map(\.id), synthesizer: nil)
        try team.configurePlan(plan)
        try team.saveTaskPreset(title: "Original", using: model)
        let saved = try #require(team.taskPresets.first)
        try team.configurePlan(nil)
        let original = team.members[1]
        var edited = original
        edited.instructions += "Changed focus"
        try team.save(edited)
        #expect(throws: MiniChipIssue.self) { try team.useTaskPreset(saved.id, using: model) }
        #expect(team.taskPlan == nil && team.taskPresets == [saved] && team.assignments.isEmpty)
        try team.save(original)
        let defaultModel = model.selectedModel
        model.selectedModel = defaultModel + "_unavailable"
        #expect(throws: MiniChipIssue.self) { try team.useTaskPreset(saved.id, using: model) }
        model.selectedModel = defaultModel
        let endpoint = try #require(model.endpoint)
        await model.applyEndpoint(LocalAPIEndpoint("http://localhost:1235/v1"), session: f.session)
        #expect(throws: MiniChipIssue.self) { try team.useTaskPreset(saved.id, using: model) }
        await model.applyEndpoint(endpoint, session: f.session)
        model.selectedModel = defaultModel
        try team.useTaskPreset(saved.id, using: model)
        #expect(team.taskPlan == plan && team.loadedTaskPreset == saved && team.assignments.isEmpty && !model.isGenerating)
        team.draft = "Next independent review"
        // Loading a saved preset pins its exact profile/route through the
        // separate initial approval. Later profile drift cannot become a
        // seemingly identical template call.
        try team.save(edited)
        #expect(throws: MiniChipIssue.self) { _ = try team.prepareInitialReview(using: model) }
        #expect(team.loadedTaskPreset == saved && team.assignments.isEmpty)
        try team.configurePlan(plan) // explicitly choose a fresh editable setup
        let fresh = try team.prepareInitialReview(using: model)
        #expect(team.loadedTaskPreset == nil && fresh.turns.last?.profile?.instructions == edited.instructions)
        #expect(team.assignments.isEmpty && !model.isGenerating)
    }
}
