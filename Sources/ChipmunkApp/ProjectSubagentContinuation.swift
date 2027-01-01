import Foundation
import CryptoKit

/// A durable, exact version receipt for a reviewed source. This is a digest
/// of the relative path, inode/version metadata and exact UTF-8 bytes; no
/// raw source, absolute paths or credentials are stored in review history.
struct ProjectSubagentSourceReceipt: Codable, Equatable {
    let path: String
    let digest: Data

    init(_ file: ProjectFile) {
        path = file.id
        var hash = SHA256()
        let header = "chipmunk-code-review-source-v1\0\(file.device)\0\(file.inode)\0\(file.mode)\0\(file.modifiedSeconds)\0\(file.modifiedNanos)\0\(file.id.utf8.count)\0\(file.byteCount)\0"
        hash.update(data: Data(header.utf8))
        hash.update(data: Data(file.id.utf8))
        hash.update(data: Data(file.text.utf8))
        digest = Data(hash.finalize())
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.path.utf8.elementsEqual(rhs.path.utf8) && lhs.digest == rhs.digest
    }
    var valid: Bool { ProjectFolderScope.permitted(path) && digest.count == 32 }
}

/// Continuations are separate immutable task records. A completed worker's
/// exact prior receipt is copied into the new record rather than requesting
/// that role again. Previous partial text is never used as new evidence.
struct ProjectSubagentContinuationLink: Codable, Equatable {
    let originID: UUID
    let retainedResultIDs: [UUID]

    func valid(for recordID: UUID, results: [ProjectSubagentResult]) -> Bool {
        guard recordID != originID,
              Set(retainedResultIDs).count == retainedResultIDs.count else { return false }
        let retained = results.filter { retainedResultIDs.contains($0.id) }
        return retained.map(\.id) == retainedResultIDs && retained.allSatisfy {
            $0.role != nil && $0.state == .complete
        }
    }
}

/// Ephemeral approved continuation proposal. The archive validates it again
/// against the latest original receipt before dispatch, so deleting a prior
/// review or forging a retained result cannot authorize a new request.
struct ProjectSubagentContinuation {
    let link: ProjectSubagentContinuationLink
    let scope: ProjectSubagentScope
    let modelName: String
    let retained: [ProjectSubagentResult]

    init(origin: ProjectSubagentRecord) {
        retained = origin.completedWorkers
        scope = origin.scope
        modelName = origin.modelName
        link = .init(originID: origin.id, retainedResultIDs: retained.map(\.id))
    }

    func startingResult(for role: ProjectSubagentRole) -> ProjectSubagentResult {
        retained.first { $0.role == role } ?? .init(role: role)
    }
}

/// Capture at the *review screen*, not when the approval button is clicked.
/// Switching the model, route, chat or project snapshot invalidates approval.
struct ProjectSubagentApproval {
    let scope: ProjectSubagentScope
    let modelName: String
    let sessionID: String?
    let source: UUID
    /// Ephemeral per-client identity only. Never part of durable reports or
    /// provider route history; a new explicit review can use a new client.
    let clientID: UUID?

    init(scope: ProjectSubagentScope, modelName: String, sessionID: String?, source: UUID, clientID: UUID? = nil) {
        self.scope = scope; self.modelName = modelName; self.sessionID = sessionID; self.source = source; self.clientID = clientID
    }

    func matches(scope currentScope: ProjectSubagentScope?, modelName currentModel: String,
                 sessionID currentSessionID: String?, source currentSource: UUID?, clientID currentClientID: UUID? = nil) -> Bool {
        scope == currentScope && modelName.utf8.elementsEqual(currentModel.utf8) &&
            sessionID == currentSessionID && source == currentSource && clientID == currentClientID
    }
}
