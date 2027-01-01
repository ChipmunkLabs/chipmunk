import Foundation

/// Foundation CharacterSet.controlCharacters also contains the Unicode
/// format category, including natural Persian joiners and joined emoji.
/// Use scalar categories explicitly: reject bidi controls, Cc and format
/// controls except ZWNJ/ZWJ, never sanitize or rewrite advertised labels.
enum ReviewedPluginTextSafety {
    static func unsafe(_ text:String,allowLineBreaks:Bool=false)->Bool {
        text.unicodeScalars.contains { scalar in
            if scalar.properties.isBidiControl || (!allowLineBreaks && CharacterSet.newlines.contains(scalar)){return true}
            switch scalar.properties.generalCategory {
            case .control:return !(allowLineBreaks && [9,10,13].contains(scalar.value))
            case .format:return ![0x200c,0x200d].contains(scalar.value)
            default:return false
            }
        }
    }


    /// Inspect known JSON Schema metadata locations, not arbitrary
    /// enum/default/examples payload data. A whole advertised descriptor
    /// with unsafe human-facing labels is withheld, never rewritten.
    static func schemaSafe(_ raw:Any,depth:Int=0)->Bool {
        guard depth<=20 else{return false}
        if CustomMCPSchema.boolean(raw){return true} // Boolean sub-schema.
        guard let schema=raw as? [String:Any] else{return false}
        for key in ["title","description"] {
            if let raw=schema[key] {
                guard let text=raw as? String,!unsafe(text,allowLineBreaks:key=="description") else{return false}
            }
        }
        func names(_ raw:Any)->Bool {
            guard let values=raw as? [String] else{return false}
            return values.allSatisfy{!unsafe($0)}
        }
        if let required=schema["required"],!names(required){return false}
        for key in ["properties","patternProperties","$defs","definitions","dependentSchemas"] {
            if let raw=schema[key] {
                guard let values=raw as? [String:Any],values.keys.allSatisfy({!unsafe($0)}),
                      values.values.allSatisfy({schemaSafe($0,depth:depth+1)}) else{return false}
            }
        }
        if let raw=schema["dependentRequired"] {
            guard let values=raw as? [String:Any],values.keys.allSatisfy({!unsafe($0)}),
                  values.values.allSatisfy(names) else{return false}
        }
        if let raw=schema["dependencies"] {
            guard let values=raw as? [String:Any],values.keys.allSatisfy({!unsafe($0)}),
                  values.values.allSatisfy({names($0)||schemaSafe($0,depth:depth+1)}) else{return false}
        }
        for key in ["additionalProperties","additionalItems","unevaluatedProperties","unevaluatedItems","contains","propertyNames","not","if","then","else","contentSchema"] {
            if let value=schema[key],!schemaSafe(value,depth:depth+1){return false}
        }
        for key in ["allOf","anyOf","oneOf","prefixItems"] {
            if let raw=schema[key] {
                guard let values=raw as? [Any],values.allSatisfy({schemaSafe($0,depth:depth+1)}) else{return false}
            }
        }
        if let items=schema["items"] {
            if let values=items as? [Any] {
                guard values.allSatisfy({schemaSafe($0,depth:depth+1)}) else{return false}
            } else if !schemaSafe(items,depth:depth+1){return false}
        }
        return true
    }}

/// Advertised handshake metadata, not authentication. Even an exact match
/// does not prove that the loopback server is the same process or behaves as
/// advertised. It does make a changed name/version/capability contract fail
/// closed during the explicit rediscovery before a reviewed tool invocation.
struct CustomMCPServerSnapshot: Equatable, Sendable {
    let protocolVersion: String
    let name: String?
    let version: String?
    let capabilities: [String]
    let fingerprint: String
    let identityFingerprint: String?
    let supportedVersions: [String]?

