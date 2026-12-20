import Foundation

/// Result of consuming one Ollama NDJSON chat stream.
///
/// `completed` is true only when an explicit `done: true` record was seen.
/// `malformed` counts non-empty lines that were not valid JSON.
public struct OllamaStreamResult: Sendable {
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

/// Incremental parser for Ollama's newline-delimited JSON chat stream.
///
/// Feed one line at a time (no trailing newline). `feed` returns the token
/// to display, if any. This is the Swift counterpart of `parseOllamaStream`
/// in src/ollama.js, with the same completion rules.
public struct OllamaStreamParser {
    public private(set) var fullText = ""
    public private(set) var completed = false
    public private(set) var doneReason: String? = nil
    public private(set) var malformed = 0

    public init() {}

    /// Feed one raw line. Returns the assistant token, if the line carried one.
    public mutating func feed(_ line: String) -> String? {
        let text = line.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        guard let data = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            malformed += 1
            return nil
        }
        var token: String? = nil
        if let message = obj["message"] as? [String: Any],
           let content = message["content"] as? String,
           !content.isEmpty {
            token = content
            fullText += content
        }
        if let done = obj["done"] as? Bool, done {
            completed = true
            doneReason = obj["done_reason"] as? String
        }
        return token
    }

    public func result() -> OllamaStreamResult {
        OllamaStreamResult(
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
    public static func parse(body: Data) -> OllamaStreamResult {
        var parser = OllamaStreamParser()
        guard let text = String(data: body, encoding: .utf8) else {
            // Undecodable body counts as one malformed record.
            var p = OllamaStreamParser()
            p.malformed += 1
            return p.result()
        }
        for line in text.components(separatedBy: "\n") {
            _ = parser.feed(line)
        }
        return parser.result()
    }
}
