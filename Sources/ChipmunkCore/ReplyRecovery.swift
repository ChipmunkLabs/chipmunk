import Foundation

/// A local-only selected quarantine revision. The opaque revision token is
/// valid only while this store retains its exact file fingerprint; filenames,
/// device/inode values, prompt IDs and storage paths are not display metadata.
public struct ReplyRecoveryItem: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let revision: UUID
    public let bytes: Int
    public let modifiedAt: Date
    public init(id: UUID, revision: UUID, bytes: Int, modifiedAt: Date) {
        self.id = id; self.revision = revision; self.bytes = bytes; self.modifiedAt = modifiedAt
    }
}

public struct ReplyRecoveryInventory: Equatable, Sendable {
    public let items: [ReplyRecoveryItem]
    public let total: Int
    public let skippedUnsafe: Int
    public init(items: [ReplyRecoveryItem], total: Int, skippedUnsafe: Int) {
        self.items = items; self.total = total; self.skippedUnsafe = skippedUnsafe
    }
}

public struct ReplyRecoveryPreview: Equatable, Sendable {
    public enum Format: String, Sendable {
        case framed = "Framed reply checkpoint"
        case framedPrefix = "Verified frame prefix"
        case boundLegacy = "Older bound checkpoint"
        case unboundLegacy = "Legacy unbound checkpoint"
        case unreadable = "Unreadable or uncertain checkpoint"
    }
    public let item: ReplyRecoveryItem
    public let format: Format
    /// Unassociated retained text, not a restored chat message. A bounded
    /// excerpt is visibly labeled and cannot masquerade as the full reply.
    public let text: String?
    public let truncated: Bool
    public init(item: ReplyRecoveryItem, format: Format, text: String?, truncated: Bool) {
        self.item = item; self.format = format; self.text = text; self.truncated = truncated
    }
}

public enum ReplyRecoveryError: Error, LocalizedError, Sendable {
    case unavailable, stale, unreadable, tooLarge, existingDestination, invalidDestination
    public var errorDescription: String? {
        switch self {
        case .unavailable: return "Reply recovery storage is unavailable or unsafe to read."
        case .stale: return "This retained checkpoint changed. Refresh and select it again."
        case .unreadable: return "There is no safely decoded text to copy. You can keep or export the original bytes."
        case .tooLarge: return "This checkpoint is too large for the bounded preview or export. It has been left untouched."
        case .existingDestination: return "Choose a new destination filename. An existing file was not overwritten."
        case .invalidDestination: return "Choose an export location outside the active session library."
        }
    }
}
