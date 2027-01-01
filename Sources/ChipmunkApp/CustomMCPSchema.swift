import CoreFoundation
import Foundation

/// A small client-side convenience layer over JSON Schema. This checks
/// ordinary shape constraints, not every 2020-12 keyword. Complex schemas
/// use raw JSON; the MCP server remains responsible for full validation.
struct CustomMCPFormField: Identifiable, Equatable {
    enum Kind: String { case string, integer, number, boolean }
    let name: String
    let kind: Kind
    let required: Bool
    let description: String
    let options: [String]
    var id: String { name }

    var initial: String {
        if let first = options.first { return first }
        switch kind {
        case .string: return ""
        case .integer, .number: return ""
        case .boolean: return "false"
        }
    }

    func value(_ text: String) throws -> Any {
        if kind == .string, options.isEmpty { return text }
        guard let value = try? JSONSerialization.jsonObject(with: Data(text.utf8), options: .fragmentsAllowed),
              CustomMCPSchema.typeMatches(kind.rawValue, value: value)
        else { throw CustomMCPProblem.argumentField(name) }
        if !options.isEmpty, !options.contains(try CustomMCPSchema.fragment(value)) {
            throw CustomMCPProblem.argumentField(name)
        }
        return value
    }
}

enum CustomMCPSchema {
    typealias Object = [String: Any]

    static func schema(_ tool: CustomMCPTool) throws -> Object {
        guard let descriptor = try? JSONSerialization.jsonObject(with: Data(tool.descriptor.utf8)) as? Object,
              let schema = descriptor["inputSchema"] as? Object,
              schema["type"] as? String == "object"
        else { throw CustomMCPProblem.malformed }
        return schema
    }

