import Foundation
import CryptoKit

/// A bounded, explicit evidence investigation lineage. Every round is a
/// wholly new set of reviewed source snapshots and independent model calls.
/// A prior model request is metadata only, never permission to read a file.
struct ProjectSubagentInvestigationLink: Codable, Equatable {
    struct AcceptedRequest: Codable, Equatable, Identifiable {
        let resultID: UUID
        let number: Int
        let path: String
        let requestDigest: Data
        var id: String { "R-" + resultID.uuidString + ":" + String(number) }

        init(resultID: UUID, number: Int, request: ProjectSubagentEvidenceRequest) throws {
            self.resultID = resultID; self.number = number; path = request.path
            requestDigest = try ProjectSubagentInvestigationLink.digest(request)
            guard valid else { throw ProjectProblem("Only an exact supported relative evidence request can be selected.") }
        }
        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.resultID == rhs.resultID && lhs.number == rhs.number && lhs.path.utf8.elementsEqual(rhs.path.utf8) && lhs.requestDigest == rhs.requestDigest
        }
        var valid: Bool {
            (1...ProjectSubagentEvidencePacket.maxEvidenceRequests).contains(number) &&
                (1...512).contains(path.utf8.count) && ProjectFolderScope.permitted(path) && requestDigest.count == 32
        }
        func matches(_ parent: ProjectSubagentRecord) -> Bool {
            guard valid, !parent.paths.contains(where: { $0.utf8.elementsEqual(path.utf8) }),
                  let result = parent.completedWorkers.first(where: { $0.id == resultID }),
                  let packet = result.evidence, packet.issue == nil,
                  packet.evidenceRequests.indices.contains(number - 1) else { return false }
            let request = packet.evidenceRequests[number - 1]
            return request.eligibleRelativePath && request.path.utf8.elementsEqual(path.utf8) &&
                (try? ProjectSubagentInvestigationLink.digest(request)) == requestDigest
        }
    }

    static let maxAdditionalRounds = 3
    let originID: UUID
    let originDigest: Data
    let round: Int
    let acceptedRequests: [AcceptedRequest]
    /// Exact source versions explicitly displayed and approved for the
    /// original follow-up round. Each later repeat has its own fresh source
    /// receipts; continuation retains the identical original round versions.
    let approvedSources: [ProjectSubagentSourceReceipt]
    var acceptedSearches: [ProjectSubagentAcceptedSearch]? = nil
    var searches: [ProjectSubagentAcceptedSearch] { acceptedSearches ?? [] }

    var acceptedPaths: Set<String> { Set(acceptedRequests.map(\.path) + searches.map(\.path)) }
    var summary: String {
        "Investigation follow-up round \(round)/\(Self.maxAdditionalRounds) · \(acceptedRequests.count) owner-selected missing-path request(s), \(searches.count) selected literal-search hit(s) · all independent calls require fresh approval"
    }
    func valid(for recordID: UUID?, paths: [String], currentSources: [ProjectSubagentSourceReceipt]?, repeatLink: ProjectSubagentRepeatLink?) -> Bool {
        guard recordID.map({ $0 != originID }) ?? true, originDigest.count == 32, (1...Self.maxAdditionalRounds).contains(round),
              (!acceptedRequests.isEmpty || !searches.isEmpty),
              acceptedRequests.count <= 6 * ProjectSubagentEvidencePacket.maxEvidenceRequests,
              searches.count <= 6 * ProjectSubagentEvidencePacket.maxEvidenceRequests,
              Set(searches.map(\.id)).count == searches.count, searches.allSatisfy(\.valid),
              searches.allSatisfy({ hit in approvedSources.contains(hit.source) }),
              Set(acceptedRequests.map(\.id)).count == acceptedRequests.count, acceptedRequests.allSatisfy(\.valid),
              (1...ProjectQuestion.maxFiles).contains(approvedSources.count), approvedSources.allSatisfy(\.valid),
              approvedSources.map({ CodingExactPath.key($0.path) }) == paths.map(CodingExactPath.key), let currentSources,
              currentSources.map({ CodingExactPath.key($0.path) }) == paths.map(CodingExactPath.key),
              Set(acceptedRequests.map { CodingExactPath.key($0.path) } + searches.map { CodingExactPath.key($0.path) })
                .isSubset(of: Set(paths.map(CodingExactPath.key))) else { return false }
        // A repeat of this exact round is explicitly reviewed on new source
        // versions. Otherwise the recorded initial approved versions must
        // remain exactly the current round's authority.
        return repeatLink != nil || currentSources == approvedSources
    }

    func matches(_ parent: ProjectSubagentRecord) -> Bool {
        guard parent.id == originID, parent.phase != .working, parent.valid,
              parent.reviewFormat == .sourceLocated, parent.sourceReceipts != nil,
              round == (parent.investigationLink?.round ?? 0) + 1,
              (try? Self.fingerprint(parent)) == originDigest else { return false }
        return acceptedRequests.allSatisfy { $0.matches(parent) } && searches.allSatisfy { $0.matches(parent) }
    }

    /// Stable immutable parent content, excluding mutable report title and
    /// updated date. Exact generated text and typed requests are bound by
    /// the digest, not inferred from a model-displayed title.
    static func fingerprint(_ parent: ProjectSubagentRecord) throws -> Data {
        struct Receipt: Encodable {
            let id: UUID
            let scope: ProjectSubagentScope
            let created: Date
            let phase: ProjectSubagentRecord.Phase
            let modelName: String
            let brief: String
            let paths: [String]
            let results: [ProjectSubagentResult]
            let issue: String?
            let execution: MiniTaskPlan.Execution?
            let sourceReceipts: [ProjectSubagentSourceReceipt]?
            let continuation: ProjectSubagentContinuationLink?
            let reviewFormat: ProjectSubagentReviewFormat?
            let workerSetups: [ProjectSubagentWorkerSetup]?
            let repeatLink: ProjectSubagentRepeatLink?
            let investigationLink: ProjectSubagentInvestigationLink?
        }
        return try digest(Receipt(id: parent.id, scope: parent.scope, created: parent.created, phase: parent.phase,
            modelName: parent.modelName, brief: parent.brief, paths: parent.paths, results: parent.results,
            issue: parent.issue, execution: parent.execution, sourceReceipts: parent.sourceReceipts,
            continuation: parent.continuation, reviewFormat: parent.reviewFormat, workerSetups: parent.workerSetups,
            repeatLink: parent.repeatLink, investigationLink: parent.investigationLink))
    }
    fileprivate static func digest<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return Data(SHA256.hash(data: try encoder.encode(value)))
    }
}

