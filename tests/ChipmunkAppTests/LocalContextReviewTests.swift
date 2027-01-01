import ChipmunkCore
import Foundation
import Testing
@testable import ChipmunkApp

@MainActor
struct LocalContextReviewTests {
    private func plan(_ model: ChatViewModel, include: Set<UUID>) throws -> LocalContextPlan {
        try LocalContextPlan(session: model.current, endpoint: model.endpoint, clientID: try #require(model.reviewedLocalClientID), model: model.selectedModel,
                             instructions: model.replyStyle.instructions, effort: model.selectedEffort,
                             draft: model.draftPrompt, selectedGroups: include, advertisedContext: model.selectedModelInfo?.maxModelLen)
    }

    @Test func sameURLClientReplacementConsumesOldReviewWithoutDispatch() async throws {
        let fixture = await WorkspaceModelFixture()
        defer { fixture.cleanup() }
        let model=fixture.model
        model.draftPrompt="Reviewed before connection replacement"
        let old = try plan(model,include:[])
        let endpoint = try #require(model.endpoint)
        await model.applyEndpoint(endpoint,apiKey:"",session:fixture.session)
        #expect(model.canUseEndpoint && model.endpoint==endpoint)
        #expect(model.reviewedLocalClientID != old.clientID)
        #expect(throws:LocalContextPlan.Issue.stale){try model.confirmLocalContext(old)}
        #expect(throws:LocalContextPlan.Issue.expired){try model.confirmLocalContext(old)}
        #expect(model.current==nil && model.usage.snapshot().day.requests==0)
        let fresh=try plan(model,include:[])
        try model.confirmLocalContext(fresh)
        try await fixture.finish()
        #expect(model.current?.messages.count==2 && model.usage.snapshot().day.completed==1)
    }

    @Test func reviewLifetimeCannotBeExtendedByClockRollback() throws {
        let date=Date(),monotonic=ContinuousClock.now
        let plan=try LocalContextPlan(session:nil,endpoint:.onDevice,clientID:UUID(),model:"apple",
            instructions:nil,effort:nil,draft:"fixture",selectedGroups:[],at:date,monotonicStart:monotonic)
        #expect(plan.isUnexpired(now:date.addingTimeInterval(1),monotonic:monotonic.advanced(by:.seconds(299))))
        #expect(!plan.isUnexpired(now:date.addingTimeInterval(-1),monotonic:monotonic))
        #expect(!plan.isUnexpired(now:date.addingTimeInterval(1),monotonic:monotonic.advanced(by:.seconds(300))))
    }

