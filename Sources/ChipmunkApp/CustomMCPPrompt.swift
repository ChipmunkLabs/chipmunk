import Foundation

enum CustomMCPPromptIssue: LocalizedError, Equatable {
    case catalog, grant, arguments, unsupported, incompatible
    var errorDescription: String? {
        switch self {
        case .catalog: return "Open the exact local prompt catalog in this scope first."
        case .grant: return "Enable this exact prompt for this project session before review."
        case .arguments: return "Supply only the advertised string arguments. Required values cannot be empty; each is limited to 4 KiB and all values to 16 KiB."
        case .unsupported: return "This server did not advertise a compatible prompt capability."
        case .incompatible: return "The server returned unsupported prompt messages. No model or chat action was taken."
        }
    }
}

struct CustomMCPPromptArgument: Equatable, Identifiable, Sendable {
    let name: String
    let description: String?
    let required: Bool
    var id: String { CustomMCPProfile.digest(name) }
}

/// User-selected prompt metadata, never an instruction to the host/model.
/// Only exact advertised string arguments may be sent to this prompt.
struct CustomMCPPromptDescriptor: Equatable, Identifiable, Sendable {
    let name: String
    let title: String?
    let description: String?
    let arguments: [CustomMCPPromptArgument]
    let descriptor: String
    var id: String { CustomMCPProfile.digest(name) }
    var fingerprint: String { CustomMCPProfile.digest(descriptor) }

    static func validName(_ name: String, maximum: Int = 256) -> Bool {
        (1...maximum).contains(name.utf8.count) &&
        !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || CharacterSet.whitespacesAndNewlines.contains($0) || $0.properties.generalCategory == .format })
    }

    init(_ raw: [String: Any]) throws {
        guard let name = raw["name"] as? String, Self.validName(name) else { throw CustomMCPPromptIssue.incompatible }
        let title = try CustomMCPResourceDescriptor.label(raw["title"], maximum: 512)
        let description = try CustomMCPResourceDescriptor.label(raw["description"], maximum: 4096, allowLineBreaks: true)
        var arguments: [CustomMCPPromptArgument] = []
        var seen = Set<String>()
        if let value = raw["arguments"] {
            guard let list = value as? [[String: Any]], list.count <= 24 else { throw CustomMCPPromptIssue.incompatible }
            for argument in list {
                guard let key = argument["name"] as? String, Self.validName(key, maximum: 128),
                      seen.insert(key).inserted else { throw CustomMCPPromptIssue.incompatible }
                let detail = try CustomMCPResourceDescriptor.label(argument["description"], maximum: 1024, allowLineBreaks: true)
                let required: Bool
                if let value = argument["required"] {
                    guard CustomMCPSchema.boolean(value), let boolean = value as? Bool else { throw CustomMCPPromptIssue.incompatible }
                    required = boolean
                } else { required = false }
                arguments.append(.init(name: key, description: detail, required: required))
            }
        }
        let data = try JSONSerialization.data(withJSONObject: raw, options: [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes])
        guard data.count <= 32 * 1024 else { throw CustomMCPProblem.oversized }
        self.name = name; self.title = title; self.description = description; self.arguments = arguments
        descriptor = String(decoding: data, as: UTF8.self)
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.name.utf8.elementsEqual(rhs.name.utf8) && lhs.descriptor.utf8.elementsEqual(rhs.descriptor.utf8)
    }

    func checkedArguments(_ values: [String: String]) throws -> String {
        var bytes = 0
        for (key, value) in values {
            guard let argument = arguments.first(where: { $0.name.utf8.elementsEqual(key.utf8) }),
                  value.utf8.count <= 4096,
                  !ReviewedPluginTextSafety.unsafe(value,allowLineBreaks:true),
                  !argument.required || !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { throw CustomMCPPromptIssue.arguments }
            bytes += key.utf8.count + value.utf8.count
            guard bytes <= 16 * 1024 else { throw CustomMCPPromptIssue.arguments }
        }
        guard arguments.filter(\.required).allSatisfy({ field in values.keys.contains(where: { $0.utf8.elementsEqual(field.name.utf8) }) })
        else { throw CustomMCPPromptIssue.arguments }
        return try CustomMCPTransport.arguments(CustomMCPSchema.fragment(values))
    }

    var auditTool: CustomMCPTool {
        .init(name: "prompts.get", description: description ?? "Get one advertised server prompt", descriptor: descriptor)
    }
}

struct CustomMCPPromptCatalog: Equatable, Identifiable, Sendable {
    let id = UUID()
    let owner: UUID
    let definition: CustomMCPDefinition
    let server: CustomMCPServerSnapshot
    let scope: CustomMCPScope
    let origin: CustomMCPResultOrigin?
    let prompts: [CustomMCPPromptDescriptor]
    let excludedCount: Int
}

struct CustomMCPPromptGrant: Equatable, Identifiable, Sendable {
    let id = UUID()
    let catalogID: UUID
    let fingerprint: String
    let scope: CustomMCPScope
}

/// Prompt messages are never installed as actual user/assistant/system
/// messages. Keep only the inert text with an explicitly advertised role
/// label, and discard all image/audio/resource/other content without fetch.
enum CustomMCPPromptPresentation {
    static func outcome(_ result: [String: Any], prompt: CustomMCPPromptDescriptor) throws -> CustomMCPOutcome {
        guard let messages = result["messages"] as? [[String: Any]], messages.count <= 32 else { throw CustomMCPPromptIssue.incompatible }
        var text: [[String: Any]] = []
        var withheld = 0
        for message in messages {
            guard let role = message["role"] as? String, ["user", "assistant"].contains(role),
                  let content = message["content"] as? [String: Any], let type = content["type"] as? String
            else { throw CustomMCPPromptIssue.incompatible }
            if type == "text" {
                guard let value = content["text"] as? String, value.utf8.count <= CustomMCPTransport.responseLimit else { throw CustomMCPPromptIssue.incompatible }
                text.append(["type": "text", "text": "[Advertised \(role) message · untrusted prompt text]\n" + value, "advertisedRole": role])
            } else {
                withheld += 1
            }
        }
        var presentation: [String: Any] = ["promptName": prompt.name, "content": text,
                                           "nonTextMessagesWithheld": withheld,
                                           "serverReturnedEmptyMessages": messages.isEmpty]
        if let description = try CustomMCPResourceDescriptor.label(result["description"], maximum: 4096, allowLineBreaks: true) {
            presentation["description"] = description
        }
        let data = try JSONSerialization.data(withJSONObject: presentation, options: [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes])
        guard data.count <= CustomMCPTransport.responseLimit else { throw CustomMCPProblem.oversized }
        return .completed(String(decoding: data, as: UTF8.self), isError: false)
    }
}
