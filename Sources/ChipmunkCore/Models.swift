import Foundation

/// Mirrors the Stage-0 prototype's session shape (Legacy/prototype/src/store.js) so the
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

/// Display-only evidence. Restoring a receipt never activates a billing route.
public struct InferenceReceipt: Codable, Equatable, Sendable {
    public let provider: String
    public let model: String
    public let remote: Bool
    public var inputTokens: Int?
    public var outputTokens: Int?
    /// Display-only indication that the owner selected this reply's context.
    public var reviewedContext: Bool?
    /// Display-only marker; no instruction text or project data is retained.
    public var projectBriefReviewed: Bool?
    public init(provider: String, model: String, remote: Bool, inputTokens: Int? = nil, outputTokens: Int? = nil,
                reviewedContext: Bool? = nil, projectBriefReviewed: Bool? = nil) {
        self.provider = provider
        self.model = model
        self.remote = remote
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.reviewedContext = reviewedContext
        self.projectBriefReviewed = projectBriefReviewed
    }
}

/// Historical, non-executable record of which whole prior turns the owner
/// reviewed for a local request. The digest binds exact message identities,
/// roles, state and UTF-8 content without duplicating the text. A copy or
/// restored record never grants permission to run a new request.
public struct ReviewedLocalContext: Codable, Equatable, Sendable {
    public static let maximumTurns = 512
    public let turnIDs: [UUID]
    public let digest: String
    public var valid: Bool {
        turnIDs.count <= Self.maximumTurns && Set(turnIDs).count == turnIDs.count
            && digest.utf8.count == 64
            && digest.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    public init(turnIDs: [UUID], digest: String) {
        self.turnIDs = turnIDs
        self.digest = digest
    }
}

public struct ChatMessage: Identifiable, Codable, Sendable {
    public var id: UUID
    public var position: Int
    public var role: MessageRole
    public var content: String
    public var state: MessageState
    public var at: Date
    public var receipt: InferenceReceipt?
    /// On a reviewed user prompt, prevent a retry (including after a crash)
    /// from silently using the formerly excluded conversation history.
    public var reviewedContext: Bool?
    /// Count of one-time native images reviewed for a user prompt. Source
    /// images and their bytes are never part of stored conversation context.
    public var reviewedImageCount: Int?
    public var reviewedLocalContext: ReviewedLocalContext?

    public init(
        id: UUID = UUID(),
        position: Int,
        role: MessageRole,
        content: String,
        state: MessageState,
        at: Date = Date(),
        receipt: InferenceReceipt? = nil,
        reviewedContext: Bool? = nil,
        reviewedImageCount: Int? = nil,
        reviewedLocalContext: ReviewedLocalContext? = nil
    ) {
        self.id = id
        self.position = position
        self.role = role
        self.content = content
        self.state = state
        self.at = at
        self.receipt = receipt
        self.reviewedContext = reviewedContext
        self.reviewedImageCount = reviewedImageCount.flatMap { (1...3).contains($0) ? $0 : nil }
        self.reviewedLocalContext = reviewedLocalContext?.valid == true ? reviewedLocalContext : nil
    }
}

/// A branch is a new local conversation, not a different view of a mutable
/// transcript. Provenance identifies the original turn even if it is renamed
/// or deleted later. No model request is performed by branching.
public enum ChatBranchMode: String, Codable, Sendable {
    case throughMessage
    case editPrompt
}

public struct ChatBranchOrigin: Codable, Equatable, Sendable {
    public let sourceSessionID: String
    public let sourceMessageID: UUID
    public let sourceTitle: String
    public let sourceMessagePosition: Int
    public let copiedMessageCount: Int
    public let mode: ChatBranchMode

    public init(sourceSessionID: String, sourceMessageID: UUID, sourceTitle: String,
                sourceMessagePosition: Int, copiedMessageCount: Int, mode: ChatBranchMode) {
        self.sourceSessionID = sourceSessionID
        self.sourceMessageID = sourceMessageID
        self.sourceTitle = sourceTitle
        self.sourceMessagePosition = sourceMessagePosition
        self.copiedMessageCount = copiedMessageCount
        self.mode = mode
    }