/// Ephemeral owner-approved path selection from the expansion sheet. It
/// cannot read anything, and changing the selected paths/root/route or the
/// retained parent receipt invalidates it. Only a later normal snapshot
/// review creates a source-bound round link and authorizes new calls.
@MainActor
struct ProjectSubagentInvestigationDraft {
    let originID: UUID
    let originDigest: Data
    let round: Int
    let accepted: [ProjectSubagentInvestigationLink.AcceptedRequest]
    var acceptedSearches: [ProjectSubagentAcceptedSearch] = []
    let scope: ProjectSubagentScope
    let root: ProjectFolderScope
    let indexID: UUID
    var acceptedPaths: Set<String> { Set(accepted.map(\.path) + acceptedSearches.map(\.path)) }

    static func prepare(setup: ProjectSubagentExpandedSetup, selected: Set<String>, index: ProjectIndex,
                        scope: ProjectSubagentScope, searchSelections: [ProjectSubagentSearchSelection] = []) throws -> Self? {
        try setup.validateSelected(selected, in: index, scope: scope, searchSelections: searchSelections)
        let searches = try setup.validatedSearches(searchSelections, selected: selected, in: index, scope: scope)
        let suggestions = setup.suggestions.filter { suggestion in
            suggestion.availability == .selectable && selected.contains(where: { $0.utf8.elementsEqual(suggestion.request.path.utf8) })
        }
        guard !suggestions.isEmpty || !searches.isEmpty else { return nil }
        let accepted = try suggestions.map { try ProjectSubagentInvestigationLink.AcceptedRequest(resultID: $0.resultID, number: $0.requestNumber, request: $0.request) }
        let nextRound = (setup.record.investigationLink?.round ?? 0) + 1
        guard nextRound <= ProjectSubagentInvestigationLink.maxAdditionalRounds else {
            throw ProjectProblem("This investigation reached its three explicit evidence follow-up rounds. Start a wholly new task if more work is needed.")
        }
        return .init(originID: setup.record.id, originDigest: try ProjectSubagentInvestigationLink.fingerprint(setup.record),
                     round: nextRound, accepted: accepted, acceptedSearches: searches, scope: scope, root: index.root, indexID: index.snapshot)
    }

