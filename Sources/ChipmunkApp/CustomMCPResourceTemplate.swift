import Foundation

/// Deliberately narrow RFC 6570 level-1 string subset: a static opaque URI
/// with one or more simple {variable} expressions. No reserved expansion,
/// query/path operators, slicing, explode, lists, completion or model input.
struct CustomMCPResourceTemplateDescriptor: Equatable, Identifiable, Sendable {
    private enum Segment: Equatable, Sendable { case literal(String), variable(String) }
    let uriTemplate: String
    let name: String
    let title: String?
    let description: String?
    let mimeType: String?
    let variables: [String]
    let descriptor: String
    private let segments: [Segment]
    var id: String { CustomMCPProfile.digest(uriTemplate) }
    var fingerprint: String { CustomMCPProfile.digest(descriptor) }

    enum Issue: LocalizedError {
        case unsupported, values
        var errorDescription: String? {
            switch self {
            case .unsupported: return "Only bounded resource templates with static URI scheme/authority and simple {variable} expressions are supported."
            case .values: return "Enter every advertised variable manually, up to 256 UTF-8 bytes each. Ambiguous dot-segment values and control characters are not allowed."
            }
        }
    }

    private static func unreserved(_ byte: UInt8) -> Bool {
        (65...90).contains(byte) || (97...122).contains(byte) || (48...57).contains(byte) || [45, 46, 95, 126].contains(byte)
    }
    private static func literalByte(_ byte: UInt8) -> Bool {
        unreserved(byte) || Array(":/?#[]@!$&'()*+,;=%".utf8).contains(byte)
    }
    private static func variableName(_ name: String) -> Bool {
        guard (1...64).contains(name.utf8.count), let first = name.utf8.first,
              (65...90).contains(first) || (97...122).contains(first) || first == 95 else { return false }
        return name.utf8.allSatisfy { (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 95 }
    }

    private static func parse(_ template: String) throws -> ([Segment], [String]) {
        guard (1...CustomMCPResourceDescriptor.maxURIBytes).contains(template.utf8.count),
              template.utf8.allSatisfy({ (33...126).contains($0) }),
              let firstExpression = template.firstIndex(of: "{"),
              let colon = template.firstIndex(of: ":"), colon < firstExpression else { throw Issue.unsupported }
        // A dynamic scheme or authority would change the apparent destination.
        // Even though the app never follows this URI, restrict dynamic parts
        // to a static authority's path/query/fragment or an opaque scheme body.
        let schemeBody = template[template.index(after: colon)...]
        if schemeBody.hasPrefix("//") {
            let authorityStart = template.index(colon, offsetBy: 3)
            let authorityEnd = template[authorityStart...].firstIndex(where: { "/?#".contains($0) }) ?? template.endIndex
            guard firstExpression >= authorityEnd else { throw Issue.unsupported }
        }
        var cursor = template.startIndex
        var parts: [Segment] = [], names: [String] = [], count = 0
        while cursor < template.endIndex {
            let next = template[cursor...].firstIndex(where: { $0 == "{" || $0 == "}" }) ?? template.endIndex
            if cursor < next {
                let literal = String(template[cursor..<next])
                guard literal.utf8.allSatisfy(literalByte) else { throw Issue.unsupported }
                parts.append(.literal(literal))
            }
            if next == template.endIndex { break }
            guard template[next] == "{", let close = template[template.index(after: next)...].firstIndex(of: "}") else { throw Issue.unsupported }
            let name = String(template[template.index(after: next)..<close])
            guard variableName(name), count < 16 else { throw Issue.unsupported }
            count += 1; parts.append(.variable(name))
            if !names.contains(name) {
                guard names.count < 8 else { throw Issue.unsupported }
                names.append(name)
            }
            cursor = template.index(after: close)
        }
        guard !names.isEmpty else { throw Issue.unsupported }
        let example = parts.map { segment in
            switch segment { case .literal(let value): return value; case .variable: return "x" }
        }.joined()
        guard CustomMCPResourceDescriptor.validURI(example) else { throw Issue.unsupported }
        return (parts, names)
    }

    init(_ object: [String: Any]) throws {
        guard let raw = object["uriTemplate"] as? String else { throw Issue.unsupported }
        let parsed = try Self.parse(raw)
        guard let name = try CustomMCPResourceDescriptor.label(object["name"], maximum: 512, required: true) else { throw Issue.unsupported }
        let title = try CustomMCPResourceDescriptor.label(object["title"], maximum: 512)
        let description = try CustomMCPResourceDescriptor.label(object["description"], maximum: 4096, allowLineBreaks: true)
        let mimeType = try CustomMCPResourceDescriptor.label(object["mimeType"], maximum: 256)
        let bytes = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes])
        guard bytes.count <= 32 * 1024 else { throw CustomMCPProblem.oversized }
        uriTemplate = raw; self.name = name; self.title = title; self.description = description; self.mimeType = mimeType
        variables = parsed.1; segments = parsed.0; descriptor = String(decoding: bytes, as: UTF8.self)
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.uriTemplate.utf8.elementsEqual(rhs.uriTemplate.utf8) && lhs.descriptor.utf8.elementsEqual(rhs.descriptor.utf8)
    }

    func expanded(_ values: [String: String]) throws -> CustomMCPResourceDescriptor {
        guard Set(values.keys) == Set(variables) else { throw Issue.values }
        for value in values.values {
            guard (1...256).contains(value.utf8.count), value != ".", value != "..",
                  !ReviewedPluginTextSafety.unsafe(value) else { throw Issue.values }
        }
        let uri = segments.map { segment -> String in
            switch segment {
            case .literal(let literal): return literal
            case .variable(let key):
                return (values[key] ?? "").utf8.map { byte in
                    Self.unreserved(byte) ? String(UnicodeScalar(byte)) : String(format: "%%%02X", byte)
                }.joined()
            }
        }.joined()
        guard CustomMCPResourceDescriptor.validURI(uri) else { throw Issue.values }
        var item: [String: Any] = ["uri": uri, "name": name, "resourceTemplateFingerprint": fingerprint]
        if let title { item["title"] = title }; if let description { item["description"] = description }; if let mimeType { item["mimeType"] = mimeType }
        return try CustomMCPResourceDescriptor(item, templateFingerprint: fingerprint)
    }
}
