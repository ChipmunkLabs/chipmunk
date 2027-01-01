import Foundation
import CoreFoundation

/// Non-tool operations use a distinct audit kind and grant. The ordinary
/// tool name/descriptor cannot authorize or masquerade as a resource read.
enum CustomMCPInvocationKind: String, Codable, Equatable, Sendable {
    case resourceRead = "resource-read"
    case resourceTemplateRead = "resource-template-read"
    case promptGet = "prompt-get"
}

enum CustomMCPResourceIssue: LocalizedError {
    case catalog, invalidURI, incompatible, grant, changed, unsupported
    var errorDescription: String? {
        switch self {
        case .catalog: return "Open the exact local resource catalog in this scope first."
        case .invalidURI: return "The advertised resource identifier is invalid or exceeds the local size limit."
        case .incompatible: return "The server returned resource data for a different identifier or an unsupported content shape. Nothing was added to the draft."
        case .grant: return "Enable this exact resource for this project session before reviewing a read."
        case .changed: return "The resource catalog, descriptor or server changed. Browse and review again."
        case .unsupported: return "This server did not advertise a compatible resource capability."
        }
    }
}

/// URI strings are opaque server identifiers, never local file paths, browser
/// URLs, navigation destinations, or requests to a resource host. Only the
/// manually configured numeric loopback MCP endpoint receives the exact URI.
struct CustomMCPResourceDescriptor: Equatable, Identifiable, Sendable {
    static let maxURIBytes = 2048
    let uri: String
    let name: String
    let title: String?
    let description: String?
    let mimeType: String?
    let size: Int64?
    let descriptor: String
    /// Only internally synthesized template expansions receive this binding.
    let templateFingerprint: String?
    var id: String { CustomMCPProfile.digest(uri) }
    var fingerprint: String { CustomMCPProfile.digest(descriptor) }

    static func validURI(_ uri: String) -> Bool {
        guard (1...maxURIBytes).contains(uri.utf8.count),
              !uri.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || CharacterSet.whitespacesAndNewlines.contains($0) || $0.properties.generalCategory == .format }),
              let colon = uri.firstIndex(of: ":"), colon != uri.startIndex
        else { return false }
        let scheme = Array(uri[..<colon].utf8)
        guard let first = scheme.first, (65...90).contains(first) || (97...122).contains(first),
              scheme.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || [43, 45, 46].contains($0) })
        else { return false }
        let bytes = Array(uri.utf8)
        for index in bytes.indices where bytes[index] == 37 { // percent escape
            guard index + 2 < bytes.count,
                  [bytes[index + 1], bytes[index + 2]].allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }) else { return false }
        }
        return true
    }

    static func label(_ raw: Any?, maximum: Int, required: Bool = false, allowLineBreaks: Bool = false) throws -> String? {
        guard let raw else {
            if required { throw CustomMCPProblem.malformed }
            return nil
        }
        guard let text = raw as? String, text.utf8.count <= maximum,
              !required || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !ReviewedPluginTextSafety.unsafe(text,allowLineBreaks:allowLineBreaks)
        else { throw CustomMCPProblem.malformed }
        return text
    }

    init(_ object: [String: Any], templateFingerprint: String? = nil) throws {
        guard let uri = object["uri"] as? String, Self.validURI(uri) else { throw CustomMCPResourceIssue.invalidURI }
        guard let name = try Self.label(object["name"], maximum: 512, required: true) else { throw CustomMCPProblem.malformed }
        let title = try Self.label(object["title"], maximum: 512)
        let description = try Self.label(object["description"], maximum: 4096, allowLineBreaks: true)
        let mimeType = try Self.label(object["mimeType"], maximum: 256)
        let size: Int64?
        if let raw = object["size"] {
            guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  number.doubleValue.isFinite, (0...9_007_199_254_740_991).contains(number.doubleValue),
                  number.doubleValue.rounded(.towardZero) == number.doubleValue else { throw CustomMCPProblem.malformed }
            size = number.int64Value
        } else { size = nil }
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes])
        guard data.count <= 32 * 1024 else { throw CustomMCPProblem.oversized }
        if let templateFingerprint {
            guard CustomMCPProfile.validDigest(templateFingerprint), object["resourceTemplateFingerprint"] as? String == templateFingerprint else { throw CustomMCPProblem.malformed }
        }
        self.uri = uri; self.name = name; self.title = title; self.description = description; self.mimeType = mimeType; self.size = size
        self.templateFingerprint = templateFingerprint
        descriptor = String(decoding: data, as: UTF8.self)
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.uri.utf8.elementsEqual(rhs.uri.utf8) && lhs.descriptor.utf8.elementsEqual(rhs.descriptor.utf8) && lhs.templateFingerprint == rhs.templateFingerprint
    }

    /// Compatibility carrier for the existing one-shot preview/audit UI;
    /// the resource variant of transport dispatch never calls tools/call or
    /// interprets this descriptor as an input schema.
    var auditTool: CustomMCPTool {
        .init(name: "resources.read", description: description ?? "Read one advertised server resource", descriptor: descriptor)
    }
}

struct CustomMCPResourceCatalog: Equatable, Identifiable, Sendable {
    let id = UUID()
    let owner: UUID
    let definition: CustomMCPDefinition
    let server: CustomMCPServerSnapshot
    let scope: CustomMCPScope
    let origin: CustomMCPResultOrigin?
    let resources: [CustomMCPResourceDescriptor]
    let excludedCount: Int
    var templates: [CustomMCPResourceTemplateDescriptor] = []
    var isTemplateCatalog = false
}

struct CustomMCPResourceGrant: Equatable, Identifiable, Sendable {
    let id = UUID()
    let catalogID: UUID
    let fingerprint: String
    let scope: CustomMCPScope
}

/// Retain only inert textual content for the exact reviewed URI. Binary
/// blobs are never decoded, displayed, persisted, or placed in a chat;
/// a different returned URI is withheld rather than broadening the read.
enum CustomMCPResourcePresentation {
    static func outcome(_ result: [String: Any], requested: CustomMCPResourceDescriptor) throws -> CustomMCPOutcome {
        guard let contents = result["contents"] as? [[String: Any]], contents.count <= 32 else { throw CustomMCPResourceIssue.incompatible }
        var text: [[String: Any]] = []
        var withheldBinary = 0
        for item in contents {
            guard let uri = item["uri"] as? String, uri.utf8.elementsEqual(requested.uri.utf8),
                  (item["text"] == nil) != (item["blob"] == nil) else { throw CustomMCPResourceIssue.incompatible }
            _ = try CustomMCPResourceDescriptor.label(item["mimeType"], maximum: 256)
            if let raw = item["text"] {
                guard let value = raw as? String, value.utf8.count <= CustomMCPTransport.responseLimit else { throw CustomMCPResourceIssue.incompatible }
                text.append(["type": "text", "text": value])
            } else {
                guard let blob = item["blob"] as? String, blob.utf8.count <= CustomMCPTransport.responseLimit else { throw CustomMCPResourceIssue.incompatible }
                // Do not decode or retain the binary value.
                withheldBinary += 1
            }
        }
        let presentation: [String: Any] = ["resourceURI": requested.uri, "content": text,
                                           "binaryBlocksWithheld": withheldBinary,
                                           "serverReturnedEmptyContents": contents.isEmpty]
        let data = try JSONSerialization.data(withJSONObject: presentation, options: [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes])
        guard data.count <= CustomMCPTransport.responseLimit else { throw CustomMCPProblem.oversized }
        return .completed(String(decoding: data, as: UTF8.self), isError: false)
    }
}
