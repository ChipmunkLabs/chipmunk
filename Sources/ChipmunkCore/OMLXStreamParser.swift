import Foundation

/// Result of consuming one oMLX server-sent-events (SSE) chat stream.
///
/// `completed` is true only when a chunk carried a non-null
/// `finish_reason`. The `data: [DONE]` sentinel alone does not count:
/// a stream cut off before the finish chunk is interrupted, never
/// complete. `malformed` counts `data:` payloads that were not valid
/// JSON; non-data lines (blank separators, SSE comments) are ignored.
public struct OMLXStreamResult: Sendable {
    public let fullText: String
    public let completed: Bool
    public let doneReason: String?
    public let malformed: Int

    public init(fullText: String, completed: Bool, doneReason: String? = nil, malformed: Int = 0) {
        self.fullText = fullText
        self.completed = completed
        self.doneReason = doneReason
        self.malformed = malformed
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

    public init() {}

    /// Feed one raw SSE line. Returns the assistant token, if the
    /// chunk carried one.
    public mutating func feed(_ line: String) -> String? {
        let text = line.trimmingCharacters(in: .whitespaces)
        guard text.hasPrefix("data:") else { return nil }
        let payload = text.dropFirst("data:".count)
            .trimmingCharacters(in: .whitespaces)
        guard !payload.isEmpty, payload != "[DONE]" else { return nil }
        guard let data = payload.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            malformed += 1
            return nil
        }
        var token: String? = nil
        if let choices = obj["choices"] as? [[String: Any]], let first = choices.first {
            if let delta = first["delta"] as? [String: Any],
               let content = delta["content"] as? String, !content.isEmpty {
                token = content
                fullText += content
            }
            if let reason = first["finish_reason"] as? String {
                completed = true
                doneReason = reason
            }
        }
        return token
    }

    public func result() -> OMLXStreamResult {
        OMLXStreamResult(
            fullText: fullText,
            completed: completed,
            doneReason: doneReason,
            malformed: malformed
        )
    }

    /// Parse a complete stream body at once (used by tests).
    /// A trailing fragment without a newline is fed as a final line: a
    /// clean stream ends on a newline, so a leftover fragment means the
    /// stream was cut mid-line.
    public static func parse(body: Data) -> OMLXStreamResult {
        var parser = OMLXStreamParser()
        guard let text = String(data: body, encoding: .utf8) else {
            // Undecodable body counts as one malformed record.
            var p = OMLXStreamParser()
            p.malformed += 1
            return p.result()
        }
        for line in text.components(separatedBy: "\n") {
            _ = parser.feed(line)
        }
        return parser.result()
    }
}
