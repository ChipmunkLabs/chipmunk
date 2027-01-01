import Foundation
import CryptoKit
import Combine
import ChipmunkCore
import SwiftUI

/// Scope history by the original project folder identity and local API
/// route. Neither the absolute project path nor endpoint URL is stored.
struct ProjectSubagentScope: Codable, Equatable {
    enum Provider: String, Codable {
        case apple = "Apple on device", local = "Local API"
    }
    let project: Data
    let route: Data
    let provider: Provider

    init(root: ProjectFolderScope, endpoint: LocalAPIEndpoint) {
        project = root.identity
        route = Data(SHA256.hash(data: Data(endpoint.url.absoluteString.utf8)))
        provider = endpoint.isOnDevice ? .apple : .local
    }

    var valid: Bool { project.count == 32 && route.count == 32 }
}

struct ProjectSubagentRecord: Identifiable, Codable, Equatable {
    enum Phase: String, Codable {
        case working = "In progress", finished = "Finished", interrupted = "Interrupted"
    }

    let id: UUID
    let scope: ProjectSubagentScope
    let created: Date
    var updated: Date
    var title: String
    let modelName: String
    let brief: String
    let paths: [String]
    var results: [ProjectSubagentResult]
    var phase: Phase
    var issue: String?
    var execution: MiniTaskPlan.Execution? = nil
    // Optional for older version-1 reports. Legacy reports are inspectable,
    // but cannot be continued without an original exact-source receipt.
    var sourceReceipts: [ProjectSubagentSourceReceipt]? = nil
    var continuation: ProjectSubagentContinuationLink? = nil
    var reviewFormat: ProjectSubagentReviewFormat? = nil
    var workerSetups: [ProjectSubagentWorkerSetup]? = nil
    var repeatLink: ProjectSubagentRepeatLink? = nil
    var investigationLink: ProjectSubagentInvestigationLink? = nil
    var focusedLink: ProjectSubagentFocusedLink? = nil

    var parallelLimit: Int { execution?.limit ?? 1 }
    var completedCount: Int { results.filter { $0.state == .complete }.count }
    var completedWorkers: [ProjectSubagentResult] { results.filter { $0.role != nil && $0.state == .complete } }
    var canRepeat: Bool { valid && phase != .working && sourceReceipts != nil && focusedLink == nil }
    var canContinue: Bool { valid && phase != .working && sourceReceipts != nil && completedCount < results.count }
    // A partial synthesis is never retained. The new synthesis, if present,
    // reflects the full newly completed set, not the old partial reports.
    var continuationCallCount: Int { results.count - completedWorkers.count }
    var status: String {
        if phase != .finished { return phase.rawValue }
        return completedCount == results.count ? "Complete" : "Partial"
    }

    var valid: Bool {
        let dates = Date.distantPast...Date.distantFuture
        let roles = results.compactMap(\.role)
        guard scope.valid, dates.contains(created), dates.contains(updated), updated >= created,
              Self.validTitle(title), (1...1024).contains(modelName.utf8.count),
              (1...4096).contains(brief.utf8.count), (1...ProjectQuestion.maxFiles).contains(paths.count),
              Set(paths).count == paths.count, paths.allSatisfy(ProjectFolderScope.permitted),
              (2...6).contains(roles.count), roles.count == Set(roles).count,
              parallelLimit <= roles.count, (parallelLimit == 1 || scope.provider == .local),
              results.count == roles.count || (results.count == roles.count + 1 && results.last?.role == nil),
              Set(results.map(\.id)).count == results.count,
              results.allSatisfy(\.validForHistory),
              results.allSatisfy({ result in
                  guard let lifecycle = result.lifecycle else { return true }
                  let retained = continuation?.retainedResultIDs.contains(result.id) == true
                  return lifecycle.latest <= updated && (retained || lifecycle.queuedAt >= created)
              }),
              (issue?.utf8.count ?? 0) <= 8192 else { return false }
        if (reviewFormat ?? .narrative) != .narrative && sourceReceipts == nil { return false }
        if reviewFormat == .patchCandidates {
            guard paths.count <= ProjectBatchSelection.maxFiles, results.allSatisfy({ $0.role != nil }) else { return false }
        }
        if let workerSetups {
            guard ProjectSubagentWorkerSetup.validLineup(workerSetups, roles: results.map(\.role)) else { return false }
        }
        for result in results {
            if let receipt = result.synthesisReceipt {
                guard reviewFormat == .sourceLocated, result.role == nil,
                      results.dropLast().allSatisfy({ $0.state == .complete }),
                      let prepared = try? ProjectSubagentSynthesisEvidence.prepare(completed: completedWorkers, paths: paths),
                      receipt == prepared.receipt else { return false }
            }
            if (reviewFormat ?? .narrative) == .sourceLocated, result.role != nil {
                if result.state == .complete {
                    guard let evidence = result.evidence, evidence.issue == nil,
                          evidence.valid(raw: result.text, paths: paths) else { return false }
                } else if let evidence = result.evidence {
                    guard result.state == .failed, evidence.issue != nil,
                          evidence.valid(raw: result.text, paths: paths) else { return false }
                }
            } else if result.evidence != nil { return false }
            if reviewFormat == .patchCandidates {
                if result.state == .complete {
                    guard let candidate = result.candidate, candidate.accepted,
                          candidate.valid(raw: result.text, paths: paths) else { return false }
                } else if let candidate = result.candidate {
                    guard result.state == .failed, !candidate.accepted,
                          candidate.valid(raw: result.text, paths: paths) else { return false }
                }
            } else if result.candidate != nil { return false }
        }
        if let sourceReceipts {
            guard sourceReceipts.map({ CodingExactPath.key($0.path) }) == paths.map(CodingExactPath.key), sourceReceipts.allSatisfy(\.valid) else { return false }
        }
        if let repeatLink {
            guard sourceReceipts != nil, repeatLink.valid(for: id, paths: paths) else { return false }
        }
        if let investigationLink {
            guard investigationLink.valid(for: id, paths: paths, currentSources: sourceReceipts, repeatLink: repeatLink) else { return false }
        }
        if let focusedLink {
            guard reviewFormat == .patchCandidates, repeatLink == nil, investigationLink == nil,
                  focusedLink.valid(for: id, forwarded: sourceReceipts) else { return false }
        }
        if let continuation {
            guard sourceReceipts != nil, continuation.valid(for: id, results: results) else { return false }
        }
        if phase != .working && results.contains(where: { $0.state == .queued || $0.state == .running }) { return false }
        if phase == .working && results.filter({ $0.state == .running }).count > parallelLimit { return false }
        if (parallelLimit > 1 || continuation != nil || (reviewFormat ?? .narrative) == .sourceLocated), let synthesis = results.last, synthesis.role == nil,
           (synthesis.state == .running || synthesis.state == .complete) {
            guard results.dropLast().allSatisfy({ $0.state == .complete }) else { return false }
        }
        return true
    }

    /// Validate the complete retained receipt against its original. The
    /// original remains available and unchanged unless explicitly deleted.
    /// A child may outlive the parent after the owner's explicit deletion.
    func matchesContinuation(of origin: Self) -> Bool {
        guard let continuation, continuation.originID == origin.id, origin.canContinue,
              created >= origin.created, scope == origin.scope, modelName.utf8.elementsEqual(origin.modelName.utf8),
              brief.utf8.elementsEqual(origin.brief.utf8), paths.map(CodingExactPath.key) == origin.paths.map(CodingExactPath.key),
              sourceReceipts == origin.sourceReceipts, workerSetups == origin.workerSetups, repeatLink == origin.repeatLink,
              investigationLink == origin.investigationLink, focusedLink == origin.focusedLink,
              (execution ?? .serial) == (origin.execution ?? .serial),
              (reviewFormat ?? .narrative) == (origin.reviewFormat ?? .narrative),
              results.map(\.role) == origin.results.map(\.role),
              continuation.retainedResultIDs == origin.completedWorkers.map(\.id) else { return false }
        let retained = results.filter { continuation.retainedResultIDs.contains($0.id) }
        let discarded = origin.results.filter { !continuation.retainedResultIDs.contains($0.id) }
        return zip(retained, origin.completedWorkers).allSatisfy { lhs, rhs in lhs.sameReceipt(as: rhs) } &&
            Set(results.map(\.id)).isDisjoint(with: Set(discarded.map(\.id)))
    }

    func matchesRepeatBaseline(_ baseline: Self) -> Bool {
        guard let repeatLink, baseline.canRepeat, repeatLink.baselineID == baseline.id,
              repeatLink.baselineReceipts == baseline.sourceReceipts,
              scope == baseline.scope, created >= baseline.created,
              modelName.utf8.elementsEqual(baseline.modelName.utf8),
              brief.utf8.elementsEqual(baseline.brief.utf8), paths.map(CodingExactPath.key) == baseline.paths.map(CodingExactPath.key),
              workerSetups == baseline.workerSetups, investigationLink == baseline.investigationLink, focusedLink == nil, baseline.focusedLink == nil,
              (execution ?? .serial) == (baseline.execution ?? .serial),
              (reviewFormat ?? .narrative) == (baseline.reviewFormat ?? .narrative),
              results.map(\.role) == baseline.results.map(\.role),
              Set(results.map(\.id)).isDisjoint(with: Set(baseline.results.map(\.id))) else { return false }
        return true
    }

