import Foundation
import CryptoKit

/// An explicit applied-candidate → fresh verification-only setup. It does
/// not run a check, transfer an approval, infer test success, or regenerate
/// code. The current changed bytes must still equal the reviewed candidate,
/// and every unchanged original reference must still be exactly versioned.
@MainActor
enum ProjectSubagentCandidateVerificationHandoff {
    static func prepare(decision: ProjectSubagentCandidateDecision, history: ProjectSubagentHistory,
                        actions: ProjectActions, index: ProjectIndex, currentScope: ProjectSubagentScope) throws -> ProjectCodePlanHandoff {
        let origin = decision.origin
        guard actions.batchJournalIssue == nil, decision.valid, origin.scope == currentScope,
              index.root.identity == currentScope.project,
              decision.observation(actions: actions) == .applied,
              history.candidateDecision(decision.id, in: currentScope) == decision,
              let record = history.report(origin.reviewID, in: currentScope), origin.matches(record) else {
            throw ProjectProblem("A matching actual applied candidate receipt is required before preparing candidate-specific verification.")
        }
        return try history.withCandidateActionAuthorization(decision.id, origin: origin) {
            guard actions.batchJournalIssue == nil, decision.observation(actions: actions) == .applied,
                  (1...ProjectBatchSelection.maxFiles).contains(origin.sources.count),
                  Set(origin.sources.map { CodingExactPath.key($0.path) }).isSubset(of: Set(index.entries.filter { !$0.missing }.map(\.codingPathKey))) else {
                throw ProjectProblem("The applied receipt or its originally reviewed files are no longer available.")
            }
            let files = try origin.sources.map { original in
                let current = try index.root.read(original.path)
                if let replacement = origin.changes.first(where: { CodingExactPath.same($0.path, original.path) }) {
                    guard current.byteCount == replacement.replacementBytes,
                          Data(SHA256.hash(data: Data(current.text.utf8))) == replacement.replacementDigest else {
                        throw ProjectProblem("The current candidate file differs from the exact applied replacement: " + original.path + ". Start a fresh review.")
                    }
                } else {
                    guard ProjectSubagentSourceReceipt(current) == original else {
                        throw ProjectProblem("An unchanged original reference changed after the candidate review: " + original.path + ". Start a fresh review.")
                    }
                }
                return current
            }
            guard files.reduce(0, { $0 + $1.byteCount + $1.id.utf8.count }) <= ProjectBatchSelection.maxBytes else {
                throw ProjectProblem("The current reviewed verification sources exceed the 48 KB guided setup limit.")
            }
            let handoff = ProjectCodePlanHandoff(goal: record.brief, root: index.root, indexID: index.snapshot,
                sources: files.enumerated().map { .init(id: $0.offset + 1, file: $0.element) }, verificationOnly: true)
            try handoff.validate(in: index)
            return handoff
        }
    }
}
