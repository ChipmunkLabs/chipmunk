import ChipmunkCore
import Foundation
import CryptoKit

/// The exact accepted generated alternative and its originally reviewed
/// source versions. This is metadata, not an approval or a capability.
struct ProjectSubagentCandidateOrigin: Codable, Equatable {
    let reviewID: UUID
    let resultID: UUID
    let scope: ProjectSubagentScope
    let rawDigest: Data
    let sources: [ProjectSubagentSourceReceipt]
    let changes: [ProjectSubagentCandidatePacket.Change]

    var valid: Bool {
        let sourceKeys = sources.map { CodingExactPath.key($0.path) }, changeKeys = changes.map { CodingExactPath.key($0.path) }
        return scope.valid && rawDigest.count == 32 &&
            (1...ProjectBatchSelection.maxFiles).contains(sources.count) &&
            Set(sources.map(\.path)).count == sources.count && sources.allSatisfy(\.valid) &&
            (1...sources.count).contains(changes.count) && changes.allSatisfy(\.valid) &&
            Set(changes.map(\.path)).count == changes.count &&
            changeKeys == sourceKeys.filter(Set(changeKeys).contains) &&
            changes.reduce(0, { $0 + $1.replacementBytes }) <= ProjectBatchSelection.maxBytes
    }

    func matches(_ record: ProjectSubagentRecord) -> Bool {
        guard valid, record.id == reviewID, record.valid, record.phase != .working,
              record.scope == scope, record.reviewFormat == .patchCandidates,
              record.sourceReceipts == sources,
              let result = record.results.first(where: { $0.id == resultID && $0.state == .complete }),
              let packet = result.candidate, packet.accepted else { return false }
        return rawDigest == packet.rawDigest && changes == packet.changes
    }

    func matches(root: ProjectFolderScope, endpoint: LocalAPIEndpoint, originals: [ProjectFile], edits: [ProjectEdit]) -> Bool {
        guard valid, ProjectSubagentScope(root: root, endpoint: endpoint) == scope,
              originals.count == sources.count, edits.count == changes.count else { return false }
        let receipts = originals.map(ProjectSubagentSourceReceipt.init)
        return sources.allSatisfy(receipts.contains) && changes.allSatisfy { expected in
            edits.contains { edit in
                CodingExactPath.same(edit.file.id, expected.path) && edit.replacement.utf8.count == expected.replacementBytes &&
                    Data(SHA256.hash(data: Data(edit.replacement.utf8))) == expected.replacementDigest &&
                    sources.contains(ProjectSubagentSourceReceipt(edit.file))
            }
        }
    }

    /// The batch journal independently records exact original and intended
    /// bytes. Verify those before interpreting its actual recovery state.
    func matches(_ journal: ProjectBatchRecord) -> Bool {
        guard valid, journal.valid, journal.rootIdentity == scope.project,
              journal.entries.count == changes.count else { return false }
        return changes.allSatisfy { expected in
            journal.entries.contains { entry in
                CodingExactPath.same(entry.id, expected.path) && entry.intended.utf8.count == expected.replacementBytes &&
                    Data(SHA256.hash(data: Data(entry.intended.utf8))) == expected.replacementDigest &&
                    sources.contains(ProjectSubagentSourceReceipt(entry.original.file))
            }
        }
    }
}

/// Immutable link from one owner-selected alternative to the normal local
/// pending-edit or batch action ID. Outcomes are derived from actual retained
/// Activity/recovery evidence, never inferred from candidate validity.
struct ProjectSubagentCandidateDecision: Identifiable, Codable, Equatable {
    enum Kind: String, Codable { case singleEdit, batch }
    let id: UUID
    let origin: ProjectSubagentCandidateOrigin
    let kind: Kind
    let created: Date

    var valid: Bool {
        origin.valid && (Date.distantPast...Date.distantFuture).contains(created) &&
            (kind == .singleEdit ? origin.changes.count == 1 : origin.changes.count >= 2)
    }

    enum Observation: String {
        case pending = "Awaiting explicit edit approval"
        case previewed = "Review prepared; no applied receipt"
        case applied = "Replacement bytes verified after apply"
        case declined = "Declined before apply"
        case expired = "Approval expired before apply"
        case notApplied = "No remaining replacements reported"
        case rolledBack = "Batch rolled back"
        case needsRecovery = "Needs exact recovery review"
        case interrupted = "Interrupted; inspect actual files"
        case undone = "Recorded batch reversed"
        case acknowledged = "Recovery acknowledgement recorded"
        case unknown = "No matching retained outcome evidence"
        case mismatch = "Receipt association does not match"
    }

    @MainActor
    func observation(actions: ProjectActions) -> Observation {
        // A read-only competing or damaged journal is not current action
        // authority. Historical inspection has a separate projection.
        guard actions.batchJournalIssue == nil else { return .unknown }
        // Both batch and durable single-edit actions use the exact
        // original action ID as their recovery journal ID. Prefer that
        // persisted evidence over an earlier historical Activity event.
        if let journal = actions.batchRecords.first(where: { $0.id == id }) {
            guard origin.matches(journal) else { return .mismatch }
            switch journal.state {
            case .applying, .interrupted: return .interrupted
            case .applied: return .applied
            case .notApplied: return .notApplied
            case .rolledBack: return .rolledBack
            case .needsRecovery: return .needsRecovery
            case .undone: return .undone
            case .acknowledged: return .acknowledged
            }
        }
        if let pending = actions.pending, pending.id == id {
            return pending.candidateOrigin == origin ? .pending : .mismatch
        }
        let events = actions.events.filter { $0.requestID == id }
        guard !events.isEmpty else { return .unknown }
        guard events.allSatisfy({ $0.candidateOrigin == origin }) else { return .mismatch }
        // Activity stores newest events first. Only actual terminal evidence
        // can establish a past apply. A started action without terminal log
        // is intentionally uncertain.
        for event in events {
            switch event.label {
            case "Applied":
                // A durable action whose retained journal is absent cannot
                // establish its exact current recovery association from an
                // Activity label alone. Only legacy single edits predate
                // the transaction pointer and have a historical receipt.
                return kind == .singleEdit && event.transactionRecordID == nil ? .applied : .unknown
            case "Declined": return .declined
            case "Expired": return .expired
            case "Needs attention": return .needsRecovery
            case "Stopped":
                // The central one-shot eligibility preflight explicitly
                // records a stop before any action starts. Mere absence of
                // Started in a bounded Activity log is not sufficient.
                if event.transactionRecordID == nil,
                   event.detail == "Approval stopped before any action began; review again.",
                   !events.contains(where: { $0.label == "Started" || $0.label == "Applied" || $0.transactionRecordID != nil }) {
                    return .notApplied
                }
                return kind == .batch ? .notApplied : .interrupted
            case "Interrupted", "Started": return .interrupted
            default: continue
            }
        }
        return .previewed
    }

    @MainActor
    func activityEventID(actions: ProjectActions) -> UUID? {
        actions.events.first(where: { $0.requestID == id && $0.candidateOrigin == origin })?.id
    }
}