    func matchesInvestigationParent(_ parent: Self) -> Bool {
        guard let investigationLink, scope == parent.scope, created >= parent.created,
              investigationLink.matches(parent) else { return false }
        return true
    }

    static func validTitle(_ title: String) -> Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            title.count <= 160 && title.utf8.count <= 1024 &&
            !title.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
    }

    /// The archive contains approved task metadata and generated reports
    /// only. It intentionally excludes the reviewed source snapshots,
    /// general chat history, credentials and tool/API payloads.
    var report: String {
        Self.render(title: title, provider: scope.provider.rawValue, modelName: modelName, brief: brief,
                    paths: paths, results: results, issue: issue, interrupted: phase == .interrupted, execution: execution ?? .serial,
                    continuation: continuation, reviewFormat: reviewFormat ?? .narrative, workerSetups: workerSetups, repeatLink: repeatLink, investigationLink: investigationLink, focusedLink: focusedLink)
    }

    static func render(title: String, provider: String? = nil, modelName: String, brief: String, paths: [String],
                       results: [ProjectSubagentResult], issue: String?, interrupted: Bool = false,
                       execution: MiniTaskPlan.Execution = .serial, continuation: ProjectSubagentContinuationLink? = nil,
                       reviewFormat: ProjectSubagentReviewFormat = .narrative,
                       workerSetups: [ProjectSubagentWorkerSetup]? = nil, repeatLink: ProjectSubagentRepeatLink? = nil,
                       investigationLink: ProjectSubagentInvestigationLink? = nil, focusedLink: ProjectSubagentFocusedLink? = nil) -> String {
        var parts = [
            "# " + title,
            "**Model:** " + modelName + (provider.map { " · " + $0 } ?? "") + " · Independent model calls · " + execution.rawValue + " · Read-only",
            "**Completed:** \(results.filter { $0.state == .complete }.count) of \(results.count) planned calls",
            "## Brief\n" + brief,
            "## Reviewed source paths\n" + paths.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n"),
            "Model-generated suggestions, not executed tests or applied edits. Review every finding and any cited location against your project."
        ]
        if reviewFormat == .sourceLocated {
            parts.append("Source-location observations describe the reviewed snapshots only; they do not prove correctness or reflect later file changes.")
        }
        if let focusedLink {
            parts.insert("**Focused candidate task · " + String(focusedLink.judgments.count) + " owner-selected findings**\nOriginal report: " + focusedLink.originID.uuidString + "\nProtected original sources (not automatically forwarded):\n" + focusedLink.protectedSources.map { "- " + $0.path }.joined(separator: "\n") + "\nOwner judgments and matching source locations do not establish defect correctness or test execution.", at: 3)
        }
        if let investigationLink {
            var details = "**" + investigationLink.summary + "**\nPrior report: " + investigationLink.originID.uuidString
            if !investigationLink.acceptedRequests.isEmpty {
                details += "\nAccepted model-requested paths (owner reviewed current sources separately):\n" +
                    investigationLink.acceptedRequests.map { "- " + $0.path + " · " + $0.id }.joined(separator: "\n")
            }
            if !investigationLink.searches.isEmpty {
                details += "\nSelected local literal-search observations (owner searched bounded paths, later reviewed exact source snapshots separately):\n" +
                    investigationLink.searches.map {
                        "- " + $0.path + ":" + String($0.line) + " · " + $0.requestID + " · " + String($0.scannedCount) +
                            " scanned, " + String($0.skippedCount) + " skipped, " + String($0.notScanned) + " not scanned"
                    }.joined(separator: "\n")
            }
            parts.insert(details, at: 3)
        }
        if let repeatLink {
            parts.insert("**Repeat baseline:** " + repeatLink.baselineID.uuidString +
                         " · fresh original-source review. Earlier baseline responses were not supplied to these requests.", at: 3)
        }
        if reviewFormat == .patchCandidates {
            parts.append("Independent exact-anchor candidate proposals are not combined. No edits or tests were executed; each accepted candidate requires a fresh exact-source owner diff review.")
        }
        if let continuation {
            let continuationDetail = reviewFormat == .patchCandidates ? "Accepted prior candidates remain separate alternatives." :
                "Only newly completed reports and these exact retained receipts are eligible for fresh synthesis."
            parts.insert("**Continuation:** \(continuation.retainedResultIDs.count) prior completed worker receipt(s) retained from review \(continuation.originID.uuidString). They were not requested again. " + continuationDetail, at: 3)
        }
        if interrupted { parts.append("**Interrupted:** The app stopped before all receipts were finalized. No model calls were replayed.") }
        if let issue { parts.append("**Review status:** " + issue) }
        for result in results {
            var section = "## \(result.title) · \(result.state.rawValue)"
            if continuation?.retainedResultIDs.contains(result.id) == true {
                section += "\n\n**Retained prior completed receipt; no new request was sent.**"
            }
            if let setup = workerSetups?.first(where: { $0.role == result.role }) {
                section += "\n\n**Reviewed model:** " + setup.modelID
                if !setup.focus.isEmpty { section += "\n\n**Owner-reviewed focus:** " + setup.focus }
            }
            if let timeline = result.lifecycle {
                section += "\n\n" + timeline.label
                if let first = timeline.firstOutputLabel { section += " · " + first }
            }
            if let issue = result.issue { section += "\n\n" + issue }
            if let receipt = result.synthesisReceipt { section += "\n\n" + receipt.summary }
            if !result.text.isEmpty {
                section += result.state == .complete ? "\n\n" : "\n\n**Partial, unverified output:**\n\n"
                section += result.candidate?.report(raw: result.text) ?? result.evidence?.report(raw: result.text, paths: paths, resultID: result.id) ?? result.text
            }
            parts.append(section)
        }
        return parts.joined(separator: "\n\n")
    }
}

@MainActor
final class ProjectSubagentHistory: ObservableObject {
    static let capacity = 24
    static let presetCapacity = 24
    static let assessmentCapacity = 24 * 6 * ProjectSubagentEvidencePacket.maxFindings
    static let candidateDecisionCapacity = 64
    static let qualificationCapacity = 16
    static let matrixCapacity = 8
    private struct Archive: Codable {
        var version = 1
        var records: [ProjectSubagentRecord]
        var presets: [ProjectSubagentPreset]? = nil
        var assessments: [ProjectSubagentAssessment]? = nil
        var candidateDecisions: [ProjectSubagentCandidateDecision]? = nil
        var qualifications: [ProjectSubagentQualificationReceipt]? = nil
        var matrices: [ProjectSubagentQualificationMatrixReceipt]? = nil
    }

    private let storage: WorkspaceArchive
    // A lease is held only through active work. Finished history objects
    // are safe to keep open; they cannot overwrite newer archive versions.
    private var writer: FileHandle?
    private var activeRecordID: UUID?
    private var activeQualificationID: UUID?
    private var invokedQualificationClaims: Set<UUID> = []
    // Process-local anti-replay receipts only, no content or persisted
    // tombstone after explicit deletion. Never evict a still-live approval.
    private var consumedQualificationPlans: [UUID: Date] = [:]
    private func requireFreshQualificationPlans(_ requested: [UUID: Date], now: Date = Date()) throws {
        consumedQualificationPlans = consumedQualificationPlans.filter { $0.value > now }
        guard requested.values.allSatisfy({ $0 > now }),
              Set(requested.keys).isDisjoint(with: Set(consumedQualificationPlans.keys)),
              consumedQualificationPlans.count + requested.count <= 256 else {
            throw ProjectProblem("This exact private process approval was already consumed, expired, or too many fresh receipts remain active. Prepare a new reviewed plan.")
        }
    }
    private func consumeQualificationPlans(_ requested: [UUID: Date]) {
        for (id, expiry) in requested { consumedQualificationPlans[id] = expiry }
    }
    private var archiveStamp: WorkspaceArchiveStamp?
    private func readStamp() throws -> WorkspaceArchiveStamp {
        try WorkspaceArchiveStamp.read(directory: storage.directory, filename: storage.filename, limit: storage.limit)
    }
    @Published private(set) var records: [ProjectSubagentRecord] = []
    @Published private(set) var rolePresets: [ProjectSubagentPreset] = []
    @Published private(set) var assessments: [ProjectSubagentAssessment] = []
    @Published private(set) var candidateDecisions: [ProjectSubagentCandidateDecision] = []
    @Published private(set) var qualifications: [ProjectSubagentQualificationReceipt] = []
    @Published private(set) var matrices: [ProjectSubagentQualificationMatrixReceipt] = []
    @Published private(set) var issue: String?