    public func valid(for sessionID: String, messageCount: Int) -> Bool {
        sourceSessionID != sessionID && !sourceSessionID.isEmpty
            && sourceSessionID.utf8.count <= 512
            && sourceSessionID.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
            && !sourceTitle.isEmpty && sourceTitle.count <= 160
            && !sourceTitle.contains(where: \.isNewline)
            && sourceMessagePosition > 0 && copiedMessageCount >= 0 && copiedMessageCount <= messageCount
            && (mode == .editPrompt || copiedMessageCount > 0)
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
    /// Optional for the existing schema and all previously saved chats.
    public var branchOrigin: ChatBranchOrigin?

    public init(
        id: String = UUID().uuidString.lowercased(),
        schemaVersion: Int = 1,
        title: String = "New session",
        model: String? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        nextEvent: Int = 1,
        messages: [ChatMessage] = [],
        branchOrigin: ChatBranchOrigin? = nil
    ) {
        self.id = id
        self.schemaVersion = schemaVersion
        self.title = title
        self.model = model
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.nextEvent = nextEvent
        self.messages = messages
        self.branchOrigin = branchOrigin
    }
}

public struct SessionSummary: Identifiable, Sendable {
    public var id: String
    public var title: String
    public var model: String?
    public var messageCount: Int
    public var updatedAt: Date
    /// Display fallback for untitled chats, never written back as a title.
    public var firstPromptPreview: String? = nil
}

/// A model served by the local API (OpenAI-style `/v1/models`).
public struct ModelInfo: Identifiable, Hashable, Sendable {
    public var id: String { name }
    public var name: String
    public var modelType: String?
    public var maxModelLen: Int?

    public let effortLevels: [String]
    public let defaultEffort: String?

    public init(
        name: String, modelType: String? = nil, maxModelLen: Int? = nil,
        effortLevels: [String] = [], defaultEffort: String? = nil
    ) {
        self.name = name
        self.modelType = modelType
        self.maxModelLen = maxModelLen.flatMap { (1...100_000_000).contains($0) ? $0 : nil }
        var seen = Set<String>()
        let levels = effortLevels.filter { level in
            !level.isEmpty && level.utf8.count <= 32
                && level.allSatisfy { $0.isLetter || $0.isNumber || "-_".contains($0) }
                && !["persistent", "fast"].contains(level.lowercased())
                && seen.insert(level).inserted
        }
        self.effortLevels = levels
        self.defaultEffort = defaultEffort.flatMap { levels.contains($0) ? $0 : nil }
            ?? levels.first(where: { $0 == "medium" }) ?? levels.first
    }

    /// Model catalogs can advertise an ordered list of strings or entries
    /// with an "effort" identifier. A reasoning flag alone says nothing
    /// about which levels the server accepts.
    init?(catalogEntry entry: [String: Any]) {
        guard let id = LocalModelCatalog.identifier(entry), !LocalModelCatalog.nonChat(entry) else { return nil }
        let capabilities = entry["capabilities"] as? [String: Any] ?? [:]
        let options = entry["reasoning_options"] as? [String: Any] ?? [:]
        let keys = ["supported_reasoning_levels", "reasoning_effort_levels",
                    "supported_reasoning_efforts", "reasoning_efforts", "reasoning_effort"]
        var advertised: [Any]?
        for source in [entry, capabilities] {
            for key in keys where advertised == nil {
                advertised = source[key] as? [Any]
            }
        }
        if advertised == nil, options["type"] as? String == "effort" {
            advertised = options["values"] as? [Any]
        }

        let levels: [String]
        if entry["supports_reasoning_effort"] as? Bool == false
            || capabilities["reasoning_effort"] as? Bool == false {
            levels = []
        } else if let advertised {
            levels = advertised.compactMap { value in
                (value as? String) ?? ((value as? [String: Any])?["effort"] as? String)
            }
        } else {
            // Some local servers expose only the standard GPT-OSS model ID.
            // Do not infer controls from arbitrary aliases or partial matches.
            switch id.lowercased() {
            case "gpt-oss", "gpt-oss:latest", "gpt-oss:20b", "gpt-oss:120b",
                 "gpt-oss-20b", "gpt-oss-120b", "openai/gpt-oss-20b", "openai/gpt-oss-120b":
                levels = ["low", "medium", "high"]
            default: levels = []
            }
        }
        let preferred = entry["default_reasoning_effort"] ?? entry["default_reasoning_level"] ?? options["default"]
        self.init(name: id, modelType: entry["model_type"] as? String,
                  maxModelLen: LocalModelCatalog.capacity(entry),
                  effortLevels: levels, defaultEffort: preferred as? String)
    }
}

public enum ConnectionState: Equatable, Sendable {
    case checking
    case connected(model: String)
    case unavailable

    public var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }

    public var label: String {
        switch self {
        case .checking: return "checking…"
        case .connected(let model): return model.isEmpty ? "Local API connected" : "Local API connected · \(model)"
        case .unavailable: return "model server unreachable"
        }
    }
}