    static func fragment(_ value: Any) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys, .withoutEscapingSlashes])
        guard let text = String(data: data, encoding: .utf8) else { throw CustomMCPProblem.invalidArguments }
        return text
    }

    static func boolean(_ value: Any) -> Bool {
        guard let number = value as? NSNumber else { return false }
        return CFGetTypeID(number) == CFBooleanGetTypeID()
    }

    static func typeMatches(_ type: String, value: Any) -> Bool {
        switch type {
        case "object": return value is Object
        case "array": return value is [Any]
        case "string": return value is String
        case "null": return value is NSNull
        case "boolean": return boolean(value)
        case "number", "integer":
            guard let number = value as? NSNumber, !boolean(value), number.doubleValue.isFinite else { return false }
            return type == "number" || number.doubleValue.rounded(.towardZero) == number.doubleValue
        default: return true // Unrecognized constraints belong to the server.
        }
    }

    /// Only use typed controls when every advertised field has a small,
    /// primitive type and no composition/reference constraints. The raw JSON
    /// editor remains available for advanced schemas and additional fields.
    static func fields(_ tool: CustomMCPTool) throws -> [CustomMCPFormField]? {
        let root = try schema(tool)
        let rootAllowed = Set(["type", "properties", "required", "additionalProperties", "description", "title", "$schema"])
        guard Set(root.keys).isSubset(of: rootAllowed), ReviewedPluginTextSafety.schemaSafe(root) else { return nil }
        let properties = root["properties"] as? Object ?? [:]
        let required = root["required"] as? [String] ?? []
        guard !properties.isEmpty, properties.count <= 24,
              Set(required).isSubset(of: Set(properties.keys)), Set(required).count == required.count else { return nil }
        let allowedField = Set(["type", "title", "description", "enum", "minLength", "maxLength", "minimum", "maximum", "default", "x-mcp-header"])
        var result: [CustomMCPFormField] = []
        for key in properties.keys.sorted() {
            guard key.utf8.count <= 128, !ReviewedPluginTextSafety.unsafe(key),
                  let spec = properties[key] as? Object,
                  Set(spec.keys).isSubset(of: allowedField),
                  let type = spec["type"] as? String, let kind = CustomMCPFormField.Kind(rawValue: type) else { return nil }
            let description = spec["description"] as? String ?? ""
            guard description.utf8.count <= 1024, !ReviewedPluginTextSafety.unsafe(description,allowLineBreaks:true) else { return nil }
            var choices: [String] = []
            if let rawOptions = spec["enum"] {
                guard let values = rawOptions as? [Any], !values.isEmpty, values.count <= 40,
                      values.allSatisfy({ typeMatches(type, value: $0) }) else { return nil }
                choices = try values.map(fragment)
                guard choices.allSatisfy({ $0.utf8.count <= 1024 && !ReviewedPluginTextSafety.unsafe($0) }), Set(choices).count == choices.count else { return nil }
            }
            result.append(.init(name: key, kind: kind, required: required.contains(key), description: description, options: choices))
        }
        return result
    }

    static func arguments(_ fields: [CustomMCPFormField], values: [String: String], include: Set<String>, tool: CustomMCPTool) throws -> String {
        var object = Object()
        for field in fields where field.required || include.contains(field.name) {
            object[field.name] = try field.value(values[field.name] ?? field.initial)
        }
        let text = try fragment(object)
        return try checked(text, for: tool)
    }

    static func checked(_ text: String, for tool: CustomMCPTool) throws -> String {
        let canonical = try CustomMCPTransport.arguments(text)
        guard let object = try JSONSerialization.jsonObject(with: Data(canonical.utf8)) as? Object else {
            throw CustomMCPProblem.invalidArguments
        }
        try check(object, schema: schema(tool), path: "", depth: 0)
        return canonical
    }

    private static func check(_ value: Any, schema: Object, path: String, depth: Int) throws {
        guard depth <= 20 else { throw CustomMCPProblem.invalidArguments }
        let location = path.isEmpty ? "arguments" : String(path.prefix(128))
        func invalid() -> CustomMCPProblem { .argumentField(location) }
        if let type = schema["type"] as? String, !typeMatches(type, value: value) { throw invalid() }
        if let types = schema["type"] as? [String], !types.contains(where: { typeMatches($0, value: value) }) { throw invalid() }
        if let options = schema["enum"] as? [Any] {
            let current = try fragment(value)
            guard try options.contains(where: { try fragment($0) == current }) else { throw invalid() }
        }
        if let constant = schema["const"], try fragment(constant) != fragment(value) { throw invalid() }
        if let object = value as? Object {
            for required in schema["required"] as? [String] ?? [] where object[required] == nil {
                throw CustomMCPProblem.argumentField(String((path + "." + required).prefix(128)))
            }
            let properties = schema["properties"] as? Object ?? [:]
            for (key, child) in object {
                if let property = properties[key] as? Object {
                    try check(child, schema: property, path: path + "." + key, depth: depth + 1)
                } else if let additional = schema["additionalProperties"] as? Bool, !additional,
                          schema["patternProperties"] == nil {
                    throw CustomMCPProblem.argumentField(String((path + "." + key).prefix(128)))
                } else if let additional = schema["additionalProperties"] as? Object, schema["patternProperties"] == nil {
                    try check(child, schema: additional, path: path + "." + key, depth: depth + 1)
                }
            }
        }
        if let array = value as? [Any], let items = schema["items"] as? Object, schema["prefixItems"] == nil {
            for (index, item) in array.enumerated() { try check(item, schema: items, path: path + "[\(index)]", depth: depth + 1) }
        }
        if let text = value as? String {
            let count = text.unicodeScalars.count
            if let min = schema["minLength"] as? Int, count < min { throw invalid() }
            if let max = schema["maxLength"] as? Int, count > max { throw invalid() }
        }
        if let number = value as? NSNumber, !boolean(value), number.doubleValue.isFinite {
            if let minimum = schema["minimum"] as? NSNumber, !boolean(minimum), number.doubleValue < minimum.doubleValue { throw invalid() }
            if let maximum = schema["maximum"] as? NSNumber, !boolean(maximum), number.doubleValue > maximum.doubleValue { throw invalid() }
        }
    }
}