    init(directory: URL?) {
        storage = WorkspaceArchive(directory: directory, filename: "code-subagents.json", limit: 16 * 1024 * 1024)
        var openingStage = "obtaining the local history lease"
        do {
            let loadingWriter = try storage.acquireWriter()
            defer { WorkspaceArchiveStamp.releaseWriter(loadingWriter) }
            openingStage = "reading exact saved archive bytes"
            let before = try readStamp()
            guard let archive = try storage.load(Archive.self) else {
                archiveStamp = before
                return
            }
            guard before == (try readStamp()) else {
                throw ProjectProblem("The local report history changed while opening it.")
            }
            openingStage = "validating saved report receipts and lineage"
            guard archive.version == 1, archive.records.count <= Self.capacity,
                  Set(archive.records.map(\.id)).count == archive.records.count,
                  archive.records.allSatisfy(\.valid), Self.validLineage(archive.records),
                  Self.validPresets(archive.presets ?? []),
                  Self.validAssessments(archive.assessments ?? [], records: archive.records),
                  Self.validCandidateDecisions(archive.candidateDecisions ?? [], records: archive.records),
                  Self.validQualifications(archive.qualifications ?? [], records: archive.records),
                  Self.validMatrices(archive.matrices ?? [], records: archive.records, qualifications: archive.qualifications ?? []),
                  archive.records.filter({ $0.phase == .working }).count + (archive.qualifications ?? []).filter({ $0.phase.active }).count +
                    (archive.matrices ?? []).filter({ $0.phase.active }).count <= 1 else {
                throw CocoaError(.fileReadCorruptFile)
            }
            openingStage = "recovering quiesced interrupted receipts"
            var recovered = archive.records
            var needsSave = false
            for index in recovered.indices where recovered[index].phase == .working {
                needsSave = true
                recovered[index].phase = .interrupted
                recovered[index].updated = max(recovered[index].updated, Date())
                let recoveredAt = recovered[index].updated
                recovered[index].issue = "The app closed before completion. Completed reports and the last saved partial output are retained; inspect them before starting a new review."
                for row in recovered[index].results.indices {
                    let state = recovered[index].results[row].state
                    if state == .queued || state == .running {
                        recovered[index].results[row].state = .interrupted
                        recovered[index].results[row].lifecycle?.finish(at: recoveredAt)
                        recovered[index].results[row].issue = state == .running
                            ? "The request may have run; no complete receipt was recorded."
                            : "No request was started."
                    }
                }
            }
            var recoveredQualifications = archive.qualifications ?? []
            for index in recoveredQualifications.indices where recoveredQualifications[index].phase.active {
                needsSave = true
                recoveredQualifications[index].stop("The app closed before qualification receipts were finalized. A recorded private fixture process may have run; no process is replayed automatically.", interrupted: true)
            }
            var recoveredMatrices = archive.matrices ?? []
            for index in recoveredMatrices.indices where recoveredMatrices[index].phase.active {
                needsSave = true
                recoveredMatrices[index].stop("The app closed before all matrix receipts were finalized. A claimed private fixture process may have run; no process is replayed automatically.", interrupted: true)
            }
            if needsSave { try storage.save(Archive(records: recovered, presets: archive.presets, assessments: archive.assessments, candidateDecisions: archive.candidateDecisions, qualifications: recoveredQualifications.isEmpty ? nil : recoveredQualifications, matrices: recoveredMatrices.isEmpty ? nil : recoveredMatrices)) }
            archiveStamp = try readStamp()
            records = recovered
            rolePresets = archive.presets ?? []
            assessments = archive.assessments ?? []
            candidateDecisions = archive.candidateDecisions ?? []
            qualifications = recoveredQualifications
            matrices = recoveredMatrices
        } catch {
            issue = "Code subagent history could not be opened safely while " + openingStage + ". Existing data was not overwritten. " + error.localizedDescription
        }
    }

    deinit {
        // FileHandle may survive in Foundation's autorelease storage after
        // this history owner is gone. Release the advisory lease explicitly
        // so a fresh owner can recover interrupted receipts immediately.
        WorkspaceArchiveStamp.releaseWriter(writer)
    }

    func reports(in scope: ProjectSubagentScope) -> [ProjectSubagentRecord] {
        records.filter { $0.scope == scope }.sorted { $0.updated > $1.updated }
    }

    func report(_ id: UUID, in scope: ProjectSubagentScope) -> ProjectSubagentRecord? {
        records.first { $0.id == id && $0.scope == scope }
    }

    /// Evidence consumers (e.g. an explicit Coding Mission link) must not
    /// treat an inert stale copy as the current retained report. No source
    /// disclosure, model request or approval is granted by this lookup.
    func currentReportForEvidence(_ id: UUID, in scope: ProjectSubagentScope) throws -> ProjectSubagentRecord {
        guard issue == nil, activeRecordID == nil, activeQualificationID == nil, let record = report(id, in: scope),
              record.phase != .working, record.valid else {
            throw ProjectProblem("Choose an exact closed report from current Code Subagent history.")
        }
        let lease: FileHandle?
        do { lease = try storage.acquireWriter() }
        catch { throw ProjectProblem("Another instance owns active Code Subagent history. Reopen when it finishes.") }
        defer { WorkspaceArchiveStamp.releaseWriter(lease) }
        guard let archiveStamp, archiveStamp == (try readStamp()) else {
            throw ProjectProblem("Saved Code Subagent history changed. Reopen it before linking evidence.")
        }
        return record
    }

    func linkedQualifications(for reportID: UUID, in scope: ProjectSubagentScope) -> [ProjectSubagentQualificationReceipt] {
        guard report(reportID, in: scope) != nil else { return [] }
        return qualifications.filter { $0.origin.reviewID == reportID && $0.origin.scope == scope }.sorted { $0.created > $1.created }
    }

    func qualification(_ id: UUID, in scope: ProjectSubagentScope) -> ProjectSubagentQualificationReceipt? {
        qualifications.first { $0.id == id && $0.origin.scope == scope }
    }

    func beginQualification(_ plan: ProjectSubagentQualificationPlan, index: ProjectIndex, scope: ProjectSubagentScope, session: String?) throws {
        guard issue == nil, activeRecordID == nil, activeQualificationID == nil,
              qualifications.count < Self.qualificationCapacity, !qualifications.contains(where: { $0.id == plan.id || $0.phase.active }),
              !matrices.contains(where: { $0.id == plan.id || $0.alternatives.contains(where: { $0.planID == plan.id }) }) else {
            throw ProjectProblem("Finish current agent work or explicitly remove a saved qualification receipt before starting another.")
        }
        try plan.validate(history: self, index: index, scope: scope, session: session)
        let requested = [plan.id: plan.expires]
        try requireFreshQualificationPlans(requested)
        let receipt = try ProjectSubagentQualificationReceipt(plan: plan)
        do { writer = try storage.acquireWriter() }
        catch { throw ProjectProblem("Another instance owns active Code Subagent history. No private fixture process was dispatched.") }
        activeQualificationID = plan.id
        var began = false
        defer { if !began { finishQualificationLease(plan.id) } }
        try persist(records, qualifications: [receipt] + qualifications, qualificationMutation: true)
        consumeQualificationPlans(requested)
        began = true
    }

    func claimQualification(_ plan: ProjectSubagentQualificationPlan, kind: ProjectSubagentQualificationRun.Kind) throws -> ProjectSubagentQualificationReceipt.Claim {
        guard issue == nil, activeQualificationID == plan.id,
              let index = qualifications.firstIndex(where: { $0.id == plan.id && $0.matches(plan) }) else {
            throw ProjectProblem("The exact trusted qualification receipt is unavailable. No fixture process was dispatched.")
        }
        var next = qualifications
        let claim = try next[index].claim(kind)
        try persist(records, qualifications: next, qualificationMutation: true)
        return claim
    }

    func beginQualificationInvocation(_ plan: ProjectSubagentQualificationPlan, claim: ProjectSubagentQualificationReceipt.Claim) throws {
        try confirmQualificationClaim(plan, claim: claim)
        guard invokedQualificationClaims.insert(claim.id).inserted else {
            throw ProjectProblem("This exact fixture process claim already has an invocation. No duplicate process was dispatched.")
        }
    }

    func confirmQualificationClaim(_ plan: ProjectSubagentQualificationPlan, claim: ProjectSubagentQualificationReceipt.Claim) throws {
        guard issue == nil, activeQualificationID == plan.id,
              let receipt = qualification(plan.id, in: plan.fixture.scope), receipt.matches(plan), receipt.activeClaim == claim,
              let retained = report(receipt.origin.reviewID, in: receipt.origin.scope), receipt.origin.matches(retained),
              let archiveStamp, archiveStamp == (try readStamp()) else {
            throw ProjectProblem("The exact saved fixture-process claim changed or is unavailable. Do not launch another process.")
        }
    }

