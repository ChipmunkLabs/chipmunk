import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// The system model never uses a network transport or a provider credential.
/// Build a fresh transcript on each request so edits, retries and restored
/// sessions use exactly the same turn selection as the local HTTP client.
public enum AppleOnDevice {
    public static let modelID = "Apple · On Device"

    public enum Issue: String, LocalizedError, Sendable {
        case unavailable = "The system model needs macOS 26 or later, Apple Intelligence and downloaded language assets."
        case tooLong = "This reviewed input is too long for the on-device model with room for a reply. Review fewer turns, shorten the prompt or digest, or explicitly choose a larger local model."
        case declined = "The on-device model declined the request."
        case language = "The on-device model doesn’t support this language."
        case busy = "The on-device model is busy. Wait a moment and try again."
        case interrupted = "The on-device response ended early. Retry when ready."
        case wrongModel = "Choose the Apple on-device model or connect a different local provider."
        case structuredRejected = "The structured model proposal did not match its bounded edit contract. Review another request if needed."
        public var errorDescription: String? { rawValue }
    }

    public static var available: Bool {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) { return SystemLanguageModel.default.availability == .available }
        #endif
        return false
    }

    /// Apple documents a finite model-dependent context limit; do not
    /// confuse free local inference with an unlimited context or quota.
    public static var contextLimit: Int? {
        #if canImport(FoundationModels)
        if #available(macOS 26.4, *), available { return SystemLanguageModel.default.contextSize }
        if #available(macOS 26.0, *), available { return 4096 }
        #endif
        return nil
    }

    static func catalog() throws -> [ModelInfo] {
        guard available else { throw Issue.unavailable }
        return [ModelInfo(name: modelID, modelType: "Apple Foundation Models", maxModelLen: contextLimit)]
    }

    public struct ContextCheck: Equatable, Sendable {
        public let inputTokens: Int?
        public let capacity: Int?
        public let reservedOutput: Int
        public var exceeded: Bool {
            guard let inputTokens, let capacity else { return false }
            return inputTokens > max(0, capacity - reservedOutput)
        }
    }

    /// Uses the Apple tokenizer locally on the same full transcript that
    /// generation will use. No inference, provider call, or metering occurs.
    /// On macOS without the token-count API the count remains unknown.
    public static func contextCheck(model: String, messages: [ChatMessage], system: String?, generation: LocalGenerationContract = .plainText) async throws -> ContextCheck {
        guard model.utf8.elementsEqual(modelID.utf8) else { throw Issue.wrongModel }
        guard available else { throw Issue.unavailable }
        let capacity = contextLimit
        let reserve = max(capacity.map { min(256, max(32, $0 / 8)) } ?? 0, generation.maximumResponseTokens ?? 0)
        #if canImport(FoundationModels)
        if #available(macOS 26.4, *), available {
            let context = ChatContext.messages(for: messages)
            guard context.last?.role == .user else { throw Issue.interrupted }
            let transcript = entries(for: context, system: system)
            do {
                let count = try await SystemLanguageModel.default.tokenCount(for: transcript)
                try Task.checkCancellation()
                return ContextCheck(inputTokens: count >= 0 ? count : nil, capacity: capacity, reservedOutput: reserve)
            } catch is CancellationError { throw CancellationError() }
            catch {
                try Task.checkCancellation()
                if case LanguageModelSession.GenerationError.exceededContextWindowSize = error { throw Issue.tooLong }
                if #available(macOS 27.0, *), let error = error as? LanguageModelError,
                   case .contextSizeExceeded = error { throw Issue.tooLong }
                // Tokenizer availability can differ from generation. Do not
                // invent an exact count or silently truncate.
                return ContextCheck(inputTokens: nil, capacity: capacity, reservedOutput: reserve)
            }
        }
        #endif
        return ContextCheck(inputTokens: nil, capacity: capacity, reservedOutput: reserve)
    }

    static func stream(model: String, messages: [ChatMessage], system: String?, generation: LocalGenerationContract = .plainText,
                       reportUsage: @escaping @Sendable (Int?, Int?) async -> Void,
                       onDelta: @escaping @Sendable (String) async -> Void) async throws -> OMLXStreamResult {
        guard model.utf8.elementsEqual(modelID.utf8) else { throw Issue.wrongModel }
        try Task.checkCancellation()
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), available {
            switch generation {
            case .plainText, .applePythonRepair:
                return try await generate(contract: generation, messages: messages, system: system, reportUsage: reportUsage, onDelta: onDelta)
            case .appleTargetedEdits: return try await generateStructured(contract: generation, messages: messages, system: system, reportUsage: reportUsage, onDelta: onDelta)
            }
        }
        #endif
        throw Issue.unavailable
    }

    #if canImport(FoundationModels)
    @available(macOS 26.0, *)
    private static func entries(for context: [ChatMessage], system: String?) -> [Transcript.Entry] {
        var result: [Transcript.Entry] = []
        if let system, !system.isEmpty {
            result.append(.instructions(.init(segments: [.text(.init(content: system))], toolDefinitions: [])))
        }
        for message in context {
            let text = Transcript.Segment.text(.init(content: message.content))
            if message.role == .user { result.append(.prompt(.init(segments: [text]))) }
            else { result.append(.response(.init(assetIDs: [], segments: [text]))) }
        }
        return result
    }

    @available(macOS 26.0, *)
    private static func generateStructured(contract: LocalGenerationContract, messages: [ChatMessage], system: String?,
                                         reportUsage: @escaping @Sendable (Int?, Int?) async -> Void,
                                         onDelta: @escaping @Sendable (String) async -> Void) async throws -> OMLXStreamResult {
        // Exact same reviewed prompt and instructions. Restrict this typed
        // route to the one fresh explicit source-authorized request.
        let context = ChatContext.messages(for: messages)
        guard messages.count == 1, context.count == 1, let last = context.last, last.role == .user else { throw Issue.structuredRejected }
        let prior = entries(for: [], system: system)
        let session = LanguageModelSession(model: SystemLanguageModel.default, transcript: Transcript(entries: prior))
        do {
            guard let cap = contract.maximumResponseTokens else { throw Issue.structuredRejected }
            let text: String
            switch contract {
            case .plainText, .applePythonRepair: throw Issue.structuredRejected
            case .appleTargetedEdits:
                text = try await AppleTargetedEditContract.respond(session: session, prompt: last.content, responseTokens: cap)
            }
            try Task.checkCancellation()
            await onDelta(text)
            if #available(macOS 27.0, *) {
                let usage = session.usage
                await reportUsage(usage.input.totalTokenCount, usage.output.totalTokenCount)
                return OMLXStreamResult(fullText: text, completed: true, inputTokens: usage.input.totalTokenCount, outputTokens: usage.output.totalTokenCount)
            }
            return OMLXStreamResult(fullText: text, completed: true)
        } catch {
            if #available(macOS 27.0, *) {
                let usage = session.usage
                if usage.input.totalTokenCount > 0 || usage.output.totalTokenCount > 0 {
                    await reportUsage(usage.input.totalTokenCount, usage.output.totalTokenCount)
                }
            }
            try Task.checkCancellation()
            if let issue = error as? Issue { throw issue }
            if #available(macOS 27.0, *), let error = error as? LanguageModelError,
               case .contextSizeExceeded = error { throw Issue.tooLong }
            switch error {
            case LanguageModelSession.GenerationError.exceededContextWindowSize: throw Issue.tooLong
            case LanguageModelSession.GenerationError.assetsUnavailable: throw Issue.unavailable
            case LanguageModelSession.GenerationError.guardrailViolation, LanguageModelSession.GenerationError.refusal: throw Issue.declined
            case LanguageModelSession.GenerationError.unsupportedLanguageOrLocale: throw Issue.language
            case LanguageModelSession.GenerationError.rateLimited, LanguageModelSession.GenerationError.concurrentRequests: throw Issue.busy
            default: throw Issue.interrupted
            }
        }
    }

    @available(macOS 26.0, *)
    private static func generate(contract: LocalGenerationContract, messages: [ChatMessage], system: String?,
                                 reportUsage: @escaping @Sendable (Int?, Int?) async -> Void,
                                 onDelta: @escaping @Sendable (String) async -> Void) async throws -> OMLXStreamResult {
        let context = ChatContext.messages(for: messages)
        guard let last = context.last, last.role == .user else { throw Issue.interrupted }
        let prior = entries(for: Array(context.dropLast()), system: system)
        let session = LanguageModelSession(model: SystemLanguageModel.default, transcript: Transcript(entries: prior))
        let options: GenerationOptions
        if contract == .applePythonRepair {
            guard messages.count == 1, context.count == 1 else { throw Issue.structuredRejected }
            #if compiler(>=6.4)
            options = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: contract.maximumResponseTokens)
            #else
            options = GenerationOptions(sampling: .greedy, maximumResponseTokens: contract.maximumResponseTokens)
            #endif
        } else {
            options = GenerationOptions()
        }
        var accumulated = ""
        do {
            for try await partial in session.streamResponse(to: last.content, options: options) {
                try Task.checkCancellation()
                // Foundation Models returns cumulative text. Compare UTF-8
                // boundaries, since a later token may extend a grapheme.
                guard partial.content.utf8.starts(with: accumulated.utf8) else { throw Issue.interrupted }
                let suffix = String(decoding: partial.content.utf8.dropFirst(accumulated.utf8.count), as: UTF8.self)
                if !suffix.isEmpty { await onDelta(suffix) }
                accumulated = partial.content
            }
            try Task.checkCancellation()
            guard !accumulated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Issue.interrupted }
            if #available(macOS 27.0, *) {
                let usage = session.usage
                await reportUsage(usage.input.totalTokenCount, usage.output.totalTokenCount)
                return OMLXStreamResult(fullText: accumulated, completed: true,
                                        inputTokens: usage.input.totalTokenCount, outputTokens: usage.output.totalTokenCount)
            }
            return OMLXStreamResult(fullText: accumulated, completed: true)
        } catch {
            if #available(macOS 27.0, *) {
                let usage = session.usage
                if usage.input.totalTokenCount > 0 || usage.output.totalTokenCount > 0 {
                    await reportUsage(usage.input.totalTokenCount, usage.output.totalTokenCount)
                }
            }
            try Task.checkCancellation()
            if #available(macOS 27.0, *), let error = error as? LanguageModelError,
               case .contextSizeExceeded = error { throw Issue.tooLong }
            switch error {
            case LanguageModelSession.GenerationError.exceededContextWindowSize: throw Issue.tooLong
            case LanguageModelSession.GenerationError.assetsUnavailable: throw Issue.unavailable
            case LanguageModelSession.GenerationError.guardrailViolation, LanguageModelSession.GenerationError.refusal: throw Issue.declined
            case LanguageModelSession.GenerationError.unsupportedLanguageOrLocale: throw Issue.language
            case LanguageModelSession.GenerationError.rateLimited, LanguageModelSession.GenerationError.concurrentRequests: throw Issue.busy
            default: throw Issue.interrupted
            }
        }
    }
    #endif
}

