import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

@MainActor
struct MiniInitialReviewTests {
    @Test func independentInitialApprovalBindsExactDraftPlanProfilesRouteAndRequestIDWithoutImplicitSend() async throws {
        let f = await WorkspaceModelFixture()
        defer { f.cleanup() }
        let model = f.model, team = model.miniChips
        let scout = team.members[0], sage = team.members[1]
        let plan = MiniTaskPlan(contributors: [scout.id, sage.id], synthesizer: nil)
        try team.configurePlan(plan)
        team.draft = "Review the exact independent task"
        let initialUsage = model.usage.snapshot().day.requests
        let approved = try team.prepareInitialReview(using: model)
        #expect(approved.routeDigest == MiniTaskPlan.routeDigest(try #require(model.endpoint).url.absoluteString))
        #expect(approved.plan == plan && approved.turns.map(\.memberID) == plan.orderedIDs)
        #expect(approved.prompt == team.draft && team.taskPlan == plan && team.assignments.isEmpty)
        #expect(model.usage.snapshot().day.requests == initialUsage && !model.isGenerating)
        #expect(throws: MiniChipIssue.self) { try team.send(using: model, useStructuredPlan: true) }
        #expect(throws: MiniChipIssue.self) { try team.send(using: model, requestID: UUID(), useStructuredPlan: true, reviewedInitial: approved) }
        team.draft += " changed"
        #expect(throws: MiniChipIssue.self) { try team.send(using: model, useStructuredPlan: true, reviewedInitial: approved) }
        team.draft = approved.prompt
        var edited = sage; edited.instructions += " New instruction."
        try team.save(edited)
        #expect(throws: MiniChipIssue.self) { try team.send(using: model, useStructuredPlan: true, reviewedInitial: approved) }
        try team.save(sage)
        let defaultModel = model.selectedModel
        model.selectedModel = defaultModel == "first" ? "second" : "first"
        #expect(throws: MiniChipIssue.self) { try team.send(using: model, useStructuredPlan: true, reviewedInitial: approved) }
        model.selectedModel = defaultModel
        try team.configurePlan(.init(contributors: [sage.id, scout.id], synthesizer: nil))
        #expect(throws: MiniChipIssue.self) { try team.send(using: model, useStructuredPlan: true, reviewedInitial: approved) }
        try team.configurePlan(plan)
        let endpoint = try #require(model.endpoint)
        await model.applyEndpoint(LocalAPIEndpoint("http://localhost:1235/v1"), session: f.session)
        #expect(throws: MiniChipIssue.self) { try team.send(using: model, useStructuredPlan: true, reviewedInitial: approved) }
        await model.applyEndpoint(endpoint, session: f.session)
        model.selectedModel = defaultModel
        let sameRoute = try team.prepareInitialReview(using: model)
        await model.applyEndpoint(endpoint, apiKey: "", session: f.session)
        #expect(model.endpoint == endpoint && model.selectedModel == defaultModel)
        #expect(model.reviewedLocalClientID != sameRoute.clientID)
        #expect(throws: MiniChipIssue.self) { try team.send(using: model, useStructuredPlan: true, reviewedInitial: sameRoute) }
        let expired = try team.prepareInitialReview(using: model, now: Date().addingTimeInterval(-400))
        #expect(throws: MiniChipIssue.self) { try team.send(using: model, useStructuredPlan: true, reviewedInitial: expired) }
        #expect(model.usage.snapshot().day.requests == initialUsage && team.assignments.isEmpty && !model.isGenerating)
        let fresh = try team.prepareInitialReview(using: model)
        try team.send(using: model, useStructuredPlan: true, reviewedInitial: fresh)
        try await f.finish()
        let result = try #require(team.assignments.last)
        #expect(result.id == fresh.requestID && result.plan == plan && result.turns.map(\.memberID) == plan.orderedIDs)
        #expect(result.turns.allSatisfy { $0.state == .complete } && model.usage.snapshot().day.requests == initialUsage + 2)
        team.draft = "A new draft is not another approval"
        #expect(throws: MiniChipIssue.self) { try team.send(using: model, useStructuredPlan: true, reviewedInitial: fresh) }
        #expect(team.assignments.last?.id == result.id && model.usage.snapshot().day.requests == initialUsage + 2)
        #expect(team.draft == "A new draft is not another approval")
    }

    @Test func changedOwnerQuoteOrRoomInvalidatesInitialApprovalAndNoOrdinaryFallbackOccurs() async throws {
        let f = await WorkspaceModelFixture()
        defer { f.cleanup() }
        let model = f.model, team = model.miniChips
        team.draft = "@Scout first task"
        try team.send(using: model)
        try await f.finish()
        let prior = try #require(team.assignments.last?.turns.first)
        team.followUp(on: prior.id, with: team.members[1])
        let plan = MiniTaskPlan(contributors: team.members.map(\.id), synthesizer: nil)
        try team.configurePlan(plan)
        let approved = try team.prepareInitialReview(using: model)
        #expect(approved.reference?.turnID == prior.id && approved.reference?.excerpt == team.reference?.excerpt)
        let started = model.usage.snapshot().day.requests
        team.clearReference()
        #expect(throws: MiniChipIssue.self) { try team.send(using: model, useStructuredPlan: true, reviewedInitial: approved) }
        team.select(team.members[0].id)
        team.draft = "Private draft"
        #expect(throws: MiniChipIssue.self) { try team.send(using: model, useStructuredPlan: true, reviewedInitial: approved) }
        #expect(team.assignments.isEmpty && team.draft == "Private draft" && model.usage.snapshot().day.requests == started)
        team.select(MiniChipArchive.teamID)
        try team.configurePlan(nil)
        #expect(throws: MiniChipIssue.self) { try team.send(using: model, useStructuredPlan: true, reviewedInitial: approved) }
        #expect(team.assignments.count == 1 && model.usage.snapshot().day.requests == started && !model.isGenerating)
    }

    @Test func sameURLReplacedClientRefusesPreviouslyReviewedRetryButAllowsFreshPreview() async throws {
        let f = await WorkspaceModelFixture()
        defer { f.cleanup() }
        let model = f.model, team = model.miniChips
        let endpoint = try #require(model.endpoint)
        try team.configurePlan(.init(contributors: team.members.map(\.id), synthesizer: nil))
        team.draft = "break-stream"
        let initial = try team.prepareInitialReview(using: model)
        try team.send(using: model, useStructuredPlan: true, reviewedInitial: initial)
        try await f.finish()
        let task = try #require(team.assignments.last)
        #expect(task.canRetry)
        let reviewed = try team.prepareRetry(using: model)
        let calls = model.usage.snapshot().day.requests
        await model.applyEndpoint(endpoint, apiKey: "", session: f.session)
        #expect(model.endpoint == endpoint && model.reviewedLocalClientID != reviewed.clientID)
        #expect(throws: MiniChipIssue.self) { try team.send(using: model, retry: true, useStructuredPlan: true, reviewedRetry: reviewed) }
        #expect(model.usage.snapshot().day.requests == calls && team.assignments.last?.id == task.id && team.assignments.last?.attempt == task.attempt)
        let fresh = try team.prepareRetry(using: model)
        #expect(fresh.clientID == model.reviewedLocalClientID && fresh.clientID != reviewed.clientID && fresh.routeDigest == reviewed.routeDigest)
        #expect(fresh.pending.map(\.memberID) == reviewed.pending.map(\.memberID) && !model.isGenerating)
    }

}