    func completeQualification(_ plan: ProjectSubagentQualificationPlan, claim: ProjectSubagentQualificationReceipt.Claim,
                               result: ProjectSubagentQualificationRun) throws {
        try confirmQualificationClaim(plan, claim: claim)
        guard invokedQualificationClaims.contains(claim.id), result.id == claim.id,
              let index = qualifications.firstIndex(where: { $0.id == plan.id }) else {
            throw ProjectProblem("The fixture qualification receipt is no longer available.")
        }
        var next = qualifications
        try next[index].complete(claim, result: result)
        try persist(records, qualifications: next, qualificationMutation: true)
        if !next[index].phase.active { finishQualificationLease(plan.id) }
    }

    func stopQualification(_ plan: ProjectSubagentQualificationPlan, reason: String, interrupted: Bool = false) throws {
        guard activeQualificationID == plan.id, let index = qualifications.firstIndex(where: { $0.id == plan.id && $0.matches(plan) }) else { return }
        var next = qualifications
        next[index].stop(reason, interrupted: interrupted)
        try persist(records, qualifications: next, qualificationMutation: true)
        finishQualificationLease(plan.id)
    }

    func finishQualificationLease(_ id: UUID) {
        guard activeQualificationID == id else { return }
        WorkspaceArchiveStamp.releaseWriter(writer); writer = nil; activeQualificationID = nil
        invokedQualificationClaims = []
    }

    func deleteQualification(_ id: UUID, in scope: ProjectSubagentScope) throws {
        guard activeQualificationID == nil, let receipt = qualification(id, in: scope), !receipt.phase.active else {
            throw ProjectProblem("Only a closed qualification receipt can be explicitly removed.")
        }
        try persist(records, qualifications: qualifications.filter { $0.id != id })
    }

    private static func validQualifications(_ entries: [ProjectSubagentQualificationReceipt], records: [ProjectSubagentRecord]) -> Bool {
        guard entries.count <= qualificationCapacity, Set(entries.map(\.id)).count == entries.count,
              entries.allSatisfy(\.valid), entries.filter({ $0.phase.active }).count <= 1 else { return false }
        let byID = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
        return entries.allSatisfy { receipt in
            guard let record = byID[receipt.origin.reviewID] else { return false }
            return receipt.origin.matches(record)
        }
    }

    func linkedMatrices(for reportID: UUID, in scope: ProjectSubagentScope) -> [ProjectSubagentQualificationMatrixReceipt] {
        guard report(reportID, in: scope) != nil else { return [] }
        return matrices.filter { $0.reviewID == reportID && $0.scope == scope }.sorted { $0.created > $1.created }
    }

    func matrix(_ id: UUID, in scope: ProjectSubagentScope) -> ProjectSubagentQualificationMatrixReceipt? {
        matrices.first { $0.id == id && $0.scope == scope }
    }

    func beginMatrix(_ plan: ProjectSubagentQualificationMatrixPlan, index: ProjectIndex, scope: ProjectSubagentScope, session: String?) throws {
        let reviewedIDs = Set(plan.plans.map(\.id) + [plan.id])
        let usedIDs = Set(qualifications.map(\.id) + matrices.map(\.id) + matrices.flatMap { $0.alternatives.map(\.planID) })
        guard issue == nil, activeRecordID == nil, activeQualificationID == nil, matrices.count < Self.matrixCapacity,
              reviewedIDs.count == plan.plans.count + 1, reviewedIDs.isDisjoint(with: usedIDs), !matrices.contains(where: { $0.id == plan.id || $0.phase.active }) else {
            throw ProjectProblem("Finish active agent work or explicitly remove a retained matrix before another dispatch.")
        }
        try plan.validate(history: self, index: index, scope: scope, session: session)
        let requested = Dictionary(uniqueKeysWithValues: plan.plans.map { ($0.id, $0.expires) } + [(plan.id, plan.expires)])
        try requireFreshQualificationPlans(requested)
        let receipt = try ProjectSubagentQualificationMatrixReceipt(plan: plan)
        do { writer = try storage.acquireWriter() }
        catch { throw ProjectProblem("Another instance owns active Code Subagent history. No matrix process was dispatched.") }
        activeQualificationID = plan.id
        var began = false
        defer { if !began { finishQualificationLease(plan.id) } }
        try persist(records, matrices: [receipt] + matrices, qualificationMutation: true)
        consumeQualificationPlans(requested)
        began = true
    }

    func claimMatrix(_ plan: ProjectSubagentQualificationMatrixPlan) throws -> ProjectSubagentQualificationMatrixReceipt.Claim {
        guard issue == nil, activeQualificationID == plan.id,
              let index = matrices.firstIndex(where: { $0.id == plan.id && $0.matches(plan) }) else {
            throw ProjectProblem("The exact matrix receipt is unavailable. No process was dispatched.")
        }
        var next = matrices
        let claim = try next[index].claimNext()
        try persist(records, matrices: next, qualificationMutation: true)
        return claim
    }

    func beginMatrixInvocation(_ plan: ProjectSubagentQualificationMatrixPlan, claim: ProjectSubagentQualificationMatrixReceipt.Claim) throws {
        try confirmMatrixClaim(plan, claim: claim)
        guard invokedQualificationClaims.insert(claim.id).inserted else {
            throw ProjectProblem("This exact matrix process claim already has an invocation. No duplicate process was dispatched.")
        }
    }

    func confirmMatrixClaim(_ plan: ProjectSubagentQualificationMatrixPlan, claim: ProjectSubagentQualificationMatrixReceipt.Claim) throws {
        guard issue == nil, activeQualificationID == plan.id,
              let receipt = matrix(plan.id, in: plan.scope), receipt.matches(plan), receipt.activeClaim == claim,
              let retained = report(receipt.reviewID, in: receipt.scope), receipt.matches(retained),
              let archiveStamp, archiveStamp == (try readStamp()) else {
            throw ProjectProblem("The exact saved matrix process claim or report changed. Do not dispatch another process.")
        }
    }

    func completeMatrix(_ plan: ProjectSubagentQualificationMatrixPlan, claim: ProjectSubagentQualificationMatrixReceipt.Claim,
                        result: ProjectSubagentQualificationRun) throws {
        try confirmMatrixClaim(plan, claim: claim)
        guard invokedQualificationClaims.contains(claim.id), result.id == claim.id,
              let index = matrices.firstIndex(where: { $0.id == plan.id }) else { throw ProjectProblem("The exact matrix invocation receipt is unavailable.") }
        var next = matrices
        try next[index].complete(claim, result: result)
        try persist(records, matrices: next, qualificationMutation: true)
        if !next[index].phase.active { finishQualificationLease(plan.id) }
    }

    func stopMatrix(_ plan: ProjectSubagentQualificationMatrixPlan, reason: String, interrupted: Bool = false) throws {
        guard activeQualificationID == plan.id, let index = matrices.firstIndex(where: { $0.id == plan.id && $0.matches(plan) }) else { return }
        var next = matrices
        next[index].stop(reason, interrupted: interrupted)
        try persist(records, matrices: next, qualificationMutation: true)
        finishQualificationLease(plan.id)
    }

    func deleteMatrix(_ id: UUID, in scope: ProjectSubagentScope) throws {
        guard activeQualificationID == nil, let receipt = matrix(id, in: scope), !receipt.phase.active else {
            throw ProjectProblem("Only a closed candidate matrix can be explicitly removed.")
        }
        try persist(records, matrices: matrices.filter { $0.id != id })
    }

    private static func validMatrices(_ entries: [ProjectSubagentQualificationMatrixReceipt], records: [ProjectSubagentRecord],
                                      qualifications: [ProjectSubagentQualificationReceipt]) -> Bool {
        let planIDs = entries.flatMap { $0.alternatives.map(\.planID) }
        guard entries.count <= matrixCapacity, Set(entries.map(\.id)).count == entries.count,
              Set(planIDs).count == planIDs.count,
              Set(planIDs + entries.map(\.id)).count == planIDs.count + entries.count,
              Set(planIDs + entries.map(\.id)).isDisjoint(with: Set(qualifications.map(\.id))),
              entries.allSatisfy(\.valid), entries.filter({ $0.phase.active }).count <= 1 else { return false }
        let byID = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
        return entries.allSatisfy { receipt in byID[receipt.reviewID].map(receipt.matches) == true }
    }

