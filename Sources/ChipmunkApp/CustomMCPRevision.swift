import Foundation

/// One local, inactive rollback slot for a plugin. It contains only the
/// former local definition/templates; never a discovery, enablement, pending
/// approval, receipt body, server session, or process state. Private saved
/// arguments retain their original scope and never appear in review/export.
struct CustomMCPRevisionSnapshot: Codable, Equatable, Sendable {
    let definition: CustomMCPDefinition
    let profiles: [CustomMCPProfile]
    var id: UUID { definition.id }

    var valid: Bool {
        definition.valid && Set(profiles.map(\.id)).count == profiles.count &&
        profiles.allSatisfy { profile in
            profile.valid && profile.definitionID == definition.id && profile.endpoint.utf8.elementsEqual(definition.endpoint.utf8) &&
            profiles.filter { $0.scope == profile.scope && $0.name.caseInsensitiveCompare(profile.name) == .orderedSame }.count == 1
        }
    }

    /// Compare exact canonical serialized bytes, not Swift String's Unicode
    /// canonical equivalence or an editable display label.
    func exactlyMatches(_ other: Self) -> Bool {
        guard let a = try? Self.exactBytes(self), let b = try? Self.exactBytes(other) else { return false }
        return a == b
    }

    static func exactBytes<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    var summary: CustomMCPRevisionSummary {
        .init(definition: definition, workspaceTemplates: profiles.filter { $0.scope == .workspace }.count,
              projectTemplates: profiles.filter { $0.scope != .workspace }.count)
    }
}

/// Review metadata contains only global definition identity and counts, not
/// another project's profile names, IDs, arguments, scopes or tool digests.
struct CustomMCPRevisionSummary: Equatable, Sendable {
    let definition: CustomMCPDefinition
    let workspaceTemplates: Int
    let projectTemplates: Int
    var total: Int { workspaceTemplates + projectTemplates }
}

struct CustomMCPRevisionPreview: Equatable, Identifiable, Sendable {
    enum Kind: Equatable, Sendable {
        case update, rollback, forget
        var title: String {
            switch self {
            case .update: return "Review local plugin revision"
            case .rollback: return "Review rollback to previous local revision"
            case .forget: return "Review forgetting the rollback slot"
            }
        }
    }
    let id = UUID()
    let kind: Kind
    let current: CustomMCPRevisionSummary
    let replacement: CustomMCPRevisionSummary?
    let previous: CustomMCPRevisionSummary?
    /// Only the newly selected data-only manifest (not saved arguments).
    let incomingManifest: String?
    let manifestFingerprint: String?
    let scope = CustomMCPScope.workspace
    let expires = Date().addingTimeInterval(300)
}

/// Process-local claim with exact private before/after snapshots. It is kept
/// out of the observable review object so cross-scope template content
/// cannot accidentally be displayed.
struct CustomMCPRevisionClaim {
    let preview: CustomMCPRevisionPreview
    let current: CustomMCPRevisionSnapshot
    let replacement: CustomMCPRevisionSnapshot?
    let previous: CustomMCPRevisionSnapshot?
}

enum CustomMCPRevisionIssue: LocalizedError, Equatable {
    case workspaceRequired, wrongPlugin, noPrevious, sameManifest, capacity, stale
    var errorDescription: String? {
        switch self {
        case .workspaceRequired: return "Local plugin revisions affect every project. Open Manage Custom Plugins from the workspace, not from a project."
        case .wrongPlugin: return "The selected manifest name does not exactly match this installed plugin."
        case .noPrevious: return "This plugin has no retained previous revision."
        case .sameManifest: return "This is the same canonical manifest as the installed local revision."
        case .capacity: return "The local rollback storage or profile limit would be exceeded. Forget an unneeded previous revision or reduce templates before retrying; nothing was changed."
        case .stale: return "The local plugin, profiles or rollback slot changed. Review the revision again."
        }
    }
}
