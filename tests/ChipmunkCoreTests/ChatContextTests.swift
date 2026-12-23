import Foundation
import Testing
@testable import ChipmunkCore

/// Model-context rules: failed or interrupted attempts stay in the
/// transcript but never enter the model context, and a retry is a fresh
/// generation from the original prompt without duplicating the user message.
struct ChatContextTests {
    private func msg(
        _ position: Int, role: MessageRole, content: String, state: MessageState
    ) -> ChatMessage {
        ChatMessage(position: position, role: role, content: content, state: state)
    }

    /// Comparable projection: ChatMessage itself is not Equatable.
    private struct Projection: Equatable {
        var position: Int
        var role: MessageRole
        var content: String
        var state: MessageState
    }

    private func projected(_ messages: [ChatMessage]) -> [Projection] {
        messages.map {
            Projection(position: $0.position, role: $0.role, content: $0.content, state: $0.state)
        }
    }

    // MARK: - Retry context

    @Test func failedReplyRetriesFromOriginalPromptWithoutTheAttempt() throws {
        let history = [
            msg(1, role: .user, content: "What is 2+2?", state: .complete),
            msg(2, role: .assistant, content: "2 + 2 =", state: .failed),
        ]
        let context = try #require(ChatContext.retryMessages(for: history))
        #expect(projected(context) == projected([history[0]]))
    }

    @Test func interruptedReplyRetriesFromOriginalPromptWithoutTheAttempt() throws {
        let history = [
            msg(1, role: .user, content: "Tell me a story", state: .complete),
            msg(2, role: .assistant, content: "Once upon a", state: .interrupted),
        ]
        let context = try #require(ChatContext.retryMessages(for: history))
        #expect(projected(context) == projected([history[0]]))
    }

    @Test func earlierCompleteHistoryIsKept() throws {
        let history = [
            msg(1, role: .user, content: "Hi", state: .complete),
            msg(2, role: .assistant, content: "Hello!", state: .complete),
            msg(3, role: .user, content: "What is 2+2?", state: .complete),
            msg(4, role: .assistant, content: "2 + 2 =", state: .failed),
        ]
        let context = try #require(ChatContext.retryMessages(for: history))
        #expect(projected(context) == projected(Array(history[0...2])))
    }

    @Test func earlierFailedAttemptsStayOutOfContext() throws {
        // A previous turn also failed; only complete assistant
        // replies may appear in a retry's context.
        let history = [
            msg(1, role: .user, content: "First question", state: .complete),
            msg(2, role: .assistant, content: "partial", state: .interrupted),
            msg(3, role: .user, content: "Second question", state: .complete),
            msg(4, role: .assistant, content: "partial again", state: .failed),
        ]
        let context = try #require(ChatContext.retryMessages(for: history))
        #expect(projected(context) == projected([history[0], history[2]]))
    }

    @Test func repeatedFailedAttemptsUseTheLatestPromptOnly() throws {
        // Two attempts at the same prompt: the context ends at the
        // prompt and contains neither attempt.
        let history = [
            msg(1, role: .user, content: "Hi", state: .complete),
            msg(2, role: .assistant, content: "Hello!", state: .complete),
            msg(3, role: .user, content: "What is 2+2?", state: .complete),
            msg(4, role: .assistant, content: "2 + 2 =", state: .failed),
            msg(5, role: .assistant, content: "2 + 2", state: .interrupted),
        ]
        let context = try #require(ChatContext.retryMessages(for: history))
        #expect(projected(context) == projected(Array(history[0...2])))
    }

    @Test func completeLastReplyIsNotRetryable() {
        let history = [
            msg(1, role: .user, content: "Hi", state: .complete),
            msg(2, role: .assistant, content: "Hello!", state: .complete),
        ]
        #expect(ChatContext.retryMessages(for: history) == nil)
    }

    @Test func lastMessageBeingAUserMessageIsNotRetryable() {
        let history = [
            msg(1, role: .user, content: "Hi", state: .complete),
            msg(2, role: .assistant, content: "partial", state: .failed),
            msg(3, role: .user, content: "Actually, hi again", state: .complete),
        ]
        #expect(ChatContext.retryMessages(for: history) == nil)
    }

    @Test func failedAssistantWithoutPrecedingUserIsNotRetryable() {
        let history = [
            msg(1, role: .assistant, content: "partial", state: .failed),
        ]
        #expect(ChatContext.retryMessages(for: history) == nil)
    }

    @Test func emptyHistoryIsNotRetryable() {
        #expect(ChatContext.retryMessages(for: []) == nil)
    }

    // MARK: - Ordinary send context

    @Test func sendContextExcludesFailedAndInterruptedAttempts() throws {
        // A failed attempt, an ordinary follow-up, an interrupted attempt,
        // then a new prompt: the discarded assistant output stays out of
        // the model context while every user message remains.
        let history = [
            msg(1, role: .user, content: "First", state: .complete),
            msg(2, role: .assistant, content: "failed partial", state: .failed),
            msg(3, role: .user, content: "Second", state: .complete),
            msg(4, role: .assistant, content: "interrupted partial", state: .interrupted),
            msg(5, role: .user, content: "Third", state: .complete),
        ]
        let context = ChatContext.messages(for: history)
        #expect(projected(context) == projected([history[0], history[2], history[4]]))
    }

    @Test func sendContextKeepsCompleteReplies() throws {
        let history = [
            msg(1, role: .user, content: "Hi", state: .complete),
            msg(2, role: .assistant, content: "Hello!", state: .complete),
            msg(3, role: .user, content: "How are you?", state: .complete),
        ]
        let context = ChatContext.messages(for: history)
        #expect(projected(context) == projected(Array(history[0...2])))
    }

    @Test func sendContextAfterSuccessfulRetryIncludesOnlyTheCompleteReply() throws {
        // Failed attempt + successful retry + next prompt: the failed
        // attempt stays visible in the transcript but is not sent, and
        // the successful retry is kept in the model context.
        let history = [
            msg(1, role: .user, content: "What is 2+2?", state: .complete),
            msg(2, role: .assistant, content: "2 + 2 =", state: .failed),
            msg(3, role: .assistant, content: "4", state: .complete),
            msg(4, role: .user, content: "And times 3?", state: .complete),
        ]
        let context = ChatContext.messages(for: history)
        #expect(projected(context) == projected([history[0], history[2], history[3]]))
    }

    @Test func sendContextExcludesOtherNonCompleteAssistantStates() throws {
        let history = [
            msg(1, role: .user, content: "Hi", state: .complete),
            msg(2, role: .assistant, content: "canceled partial", state: .canceled),
            msg(3, role: .assistant, content: "streaming partial", state: .streaming),
            msg(4, role: .assistant, content: "final", state: .complete),
        ]
        let context = ChatContext.messages(for: history)
        #expect(projected(context) == projected([history[0], history[3]]))
    }
}
