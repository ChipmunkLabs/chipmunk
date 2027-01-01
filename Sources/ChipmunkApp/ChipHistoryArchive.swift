import Foundation
import CryptoKit
import ChipmunkCore

/// Provider-scoped personal histories. The route is a fingerprint, never a
/// credential or executable endpoint. Restoring this archive cannot connect.
struct ChipHistoryArchive: Codable {
    struct Thread: Codable, Identifiable {
        var id = UUID()
        let provider: String
        var updated = Date()
        var messages: [ChatMessage] = []
        var draft = ""
        var modelID = ""
        var mode: ChipConversation.Mode = .chat
        var excerpt: ChipConversation.Excerpt?
        var shared: [UUID: ChipConversation.Excerpt] = [:]
        var problem: String?

        var title: String {
            if let first = messages.first(where: { $0.role == .user }) {
                return String(first.content.split(whereSeparator: \.isNewline).first.map(String.init)?.prefix(70) ?? "Conversation")
            }
            return draft.isEmpty ? "New conversation" : String(draft.prefix(70))
        }
        var empty: Bool { messages.isEmpty && draft.isEmpty && excerpt == nil }
        var valid: Bool {
            let userIDs = Set(messages.filter { $0.role == .user }.map(\.id))
            return !provider.isEmpty && provider.count <= 100 && messages.count <= 20_000
            && Set(messages.map(\.id)).count == messages.count && draft.utf8.count <= 512 * 1024
            && modelID.utf8.count <= 2048 && (excerpt?.valid ?? true)
            && shared.keys.allSatisfy { userIDs.contains($0) }
            && shared.values.allSatisfy(\.valid)
            && messages.allSatisfy { $0.content.utf8.count <= 2 * 1024 * 1024 }
        }

        mutating func recover() -> Bool {
            var changed = false
            for index in messages.indices where messages[index].state == .streaming {
                messages[index].state = .interrupted
                changed = true
            }
            if changed { problem = "Chip stopped before finishing. Retry when ready." }
            return changed
        }
    }

    static let filename = "chip-history.json"
    static let maximum = 64 * 1024 * 1024
    var version = 1
    var threads: [Thread] = []
    var selected: [String: UUID] = [:]
    // Optional to decode version-1 histories and older backups unchanged.
    // No inclusion grants or model replies are stored here.
    var personalNotes: [String: String]? = nil
    static let notesLimit = 4 * 1024
    static let notesProviderLimit = 64

    static func validNotesProvider(_ key: String) -> Bool {
        key.utf8.count == 64 && key.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private var validNotes: Bool {
        guard let personalNotes else { return true }
        return personalNotes.count <= Self.notesProviderLimit && personalNotes.allSatisfy {
            Self.validNotesProvider($0.key) && !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && $0.value.utf8.count <= Self.notesLimit
        }
    }

    var valid: Bool {
        version == 1 && validNotes && threads.count <= 512 && Set(threads.map(\.id)).count == threads.count
        && threads.allSatisfy(\.valid)
        && selected.allSatisfy { key, id in threads.contains { $0.provider == key && $0.id == id } }
    }

    static func provider(_ endpoint: LocalAPIEndpoint?) -> String {
        guard let endpoint else { return "unconfigured" }
        return SHA256.hash(data: Data(endpoint.url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func storage(_ directory: URL?) -> WorkspaceArchive {
        WorkspaceArchive(directory: directory, filename: filename, limit: maximum)
    }
}
