import Foundation

/// Mirrors the Stage-0 prototype's session shape (src/store.js) so the
/// Swift app and the web prototype speak about the same data model.
public enum MessageRole: String, Codable, Sendable {
    case user
    case assistant
}

/// Honest per-message state (ROADMAP design principle 4). A partial reply
/// is never marked complete.
public enum MessageState: String, Codable, Sendable {
    case complete
    case interrupted
    case failed
    case canceled
    case streaming
}

public struct ChatMessage: Identifiable, Codable, Sendable {
    public var id: UUID
    public var position: Int
    public var role: MessageRole
    public var content: String
    public var state: MessageState
    public var at: Date

    public init(
        id: UUID = UUID(),
        position: Int,
        role: MessageRole,
        content: String,
        state: MessageState,
        at: Date = Date()
    ) {
        self.id = id
        self.position = position
        self.role = role
        self.content = content
        self.state = state
        self.at = at
    }
}

public struct Session: Identifiable, Codable, Sendable {
    public var id: String
    public var schemaVersion: Int
    public var title: String
    public var model: String?
    public var createdAt: Date
    public var updatedAt: Date
    public var nextEvent: Int
    public var messages: [ChatMessage]

    public init(
        id: String = UUID().uuidString.lowercased(),
        schemaVersion: Int = 1,
        title: String = "New session",
        model: String? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        nextEvent: Int = 1,
        messages: [ChatMessage] = []
    ) {
        self.id = id
        self.schemaVersion = schemaVersion
        self.title = title
        self.model = model
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.nextEvent = nextEvent
        self.messages = messages
    }
}

public struct SessionSummary: Identifiable, Sendable {
    public var id: String
    public var title: String
    public var model: String?
    public var messageCount: Int
    public var updatedAt: Date
}

public struct OllamaModel: Identifiable, Hashable, Sendable {
    public var id: String { name }
    public var name: String
    public var size: UInt64?
    public var runner: String?
    public var capabilities: [String]

    public init(name: String, size: UInt64? = nil, runner: String? = nil, capabilities: [String] = []) {
        self.name = name
        self.size = size
        self.runner = runner
        self.capabilities = capabilities
    }
}

public enum ConnectionState: Equatable, Sendable {
    case checking
    case connected(version: String)
    case unavailable

    public var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }

    public var label: String {
        switch self {
        case .checking: return "checking…"
        case .connected(let version): return "ollama \(version) · reachable"
        case .unavailable: return "model server unreachable"
        }
    }
}
