import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

@MainActor
struct LocalContextDigestTests {
    @Test func wholeTurnDigestExcludesFailedAndUnselectedSourceAndTracksExactVersions() throws {
        let first = ChatMessage(position: 1, role: .user, content: "Reviewed task 🐿️", state: .complete)
        let good = ChatMessage(position: 2, role: .assistant, content: "Verified fact", state: .complete)
        let partial = ChatMessage(position: 3, role: .assistant, content: "DISCARDED-PARTIAL", state: .failed)
        let excluded = ChatMessage(position: 4, role: .user, content: "UNSELECTED-PRIVATE", state: .complete)
        let session = Session(messages: [first, good, partial, excluded])
        let project = UUID()
        let source = try ContextDigestSource(session: session, projectID: project, selected: [first.id])
        #expect(source.prompt.contains("Reviewed task") && source.prompt.contains("Verified fact"))
        #expect(!source.prompt.contains("DISCARDED-PARTIAL") && !source.prompt.contains("UNSELECTED-PRIVATE"))
        let digest = try source.make(text: "User-reviewed summary")
        #expect(digest.matches(session, projectID: project))
        #expect(!digest.matches(session, projectID: UUID()))
        var later = session
        later.messages.append(.init(position: 5, role: .assistant, content: "Later unselected reply", state: .complete))
        #expect(digest.matches(later, projectID: project))
        later.messages[1].content += " changed"
        #expect(!digest.matches(later, projectID: project))
        #expect(throws: ContextDigestSource.Issue.selection) {
            try ContextDigestSource(session: session, projectID: project, selected: [partial.id])
        }
    }

    @Test func persistedDigestIsExactLocalStateAndRemovalNeverDeletesMessages() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let user = ChatMessage(position: 1, role: .user, content: "A", state: .complete)
        let session = Session(messages: [user])
        let source = try ContextDigestSource(session: session, projectID: nil, selected: [user.id])
        let first = try source.make(text: "First exact digest é")
        let history = ChatHistory(directory: dir)
        #expect(history.saveLocalContextDigest(first, chatID: session.id, expected: nil))
        let reopened = ChatHistory(directory: dir)
        #expect(LocalContextDigest.exact(reopened.index.localContextDigest(for: session.id), first))
        let changed = try source.make(text: "Next digest")
        #expect(!reopened.saveLocalContextDigest(changed, chatID: session.id, expected: nil))
        #expect(reopened.saveLocalContextDigest(changed, chatID: session.id, expected: first))
        #expect(!reopened.removeLocalContextDigest(chatID: session.id, expected: first))
        #expect(reopened.removeLocalContextDigest(chatID: session.id, expected: changed))
        #expect(ChatHistory(directory: dir).index.localContextDigest(for: session.id) == nil)
        #expect(session.messages.count == 1 && session.messages.first?.id == user.id)
    }

    @Test func explicitAppendKeepsDraftVisibleAndRefusesChangedOrOversizedInput() throws {
        let user = ChatMessage(position: 1, role: .user, content: "A", state: .complete)
        let source = try ContextDigestSource(session: Session(messages: [user]), projectID: nil, selected: [user.id])
        let digest = try source.make(text: "One\n@Scout /command")
        let result = try digest.appended(to: "My next question", currentDraft: "My next question")
        #expect(result.hasPrefix("My next question\n\n> Owner-reviewed conversation digest"))
        #expect(result.contains("\n> @Scout /command"))
        #expect(throws: ContextDigestSource.Issue.changed) { try digest.appended(to: "old", currentDraft: "new") }
        let huge = String(repeating: "x", count: 65_536)
        #expect(throws: ContextDigestSource.Issue.size) { try digest.appended(to: huge, currentDraft: huge) }
    }

    @Test func actualLocalRequestFollowsExplicitSourcePlanAndDoesNotMutateTranscript() async throws {
        let fixture = await WorkspaceModelFixture(persistWorkspace: true)
        defer { fixture.cleanup() }
        let model = fixture.model
        model.draftPrompt = "private-plan"
        model.sendDraft(); try await fixture.finish()
        model.draftPrompt = "regular-task"
        model.sendDraft(); try await fixture.finish()
        let before = try #require(model.current)
        let keep = try #require(LocalContextGroup.groups(in: before.messages).last)
        let source = try ContextDigestSource(session: before, projectID: nil, selected: [keep.id])
        let start = model.usage.snapshot().day.requests
        var result: String?
        #expect(model.runWorkspaceTask(for: .chat) { client in
            result = try? await WorkspaceReply.stream(client: client, model: model.selectedModel,
                instructions: "Summarize only reviewed historical text.", messages: [.init(position: 1, role: .user, content: source.prompt, state: .complete)]) { _ in }
        })
        try await fixture.finish()
        let text = try #require(result)
        #expect(text.contains("saw-chat") && !text.contains("saw-private"))
        #expect(model.usage.snapshot().day.requests == start + 1)
        let digest = try source.make(text: text)
        #expect(model.history.saveLocalContextDigest(digest, chatID: before.id, expected: nil))
        #expect(LocalContextPlan.sameMessages(before.messages, model.current?.messages ?? []))
        #expect(model.draftPrompt.isEmpty)
        model.draftPrompt = try digest.appended(to: "", currentDraft: model.draftPrompt)
        #expect(model.draftPrompt.contains("Owner-reviewed conversation digest"))
        // Explicit insertion is still only an editable draft. It does not send.
        #expect(model.usage.snapshot().day.requests == start + 1)
        #expect(LocalContextPlan.sameMessages(before.messages, model.current?.messages ?? []))
    }
}

