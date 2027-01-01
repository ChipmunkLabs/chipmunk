import SwiftUI
import ChipmunkCore

/// Matches are scoped to an immutable snapshot of the visible conversation.
struct TranscriptFindRequest: Hashable, Sendable {
    let sessionID: String
    let updatedAt: Date
    let messageCount: Int
    let term: String

    init(session: Session, term: String) {
        sessionID = session.id
        updatedAt = session.updatedAt
        messageCount = session.messages.count
        self.term = term.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct TranscriptMatch: Identifiable, Equatable, Sendable {
    let id: UUID
    let role: MessageRole
    let before: String
    let match: String
    let after: String
}

enum TranscriptSearch {
    /// One result per matching message, with a short literal excerpt. Search
    /// uses the saved source text, not rendered Markdown, and never a provider.
    static func matches(_ messages: [ChatMessage], term: String) -> [TranscriptMatch] {
        guard !term.isEmpty else { return [] }
        var results: [TranscriptMatch] = []
        for message in messages {
            guard !Task.isCancelled else { return [] }
            let text = message.content
            guard let hit = text.range(of: term, options: [.caseInsensitive, .diacriticInsensitive]) else { continue }
            let start = text.index(hit.lowerBound, offsetBy: -35, limitedBy: text.startIndex) ?? text.startIndex
            let end = text.index(hit.upperBound, offsetBy: 65, limitedBy: text.endIndex) ?? text.endIndex
            results.append(.init(id: message.id, role: message.role,
                                 before: (start == text.startIndex ? "" : "…") + String(text[start..<hit.lowerBound]),
                                 match: String(text[hit].prefix(160)),
                                 after: String(text[hit.upperBound..<end]) + (end == text.endIndex ? "" : "…")))
        }
        return results
    }

    static func load(_ messages: [ChatMessage], term: String) async throws -> [TranscriptMatch] {
        let worker = Task.detached(priority: .userInitiated) { matches(messages, term: term) }
        return try await withTaskCancellationHandler(operation: {
            let result = await worker.value
            try Task.checkCancellation()
            return result
        }, onCancel: { worker.cancel() })
    }
}

struct TranscriptFindSelection: Equatable {
    private(set) var results: [TranscriptMatch] = []
    private(set) var position = 0
    private(set) var navigationRevision = 0
    var selected: TranscriptMatch? { results.indices.contains(position) ? results[position] : nil }

    mutating func replace(with next: [TranscriptMatch], preserveSelection: Bool = false) {
        let previous = preserveSelection ? selected?.id : nil
        results = next
        position = previous.flatMap { id in next.firstIndex { $0.id == id } } ?? 0
        navigationRevision &+= 1
    }

    mutating func move(forward: Bool) {
        guard !results.isEmpty else { return }
        position = (position + (forward ? 1 : results.count - 1)) % results.count
        navigationRevision &+= 1
    }
}

/// Scene-scoped handlers keep menu shortcuts bound to the front Mac window.
struct TranscriptFindCommands {
    let find: () -> Void
    let next: () -> Void
    let previous: () -> Void
    let canFind: Bool
    let canNavigate: Bool
}

private struct TranscriptFindCommandsKey: FocusedValueKey {
    typealias Value = TranscriptFindCommands
}

extension FocusedValues {
    var transcriptFindCommands: TranscriptFindCommands? {
        get { self[TranscriptFindCommandsKey.self] }
        set { self[TranscriptFindCommandsKey.self] = newValue }
    }
}