    init(protocolVersion: String, info: [String: Any], capabilities: [String: Any], supportedVersions: [String]? = nil) throws {
        let server: [String: Any]?
        if let raw = info["serverInfo"] {
            guard let object = raw as? [String: Any] else { throw CustomMCPProblem.malformed }
            server = object
        } else {
            // Older incomplete loopback servers were admitted in previous
            // builds. Preserve explicit manual interoperability with them,
            // but make absence visible and bind it into the exact snapshot.
            server = nil
        }
        func label(_ value: Any?) throws -> String? {
            guard let value else { return nil }
            guard let text = value as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  text.utf8.count <= 512,
                  !ReviewedPluginTextSafety.unsafe(text) else { throw CustomMCPProblem.malformed }
            return text
        }
        let name = try label(server?["name"]), version = try label(server?["version"])
        if let raw=server?["title"] {
            guard let title=raw as? String,title.utf8.count<=512,!ReviewedPluginTextSafety.unsafe(title) else{throw CustomMCPProblem.malformed}
        }
        if let raw=server?["description"] {
            guard let description=raw as? String,description.utf8.count<=4096,
                  !ReviewedPluginTextSafety.unsafe(description,allowLineBreaks:true) else{throw CustomMCPProblem.malformed}
        }
        if server != nil, name == nil || version == nil { throw CustomMCPProblem.malformed }
        let keys = capabilities.keys.sorted()
        guard keys.count <= 64, keys.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 128 && !ReviewedPluginTextSafety.unsafe($0) })
        else { throw CustomMCPProblem.malformed }
        let serverValue: Any = server.map { $0 as Any } ?? NSNull()
        var exact: [String: Any] = ["protocolVersion": protocolVersion, "serverInfo": serverValue, "capabilities": capabilities]
        if let supportedVersions { exact["supportedVersions"] = supportedVersions }
        let data = try JSONSerialization.data(withJSONObject: exact, options: [.sortedKeys, .withoutEscapingSlashes])
        guard data.count <= 64 * 1024, let canonical = String(data: data, encoding: .utf8) else { throw CustomMCPProblem.oversized }
        self.protocolVersion = protocolVersion
        self.name = name
        self.version = version
        self.capabilities = keys
        fingerprint = CustomMCPProfile.digest(canonical)
        identityFingerprint = try server.map { value in
            let data = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes])
            guard let text = String(data: data, encoding: .utf8) else { throw CustomMCPProblem.malformed }
            return CustomMCPProfile.digest(text)
        }
        self.supportedVersions = supportedVersions
    }

    var displayName: String {
        guard let name, let version else { return "Server identity not provided" }
        return name + " · " + version
    }
}

/// Human-readable untrusted MCP hints. They never enable a tool, weaken
/// confirmation, make a write safe, or allow automatic replay.
struct CustomMCPToolHints: Equatable, Sendable {
    let readOnly: Bool?
    let destructive: Bool?
    let idempotent: Bool?
    let openWorld: Bool?
    let directCallSupported: Bool
    let hasOutputSchema: Bool

    init(descriptor: String) {
        let object = (try? JSONSerialization.jsonObject(with: Data(descriptor.utf8)) as? [String: Any]) ?? [:]
        let annotations = object["annotations"] as? [String: Any] ?? [:]
        func claim(_ key: String) -> Bool? {
            guard let value = annotations[key], CustomMCPSchema.boolean(value) else { return nil }
            return value as? Bool
        }
        readOnly = claim("readOnlyHint")
        destructive = claim("destructiveHint")
        idempotent = claim("idempotentHint")
        openWorld = claim("openWorldHint")
        hasOutputSchema = object["outputSchema"] is [String: Any]
        if let raw = object["execution"] {
            if let execution = raw as? [String: Any] {
                if let mode = execution["taskSupport"] {
                    directCallSupported = (mode as? String).map { ["optional", "forbidden"].contains($0) } ?? false
                } else { directCallSupported = true }
            } else { directCallSupported = false }
        } else { directCallSupported = true }
    }

    var labels: [String] {
        var result: [String] = []
        switch readOnly {
        case true?: result.append("Claims read-only")
        case false?: result.append("May modify state")
        case nil: result.append("Read-only not claimed")
        }
        if destructive == true { result.append("May destroy data") }
        else if destructive == false { result.append("Claims non-destructive") }
        if idempotent == true { result.append("Claims safe to repeat; no automatic retry") }
        else if idempotent == false { result.append("May not be safe to repeat") }
        if openWorld == true { result.append("May affect external systems") }
        else if openWorld == false { result.append("Claims bounded environment") }
        if hasOutputSchema { result.append("Advertises structured output schema") }
        if !directCallSupported { result.append("Requires unsupported task-augmented mode") }
        return result
    }
}
