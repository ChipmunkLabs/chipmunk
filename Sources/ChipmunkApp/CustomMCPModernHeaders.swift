import Foundation
import CoreFoundation

/// Exact values mirrored into HTTP headers for a manually reviewed modern
/// MCP call. Values are wire-encoded (including a Base64 sentinel when
/// required) and shown with the corresponding parsed JSON in the review.
/// They never become durable audit metadata.
struct CustomMCPMirroredHeader: Equatable, Identifiable, Sendable {
    let name: String
    let value: String
    let propertyPath: [String]
    var id: String { name.lowercased() }
}

/// MCP 2026-07-28 Streamable HTTP parameter-header subset. Only statically
/// reachable primitive schema properties can mirror values into the fixed
/// Mcp-Param-* namespace. No arbitrary header, reference resolution, external
/// URL lookup, interpolation or caller-supplied wire header is accepted.
/// Spec: https://modelcontextprotocol.io/specification/2026-07-28/basic/transports/streamable-http#custom-headers-from-tool-parameters
struct CustomMCPModernHeaders {
    enum Kind: String, Sendable { case string, integer, boolean }
    struct Template: Equatable, Sendable {
        let name: String
        let path: [String]
        let kind: Kind
    }

    static let maxCount = 24
    static let maxHeaderBytes = 8192
    static let maxTotalHeaderBytes = 16 * 1024
    private static let tokenCharacters = Set("!#$%&'*+-.^_`|~0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ".utf8)
    private static let literalKeywords = Set(["enum", "const", "default", "examples", "example", "$comment", "description", "title"])

    static func templates(schema: [String: Any]) throws -> [Template] {
        var output: [Template] = [], names = Set<String>(), visited = 0
        func walk(_ value: Any, path: [String]?, depth: Int) throws {
            visited += 1
            guard depth <= 24, visited <= 4096 else { throw CustomMCPProblem.oversized }
            if let object = value as? [String: Any] {
                if let annotation = object["x-mcp-header"] {
                    guard let path, !path.isEmpty,
                          let name = annotation as? String, (1...64).contains(name.utf8.count),
                          name.utf8.allSatisfy(tokenCharacters.contains), names.insert(name.lowercased()).inserted,
                          let type = object["type"] as? String, let kind = Kind(rawValue: type),
                          output.count < maxCount else { throw CustomMCPProblem.malformed }
                    output.append(.init(name: "Mcp-Param-" + name, path: path, kind: kind))
                }
                for key in object.keys.sorted() {
                    guard let child = object[key], key != "x-mcp-header", !literalKeywords.contains(key) else { continue }
                    if key == "properties", let properties = child as? [String: Any] {
                        for property in properties.keys.sorted() {
                            guard let subschema = properties[property] else { continue }
                            // Only a chain of properties preserves reachability.
                            try walk(subschema, path: path.map { $0 + [property] }, depth: depth + 1)
                        }
                    } else {
                        // Annotation below arrays, composition, refs/defs or
                        // other schema locations is forbidden. Scan to detect
                        // rather than silently treating it as a safe path.
                        try walk(child, path: nil, depth: depth + 1)
                    }
                }
            } else if let list = value as? [Any] {
                for element in list { try walk(element, path: nil, depth: depth + 1) }
            }
        }
        try walk(schema, path: [], depth: 0)
        return output.sorted { $0.name.lowercased() < $1.name.lowercased() }
    }

    static func encode(_ text: String) -> String {
        let bytes = Array(text.utf8)
        let sentinel = text.hasPrefix("=?base64?") && text.hasSuffix("?=")
        // Also encode empty values and tabs conservatively to avoid HTTP
        // framework trimming/normalization; decoded value remains exact.
        let plain = !bytes.isEmpty && bytes.allSatisfy { (32...126).contains($0) }
            && bytes.first != 32 && bytes.last != 32 && !sentinel
        return plain ? text : "=?base64?" + Data(bytes).base64EncodedString() + "?="
    }

    static func mirrored(_ templates: [Template], arguments: [String: Any]) throws -> [CustomMCPMirroredHeader] {
        guard templates.count <= maxCount else { throw CustomMCPProblem.oversized }
        var output: [CustomMCPMirroredHeader] = [], total = 0
        for template in templates {
            var value: Any? = arguments
            for element in template.path {
                value = (value as? [String: Any])?[element]
            }
            guard let value, !(value is NSNull) else { continue }
            let text: String
            switch template.kind {
            case .string:
                guard let string = value as? String else { throw CustomMCPProblem.argumentField(template.path.last ?? "header") }
                text = string
            case .boolean:
                guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { throw CustomMCPProblem.argumentField(template.path.last ?? "header") }
                text = number.boolValue ? "true" : "false"
            case .integer:
                guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                      number.doubleValue.isFinite, number.doubleValue.rounded(.towardZero) == number.doubleValue,
                      abs(number.doubleValue) <= 9_007_199_254_740_991 else { throw CustomMCPProblem.argumentField(template.path.last ?? "header") }
                text = String(Int64(number.doubleValue))
            }
            let encoded = encode(text)
            guard encoded.utf8.count <= maxHeaderBytes else { throw CustomMCPProblem.oversized }
            total += template.name.utf8.count + encoded.utf8.count
            guard total <= maxTotalHeaderBytes else { throw CustomMCPProblem.oversized }
            output.append(.init(name: template.name, value: encoded, propertyPath: template.path))
        }
        return output
    }
}
