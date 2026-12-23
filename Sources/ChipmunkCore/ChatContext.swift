import Foundation

/// Builds the messages sent to the model from a stored transcript.
///
/// Failed, interrupted, or otherwise non-complete assistant attempts stay
/// visible in the transcript, but they are never sent back to the model as
/// context for a later generation.
public enum ChatContext {
    /// Model context for an ordinary send: every user message and only
    /// assistant replies that completed. Failed or interrupted attempts are
    /// left out, so an ordinary send after a failed attempt or a successful
    /// retry does not feed discarded partial output back to the model.
    public static func messages(for sessionMessages: [ChatMessage]) -> [ChatMessage] {
        sessionMessages.filter { message in
            message.role == .user || message.state == .complete
        }
    }

    /// Returns the model context for retrying the latest failed or
    /// interrupted assistant reply, or `nil` when the last message is not a
    /// retryable failed/interrupted assistant reply or has no preceding user
    /// prompt.
    ///
    /// A retry is a fresh generation from the original prompt: the context
    /// ends at the user message that prompted the failed attempt, and no
    /// assistant message whose state is not `.complete` is included. The
    /// failed or partial attempt remains in the transcript (and is displayed
    /// as-is), the original user message is never duplicated, and any other
    /// discarded attempt is kept out of the retry's context.
    public static func retryMessages(for sessionMessages: [ChatMessage]) -> [ChatMessage]? {
        guard let last = sessionMessages.last,
              last.role == .assistant,
              last.state == .failed || last.state == .interrupted
        else { return nil }
        // The prompt for the failed attempt: the nearest preceding user
        // message. Everything after it (including any other attempts at the
        // same prompt) is excluded from the context.
        guard let promptIndex = sessionMessages.indices.reversed()
            .first(where: { sessionMessages[$0].role == .user })
        else { return nil }
        return messages(for: Array(sessionMessages[...promptIndex]))
    }
}
