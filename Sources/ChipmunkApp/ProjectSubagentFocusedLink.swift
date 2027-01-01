import Foundation
import CryptoKit

/// Immutable local provenance for a fresh candidate task from selected
/// owner-assessed hypotheses. This does not confirm a defect or authorize
/// tools, edits, tests or additional source disclosure.
struct ProjectSubagentFocusedLink: Codable, Equatable {
    struct Judgment: Codable, Equatable {
        let id: UUID
        let key: ProjectSubagentAssessment.Key
        let disposition: ProjectSubagentAssessment.Judgment
        let receiptDigest: Data
        init(_ assessment: ProjectSubagentAssessment) throws {
            id = assessment.id; key = assessment.key; disposition = assessment.judgment
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
            receiptDigest = Data(SHA256.hash(data: try encoder.encode(assessment)))
        }
        var valid: Bool { key.digest.count == 32 && key.findingID > 0 && disposition != .dismissed && receiptDigest.count == 32 }
        func matches(_ assessment: ProjectSubagentAssessment) -> Bool {
            assessment.valid && (try? Judgment(assessment)) == self
        }
    }
    let originID: UUID
    let originDigest: Data
    let judgments: [Judgment]
    let requiredPaths: [String]
    let protectedSources: [ProjectSubagentSourceReceipt]

    init(parent: ProjectSubagentRecord, selected: [ProjectSubagentAssessment], required: Set<String>) throws {
        originID = parent.id; originDigest = try ProjectSubagentInvestigationLink.fingerprint(parent)
        guard let receipts = parent.sourceReceipts else { throw ProjectProblem("Original source receipts are unavailable.") }
        protectedSources = receipts
        judgments = try selected.map(Judgment.init)
        requiredPaths = parent.paths.filter { CodingExactPath.contains(required, $0) }
        guard matches(parent) else { throw ProjectProblem("The selected owner judgments do not match the original located findings.") }
    }

    func valid(for recordID: UUID?, forwarded: [ProjectSubagentSourceReceipt]?) -> Bool {
        guard recordID.map({ $0 != originID }) ?? true, originDigest.count == 32,
              (1...5).contains(judgments.count), judgments.allSatisfy({ $0.valid && $0.key.recordID == originID }),
              Set(judgments.map(\.id)).count == judgments.count, Set(judgments.map(\.key)).count == judgments.count,
              (1...ProjectQuestion.maxFiles).contains(protectedSources.count), protectedSources.allSatisfy(\.valid),
              Set(protectedSources.map { Data($0.path.utf8) }).count == protectedSources.count,
              (1...5).contains(requiredPaths.count), Set(requiredPaths.map { Data($0.utf8) }).count == requiredPaths.count,
              let forwarded, (1...ProjectBatchSelection.maxFiles).contains(forwarded.count),
              forwarded.allSatisfy({ protectedSources.contains($0) }),
              requiredPaths.allSatisfy({ path in forwarded.contains(where: { $0.path.utf8.elementsEqual(path.utf8) }) }) else { return false }
        return true
    }

    func matches(_ parent: ProjectSubagentRecord) -> Bool {
        guard parent.id == originID, parent.phase != .working, parent.reviewFormat == .sourceLocated,
              parent.sourceReceipts == protectedSources,
              (try? ProjectSubagentInvestigationLink.fingerprint(parent)) == originDigest else { return false }
        let keys = Set(judgments.map(\.key)), findings = ProjectSubagentAssessmentFinding.list(parent).filter { keys.contains($0.key) }
        return findings.count == judgments.count && Set(findings.map { Data($0.path.utf8) }) == Set(requiredPaths.map { Data($0.utf8) })
    }

    @MainActor func validateCurrent(history: ProjectSubagentHistory, scope: ProjectSubagentScope) throws {
        let parent = try history.currentReportForEvidence(originID, in: scope)
        let current = history.findingAssessments(for: originID, in: scope)
        guard matches(parent), judgments.allSatisfy({ prior in current.contains(where: prior.matches) }) else {
            throw ProjectProblem("The selected owner judgment or original report changed. Prepare a new focused task.")
        }
    }
}