    func rolePresets(in scope: ProjectSubagentScope) -> [ProjectSubagentPreset] {
        rolePresets.filter { $0.scope == scope }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func rolePreset(_ id: UUID, in scope: ProjectSubagentScope) -> ProjectSubagentPreset? {
        rolePresets.first { $0.id == id && $0.scope == scope }
    }

    func saveRolePreset(name supplied: String, scope: ProjectSubagentScope,
                        settings: ProjectSubagentPresetDraft) throws -> ProjectSubagentPreset {
        let name = supplied.trimmingCharacters(in: .whitespacesAndNewlines)
        let preset = ProjectSubagentPreset(id: UUID(), scope: scope, name: name, created: Date(), settings: settings)
        guard preset.valid, rolePresets.count < Self.presetCapacity,
              !rolePresets.contains(where: { $0.scope == scope && ProjectSubagentPreset.nameKey($0.name) == ProjectSubagentPreset.nameKey(name) }) else {
            throw ProjectProblem("Use a unique preset name and valid role settings. Up to 24 saved presets are retained; delete one explicitly if full.")
        }
        try persist(records, presets: [preset] + rolePresets)
        return preset
    }

    func deleteRolePreset(_ id: UUID, in scope: ProjectSubagentScope) throws {
        guard rolePreset(id, in: scope) != nil else { throw ProjectProblem("The preset is unavailable in this exact project/provider scope.") }
        try persist(records, presets: rolePresets.filter { $0.id != id })
    }

    func findingAssessments(for recordID: UUID, in scope: ProjectSubagentScope) -> [ProjectSubagentAssessment] {
        guard report(recordID, in: scope) != nil else { return [] }
        return assessments.filter { $0.key.recordID == recordID }
    }

    func saveFindingAssessment(_ key: ProjectSubagentAssessment.Key, in scope: ProjectSubagentScope,
                               judgment: ProjectSubagentAssessment.Judgment, note: String) throws {
        guard let record = report(key.recordID, in: scope),
              ProjectSubagentAssessmentFinding.list(record).contains(where: { $0.key == key }) else {
            throw ProjectProblem("The exact located finding is not available in this report scope.")
        }
        let old = assessments.first(where: { $0.key == key })
        let entry = ProjectSubagentAssessment(id: old?.id ?? UUID(), key: key, judgment: judgment, note: note,
                                             updated: max(old?.updated ?? Date.distantPast, Date()))
        guard entry.valid else { throw ProjectProblem("Keep the owner assessment note within 2 KB.") }
        let next = assessments.filter { $0.key != key } + [entry]
        try persist(records, assessments: next)
    }

    func removeFindingAssessment(_ key: ProjectSubagentAssessment.Key, in scope: ProjectSubagentScope) throws {
        guard report(key.recordID, in: scope) != nil, assessments.contains(where: { $0.key == key }) else {
            throw ProjectProblem("The owner assessment is unavailable in this report scope.")
        }
        try persist(records, assessments: assessments.filter { $0.key != key })
    }

    func linkedCandidateDecisions(for recordID: UUID, in scope: ProjectSubagentScope) -> [ProjectSubagentCandidateDecision] {
        guard report(recordID, in: scope) != nil else { return [] }
        return candidateDecisions.filter { $0.origin.reviewID == recordID && $0.origin.scope == scope }.sorted { $0.created > $1.created }
    }

    func candidateDecision(_ requestID: UUID, in scope: ProjectSubagentScope) -> ProjectSubagentCandidateDecision? {
        candidateDecisions.first { $0.id == requestID && $0.origin.scope == scope }
    }

    func recordCandidateDecision(requestID: UUID, origin: ProjectSubagentCandidateOrigin,
                                 kind: ProjectSubagentCandidateDecision.Kind) throws {
        let entry = ProjectSubagentCandidateDecision(id: requestID, origin: origin, kind: kind, created: Date())
        guard entry.valid, candidateDecisions.count < Self.candidateDecisionCapacity,
              !candidateDecisions.contains(where: { $0.id == requestID }),
              let record = report(origin.reviewID, in: origin.scope), origin.matches(record) else {
            throw ProjectProblem("The exact saved candidate or action link is unavailable. No candidate approval was recorded. Remove an unwanted link explicitly if full.")
        }
        try persist(records, candidateDecisions: [entry] + candidateDecisions)
    }

    /// Hold the history lease across the one-shot ordinary coding action,
    /// so a second app instance cannot delete or replace the exact accepted
    /// candidate link between authorization and the normal file write.
    func withCandidateActionAuthorization<T>(_ requestID: UUID, origin: ProjectSubagentCandidateOrigin,
                                             perform: () throws -> T) throws -> T {
        guard issue == nil, activeRecordID == nil, activeQualificationID == nil,
              candidateDecision(requestID, in: origin.scope)?.origin == origin,
              let record = report(origin.reviewID, in: origin.scope), origin.matches(record) else {
            throw ProjectProblem("The exact saved candidate action link is unavailable. No edit is authorized.")
        }
        let lease = try storage.acquireWriter()
        defer { WorkspaceArchiveStamp.releaseWriter(lease) }
        guard let archiveStamp, archiveStamp == (try readStamp()) else {
            issue = "Saved candidate history changed in another instance. Reopen it before approving any change."
            throw ProjectProblem(issue!)
        }
        return try perform()
    }

    func removeCandidateDecision(_ requestID: UUID, in scope: ProjectSubagentScope) throws {
        guard candidateDecision(requestID, in: scope) != nil else {
            throw ProjectProblem("The candidate action link is unavailable in this exact report scope.")
        }
        try persist(records, candidateDecisions: candidateDecisions.filter { $0.id != requestID })
    }

    private static func validCandidateDecisions(_ decisions: [ProjectSubagentCandidateDecision], records: [ProjectSubagentRecord]) -> Bool {
        guard decisions.count <= candidateDecisionCapacity, Set(decisions.map(\.id)).count == decisions.count,
              decisions.allSatisfy(\.valid) else { return false }
        let byID = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
        return decisions.allSatisfy { decision in
            byID[decision.origin.reviewID].map(decision.origin.matches) ?? false
        }
    }

    private static func validPresets(_ presets: [ProjectSubagentPreset]) -> Bool {
        guard presets.count <= presetCapacity, Set(presets.map(\.id)).count == presets.count,
              presets.allSatisfy(\.valid) else { return false }
        return presets.enumerated().allSatisfy { offset, item in
            !presets.prefix(offset).contains { $0.scope == item.scope && ProjectSubagentPreset.nameKey($0.name) == ProjectSubagentPreset.nameKey(item.name) }
        }
    }

    private static func validAssessments(_ assessments: [ProjectSubagentAssessment], records: [ProjectSubagentRecord]) -> Bool {
        guard assessments.count <= assessmentCapacity,
              Set(assessments.map(\.id)).count == assessments.count,
              Set(assessments.map(\.key)).count == assessments.count,
              assessments.allSatisfy(\.valid) else { return false }
        // Recompute keys only from the immutable, accepted located receipts.
        let recordIDs = Set(assessments.map { $0.key.recordID })
        let keys = Set(records.filter { recordIDs.contains($0.id) }.flatMap { ProjectSubagentAssessmentFinding.list($0).map(\.key) })
        return assessments.allSatisfy { keys.contains($0.key) }
    }

    private static func validLineage(_ records: [ProjectSubagentRecord]) -> Bool {
        let byID = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
        for record in records {
            if let link = record.continuation, let parent = byID[link.originID],
               !record.matchesContinuation(of: parent) { return false }
            if let link = record.repeatLink, let baseline = byID[link.baselineID],
               !record.matchesRepeatBaseline(baseline) { return false }
            if let link = record.investigationLink, let parent = byID[link.originID],
               !record.matchesInvestigationParent(parent) { return false }
            if let link = record.focusedLink, let parent = byID[link.originID],
               !(record.scope == parent.scope && record.created >= parent.created && link.matches(parent)) { return false }
        }
        // Explicit deletion of an ancestor is permitted. For ancestors
        // still present, every continuation, repeat and investigation link must be acyclic.
        var visiting = Set<UUID>(), checked = Set<UUID>()
        func visit(_ id: UUID) -> Bool {
            if checked.contains(id) { return true }
            guard !visiting.contains(id) else { return false }
            guard let record = byID[id] else { return true }
            visiting.insert(id)
            guard [record.continuation?.originID, record.repeatLink?.baselineID, record.investigationLink?.originID, record.focusedLink?.originID]
                .compactMap({ $0 }).allSatisfy(visit) else { return false }
            visiting.remove(id)
            checked.insert(id)
            return true
        }
        return records.allSatisfy { visit($0.id) }
    }

    private func persist(_ next: [ProjectSubagentRecord], presets nextPresets: [ProjectSubagentPreset]? = nil,
                         assessments nextAssessments: [ProjectSubagentAssessment]? = nil,
                         candidateDecisions nextCandidateDecisions: [ProjectSubagentCandidateDecision]? = nil,
                         qualifications nextQualifications: [ProjectSubagentQualificationReceipt]? = nil,
                         matrices nextMatrices: [ProjectSubagentQualificationMatrixReceipt]? = nil,
                         qualificationMutation: Bool = false) throws {
        let savedPresets = nextPresets ?? rolePresets
        let savedAssessments = nextAssessments ?? assessments
        let savedCandidateDecisions = nextCandidateDecisions ?? candidateDecisions
        let savedQualifications = nextQualifications ?? qualifications
        let savedMatrices = nextMatrices ?? matrices
        guard activeQualificationID == nil || qualificationMutation else {
            throw ProjectProblem("Finish the active trusted fixture qualification before modifying agent history.")
        }
        guard issue == nil, next.count <= Self.capacity, next.allSatisfy(\.valid),
              Set(next.map(\.id)).count == next.count, Self.validLineage(next),
              Self.validPresets(savedPresets), Self.validAssessments(savedAssessments, records: next),
              Self.validCandidateDecisions(savedCandidateDecisions, records: next),
              Self.validQualifications(savedQualifications, records: next),
              Self.validMatrices(savedMatrices, records: next, qualifications: savedQualifications),
              next.filter({ $0.phase == .working }).count + savedQualifications.filter({ $0.phase.active }).count + savedMatrices.filter({ $0.phase.active }).count <= 1 else {
            throw ProjectProblem(issue ?? "The report history is outside its storage limits.")
        }
        do {
            let transientWriter = activeRecordID == nil && activeQualificationID == nil ? try storage.acquireWriter() : nil
            defer { WorkspaceArchiveStamp.releaseWriter(transientWriter) }
            guard let archiveStamp, archiveStamp == (try readStamp()) else {
                throw ProjectProblem("Saved history changed in another instance. Reopen it; no stale overwrite was permitted.")
            }
            try storage.save(Archive(records: next, presets: savedPresets.isEmpty ? nil : savedPresets,
                                     assessments: savedAssessments.isEmpty ? nil : savedAssessments,
                                     candidateDecisions: savedCandidateDecisions.isEmpty ? nil : savedCandidateDecisions,
                                     qualifications: savedQualifications.isEmpty ? nil : savedQualifications,
                                     matrices: savedMatrices.isEmpty ? nil : savedMatrices))
            self.archiveStamp = try readStamp()
            records = next
            rolePresets = savedPresets
            assessments = savedAssessments
            candidateDecisions = savedCandidateDecisions
            qualifications = savedQualifications
            matrices = savedMatrices
        } catch {
            issue = "Code subagent history could not be saved safely. Existing receipts are retained. " + error.localizedDescription
            throw ProjectProblem(issue!)
        }
    }

    /// Refuse to overwrite or evict older reports automatically.
    func begin(_ record: ProjectSubagentRecord) throws {
        guard activeRecordID == nil, activeQualificationID == nil, record.phase == .working, record.valid,
              !records.contains(where: { $0.id == record.id || $0.phase == .working }) else {
            throw ProjectProblem("A recorded review is already active or invalid.")
        }
        if let continuation = record.continuation {
            guard let origin = records.first(where: { $0.id == continuation.originID }),
                  record.matchesContinuation(of: origin),
                  record.results.allSatisfy({ result in
                      continuation.retainedResultIDs.contains(result.id) ? result.state == .complete : result.state == .queued
                  }) else {
                throw ProjectProblem("The original review or retained receipts changed. Review a continuation again; no requests were sent.")
            }
        } else if !record.results.allSatisfy({ $0.state == .queued }) {
            throw ProjectProblem("A new review cannot begin with completed worker results.")
        }
        if record.continuation == nil, let link = record.repeatLink {
            guard let baseline = records.first(where: { $0.id == link.baselineID }),
                  record.matchesRepeatBaseline(baseline) else {
                throw ProjectProblem("The baseline review was deleted or changed. Review a new task instead; no requests were sent.")
            }
        }
        if let focus = record.focusedLink {
            guard let parent = records.first(where: { $0.id == focus.originID && $0.scope == record.scope }),
                  focus.matches(parent), focus.judgments.allSatisfy({ selected in assessments.contains(where: selected.matches) }) else {
                throw ProjectProblem("The original focused report or selected owner judgment changed. No new model requests were sent.")
            }
        }
        if record.continuation == nil, record.repeatLink == nil, let link = record.investigationLink {
            guard let parent = records.first(where: { $0.id == link.originID }), record.matchesInvestigationParent(parent) else {
                throw ProjectProblem("The exact parent investigation request was deleted or changed. No new model calls were sent.")
            }
        }
        guard records.count < Self.capacity else {
            throw ProjectProblem("24 saved code review reports are retained. Explicitly delete a past report before starting another.")
        }
        // Acquire before accepting the working record, not during init.
        do { writer = try storage.acquireWriter() }
        catch { throw ProjectProblem("Another instance owns active Code Subagent history. No request was sent.") }
        activeRecordID = record.id
        var began = false
        defer { if !began { finishReviewLease(record.id) } }
        try persist([record] + records)
        began = true
    }

    func finishReviewLease(_ id: UUID) {
        guard activeRecordID == id else { return }
        WorkspaceArchiveStamp.releaseWriter(writer)
        writer = nil
        activeRecordID = nil
    }

    func checkpoint(_ record: ProjectSubagentRecord) throws {
        guard activeRecordID == record.id, let index = records.firstIndex(where: { $0.id == record.id }),
              records[index].phase == .working, record.valid,
              record.phase == .working || record.phase == .finished else {
            throw ProjectProblem("The recorded review changed; no additional work can be dispatched.")
        }
        let prior = records[index]
        guard prior.scope == record.scope, prior.created == record.created, prior.title.utf8.elementsEqual(record.title.utf8),
              prior.modelName.utf8.elementsEqual(record.modelName.utf8), prior.brief.utf8.elementsEqual(record.brief.utf8),
              prior.paths.map(CodingExactPath.key) == record.paths.map(CodingExactPath.key), prior.execution == record.execution,
              prior.sourceReceipts == record.sourceReceipts, prior.continuation == record.continuation,
              prior.reviewFormat == record.reviewFormat, prior.workerSetups == record.workerSetups, prior.repeatLink == record.repeatLink,
              prior.investigationLink == record.investigationLink, prior.focusedLink == record.focusedLink,
              record.updated >= prior.updated,
              prior.results.map(\.id) == record.results.map(\.id),
              prior.results.map(\.role) == record.results.map(\.role),
              zip(prior.results, record.results).allSatisfy({ old, new in
                  new.followsCheckpoint(old)
              }) else {
            throw ProjectProblem("The reviewed scope or a finalized worker receipt changed.")
        }
        var next = records
        next[index] = record
        try persist(next)
        if record.phase == .finished { finishReviewLease(record.id) }
    }

    func rename(_ id: UUID, in scope: ProjectSubagentScope, to supplied: String) throws {
        let title = supplied.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ProjectSubagentRecord.validTitle(title),
              let index = records.firstIndex(where: { $0.id == id && $0.scope == scope && $0.phase != .working }) else {
            throw ProjectProblem("Choose a completed or interrupted report and enter a title of up to 160 characters.")
        }
        var next = records
        next[index].title = title
        next[index].updated = max(Date(), next[index].updated)
        try persist(next)
    }

    func delete(_ id: UUID, in scope: ProjectSubagentScope) throws {
        guard let index = records.firstIndex(where: { $0.id == id && $0.scope == scope && $0.phase != .working }) else {
            throw ProjectProblem("The report is unavailable in the current scope or is still running.")
        }
        var next = records
        next.remove(at: index)
        try persist(next, assessments: assessments.filter { $0.key.recordID != id },
                    candidateDecisions: candidateDecisions.filter { $0.origin.reviewID != id },
                    qualifications: qualifications.filter { $0.origin.reviewID != id },
                    matrices: matrices.filter { $0.reviewID != id })
    }

    /// Only whole-library reset can explicitly clear an unreadable archive.
    func reset() throws {
        guard !records.contains(where: { $0.phase == .working }) else { throw LibraryBackup.Issue.busy }
        guard activeRecordID == nil, activeQualificationID == nil, !qualifications.contains(where: { $0.phase.active }),
              !matrices.contains(where: { $0.phase.active }) else { throw LibraryBackup.Issue.busy }
        let resetWriter = try storage.acquireWriter()
        defer { WorkspaceArchiveStamp.releaseWriter(resetWriter) }
        try storage.remove()
        archiveStamp = try readStamp()
        records = []; rolePresets = []; assessments = []; candidateDecisions = []; qualifications = []; matrices = []; issue = nil
    }
}

struct ProjectSubagentHistoryView: View {
    @ObservedObject var history: ProjectSubagentHistory
    @ObservedObject var model: ChatViewModel
    @ObservedObject var actions: ProjectActions
    let scope: ProjectSubagentScope
    var onContinue: (ProjectSubagentRecord) -> Void = { _ in }
    var onGuide: ((ProjectSubagentRecord) -> Void)? = nil
    var onCompare: ((ProjectSubagentRecord) -> Void)? = nil
    var onRepeat: ((ProjectSubagentRecord) -> Void)? = nil
    var onAssess: ((ProjectSubagentRecord) -> Void)? = nil
    var onOpenCandidateActivity: ((ProjectSubagentCandidateDecision, UUID) throws -> Void)? = nil
    var onVerifyCandidate: ((ProjectSubagentCandidateDecision) throws -> Void)? = nil
    var onExpand: ((ProjectSubagentRecord) -> Void)? = nil
    var initialID: UUID? = nil
    @State private var selectedID: UUID?
    @State private var title = ""
    @State private var issue: String?
    @State private var confirmingDelete = false
    @State private var comparison: ProjectSubagentRepeatComparison?
    @State private var deletingDecision: ProjectSubagentCandidateDecision?
    @State private var selectedQualification: ProjectSubagentQualificationReceipt?
    @State private var deletingQualification: ProjectSubagentQualificationReceipt?
    @State private var selectedMatrix: ProjectSubagentQualificationMatrixReceipt?
    @State private var deletingMatrix: ProjectSubagentQualificationMatrixReceipt?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.runWorkspaceCommand) private var navigate

