import CryptoKit
import Foundation

enum CustomMCPScope: Codable, Equatable, Hashable, Sendable {
    case workspace
    case project(UUID)

    static func current(projects: ChatProjects, chatID: String?) -> Self? {
        guard projects.valid else { return nil }
        if let project = projects.project(for: chatID) {
            // A loopback MCP server may forward data outside the Mac.
            guard project.localOnly != true else { return nil }
            return .project(project.id)
        }
        return .workspace
    }

    var label: String {
        switch self {
        case .workspace: return "Workspace manual"
        case .project(let id): return "Project " + String(id.uuidString.prefix(8))
        }
    }
}

/// A locally saved template, not an authorization. Every launch starts with
/// zero enabled profiles; explicit session enablement and per-call approval
/// are separate actions. Profiles are never imported in portable backups.
struct CustomMCPProfile: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let name: String
    let definitionID: UUID
    let endpoint: String
    let tool: String
    let descriptorDigest: String
    let scope: CustomMCPScope
    let savedArguments: String?
    let serverFingerprint: String?

    init(id: UUID, name: String, definitionID: UUID, endpoint: String, tool: String, descriptorDigest: String,
         scope: CustomMCPScope, savedArguments: String?, serverFingerprint: String? = nil) {
        self.id = id; self.name = name; self.definitionID = definitionID; self.endpoint = endpoint
        self.tool = tool; self.descriptorDigest = descriptorDigest; self.scope = scope
        self.savedArguments = savedArguments; self.serverFingerprint = serverFingerprint
    }

    static func digest(_ descriptor: String) -> String {
        SHA256.hash(data: Data(descriptor.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    static func validDigest(_ digest: String) -> Bool {
        digest.count == 64 && digest.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    static func validTool(_ name: String) -> Bool {
        (1...128).contains(name.utf8.count) && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "_.-".contains($0)) }
    }
    static func validLabel(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 80 && name.utf8.count <= 512 && name == name.trimmingCharacters(in: .whitespacesAndNewlines)
        && !ReviewedPluginTextSafety.unsafe(name)
    }
    var valid: Bool {
        Self.validLabel(name) && Self.validTool(tool) && Self.validDigest(descriptorDigest)
            && (try? CustomMCPEndpoint(endpoint).url.absoluteString) == endpoint
            && (savedArguments.map { original in (try? CustomMCPTransport.arguments(original)).map { $0.utf8.elementsEqual(original.utf8) } ?? false } ?? true)
            && (serverFingerprint.map(Self.validDigest) ?? true)
    }
    func matches(_ definition: CustomMCPDefinition, tool: CustomMCPTool, server: CustomMCPServerSnapshot, scope: CustomMCPScope) -> Bool {
        definition.id == definitionID && definition.endpoint == endpoint
            && tool.name == self.tool && Self.digest(tool.descriptor) == descriptorDigest && self.scope == scope
            && (serverFingerprint.map { $0 == server.fingerprint } ?? true)
    }
}

enum CustomMCPAuditState: String, Codable, Equatable, Sendable {
    case approved, dispatching, completed, toolError, notSent, uncertain
    var label: String {
        switch self {
        case .approved: return "Approved, not dispatched"
        case .dispatching: return "Dispatch began"
        case .completed: return "Server returned a response"
        case .toolError: return "Server reported an error"
        case .notSent: return "Not dispatched"
        case .uncertain: return "Outcome uncertain"
        }
    }
    var terminal: Bool { self != .approved && self != .dispatching }
}

/// The durable audit intentionally excludes endpoint URL, arguments, results,
/// secrets, pasted text and provider identity. It records the approved tool
/// name, opaque plug-in/project IDs and descriptor hash, not its behavior.
struct CustomMCPAuditRecord: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let definitionID: UUID
    let definitionRevisionID: UUID?
    let operation: CustomMCPInvocationKind?
    let resourceGrantID: UUID?
    let promptGrantID: UUID?
    let tool: String
    let profileID: UUID?
    let scope: CustomMCPScope
    let descriptorDigest: String
    let serverFingerprint: String?
    let runbookLink: CustomMCPRunbookLink?
    let approvedAt: Date
    var dispatchAt: Date?
    var finishedAt: Date?
    var state: CustomMCPAuditState

    init(_ preview: CustomMCPPreview, at date: Date = Date()) {
        id = preview.id
        definitionID = preview.definition.id
        definitionRevisionID = preview.definition.revisionID
        operation = preview.operation
        resourceGrantID = preview.resourceGrantID
        promptGrantID = preview.promptGrantID
        tool = preview.tool.name
        profileID = preview.profileID
        scope = preview.scope
        // Template variables are caller-supplied arguments, not advertised
        // metadata. Even their deterministic hash is withheld from durable
        // receipts; the exact expansion/payload remains a one-shot memory gate.
        descriptorDigest = preview.resourceTemplate?.fingerprint ?? CustomMCPProfile.digest(preview.tool.descriptor)
        serverFingerprint = preview.server.fingerprint
        runbookLink = preview.runbookLink
        approvedAt = date
        state = .approved
    }
    var valid: Bool {
        CustomMCPProfile.validTool(tool) && CustomMCPProfile.validDigest(descriptorDigest)
            && validOperation
            && (runbookLink.map { $0.valid && profileID != nil } ?? true)
            && (serverFingerprint.map(CustomMCPProfile.validDigest) ?? true)
            && approvedAt.timeIntervalSinceReferenceDate.isFinite
            && (dispatchAt.map { $0.timeIntervalSinceReferenceDate.isFinite && $0 >= approvedAt } ?? true)
            && (finishedAt.map { $0.timeIntervalSinceReferenceDate.isFinite && $0 >= (dispatchAt ?? approvedAt) } ?? true)
            && (state.terminal == (finishedAt != nil))
            && (state == .approved ? dispatchAt == nil : true)
            && (state == .notSent ? dispatchAt == nil : true)
            && ([.dispatching, .completed, .toolError, .uncertain].contains(state) ? dispatchAt != nil : true)
    }
    private var validOperation: Bool {
        switch operation {
        case .resourceRead?, .resourceTemplateRead?:
            return tool == "resources.read" && profileID == nil && runbookLink == nil && promptGrantID == nil
                && ((scope == .workspace) == (resourceGrantID == nil))
        case .promptGet?:
            return tool == "prompts.get" && profileID == nil && runbookLink == nil && resourceGrantID == nil
                && ((scope == .workspace) == (promptGrantID == nil))
        case nil:
            return resourceGrantID == nil && promptGrantID == nil
        }
    }

    mutating func begin(at date: Date = Date()) {
        dispatchAt = max(date, approvedAt)
        state = .dispatching
    }
    mutating func finish(_ outcome: CustomMCPAuditState, at date: Date = Date()) {
        state = outcome
        finishedAt = max(date, dispatchAt ?? approvedAt)
    }
}