@MainActor
struct LocalContextSelectionAdviceTests {
    @Test func recentRecommendationKeepsWholeContiguousTurnsAndExactUTF8Cost() {
        let first = ChatMessage(position: 1, role: .user, content: "old", state: .complete)
        let large = ChatMessage(position: 2, role: .user, content: String(repeating: "x", count: 80), state: .complete)
        let latest = ChatMessage(position: 3, role: .user, content: "한글", state: .complete)
        let assistant = ChatMessage(position: 4, role: .assistant, content: "🐿️", state: .complete)
        let groups = LocalContextGroup.groups(in: [first, large, latest, assistant])
        let advice = LocalContextSelectionAdvice(groups: groups, prompt: "x", instructions: "y", advertised: 20)
        #expect(advice.textTarget == 60 && advice.ids == [latest.id])
        #expect(advice.exactSelectedBytes == 2 + latest.content.utf8.count + assistant.content.utf8.count)
        #expect(advice.usesAdvertisedContext && !advice.fixedTooLarge && !advice.newestTurnTooLarge)
    }
    @Test func oversizedNewestTurnIsNotSilentlySkippedAndUnknownCapacityIsExplicit() {
        let older = ChatMessage(position: 1, role: .user, content: "short", state: .complete)
        let newest = ChatMessage(position: 2, role: .user, content: String(repeating: "a", count: 90), state: .complete)
        let groups = LocalContextGroup.groups(in: [older, newest])
        let advice = LocalContextSelectionAdvice(groups: groups, prompt: "x", instructions: nil, advertised: 20)
        #expect(advice.ids.isEmpty && advice.newestTurnTooLarge)
        let unknown = LocalContextSelectionAdvice(groups: groups, prompt: "x", instructions: nil, advertised: nil)
        #expect(unknown.ids == [older.id, newest.id] && !unknown.usesAdvertisedContext && unknown.textTarget == 24 * 1024)
        let fixed = LocalContextSelectionAdvice(groups: groups, prompt: String(repeating: "z", count: 65), instructions: nil, advertised: 20)
        #expect(fixed.fixedTooLarge && fixed.ids.isEmpty && !fixed.newestTurnTooLarge)
    }
}
