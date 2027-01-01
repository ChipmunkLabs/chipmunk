import Foundation

/// A runbook is only an ordered collection of existing local tool profiles.
/// It has no embedded instructions, executable code, args, grants or model
/// outputs. Missing profiles make it unusable rather than silently changing
/// the meaning or order of a saved procedure.
struct CustomMCPRunbook: Codable, Equatable, Identifiable, Sendable {
    static let maxSteps = 8
    static let maxSaved = 24
    let id: UUID
    let name: String
    let scope: CustomMCPScope
    let profileIDs: [UUID]

    var valid: Bool {
        CustomMCPProfile.validLabel(name) && (2...Self.maxSteps).contains(profileIDs.count)
    }
}

/// Redacted correlation metadata stored with each separately approved call.
/// No runbook is resumed or redispatched from an audit record.
struct CustomMCPRunbookLink: Codable, Equatable, Hashable, Sendable {
    let runbookID: UUID
    let runID: UUID
    let step: Int
    let total: Int

    var valid: Bool {
        (2...CustomMCPRunbook.maxSteps).contains(total) && (1...total).contains(step)
    }
}

/// The current execution state is deliberately process-local. Its exact
/// profile/discovery snapshot and scope must survive unchanged on each step.
/// Restarting Chipmunk forgets this state and all session grants; only the
/// separate per-call audit can indicate what was already sent or uncertain.
struct CustomMCPRunbookRun: Equatable, Identifiable, Sendable {
    enum Phase: Equatable, Sendable {
        case ready
        case reviewing(UUID)
        case running(UUID)
        case reviewResult(UUID)
        case completed
        case stopped

        var terminal: Bool { self == .completed || self == .stopped }
        var callID: UUID? {
            switch self {
            case .reviewing(let id), .running(let id), .reviewResult(let id): return id
            default: return nil
            }
        }
    }

    let id = UUID()
    let runbook: CustomMCPRunbook
    let origin: CustomMCPResultOrigin?
    let profiles: [CustomMCPProfile]
    let discoveryIDs: [UUID]
    var phase: Phase = .ready
    /// Call identifiers are appended only after the durable audit claim.
    var callIDs: [UUID] = []

    var nextIndex: Int { callIDs.count }
    var nextProfile: CustomMCPProfile? { profiles.indices.contains(nextIndex) ? profiles[nextIndex] : nil }
    var nextLink: CustomMCPRunbookLink? {
        guard nextProfile != nil else { return nil }
        return .init(runbookID: runbook.id, runID: id, step: nextIndex + 1, total: profiles.count)
    }

    func matches(_ preview: CustomMCPPreview) -> Bool {
        guard let link = preview.runbookLink, link.valid, link.runID == id,
              link.runbookID == runbook.id, link.total == profiles.count,
              profiles.indices.contains(link.step - 1),
              profiles[link.step - 1].id == preview.profileID,
              discoveryIDs[link.step - 1] == preview.discovery,
              preview.scope == runbook.scope, preview.origin == origin else { return false }
        switch phase {
        case .reviewing(let id): return id == preview.id && link.step == nextIndex + 1
        case .running(let id): return id == preview.id && callIDs.last == id && link.step == nextIndex
        default: return false
        }
    }
}
