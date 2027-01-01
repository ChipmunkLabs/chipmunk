import ChipmunkCore
import Foundation
import Testing
@testable import ChipmunkApp

@MainActor
struct ReviewedLocalRetryTests {
    @Test func reviewedRetryReusesExactSubsetWithoutDuplicatePromptOrNewDraft() async throws {
        let fixture = await WorkspaceModelFixture()
        defer { fixture.cleanup() }
        let model = fixture.model
        model.draftPrompt = "private-plan"
        model.sendDraft()
        try await fixture.finish()
        model.draftPrompt = "regular-task"
        model.sendDraft()
        try await fixture.finish()
        let original = try #require(model.current)
        let selected = try #require(LocalContextGroup.groups(in: original.messages).last)
        model.draftPrompt = "break-stream"
        let plan = try LocalContextPlan(session: original, endpoint: model.endpoint, clientID: try #require(model.reviewedLocalClientID), model: model.selectedModel,
                                        instructions: model.replyStyle.instructions, effort: model.selectedEffort,
                                        draft: model.draftPrompt, selectedGroups: [selected.id])
        try model.confirmLocalContext(plan)
        try await fixture.finish()
        let failed = try #require(model.current)
        #expect(failed.messages.last?.state == .interrupted)
        #expect(failed.messages.dropLast().last?.reviewedLocalContext == plan.metadata)
        #expect(!model.canRetryLastReply && model.canReviewLocalRetry)
        let store = SessionStore(directory: fixture.directory.appendingPathComponent("sessions"))
        let persisted = try await store.load(id: failed.id)
        #expect(persisted.messages.dropLast().last?.reviewedLocalContext == plan.metadata)
        // A changed model is newly reviewed, never substituted automatically.
        // The prior selected messages and original prompt still must match.
        model.selectedModel = "second"
        model.draftPrompt = "My unsent draft"
        let retry = try LocalContextRetryPlan(session: persisted, endpoint: model.endpoint, clientID: try #require(model.reviewedLocalClientID), model: model.selectedModel,
                                              instructions: model.replyStyle.instructions, effort: model.selectedEffort)
        #expect(retry.selected.map(\.id) == selected.messages.map(\.id))
        model.selectedModel = "first"
        #expect(throws: LocalContextPlan.Issue.stale) { try model.confirmLocalRetry(retry) }
        model.selectedModel = "second"
        #expect(throws:LocalContextPlan.Issue.expired){try model.confirmLocalRetry(retry)}
        let freshRetry=try LocalContextRetryPlan(session:persisted,endpoint:model.endpoint,clientID:try #require(model.reviewedLocalClientID),
            model:model.selectedModel,instructions:model.replyStyle.instructions,effort:model.selectedEffort)
        try model.confirmLocalRetry(freshRetry)
        try await fixture.finish()
        let result = try #require(model.current)
        #expect(result.messages.last?.content == "second saw-chat")
        #expect(result.messages.last?.state == .complete && result.messages.last?.receipt?.reviewedContext == true)
        #expect(result.messages.count == failed.messages.count + 1)
        #expect(LocalContextPlan.sameMessages(failed.messages, Array(result.messages.dropLast())))
        #expect(model.draftPrompt == "My unsent draft")
        #expect(!model.canReviewLocalRetry)
        #expect(throws: LocalContextPlan.Issue.expired) { try model.confirmLocalRetry(freshRetry) }
    }

    @Test func staleStoredSelectionAndCloudImageReviewCannotAuthorizeLocalRetry() throws {
        let before = ChatMessage(position: 1, role: .user, content: "Selected", state: .complete)
        let omitted = ChatMessage(position: 2, role: .user, content: "Omitted", state: .complete)
        let session = Session(nextEvent: 3, messages: [before, omitted])
        let original = try LocalContextPlan(session: session, endpoint: .onDevice, clientID: UUID(), model: "apple", instructions: nil,
                                           effort: nil, draft: "Retry target", selectedGroups: [before.id])
        let user = ChatMessage(id: original.id, position: 3, role: .user, content: "Retry target", state: .complete,
                               reviewedContext: true, reviewedLocalContext: original.metadata)
        let partial = ChatMessage(position: 4, role: .assistant, content: "Partial", state: .interrupted)
        var failed = session
        failed.messages += [user, partial]; failed.nextEvent = 5
        let retry = try LocalContextRetryPlan(session: failed, endpoint: .onDevice, clientID: UUID(), model: "apple", instructions: nil, effort: nil)
        #expect(retry.context.map(\.id) == [before.id, user.id])
        var changedExcluded = failed
        changedExcluded.messages[1].content = "Changed omitted"
        #expect(!retry.matchesBeforeRetry(changedExcluded))
        var changedSelected = failed
        changedSelected.messages[0].content = "Changed selected"
        #expect(throws: LocalContextPlan.Issue.selection) {
            _ = try LocalContextRetryPlan(session: changedSelected, endpoint: .onDevice, clientID: UUID(), model: "apple", instructions: nil, effort: nil)
        }
        var copied = failed
        copied.messages[0].id = UUID() // branch identities are not the original approval
        #expect(throws: LocalContextPlan.Issue.selection) {
            _ = try LocalContextRetryPlan(session: copied, endpoint: .onDevice, clientID: UUID(), model: "apple", instructions: nil, effort: nil)
        }
        var cloud = failed
        cloud.messages[2].reviewedLocalContext = nil
        cloud.messages[2].reviewedImageCount = 1
        #expect(LocalContextRetryPlan.originalReviewedUser(in: cloud) == nil)
        #expect(LocalContextPlan.blocksUnreviewedRetry(cloud.messages))
    }
}
