import Foundation
import Combine
import ChipmunkCore

/// One app-lifetime conversation. It never opens a regular session or writes
/// messages to Recents. Only the Local API connection is shared with chat.
@MainActor
final class ChipConversation: ObservableObject {
    static let instructions = """
        You are Chip, Chipmunk's local chat companion. Talk naturally, like a friendly text conversation.
        Keep replies short unless more detail is useful. You can only read this conversation and reply.
        You cannot use tools, see files or other chats, or do work in the background.
        """

    @Published var draft = ""
    @Published var modelID = ""
    @Published private(set) var messages: [ChatMessage] = []
    @Published private(set) var problem: String?

    var hasDraft: Bool { !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    func clear() {
        messages = []
        draft = ""
        problem = nil
    }

    /// Create the outgoing bubble and reserve one incoming bubble before
    /// starting the request. A retry uses the existing outgoing message.
    func begin(retry: Bool) -> [ChatMessage]? {
        let context: [ChatMessage]
        if retry {
            guard let previous = ChatContext.retryMessages(for: messages) else { return nil }
            context = previous
        } else {
            let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            messages.append(ChatMessage(position: messages.count + 1, role: .user, content: text, state: .complete))
            draft = ""
            context = ChatContext.messages(for: messages)
        }
        problem = nil
        messages.append(ChatMessage(position: messages.count + 1, role: .assistant, content: "", state: .streaming))
        return context
    }

    func receive(_ delta: String) {
        guard !Task.isCancelled, messages.last?.state == .streaming else { return }
        messages[messages.count - 1].content += delta
    }

    func finish(_ state: MessageState, problem: String? = nil) {
        guard messages.last?.state == .streaming else { return }
        messages[messages.count - 1].state = state
        self.problem = problem
    }
}
