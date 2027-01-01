import Foundation

/// Pure branch construction. The store separately verifies the source is
/// still the reviewed snapshot, and writes the returned session atomically.
public enum ChatBranch {
    public static func make(
        id: String, source: Session, through messageID: UUID, mode: ChatBranchMode,
        title: String, now: Date = Date()
    ) throws -> Session {
        guard id != source.id, !id.isEmpty,
              !source.messages.contains(where: { $0.state == .streaming }),
              let offset = source.messages.firstIndex(where: { $0.id == messageID }),
              mode != .editPrompt || (source.messages[offset].role == .user && source.messages[offset].state == .complete)
        else { throw SessionStoreError.conflict(source.id) }
        let branchTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !branchTitle.isEmpty, branchTitle.count <= 160,
              branchTitle.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
        else { throw SessionStoreError.conflict(source.id) }
        let end = mode == .editPrompt ? offset : offset + 1
        let copied = source.messages.prefix(end).enumerated().map { index, original in
            var message = original
            message.id = UUID()
            message.position = index + 1
            return message
        }
        let rawTitle = source.title == "New session" || source.title.isEmpty
            ? (source.messages.first(where: { $0.role == .user })?.content ?? "Untitled chat") : source.title
        let originalTitle = rawTitle.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let origin = ChatBranchOrigin(
            sourceSessionID: source.id, sourceMessageID: messageID,
            sourceTitle: String((originalTitle.isEmpty ? "Untitled chat" : originalTitle).prefix(160)),
            sourceMessagePosition: source.messages[offset].position,
            copiedMessageCount: copied.count, mode: mode
        )
        guard origin.valid(for: id, messageCount: copied.count) else { throw SessionStoreError.conflict(source.id) }
        return Session(id: id, title: branchTitle, model: source.model, createdAt: now, updatedAt: now,
                       nextEvent: copied.count + 1, messages: copied, branchOrigin: origin)
    }

    /// Only matching source contents may be copied. Timestamps can be rounded
    /// by the JSON store, but message identity, content, state and model
    /// snapshot must remain unchanged.
    public static func matches(_ current: Session, snapshot: Session) -> Bool {
        guard current.id.utf8.elementsEqual(snapshot.id.utf8),
              current.title.utf8.elementsEqual(snapshot.title.utf8),
              exactOptional(current.model, snapshot.model),
              current.nextEvent == snapshot.nextEvent, current.messages.count == snapshot.messages.count,
              current.branchOrigin == snapshot.branchOrigin else { return false }
        return zip(current.messages, snapshot.messages).allSatisfy { a, b in
            a.id == b.id && a.position == b.position && a.role == b.role
                && a.content.utf8.elementsEqual(b.content.utf8)
                && a.state == b.state && a.receipt == b.receipt
                && a.reviewedContext == b.reviewedContext && a.reviewedImageCount == b.reviewedImageCount
                && a.reviewedLocalContext == b.reviewedLocalContext
        }
    }

    private static func exactOptional(_ lhs: String?, _ rhs: String?) -> Bool {
        switch (lhs, rhs) {
        case (.some(let a), .some(let b)): return a.utf8.elementsEqual(b.utf8)
        case (.none, .none): return true
        default: return false
        }
    }
}