    private var selected: ProjectSubagentRecord? {
        selectedID.flatMap { history.report($0, in: scope) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("This project · \(scope.provider.rawValue)")
                .font(.headline)
            Text("App-local history for the exact project folder and provider route. Incomplete reviews with exact source receipts can be explicitly continued using the same model; never automatically replayed. Reports are not included in portable backups unless saved in Artifacts.")
                .font(.caption).foregroundStyle(.secondary)
            if let error = history.issue { Text(error).font(.caption).foregroundStyle(.orange) }
            if let issue { Text(issue).font(.caption).foregroundStyle(.orange) }
            if history.reports(in: scope).isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "clock.arrow.circlepath").font(.largeTitle).foregroundStyle(.secondary)
                    Text("No saved reports in this scope").font(.headline)
                    Text("Completed and interrupted review receipts will appear here.").foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(alignment: .top, spacing: 12) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(history.reports(in: scope)) { record in
                                Button {
                                    selectedID = record.id
                                    title = record.title; issue = nil
                                } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(verbatim: record.title).fontWeight(.medium).lineLimit(2)
                                        Text("\(record.status) · \(record.completedCount)/\(record.results.count) · \(record.execution?.rawValue ?? MiniTaskPlan.Execution.serial.rawValue)")
                                            .font(.caption).foregroundStyle(record.phase == .interrupted ? Color.orange : Color.secondary)
                                        Text(record.updated.formatted(date: .abbreviated, time: .shortened))
                                            .font(.caption2).foregroundStyle(.secondary)
                                    }.frame(maxWidth: .infinity, alignment: .leading).padding(8)
                                        .background(record.id == selectedID ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.055),
                                                    in: RoundedRectangle(cornerRadius: 8))
                                }.buttonStyle(.plain).accessibilityAddTraits(record.id == selectedID ? .isSelected : [])
                            }
                        }
                    }.frame(width: 205).frame(maxHeight: .infinity)
                    Divider()
                    if let record = selected {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                TextField("Report title", text: $title).workspaceField()
                                Button("Rename") {
                                    do { try history.rename(record.id, in: scope, to: title); issue = nil }
                                    catch { issue = error.localizedDescription }
                                }.buttonStyle(ActionStyle(.quiet)).disabled(record.phase == .working || history.issue != nil)
                            }
                            if record.phase == .interrupted {
                                Label("Recovered interrupted review · no automatic replay", systemImage: "exclamationmark.triangle")
                                    .font(.caption).foregroundStyle(.orange)
                            }
                            let qualifications = history.linkedQualifications(for: record.id, in: scope)
                            if !qualifications.isEmpty {
                                DisclosureGroup("Private fixture qualifications (\(qualifications.count))") {
                                    ScrollView {
                                        VStack(alignment: .leading, spacing: 6) {
                                            ForEach(qualifications) { entry in
                                                HStack {
                                                    VStack(alignment: .leading, spacing: 2) {
                                                        Text(record.results.first(where: { $0.id == entry.origin.resultID })?.title ?? "Candidate")
                                                            .font(.caption.weight(.medium))
                                                        Text(entry.execution.label + " · " + entry.phase.rawValue)
                                                            .font(.caption).foregroundStyle(.secondary)
                                                        Text(entry.created.formatted(date: .abbreviated, time: .shortened)).font(.caption2).foregroundStyle(.secondary)
                                                    }
                                                    Spacer()
                                                    Button("Inspect receipt…") { selectedQualification = entry }.buttonStyle(ActionStyle(.quiet, compact: true))
                                                    Button("Remove…") { deletingQualification = entry }.buttonStyle(ActionStyle(.quiet, compact: true))
                                                        .disabled(entry.phase.active || history.issue != nil)
                                                }
                                            }
                                        }.padding(.vertical, 6)
                                    }.frame(maxHeight: 112)
                                    Text("Historical private copies only; current source and test correctness are not established.").font(.caption2).foregroundStyle(.secondary)
                                }.font(.caption)
                            }
                            matrixHistoryRows(record)
                            let linkedDecisions = history.linkedCandidateDecisions(for: record.id, in: scope)
                            if !linkedDecisions.isEmpty {
                                DisclosureGroup("Linked candidate actions (\(linkedDecisions.count))") {
                                    VStack(alignment: .leading, spacing: 7) {
                                        ForEach(linkedDecisions) { decision in
                                            VStack(alignment: .leading, spacing: 4) {
                                                Text(record.results.first(where: { $0.id == decision.origin.resultID })?.title ?? "Candidate")
                                                    .font(.caption.weight(.medium))
                                                Text(decision.observation(actions: actions).rawValue)
                                                    .font(.caption).foregroundStyle(.secondary)
                                                Text(decision.created.formatted(date: .abbreviated, time: .shortened))
                                                    .font(.caption2).foregroundStyle(.secondary)
                                                HStack {
                                                    if let onVerifyCandidate, decision.observation(actions: actions) == .applied {
                                                        Button("Prepare verification…") {
                                                            do { try onVerifyCandidate(decision) }
                                                            catch { issue = error.localizedDescription }
                                                        }.buttonStyle(ActionStyle(.quiet, compact: true))
                                                    }
                                                    if let onOpenCandidateActivity, let eventID = decision.activityEventID(actions: actions) {
                                                        Button("Inspect Activity receipt…") {
                                                            do { try onOpenCandidateActivity(decision, eventID) }
                                                            catch { issue = error.localizedDescription }
                                                        }.buttonStyle(ActionStyle(.quiet, compact: true))
                                                    }
                                                    Button("Remove link…") { deletingDecision = decision }
                                                        .buttonStyle(ActionStyle(.quiet, compact: true))
                                                }
                                            }
                                        }
                                        Text("An action was observed then; current source and test outcomes may differ. No tests are implied.")
                                            .font(.caption2).foregroundStyle(.secondary)
                                    }.padding(.vertical, 7)
                                }.font(.caption)
                            }
                            if let onAssess, !ProjectSubagentAssessmentFinding.list(record).isEmpty {
                                HStack {
                                    Text("\(history.findingAssessments(for: record.id, in: scope).count) local owner assessment(s) · not test proof")
                                        .font(.caption).foregroundStyle(.secondary)
                                    Spacer()
                                    Button("Assess located findings…") { onAssess(record) }
                                        .buttonStyle(ActionStyle(.quiet, compact: true)).disabled(history.issue != nil)
                                }
                            }
                            if let onRepeat, record.canRepeat {
                                HStack(alignment: .center) {
                                    Text("Run every original role again on the latest reviewed source versions. No prior output is reused.")
                                        .font(.caption).foregroundStyle(.secondary)
                                    Spacer()
                                    Button("Repeat on latest sources…") { onRepeat(record) }
                                        .buttonStyle(ActionStyle(.quiet, compact: true))
                                        .disabled(!model.canPickModel || history.issue != nil || !record.modelName.utf8.elementsEqual(model.selectedModel.utf8))
                                }
                            }
                            if let onExpand, record.phase != .working {
                                HStack {
                                    Text("Prefill a new editable review and add/remove current evidence.")
                                        .font(.caption).foregroundStyle(.secondary)
                                    Spacer()
                                    Button("Edit sources for new review…") { onExpand(record) }
                                        .buttonStyle(ActionStyle(.quiet, compact: true)).disabled(history.issue != nil)
                                }
                            }
                            if let link = record.focusedLink {
                                Text("Focused candidate task · " + String(link.judgments.count) + " selected owner judgments · " + String(link.protectedSources.count) + " protected original sources")
                                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                                if history.report(link.originID, in: scope) == nil {
                                    Text("Original focused report was removed. Historical candidate remains readable; continuation requires the original exact evidence.").font(.caption2).foregroundStyle(.orange)
                                }
                            }
                            if let link = record.investigationLink {
                                DisclosureGroup("Investigation round \(link.round)/\(ProjectSubagentInvestigationLink.maxAdditionalRounds) · \(link.acceptedRequests.count + link.searches.count) accepted evidence receipt(s)") {
                                    VStack(alignment: .leading, spacing: 5) {
                                        ForEach(link.acceptedRequests) { request in
                                            Text(verbatim: request.path + " · " + request.id).font(.caption).textSelection(.enabled)
                                        }
                                        ForEach(link.searches) { observation in
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(verbatim: observation.path + ":" + String(observation.line) + " · " + observation.requestID)
                                                    .font(.caption).textSelection(.enabled)
                                                Text("Owner-selected literal hit · " + String(observation.scannedCount) + " scanned, " +
                                                     String(observation.skippedCount) + " skipped, " + String(observation.notScanned) + " not scanned")
                                                    .font(.caption2).foregroundStyle(.secondary)
                                            }
                                        }
                                        if let parent = history.report(link.originID, in: scope) {
                                            if let versions = try? ProjectSubagentInvestigationSourceChanges(parent: parent, current: record) {
                                                DisclosureGroup(versions.label) {
                                                    VStack(alignment: .leading, spacing: 4) {
                                                        ForEach(versions.changes) { change in
                                                            Text(verbatim: change.path + " · " + change.kind.rawValue).font(.caption).textSelection(.enabled)
                                                        }
                                                    }
                                                }.font(.caption)
                                            }
                                            Button("Inspect prior investigation round") {
                                                selectedID = parent.id; title = parent.title; issue = nil
                                            }.buttonStyle(ActionStyle(.quiet, compact: true))
                                        } else {
                                            Text("Prior report removed; this exact linked round remains inspectable.").font(.caption).foregroundStyle(.secondary)
                                        }
                                    }.padding(.vertical, 5)
                                }.font(.caption)
                            }
                            if let link = record.repeatLink, record.phase != .working {
                                HStack {
                                    Text("Fresh repeated review · baseline receipt " + String(link.baselineID.uuidString.prefix(8)))
                                        .font(.caption).foregroundStyle(.secondary)
                                    Spacer()
                                    if let baseline = history.report(link.baselineID, in: scope) {
                                        Button("Compare baseline…") {
                                            do { comparison = try ProjectSubagentRepeatComparison(baseline: baseline, current: record); issue = nil }
                                            catch { issue = error.localizedDescription }
                                        }.buttonStyle(ActionStyle(.quiet, compact: true))
                                    } else { Text("Baseline removed").font(.caption).foregroundStyle(.secondary) }
                                }
                            }
                            if record.canContinue {
                                let sameModel = record.modelName.utf8.elementsEqual(model.selectedModel.utf8)
                                HStack(alignment: .center) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text("\(record.completedWorkers.count) independent report(s) retained · \(record.continuationCallCount) new call(s)")
                                            .font(.caption)
                                        if !sameModel { Text("Choose the original model: \(record.modelName)").font(.caption2).foregroundStyle(.orange) }
                                        else { Text("Will recheck exact source versions before approval.").font(.caption2).foregroundStyle(.secondary) }
                                    }
                                    Spacer()
                                    Button("Review continuation…") { onContinue(record) }
                                        .buttonStyle(ActionStyle(.primary, compact: true))
                                        .disabled(!sameModel || history.issue != nil || !model.canPickModel)
                                }
                            } else if record.sourceReceipts == nil && record.completedCount < record.results.count {
                                Text("This older report has no exact source-version receipts. Start a fresh review.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            ScrollView {
                                Text(verbatim: record.report).font(.callout).textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }.frame(maxHeight: .infinity)
                            HStack {
                                Button("Delete report…", role: .destructive) { confirmingDelete = true }
                                    .buttonStyle(ActionStyle(.danger, compact: true))
                                    .disabled(record.phase == .working || history.issue != nil)
                                Spacer()
                                if let onCompare, record.reviewFormat == .patchCandidates, record.completedCount > 0 {
                                    Button("Compare candidates…") { onCompare(record) }
                                        .buttonStyle(ActionStyle(.quiet, compact: true)).disabled(record.phase == .working || history.issue != nil)
                                } else if let onGuide, record.reviewFormat != .patchCandidates, record.sourceReceipts != nil, record.completedCount > 0 {
                                    Button("Prepare Guided task…") { onGuide(record) }
                                        .buttonStyle(ActionStyle(.quiet, compact: true)).disabled(record.phase == .working || history.issue != nil)
                                }
                                Button("Save in Artifacts") {
                                    guard model.artifacts.create(title: record.title, body: record.report, label: "Saved review report") != nil else {
                                        issue = "Couldn’t save the report in Artifacts."; return
                                    }
                                    dismiss(); navigate(.artifact)
                                }.buttonStyle(ActionStyle(.primary, compact: true)).disabled(record.phase == .working)
                            }
                        }.frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        Text("Select a report to inspect worker receipts and generated findings.")
                            .font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }.frame(maxHeight: .infinity)
            }
            Text("\(history.records.count) / \(ProjectSubagentHistory.capacity) saved reports across this Mac. Delete unwanted reports in their original scope to make room; no automatic eviction.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxHeight: .infinity)
        .onAppear {
            if let initialID, let record = history.report(initialID, in: scope) {
                selectedID = record.id; title = record.title; issue = nil
            }
        }
        .sheet(item: $comparison) { comparison in ProjectSubagentRepeatComparisonView(comparison: comparison) }
        .sheet(item: $selectedMatrix) { receipt in
            ProjectSubagentQualificationMatrixReceiptView(receipt: receipt, titleFor: { id in
                history.report(receipt.reviewID, in: receipt.scope)?.results.first(where: { $0.id == id })?.title ?? id.uuidString
            }, save: {
                if model.artifacts.create(title: "Independent private qualification matrix", body: receipt.report, label: "Qualification") == nil {
                    issue = "Could not save the matrix receipt in Artifacts."
                }
            }, close: { selectedMatrix = nil })
        }
        .confirmationDialog("Remove the saved candidate matrix?", isPresented: Binding(get: { deletingMatrix != nil }, set: { if !$0 { deletingMatrix = nil } }), titleVisibility: .visible) {
            Button("Remove matrix receipt", role: .destructive) {
                guard let matrix = deletingMatrix else { return }
                do { try history.deleteMatrix(matrix.id, in: scope); deletingMatrix = nil }
                catch { issue = error.localizedDescription; deletingMatrix = nil }
            }
        } message: { Text("This removes only the saved matrix receipt. Project files and previously saved Artifacts are unaffected.") }
        .sheet(item: $selectedQualification) { receipt in
            ProjectSubagentQualificationReceiptView(receipt: receipt, title: "Saved private fixture qualification",
                detail: "Actual historical observations · no current test proof", save: {
                    if model.artifacts.create(title: "Private fixture qualification", body: receipt.report, label: "Qualification") == nil {
                        issue = "Couldn’t save the qualification receipt in Artifacts."
                    }
                }, close: { selectedQualification = nil })
        }
        .confirmationDialog("Remove this private fixture receipt?", isPresented: Binding(get: { deletingQualification != nil }, set: { if !$0 { deletingQualification = nil } }), titleVisibility: .visible) {
            Button("Remove receipt", role: .destructive) {
                guard let receipt = deletingQualification else { return }
                do { try history.deleteQualification(receipt.id, in: scope); deletingQualification = nil }
                catch { issue = error.localizedDescription; deletingQualification = nil }
            }
        } message: { Text("This removes only the saved qualification receipt. Project files and previously saved Artifacts are unaffected.") }
        .onChange(of: scope) { _ in selectedID = nil; title = ""; issue = nil }
        .confirmationDialog("Remove this candidate action link?", isPresented: Binding(get: { deletingDecision != nil }, set: { if !$0 { deletingDecision = nil } }), titleVisibility: .visible) {
            Button("Remove link", role: .destructive) {
                guard let decision = deletingDecision else { return }
                do { try history.removeCandidateDecision(decision.id, in: scope); deletingDecision = nil }
                catch { issue = error.localizedDescription; deletingDecision = nil }
            }
        } message: { Text("This removes only the candidate-to-action history link. Actual edits, Activity and Recovery receipts are unaffected.") }
        .confirmationDialog("Delete this saved report?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete report", role: .destructive) {
                guard let record = selected else { return }
                do { try history.delete(record.id, in: scope); selectedID = nil; title = ""; issue = nil }
                catch { issue = error.localizedDescription }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes the local report history entry and its linked private fixture and matrix receipts. Previously saved Artifacts and project files are unaffected.")
        }
    }

    @ViewBuilder private func matrixHistoryRows(_ record: ProjectSubagentRecord) -> some View {
        let linked = history.linkedMatrices(for: record.id, in: scope)
        if !linked.isEmpty {
            DisclosureGroup("Independent private matrices (\(linked.count))") {
                ScrollView {
                    VStack(alignment: .leading, spacing: 7) {
                        ForEach(linked) { entry in
                            HStack(alignment: .top) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("One baseline · \(entry.alternatives.count) alternatives").font(.caption.weight(.medium))
                                    Text(entry.phase.rawValue + " · " + entry.test.name).font(.caption).foregroundStyle(.secondary)
                                    Text(entry.created.formatted(date: .abbreviated, time: .shortened)).font(.caption2).foregroundStyle(.secondary)
                                }
                                Spacer(); Button("Inspect…") { selectedMatrix = entry }.buttonStyle(ActionStyle(.quiet, compact: true))
                                Button("Remove…") { deletingMatrix = entry }.buttonStyle(ActionStyle(.quiet, compact: true))
                                    .disabled(entry.phase.active || history.issue != nil)
                            }
                        }
                    }.padding(.vertical, 6)
                }.frame(maxHeight: 112)
                Text("Historical independent copies only; current source and correctness are not established.").font(.caption2).foregroundStyle(.secondary)
            }.font(.caption)
        }
    }

}