    @discardableResult
    func validate(history: ProjectSubagentHistory, index: ProjectIndex, scope currentScope: ProjectSubagentScope,
                  names: Set<String>) throws -> ProjectSubagentRecord {
        guard currentScope == scope, index.root == root, index.snapshot == indexID,
              (1...ProjectQuestion.maxFiles).contains(names.count), (!accepted.isEmpty || !acceptedSearches.isEmpty),
              (1...ProjectSubagentInvestigationLink.maxAdditionalRounds).contains(round),
              acceptedPaths.allSatisfy({ path in
                  names.contains(where: { $0.utf8.elementsEqual(path.utf8) }) &&
                    index.entries.contains(where: { !$0.missing && $0.id.utf8.elementsEqual(path.utf8) })
              }) else {
            throw ProjectProblem("Keep the explicitly accepted evidence paths and exact original project/provider, or start a new independent draft.")
        }
        let parent = try history.currentReportForEvidence(originID, in: scope)
        guard try ProjectSubagentInvestigationLink.fingerprint(parent) == originDigest,
              parent.reviewFormat == .sourceLocated, parent.sourceReceipts != nil,
              round == (parent.investigationLink?.round ?? 0) + 1,
              accepted.allSatisfy({ $0.matches(parent) }), acceptedSearches.allSatisfy({ $0.matches(parent) }) else {
            throw ProjectProblem("The saved investigation requests changed. Review the current exact report before choosing more evidence.")
        }
        return parent
    }

    func link(for request: ProjectQuestion, history: ProjectSubagentHistory, index: ProjectIndex,
              scope: ProjectSubagentScope) throws -> ProjectSubagentInvestigationLink {
        let parent = try validate(history: history, index: index, scope: scope, names: Set(request.files.map(\.id)))
        guard request.root == root, request.source == indexID else {
            throw ProjectProblem("Review current source snapshots before starting this investigation round.")
        }
        guard acceptedSearches.allSatisfy({ hit in
            request.files.contains(where: { hit.matchesCurrent($0, parent: parent) })
        }) else { throw ProjectProblem("A selected literal-search hit changed. Run a new reviewed local search before choosing it.") }
        let link = ProjectSubagentInvestigationLink(originID: originID, originDigest: originDigest, round: round,
            acceptedRequests: accepted, approvedSources: request.files.map(ProjectSubagentSourceReceipt.init),
            acceptedSearches: acceptedSearches.isEmpty ? nil : acceptedSearches)
        guard link.valid(for: nil, paths: request.files.map(\.id), currentSources: link.approvedSources, repeatLink: nil) else {
            throw ProjectProblem("The selected investigation source authority is incomplete.")
        }
        return link
    }
}


/// Read-only source version differences between an exact retained parent
/// and its current investigation round. No source file is opened here.
struct ProjectSubagentInvestigationSourceChanges {
    struct Change: Identifiable {
        enum Kind: String { case added = "Added current evidence", removed = "Not selected this round", changed = "Source version changed", unchanged = "Same exact source version" }
        let path: String
        let kind: Kind
        var id: String { kind.rawValue + ":" + path }
    }
    let changes: [Change]
    init(parent: ProjectSubagentRecord, current: ProjectSubagentRecord) throws {
        guard current.matchesInvestigationParent(parent), let before = parent.sourceReceipts, let after = current.sourceReceipts else {
            throw ProjectProblem("Choose the exact retained investigation parent and current source receipts.")
        }
        let prior = Dictionary(uniqueKeysWithValues: before.map { (Data($0.path.utf8), $0) })
        let now = Set(after.map { Data($0.path.utf8) })
        changes = after.map { receipt in
            let kind: Change.Kind = prior[Data(receipt.path.utf8)].map { $0 == receipt ? .unchanged : .changed } ?? .added
            return .init(path: receipt.path, kind: kind)
        } + before.filter { !now.contains(Data($0.path.utf8)) }.map { .init(path: $0.path, kind: .removed) }
    }
    var label: String {
        let added = changes.filter { $0.kind == .added }.count, changed = changes.filter { $0.kind == .changed }.count
        let removed = changes.filter { $0.kind == .removed }.count, unchanged = changes.filter { $0.kind == .unchanged }.count
        return "\(added) added · \(changed) version changed · \(removed) removed · \(unchanged) unchanged"
    }
}
