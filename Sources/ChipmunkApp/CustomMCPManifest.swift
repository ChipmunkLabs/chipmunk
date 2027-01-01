import Darwin
import Foundation
import UniformTypeIdentifiers

/// A Chipmunk-specific data-only exchange format. This is not an MCP server
/// bundle, registry server.json, executable, OAuth configuration or installer.
struct CustomMCPManifest: Encodable, Equatable, Sendable {
    struct Template: Encodable, Equatable, Sendable {
        let name: String
        let tool: String
        let descriptorDigest: String

        var valid: Bool {
            CustomMCPProfile.validLabel(name) && CustomMCPProfile.validTool(tool) && CustomMCPProfile.validDigest(descriptorDigest)
        }
    }
    enum Issue: LocalizedError {
        case format, size, conflict
        var errorDescription: String? {
            switch self {
            case .format: return "This is not a valid data-only .chipplugin manifest. Unknown fields, executable instructions and remote endpoints are not allowed."
            case .size: return "Plugin manifests are limited to 64 KiB and 24 profile templates."
            case .conflict: return "Import requires a unique plugin name and free profile slots. To replace an existing local revision, use its separate reviewed Update action."
            }
        }
    }

    static let maximum = 64 * 1024
    static let maxTemplates = 24
    static let identifier = "chipmunk-local-mcp"
    static var contentType: UTType { UTType(filenameExtension: "chipplugin") ?? .data }
    let format: String
    let version: Int
    let name: String
    let endpoint: String
    let profiles: [Template]
    let protocolMode: CustomMCPProtocolMode?
    var mode: CustomMCPProtocolMode { protocolMode ?? .legacyHandshake }

    init(name: String, endpoint: String, profiles: [Template], mode: CustomMCPProtocolMode = .legacyHandshake) throws {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard profiles.count <= Self.maxTemplates else { throw Issue.size }
        guard CustomMCPProfile.validLabel(title), profiles.allSatisfy(\.valid),
              Set(profiles.map { $0.name.lowercased() }).count == profiles.count
        else { throw Issue.format }
        self.format = Self.identifier; self.version = mode == .legacyHandshake ? 1 : 2
        protocolMode = mode == .legacyHandshake ? nil : mode
        self.name = title
        do { self.endpoint = try CustomMCPEndpoint(endpoint).url.absoluteString }
        catch { throw Issue.format }
        self.profiles = profiles
        _ = try encoded()
    }

    /// Strict key allowlist before decoding. No silently ignored authority,
    /// executable paths, args, project membership, credentials or metadata.
    static func decode(_ data: Data) throws -> Self {
        guard !data.isEmpty else { throw Issue.format }
        guard data.count <= maximum else { throw Issue.size }
        do { try CustomMCPStrictJSON.validateObject(data, maxBytes: maximum) }
        catch { throw Issue.format }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["format"] as? String == identifier, let version = object["version"] as? Int,
              object["version"].map(CustomMCPSchema.boolean) == false,
              let name = object["name"] as? String, let endpoint = object["endpoint"] as? String,
              let profiles = object["profiles"] as? [[String: Any]] else { throw Issue.format }
        let mode: CustomMCPProtocolMode
        switch version {
        case 1:
            guard Set(object.keys) == ["format", "version", "name", "endpoint", "profiles"] else { throw Issue.format }
            mode = .legacyHandshake
        case 2:
            guard Set(object.keys) == ["format", "version", "name", "endpoint", "profiles", "protocolMode"],
                  object["protocolMode"] as? String == CustomMCPProtocolMode.stateless2026.rawValue else { throw Issue.format }
            mode = .stateless2026
        default: throw Issue.format
        }
        guard profiles.count <= maxTemplates else { throw Issue.size }
        let templates = try profiles.map { profile -> Template in
            guard Set(profile.keys) == ["name", "tool", "descriptorDigest"],
                  let name = profile["name"] as? String, let tool = profile["tool"] as? String,
                  let digest = profile["descriptorDigest"] as? String else { throw Issue.format }
            return Template(name: name, tool: tool, descriptorDigest: digest)
        }
        return try Self(name: name, endpoint: endpoint, profiles: templates, mode: mode)
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        let data = try encoder.encode(self)
        guard data.count <= Self.maximum else { throw Issue.size }
        return data
    }

    /// Fingerprint the exact canonical data-only manifest shown to the owner,
    /// not a claim about publisher identity or server authenticity.
    func canonicalFingerprint() throws -> String {
        CustomMCPProfile.digest(String(decoding: try encoded(), as: UTF8.self))
    }

    var exportName: String {
        let cleaned = name.components(separatedBy: CharacterSet(charactersIn: "/:\\").union(.controlCharacters))
            .joined(separator: "-").trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return (cleaned.isEmpty ? "Chipmunk plugin" : String(cleaned.prefix(80))) + ".chipplugin"
    }

    static func read(_ url: URL) throws -> Self {
        // The file picker selects a single regular local manifest, never a
        // directory, symlink, alias, executable bundle or streaming device.
        guard url.isFileURL, url.pathExtension.lowercased() == "chipplugin" else { throw Issue.format }
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW)
        guard fd >= 0 else { throw Issue.format }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw Issue.format }
        guard info.st_size > 0, info.st_size <= maximum else { throw Issue.size }
        let bytes = try file.read(upToCount: maximum + 1) ?? Data()
        return try decode(bytes)
    }

    func write(to url: URL) throws {
        guard url.isFileURL, url.pathExtension.lowercased() == "chipplugin" else { throw Issue.format }
        let bytes = try encoded()
        let destination = try ReviewedPrivateExportDestination.prepare(url, bytes: bytes, fileExtension: "chipplugin", limit: Self.maximum)
        try destination.publish(bytes)
    }
}

struct CustomMCPImportPreview: Equatable, Identifiable, Sendable {
    let id = UUID()
    let manifest: CustomMCPManifest
    let scope: CustomMCPScope
    let expires = Date().addingTimeInterval(300)
}