    @Test func wholeGroupsExcludeFailedAttemptsAndMeasureExactBytes() throws {
        let first = ChatMessage(position: 1, role: .user, content: "Old secret", state: .complete)
        let failed = ChatMessage(position: 2, role: .assistant, content: "Discarded partial", state: .failed)
        let second = ChatMessage(position: 3, role: .user, content: "한글", state: .complete)
        let reply = ChatMessage(position: 4, role: .assistant, content: "é", state: .complete)
        let session = Session(nextEvent: 5, messages: [first, failed, second, reply])
        let groups = LocalContextGroup.groups(in: session.messages)
        #expect(groups.count == 2 && groups[0].messages.count == 1)
        #expect(groups[1].messages.map(\.id) == [second.id, reply.id])
        let proposal = try LocalContextPlan(session: session, endpoint: .onDevice, clientID: UUID(), model: "apple", instructions: "a",
                                            effort: nil, draft: " b ", selectedGroups: [second.id], advertisedContext: 3)
        #expect(proposal.budget.textBytes == 10 && proposal.budget.roughTokens == 3)
        #expect(proposal.budget.omittedMessages == 1 && proposal.budget.nearAdvertisedWindow)
        #expect(proposal.matchesBeforeAppend(session) && proposal.matchesDraft("b"))
        #expect(!proposal.matchesDraft("changed"))
        var edited = session
        edited.messages[0].content = "Changed excluded message"
        #expect(!proposal.matchesBeforeAppend(edited))
        var appended = session
        appended.messages.append(ChatMessage(id: proposal.id, position: 5, role: .user,
                                             content: "b", state: .complete, reviewedContext: true, reviewedLocalContext: proposal.metadata))
        appended.nextEvent = 6
        #expect(proposal.context(afterAppend: appended, expectedUserID: proposal.id)?.map(\.id) ==
                [second.id, reply.id, proposal.id])
        appended.messages[4].reviewedContext = nil
        #expect(proposal.context(afterAppend: appended) == nil)
        #expect(throws: LocalContextPlan.Issue.selection) {
            try LocalContextPlan(session: session, endpoint: .onDevice, clientID: UUID(), model: "apple", instructions: nil,
                                 effort: nil, draft: "x", selectedGroups: [reply.id])
        }
    }

    @Test func actualLocalRequestSeesOnlySelectedTurnsAndKeepsOriginalTranscript() async throws {
        let fixture = await WorkspaceModelFixture()
        defer { fixture.cleanup() }
        let model = fixture.model
        model.draftPrompt = "private-plan"
        model.sendDraft()
        try await fixture.finish()
        model.draftPrompt = "regular-task"
        model.sendDraft()
        try await fixture.finish()
        let history = try #require(model.current)
        let keep = try #require(LocalContextGroup.groups(in: history.messages).last)
        model.draftPrompt = "Now respond only with this selected context"
        let proposal = try plan(model, include: [keep.id])
        try model.confirmLocalContext(proposal)
        try await fixture.finish()
        let returned = try #require(model.current)
        #expect(returned.messages.last?.content == "first saw-chat")
        #expect(returned.messages.last?.receipt?.reviewedContext == true)
        #expect(returned.messages.dropLast().last?.reviewedContext == true)
        #expect(LocalContextPlan.sameMessages(history.messages, Array(returned.messages.prefix(history.messages.count))))
        #expect(returned.messages.count == history.messages.count + 2)
        #expect(throws: LocalContextPlan.Issue.expired) { try model.confirmLocalContext(proposal) }
        model.draftPrompt = "Ordinary full context"
        model.sendDraft()
        try await fixture.finish()
        #expect(model.current?.messages.last?.content == "first saw-private saw-chat")
        #expect(model.current?.messages.last?.receipt?.reviewedContext == nil)
    }

    @Test func changedDraftModelOrPersistedSourceRejectsWithoutSending() async throws {
        let fixture = await WorkspaceModelFixture()
        defer { fixture.cleanup() }
        let model = fixture.model
        model.draftPrompt = "Earlier"
        model.sendDraft()
        try await fixture.finish()
        let session = try #require(model.current)
        model.draftPrompt = "Reviewed draft"
        let proposal = try plan(model, include: [])
        model.draftPrompt = "Different draft"
        #expect(throws: LocalContextPlan.Issue.stale) { try model.confirmLocalContext(proposal) }
        model.draftPrompt = "Reviewed draft"
        let styleProposal = try plan(model, include: [])
        model.replyStyle = .concise
        #expect(throws: LocalContextPlan.Issue.expired) { try model.confirmLocalContext(proposal) }
        #expect(throws: LocalContextPlan.Issue.stale) { try model.confirmLocalContext(styleProposal) }
        model.replyStyle = .balanced
        let exact = try plan(model, include: [])
        let otherWriter = SessionStore(directory: fixture.directory.appendingPathComponent("sessions"))
        _ = try await otherWriter.appendUserMessage(to: session, content: "Competing stored edit")
        // The displayed session remains unchanged, but the disk snapshot
        // does not match. No reviewed prompt or generated reply may append.
        try model.confirmLocalContext(exact)
        try await fixture.finish()
        let stored = try await otherWriter.load(id: session.id)
        #expect(stored.messages.last?.content == "Competing stored edit")
        #expect(stored.messages.count == session.messages.count + 1)
        #expect(model.draftPrompt == "Reviewed draft")
        #expect(model.errorNotice?.title == "Reviewed context changed")
    }

    @Test func reviewedFailureAndCrashRecoveryMarkerNeverAutoRetryFullHistory() async throws {
        let fixture = await WorkspaceModelFixture()
        defer { fixture.cleanup() }
        let model = fixture.model
        model.draftPrompt = "break-stream"
        // This also tests a reviewed send from a new, empty conversation.
        let proposal = try plan(model, include: [])
        try model.confirmLocalContext(proposal)
        try await fixture.finish()
        let session = try #require(model.current)
        #expect(session.messages.first?.reviewedContext == true)
        #expect(session.messages.last?.state != .complete)
        #expect(session.messages.last?.receipt?.reviewedContext == true)
        #expect(!model.canRetryLastReply)
        model.retryLastReply()
        #expect(!model.isGenerating)
        let store = SessionStore(directory: fixture.directory.appendingPathComponent("sessions"))
        var loaded = try await store.load(id: session.id)
        #expect(loaded.messages.first?.reviewedContext == true)
        #expect(loaded.messages.last?.receipt?.reviewedContext == true)
        // A recovered streaming reply may have no inference receipt at all.
        loaded.messages[loaded.messages.count - 1].receipt = nil
        #expect(LocalContextPlan.blocksUnreviewedRetry(loaded.messages))
    }
}
