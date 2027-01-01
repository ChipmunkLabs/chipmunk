import Foundation
import CoreFoundation

/// Result of consuming one oMLX server-sent-events (SSE) chat stream.
///
/// `completed` is true only when a chunk carried a non-null
/// `finish_reason`. The `data: [DONE]` sentinel alone does not count:
/// a stream cut off before the finish chunk is interrupted, never
/// complete. `malformed` counts `data:` payloads that were not valid
/// JSON; non-data lines (blank separators, SSE comments) are ignored.
public struct OMLXStreamResult: Sendable {
    public enum Disposition: Equatable, Sendable {
        case complete, incomplete, outputLimit, filtered, malformed, empty, unsupportedFinish
    }

    /// A transport completion marker alone is not proof of a complete
    /// textual answer. Keep the same outcome across usage, chat and tools.
    public var disposition: Disposition {
        if let localStop { return localStop == .visibleOutput ? .outputLimit : .incomplete }
        guard completed else { return .incomplete }
        guard malformed == 0 else { return .malformed }
        switch doneReason {
        case "length": return .outputLimit
        case "content_filter": return .filtered
        case "stop", nil: break
        default: return .unsupportedFinish
        }
        return fullText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .empty : .complete
    }

    public let fullText: String
    public let completed: Bool
    public let doneReason: String?
    public let malformed: Int
    /// Set only by Chipmunk’s explicit local-client guard; not a provider finish reason.
    public let localStop: LocalInferenceStop?
    /// Actual provider-reported token counts, never an estimate.
    public let inputTokens: Int?
    public let outputTokens: Int?

    public init(fullText: String, completed: Bool, doneReason: String? = nil, malformed: Int = 0,
                inputTokens: Int? = nil, outputTokens: Int? = nil, localStop: LocalInferenceStop? = nil) {
        self.fullText = fullText
        self.completed = completed
        self.doneReason = doneReason
        self.malformed = malformed
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.localStop = localStop
    }
}

/// Incremental parser for oMLX's SSE chat stream (OpenAI-compatible
/// `chat.completion.chunk` events, one `data:` line per chunk).
///
/// Feed one line at a time (no trailing newline). `feed` returns the
/// assistant token to display, if the chunk carried one. A reply is
/// `complete` only after an explicit finish chunk with no malformed
/// lines; truncated streams save as `interrupted`, malformed data as
/// `failed` (see the client), with the partial text preserved.
public struct OMLXStreamParser {
    public private(set) var fullText = ""
    public private(set) var completed = false
    public private(set) var doneReason: String? = nil
    public private(set) var malformed = 0
    private var inputTokens: Int?
    private var outputTokens: Int?

    public init() {}

    /// The wire client calls this if a complete line contains invalid UTF-8.
    public mutating func noteMalformed() { malformed += 1 }

    private static func tokenCount(_ raw: Any?) -> Int? {
        guard let value = raw as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID() else { return nil }
        let exact = value.doubleValue
        guard exact.isFinite, exact >= 0, exact <= Double(Int32.max), exact.rounded() == exact else { return nil }
        return Int(exact)
    }

    /// Feed one raw SSE line. Returns the assistant token, if the
    /// chunk carried one.
    public mutating func feed(_ line: String) -> String? {
        let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix("data:") else { return nil }
        let payload = text.dropFirst("data:".count)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !payload.isEmpty, payload != "[DONE]" else { return nil }
        guard let data = payload.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            malformed += 1
            return nil
        }
        if let error = obj["error"], !(error is NSNull) {
            malformed += 1
            return nil
        }
        if let usage = obj["usage"] as? [String: Any] {
            // Only accept nonnegative integral token counts. Usage may arrive
            // in a final, choices-empty event after the finish marker.
            if let input = Self.tokenCount(usage["prompt_tokens"]) { inputTokens = input }
            if let output = Self.tokenCount(usage["completion_tokens"]) { outputTokens = output }
        }
        var token: String? = nil
        if let rawChoices = obj["choices"], !(rawChoices is NSNull) {
            guard let choices = rawChoices as? [[String: Any]], choices.count <= 1 else {
                malformed += 1; return nil
            }
            if let first = choices.first {
                if let index = first["index"], Self.tokenCount(index) != 0 {
                    malformed += 1; return nil
                }
                if let rawDelta = first["delta"], !(rawDelta is NSNull) {
                    guard let delta = rawDelta as? [String: Any] else { malformed += 1; return nil }
                    for key in ["tool_calls", "function_call"] {
                        if let value = delta[key], !(value is NSNull), !((value as? [Any])?.isEmpty ?? false) {
                            malformed += 1; return nil
                        }
                    }
                    if let content = delta["content"], !(content is NSNull) {
                        guard let value = content as? String else { malformed += 1; return nil }
                        if !value.isEmpty {
                            guard !completed else { malformed += 1; return nil }
                            token = value
                            fullText += value
                        }
                    }
                }
                if let rawReason = first["finish_reason"], !(rawReason is NSNull) {
                    guard let reason = rawReason as? String, !completed else { malformed += 1; return token }
                    completed = true
                    doneReason = reason
                }
            }
        }
        return token
    }

    public var reportedUsage: ReportedModelUsage {
        ReportedModelUsage(input: inputTokens, output: outputTokens)
    }

    public func result() -> OMLXStreamResult {
        OMLXStreamResult(
            fullText: fullText,
            completed: completed,
            doneReason: doneReason,
            malformed: malformed,
            inputTokens: inputTokens, outputTokens: outputTokens
        )
    }

    /// Parse a complete stream body at once (used by tests).
    /// A trailing fragment without a line ending is malformed. It cannot
    /// be promoted to a completed provider event.
    public static func parse(body: Data) -> OMLXStreamResult {
        var parser = OMLXStreamParser()
        var framing = SSEWireFramer(maximumLineBytes: 1 << 20, maximumEventBytes: 1 << 20, maximumStreamBytes: 32 << 20)
        func consume(_ value: SSEWireFramer.Output) {
            switch value {
            case .event(let event): _ = parser.feed(event)
            case .malformed: parser.noteMalformed()
            }
        }
        do {
            for byte in body { if let output = try framing.feed(byte) { consume(output) } }
            if let output = framing.finish() { consume(output) }
        } catch { parser.noteMalformed() }
        return parser.result()
    }
}
