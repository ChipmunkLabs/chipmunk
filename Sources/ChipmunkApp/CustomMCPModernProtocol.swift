import Foundation
import CoreFoundation

/// Explicit protocol selection. Old definitions retain the handshake mode;
/// Chipmunk never probes another protocol or falls back after a failure.
enum CustomMCPProtocolMode: String, Codable, Equatable, CaseIterable, Sendable {
    case legacyHandshake = "legacy-handshake"
    case stateless2026 = "2026-07-28"

    var label: String {
        switch self {
        case .legacyHandshake: return "Handshake · 2025 MCP"
        case .stateless2026: return "Stateless · 2026-07-28"
        }
    }
}

/// Manual Streamable HTTP tools, exact resource reads and prompt retrieval subset of the 2026-07-28 specification. No
/// MRTR/elicitation, task extension, subscriptions, remote authorization or
/// automatic version fallback is advertised. Every request is independent.
/// https://modelcontextprotocol.io/specification/2026-07-28/server/discover
/// https://modelcontextprotocol.io/specification/2026-07-28/basic/transports/streamable-http
struct CustomMCPModernProtocol {
    typealias Object = [String: Any]
    static let version = "2026-07-28"
    static let serverInfoKey = "io.modelcontextprotocol/serverInfo"

    static var requestMetadata: Object {
        ["io.modelcontextprotocol/protocolVersion": version,
         "io.modelcontextprotocol/clientInfo": ["name": "Chipmunk", "version": "1.0"],
         "io.modelcontextprotocol/clientCapabilities": Object()]
    }

    static func requireComplete(_ result: Object) throws {
        guard let type = result["resultType"] as? String else { throw CustomMCPProblem.malformed }
        if type == "input_required" { throw CustomMCPProblem.unsupportedInteraction }
        guard type == "complete" else { throw CustomMCPProblem.malformed }
    }

    /// Cache hints are validated but never used for authorization or stale
    /// tool reuse. Each invocation still performs fresh discovery and listing.
    static func requireCacheHints(_ result: Object) throws {
        guard let scope = result["cacheScope"] as? String, ["private", "public"].contains(scope),
              let ttl = result["ttlMs"] as? NSNumber, CFGetTypeID(ttl) != CFBooleanGetTypeID(),
              ttl.doubleValue.isFinite, ttl.doubleValue.rounded(.towardZero) == ttl.doubleValue,
              (0...9_007_199_254_740_991).contains(ttl.doubleValue) else { throw CustomMCPProblem.malformed }
    }

    static func reportedIdentity(_ result: Object) throws -> Any? {
        guard let raw = result["_meta"] else { return nil }
        guard let meta = raw as? Object else { throw CustomMCPProblem.malformed }
        return meta[serverInfoKey]
    }

    static func snapshot(_ result: Object, capability: String = "tools") throws -> CustomMCPServerSnapshot {
        try requireComplete(result)
        try requireCacheHints(result)
        guard let versions = result["supportedVersions"] as? [String], (1...16).contains(versions.count),
              Set(versions).count == versions.count, versions.contains(version),
              versions.allSatisfy({ (1...32).contains($0.utf8.count) && $0.utf8.allSatisfy { (48...57).contains($0) || $0 == 45 } }),
              let capabilities = result["capabilities"] as? Object, ["tools", "resources", "prompts"].contains(capability), capabilities[capability] is Object
        else {
            if capability == "resources" { throw CustomMCPResourceIssue.unsupported }
            if capability == "prompts" { throw CustomMCPPromptIssue.unsupported }
            throw CustomMCPProblem.malformed
        }
        var info = Object()
        if let identity = try reportedIdentity(result) { info["serverInfo"] = identity }
        return try CustomMCPServerSnapshot(protocolVersion: version, info: info, capabilities: capabilities,
                                           supportedVersions: versions.sorted())
    }

    static func verifyReportedIdentity(_ result: Object, server: CustomMCPServerSnapshot) throws {
        guard let identity = try reportedIdentity(result) else { return }
        // ServerInfo is optional/self-reported, not an authentication claim.
        // If discovery included it, a contradictory stamped response stops
        // the reviewed workflow. Absent identity stays visibly unverified.
        let reported = try CustomMCPServerSnapshot(protocolVersion: version, info: ["serverInfo": identity], capabilities: [:])
        if let expected = server.identityFingerprint, reported.identityFingerprint != expected {
            throw CustomMCPProblem.stale
        }
    }
}
