import Foundation
import ChipmunkCore

/// Reuse the configured loopback client and the same completion rules as chat.
/// Never expose a server's raw error body in a team transcript or review.
enum WorkspaceReply {
    @discardableResult
    static func stream(
        client: OMLXClient, model: String, instructions: String, messages: [ChatMessage],
        reasoningEffort: String? = nil, generation: LocalGenerationContract = .plainText,
        receive: @escaping @MainActor @Sendable (String) -> Void
    ) async throws -> String {
        try Task.checkCancellation()
        let result = try await client.streamChat(
            model: model, messages: messages, systemPrompt: instructions, reasoningEffort: reasoningEffort, generation: generation
        ) { delta in
            guard !Task.isCancelled else { return }
            await receive(delta)
        }
        try Task.checkCancellation()
        if let stop = result.localStop { throw stop }
        guard result.disposition == .complete else {
            throw ModelServerError.incomplete(partialText: result.fullText, malformed: result.malformed)
        }
        return result.fullText
    }

    static func problem(_ error: Error) -> String {
        if error is CancellationError || Task.isCancelled { return "Stopped" }
        if let issue = error as? ModelUsagePolicyError { return issue.localizedDescription }
        if let issue = error as? AppleOnDevice.Issue { return issue.localizedDescription }
        if let stop = error as? LocalInferenceStop { return stop.localizedDescription }
        switch error {
        case ModelServerError.incomplete: return "The model returned an empty or incomplete reply."
        case ModelServerError.httpStatus(let code, _): return "Local API error \(code). Check the model and API settings."
        default: return "Couldn’t reach the local model. Check the connection and try again."
        }
    }
}
