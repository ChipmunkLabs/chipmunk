import Foundation
import CoreFoundation

/// One bounded parser is shared by loopback discovery and the actual local
/// client. An available catalog is not a statement about model quality or
/// successful generation.
public struct LocalModelCatalog: Sendable, Equatable {
    public static let maxBytes = 512 * 1024
    public static let maxEntries = 1000
    public enum Kind: Equatable, Sendable { case usable, empty, nonChatOnly }
    public enum Invalid: LocalizedError, Sendable {
        case malformed, oversized
        public var errorDescription: String? {
            switch self {
            case .malformed: "The local server returned an invalid or ambiguous model catalog."
            case .oversized: "The local server model catalog exceeded the size limit."
            }
        }
    }

    public let models: [ModelInfo]
    public let kind: Kind
    public let excludedNonChat: Int
    public let excludedInvalid: Int

    init(appleModels: [ModelInfo]) {
        models = appleModels
        kind = models.isEmpty ? .empty : .usable
        excludedNonChat = 0; excludedInvalid = 0
    }

    public static func validIdentifier(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 1024 &&
        value == value.trimmingCharacters(in: .whitespacesAndNewlines) &&
        value.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
    }

    static func identifier(_ entry: [String: Any]) -> String? {
        // A present malformed primary ID is not silently replaced by its
        // display name. Providers without IDs may use slug or name.
        guard let value = (entry["id"] ?? entry["slug"] ?? entry["name"]) as? String,
              validIdentifier(value) else { return nil }
        return value
    }

    static func nonChat(_ entry: [String: Any]) -> Bool {
        let excluded: Set<String> = ["embedding", "embeddings", "embed", "reranker", "rerank", "reranking",
            "audio", "audio_transcription", "speech", "transcription", "text_to_speech",
            "image_generation", "image-generation", "diffusion", "moderation"]
        for key in ["model_type", "type", "task"] {
            if let type = entry[key] as? String, excluded.contains(type.lowercased()) { return true }
        }
        if let capabilities = entry["capabilities"] as? [String: Any],
           let flag = capabilities["chat"] as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID(),
           !flag.boolValue { return true }
        return false
    }

    static func capacity(_ entry: [String: Any]) -> Int? {
        guard let value = (entry["max_model_len"] ?? entry["context_length"]) as? NSNumber,
              CFGetTypeID(value) != CFBooleanGetTypeID() else { return nil }
        let number = value.doubleValue
        guard number.isFinite, number.rounded(.towardZero) == number, (1...100_000_000).contains(number) else { return nil }
        return Int(number)
    }

    public init(data: Data) throws {
        guard data.count <= Self.maxBytes else { throw Invalid.oversized }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (root["data"] == nil) != (root["models"] == nil),
              let entries = (root["data"] ?? root["models"]) as? [Any],
              entries.count <= Self.maxEntries else { throw Invalid.malformed }
        if entries.isEmpty {
            models = []; kind = .empty; excludedNonChat = 0; excludedInvalid = 0
            return
        }
        // Swift equality folds canonically equivalent Unicode. A name whose
        // exact wire ID or capability metadata conflicts is not selectable.
        var accepted: [String: ModelInfo] = [:], order: [String] = [], ambiguous = Set<String>()
        var invalid = 0, nonChat = 0
        var nonChatIDs = Set<String>()
        for raw in entries {
            guard let entry = raw as? [String: Any], let id = Self.identifier(entry) else { invalid += 1; continue }
            if Self.nonChat(entry) {
                nonChat += 1; nonChatIDs.insert(id)
                if accepted.removeValue(forKey: id) != nil { ambiguous.insert(id); invalid += 1 }
                continue
            }
            if nonChatIDs.contains(id) { ambiguous.insert(id); invalid += 1; continue }
            guard let model = ModelInfo(catalogEntry: entry) else { invalid += 1; continue }
            if ambiguous.contains(id) { invalid += 1; continue }
            if let previous = accepted[id] {
                if !previous.name.utf8.elementsEqual(id.utf8) || previous != model {
                    accepted.removeValue(forKey: id); ambiguous.insert(id); invalid += 2
                }
            } else {
                accepted[id] = model; order.append(id)
            }
        }
        models = order.compactMap { accepted[$0] }
        excludedNonChat = nonChat; excludedInvalid = invalid
        if !models.isEmpty { kind = .usable }
        else if nonChat > 0 && invalid == 0 { kind = .nonChatOnly }
        else { throw Invalid.malformed }
    }
}
