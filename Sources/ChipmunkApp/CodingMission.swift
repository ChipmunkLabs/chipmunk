import Foundation
import Darwin
import CryptoKit
import SwiftUI

/// A private local owner-authored checklist. It stores plan text and selected
/// project-relative path names, not source content, commands, model output,
/// credentials or permissions. Every next step is an explicit fresh review.
struct CodingMission: Codable, Equatable, Identifiable {
    static let maxSteps = 8
    static let maxLinksPerStep = 8

    struct Evidence: Codable, Equatable, Identifiable {
        enum Kind: String, Codable { case guided, candidate }
        let kind: Kind
        let recordID: UUID
        let resultID: UUID?
        let fingerprint: Data
        let attachedAt: Date
        var id: String { kind.rawValue + ":" + recordID.uuidString + (resultID.map { ":" + $0.uuidString } ?? "") }

        var valid: Bool {
            fingerprint.count == SHA256.byteCount && (kind == .candidate) == (resultID != nil) &&
            (Date.distantPast...Date.distantFuture).contains(attachedAt)
        }

        fileprivate static func fingerprint<T: Encodable>(_ value: T) throws -> Data {
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            return Data(SHA256.hash(data: try encoder.encode(value)))
        }

        fileprivate static func guided(_ record: CodingWorkflowRecoveryRecord, now: Date) throws -> Self {
            guard record.valid, record.phase != .active else { throw ProjectProblem("Only a closed historical Guided checkpoint can be attached.") }
            return .init(kind: .guided, recordID: record.id, resultID: nil, fingerprint: try fingerprint(record), attachedAt: now)
        }
    }

    struct CandidateChoice: Identifiable {
        let record: ProjectSubagentRecord
        let result: ProjectSubagentResult
        var id: String { record.id.uuidString + ":" + result.id.uuidString }
        var label: String { result.title + " · " + record.title }

        fileprivate struct Fingerprint: Encodable {
            let reportID: UUID
            let scope: ProjectSubagentScope
            let brief: String
            let paths: [String]
            let sources: [ProjectSubagentSourceReceipt]
            let modelName: String
            let workerSetups: [ProjectSubagentWorkerSetup]?
            let result: ProjectSubagentResult
        }

        fileprivate func fingerprint() throws -> Data {
            guard let sources = record.sourceReceipts else { throw ProjectProblem("The candidate lacks exact source receipts.") }
            // Report title and rename time are metadata; retain the exact
            // immutable reviewed input, route, worker identity and proposal.
            return try Evidence.fingerprint(Fingerprint(reportID: record.id, scope: record.scope, brief: record.brief,
                paths: record.paths, sources: sources, modelName: record.modelName, workerSetups: record.workerSetups, result: result))
        }
    }

    struct Step: Codable, Equatable, Identifiable {
        let id: UUID
        var goal: String
        var paths: [String]
        var evidence: [Evidence]

        init(goal: String) { id = UUID(); self.goal = goal; paths = []; evidence = [] }

        var valid: Bool {
            (1...4096).contains(goal.utf8.count) && goal == goal.trimmingCharacters(in: .whitespacesAndNewlines) &&
            paths.count <= ProjectBatchSelection.maxFiles && paths == paths.sorted() &&
            Set(paths).count == paths.count && paths.allSatisfy(ProjectFolderScope.permitted) &&
            evidence.count <= CodingMission.maxLinksPerStep && evidence.allSatisfy(\.valid) &&
            Set(evidence.map(\.id)).count == evidence.count && zip(evidence, evidence.dropFirst()).allSatisfy { $0.0.attachedAt <= $0.1.attachedAt } && (evidence.isEmpty || !paths.isEmpty)
        }

        fileprivate static func samePaths(_ lhs: [String], _ rhs: [String]) -> Bool {
            lhs.count == rhs.count && zip(lhs.sorted(), rhs.sorted()).allSatisfy { $0.0.utf8.elementsEqual($0.1.utf8) }
        }

        func matches(_ record: CodingWorkflowRecoveryRecord, projectIdentity: Data) -> Bool {
            guard record.valid, record.phase != .active, record.rootIdentity == projectIdentity,
                  record.goal.utf8.elementsEqual(goal.utf8), !paths.isEmpty else { return false }
            let boundDeclarations = ([record.primaryDeclaration] + record.checks.map { $0.spec.declaration }).compactMap { $0?.path }
            let covered = record.paths + record.protected.map(\.id) + boundDeclarations
            func includes(_ wanted: String, in values: [String]) -> Bool { values.contains { $0.utf8.elementsEqual(wanted.utf8) } }
            // Each mission path is present with exact recorded version
            // evidence, editable or explicitly read-only. Extra protected
            // test fixtures are permitted, never extra editable targets.
            return paths.allSatisfy { includes($0, in: covered) } && record.paths.allSatisfy { includes($0, in: paths) }
        }
        func matches(_ record: ProjectSubagentRecord, scope: ProjectSubagentScope, projectIdentity: Data) -> Bool {
            record.valid && record.phase != .working && record.reviewFormat == .patchCandidates &&
            record.scope == scope && scope.project == projectIdentity && record.sourceReceipts != nil &&
            record.brief.utf8.elementsEqual(goal.utf8) && Self.samePaths(record.paths, paths) && !paths.isEmpty
        }
    }

    enum Status: String, Equatable {
        case pending = "Not yet verified"
        case verified = "Historical suite verified"
        case failed = "Reviewed suite failed"
        case unconfirmed = "Historical outcome unconfirmed"
        case unavailable = "Linked evidence unavailable"
        case candidate = "Candidate proposal · not verified"
    }

    let id: UUID
    let projectIdentity: Data
    let title: String
    let objective: String
    let created: Date
    var updated: Date
    var steps: [Step]

    init(root: ProjectFolderScope, title: String, objective: String, goals: [String], now: Date = Date()) throws {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanObjective = objective.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanGoals = goals.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        id = UUID(); projectIdentity = root.identity; self.title = cleanTitle; self.objective = cleanObjective
        created = now; updated = now; steps = cleanGoals.map(Step.init(goal:))
        guard valid else { throw ProjectProblem("Use a title up to 160 bytes, an objective up to 4 KB, and one to eight nonempty steps of up to 4 KB each.") }
    }

    var valid: Bool {
        let dates = Date.distantPast...Date.distantFuture
        let links = steps.flatMap(\.evidence)
        return projectIdentity.count == SHA256.byteCount && dates.contains(created) && dates.contains(updated) &&
            updated >= created && (1...160).contains(title.utf8.count) && (1...4096).contains(objective.utf8.count) &&
            title == title.trimmingCharacters(in: .whitespacesAndNewlines) &&
            objective == objective.trimmingCharacters(in: .whitespacesAndNewlines) &&
            (1...Self.maxSteps).contains(steps.count) && Set(steps.map(\.id)).count == steps.count && steps.allSatisfy(\.valid) &&
            Set(links.map(\.id)).count == links.count && links.allSatisfy { $0.attachedAt >= created && $0.attachedAt <= updated }
    }

    /// A known terminal outcome is not automatically a passing suite.
    static func guidedStatus(_ record: CodingWorkflowRecoveryRecord) -> Status {
        guard record.valid, record.phase != .active else { return .unavailable }
        guard record.phase == .completed, record.terminalKnown, let last = record.events.last else { return .unconfirmed }
        if record.checks.isEmpty, last.step == .verificationObserved, last.positive { return .verified }
        if last.step == .additionalObserved, let i = last.additionalIndex, i == record.checks.count - 1,
           record.checks.indices.contains(i),
           record.checks[i].spec.confirms(status: last.status, execution: last.execution) { return .verified }
        return last.failed ? .failed : .unconfirmed
    }

    func candidateChoices(for step: Step, records: [ProjectSubagentRecord], scope: ProjectSubagentScope?) -> [CandidateChoice] {
        guard steps.contains(step), let scope else { return [] }
        return records.filter { step.matches($0, scope: scope, projectIdentity: projectIdentity) }
            .flatMap { record in
                record.results.filter { $0.role != nil && $0.state == .complete && $0.candidate?.accepted == true }
                    .map { CandidateChoice(record: record, result: $0) }
            }
    }

    func status(of link: Evidence, in step: Step, guided records: [CodingWorkflowRecoveryRecord],
                candidates: [ProjectSubagentRecord] = [], scope: ProjectSubagentScope? = nil) -> Status {
        guard step.evidence.contains(link) else { return .unavailable }
        switch link.kind {
        case .guided:
            guard let record = records.first(where: { $0.id == link.recordID }), step.matches(record, projectIdentity: projectIdentity),
                  (try? Evidence.fingerprint(record)) == link.fingerprint else { return .unavailable }
            return Self.guidedStatus(record)
        case .candidate:
            guard let choice = candidateChoices(for: step, records: candidates, scope: scope).first(where: {
                $0.record.id == link.recordID && $0.result.id == link.resultID
            }), (try? choice.fingerprint()) == link.fingerprint else { return .unavailable }
            return .candidate
        }
    }

    func status(of step: Step, guided records: [CodingWorkflowRecoveryRecord],
                candidates: [ProjectSubagentRecord] = [], scope: ProjectSubagentScope? = nil) -> Status {
        guard steps.contains(step) else { return .unavailable }
        if let latest = step.evidence.last(where: { $0.kind == .guided }) {
            return status(of: latest, in: step, guided: records, candidates: candidates, scope: scope)
        }
        if let latest = step.evidence.last(where: { $0.kind == .candidate }) {
            return status(of: latest, in: step, guided: records, candidates: candidates, scope: scope)
        }
        return .pending
    }

    func verifiedCount(guided records: [CodingWorkflowRecoveryRecord]) -> Int {
        steps.filter { status(of: $0, guided: records) == .verified }.count
    }

    func nextStep(guided records: [CodingWorkflowRecoveryRecord]) -> UUID? {
        steps.first { status(of: $0, guided: records) != .verified }?.id
    }
}

@MainActor
final class CodingMissionStore: ObservableObject {
    static let capacity = 24
    private struct Archive: Codable { var version = 1; let missions: [CodingMission] }
    private let storage: WorkspaceArchive
    private var writer: FileHandle?
    private var archiveStamp: WorkspaceArchiveStamp?
    private func readStamp() throws -> WorkspaceArchiveStamp {
        try WorkspaceArchiveStamp.read(directory: storage.directory, filename: storage.filename, limit: storage.limit)
    }
    @Published private(set) var missions: [CodingMission] = []
    @Published private(set) var issue: String?

    init(directory: URL?) {
        storage = WorkspaceArchive(directory: directory, filename: "coding-missions.json", limit: 2 * 1024 * 1024)
        do {
            writer = try storage.acquireWriter()
            let before = try readStamp()
            let loaded = try storage.load(Archive.self)
            guard before == (try readStamp()) else { throw CocoaError(.fileReadCorruptFile) }
            archiveStamp = before
            guard let archive = loaded else { return }
            guard archive.version == 1, archive.missions.count <= Self.capacity,
                  Set(archive.missions.map(\.id)).count == archive.missions.count,
                  archive.missions.allSatisfy(\.valid) else { throw CocoaError(.fileReadCorruptFile) }
            missions = archive.missions
        } catch { issue = "Coding missions could not be opened safely. Existing data was left untouched." }
    }

    deinit { WorkspaceArchiveStamp.releaseWriter(writer) }

    func reports(in root: ProjectFolderScope) -> [CodingMission] {
        missions.filter { $0.projectIdentity == root.identity }.sorted { $0.updated > $1.updated }
    }

    private func persist(_ next: [CodingMission]) throws {
        guard issue == nil, next.count <= Self.capacity, next.allSatisfy(\.valid),
              Set(next.map(\.id)).count == next.count else {
            throw ProjectProblem(issue ?? "The mission history exceeds its safe storage limits.")
        }
        do {
            try validateCurrentArchive()
            guard let expected = archiveStamp else { throw CocoaError(.fileReadCorruptFile) }
            let committed = try storage.saveStamped(Archive(missions: next), expected: expected)
            guard committed == (try readStamp()) else { throw CocoaError(.fileReadCorruptFile) }
            archiveStamp = committed; missions = next
        }
        catch {
            issue = "Mission changes could not be saved. Reopen the mission store before editing again."
            throw ProjectProblem(issue!)
        }
    }

    func validateCurrentArchive() throws {
        do {
            guard issue == nil, let archiveStamp, archiveStamp == (try readStamp()) else { throw CocoaError(.fileReadCorruptFile) }
        } catch {
            issue = "Coding mission history changed outside this writer. Reopen before using its saved recipes or evidence."
            throw ProjectProblem(issue!)
        }
    }

    private func validateRoot(_ root: ProjectFolderScope) throws {
        let fd = try root.openRoot()
        close(fd)
    }

    @discardableResult
    func create(root: ProjectFolderScope, title: String, objective: String, goals: [String]) throws -> UUID {
        try validateRoot(root)
        guard missions.count < Self.capacity else { throw ProjectProblem("Up to 24 missions can be saved. Delete an unused plan before creating another.") }
        let record = try CodingMission(root: root, title: title, objective: objective, goals: goals)
        try persist([record] + missions)
        return record.id
    }

    private func location(_ id: UUID, step: UUID, root: ProjectFolderScope) throws -> (Int, Int) {
        try validateRoot(root)
        try validateCurrentArchive()
        guard let m = missions.firstIndex(where: { $0.id == id && $0.projectIdentity == root.identity }),
              let s = missions[m].steps.firstIndex(where: { $0.id == step }) else {
            throw ProjectProblem("The selected mission step is not available in this project.")
        }
        return (m, s)
    }

    func configure(_ id: UUID, step: UUID, index: ProjectIndex, goal: String, paths: Set<String>) throws {
        let (m, s) = try location(id, step: step, root: index.root)
        let trimmed = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        let wanted = Set(paths.map { Data($0.utf8) })
        let available = index.entries.filter { !$0.missing }.map { Data($0.id.utf8) }
        guard !index.sourceScopeBlocked, missions[m].steps[s].evidence.isEmpty,
              (1...4096).contains(trimmed.utf8.count), paths.count <= ProjectBatchSelection.maxFiles,
              paths.allSatisfy(ProjectFolderScope.permitted), wanted.isSubset(of: Set(available)),
              available.filter({ wanted.contains($0) }).count == wanted.count else {
            throw ProjectProblem("Choose up to five current project paths and a nonempty goal. Detach linked evidence before changing a step's reviewed recipe.")
        }
        var next = missions
        next[m].steps[s].goal = trimmed; next[m].steps[s].paths = paths.sorted()
        next[m].updated = max(Date(), next[m].updated)
        try persist(next)
    }

    @discardableResult
    func appendStep(_ id: UUID, root: ProjectFolderScope, goal: String) throws -> UUID {
        try validateRoot(root)
        guard let m = missions.firstIndex(where: { $0.id == id && $0.projectIdentity == root.identity }),
              missions[m].steps.count < CodingMission.maxSteps else {
            throw ProjectProblem("Choose the current mission with fewer than eight steps.")
        }
        let step = CodingMission.Step(goal: goal.trimmingCharacters(in: .whitespacesAndNewlines))
        guard step.valid else { throw ProjectProblem("Enter a nonempty step goal up to 4 KB.") }
        var next = missions; next[m].steps.append(step); next[m].updated = max(Date(), next[m].updated)
        try persist(next)
        return step.id
    }

    func moveStep(_ id: UUID, step: UUID, root: ProjectFolderScope, offset: Int) throws {
        let (m, s) = try location(id, step: step, root: root)
        guard offset == -1 || offset == 1, missions[m].steps.indices.contains(s + offset) else {
            throw ProjectProblem("The step cannot move further in that direction.")
        }
        var next = missions; next[m].steps.swapAt(s, s + offset); next[m].updated = max(Date(), next[m].updated)
        try persist(next)
    }

    func removeStep(_ id: UUID, step: UUID, root: ProjectFolderScope) throws {
        let (m, s) = try location(id, step: step, root: root)
        guard missions[m].steps.count > 1, missions[m].steps[s].evidence.isEmpty else {
            throw ProjectProblem("Keep at least one step, and detach evidence before removing a step.")
        }
        var next = missions; next[m].steps.remove(at: s); next[m].updated = max(Date(), next[m].updated)
        try persist(next)
    }

    /// Reads only the exact owner-selected paths; the usual destination view
    /// will present another source review before any model or tool activity.
    func handoff(_ id: UUID, step: UUID, index: ProjectIndex, allowLargeGuided: Bool = false) throws -> ProjectCodePlanHandoff {
        guard issue == nil else { throw ProjectProblem(issue!) }
        let (m, s) = try location(id, step: step, root: index.root)
        let selected = missions[m].steps[s]
        guard !selected.paths.isEmpty else { throw ProjectProblem("Choose at least one current source path for this step.") }
        let files: [ProjectFile]
        if allowLargeGuided { files = try CodingWorkflowSelection(question: selected.goal, names: Set(selected.paths), index: index).files }
        else { files = try ProjectQuestion(question: selected.goal, names: Set(selected.paths), index: index).files }
        let sources = files.enumerated().map { ProjectCodePlanRequest.Source(id: $0.offset + 1, file: $0.element) }
        let handoff = ProjectCodePlanHandoff(goal: selected.goal, root: index.root, indexID: index.snapshot, sources: sources)
        try handoff.validate(in: index)
        return handoff
    }

    func handoffFresh(_ id: UUID, step: UUID, index: ProjectIndex, allowLargeGuided: Bool = false) async throws -> ProjectCodePlanHandoff {
        let (m, s) = try location(id, step: step, root: index.root)
        let selected = missions[m].steps[s]
        try await CodingSourceEligibility.validate(paths: Set(selected.paths), in: index)
        try Task.checkCancellation()
        let (currentMission, currentStep) = try location(id, step: step, root: index.root)
        guard missions[currentMission].steps[currentStep] == selected else { throw ProjectProblem("The saved mission recipe changed during source review.") }
        let handoff = try handoff(id, step: step, index: index, allowLargeGuided: allowLargeGuided)
        try await CodingSourceEligibility.validate(paths: Set(selected.paths), in: index)
        try Task.checkCancellation()
        let (latestMission, latestStep) = try location(id, step: step, root: index.root)
        guard missions[latestMission].steps[latestStep] == selected else { throw ProjectProblem("The saved mission recipe changed during source review.") }
        try handoff.validate(in: index)
        return handoff
    }

    /// The owner selects the exact closed record from the current authorized
    /// history. Never infer completion from a title or goal string alone.
    func attachGuided(_ id: UUID, step: UUID, checkpointID: UUID, root: ProjectFolderScope,
                      history: CodingWorkflowRecovery) throws {
        let (m, s) = try location(id, step: step, root: root)
        let mission = missions[m], selected = mission.steps[s]
        let checkpoint = try history.currentReportForEvidence(checkpointID, in: root)
        guard selected.matches(checkpoint, projectIdentity: mission.projectIdentity) else {
            throw ProjectProblem("Choose a closed checkpoint for this exact project, step goal and reviewed source coverage (editable or explicitly read-only).")
        }
        let now = max(Date(), mission.updated)
        let link = try CodingMission.Evidence.guided(checkpoint, now: now)
        try append(link, mission: m, step: s, now: now)
    }

    func attachCandidate(_ id: UUID, step: UUID, reportID: UUID, resultID: UUID, root: ProjectFolderScope,
                         history: ProjectSubagentHistory, scope: ProjectSubagentScope) throws {
        let (m, s) = try location(id, step: step, root: root)
        let mission = missions[m], selected = mission.steps[s]
        let record = try history.currentReportForEvidence(reportID, in: scope)
        guard let choice = mission.candidateChoices(for: selected, records: [record], scope: scope).first(where: { $0.result.id == resultID }) else {
            throw ProjectProblem("Choose a completed accepted proposal for this exact project/provider, goal and source path set.")
        }
        let now = max(Date(), mission.updated)
        let link = CodingMission.Evidence(kind: .candidate, recordID: choice.record.id, resultID: choice.result.id,
            fingerprint: try choice.fingerprint(), attachedAt: now)
        try append(link, mission: m, step: s, now: now)
    }

    private func append(_ link: CodingMission.Evidence, mission m: Int, step s: Int, now: Date) throws {
        guard missions[m].steps[s].evidence.count < CodingMission.maxLinksPerStep,
              !missions[m].steps.flatMap(\.evidence).contains(where: { $0.id == link.id }) else {
            throw ProjectProblem("That exact evidence is already attached to this mission, or the step's evidence limit was reached.")
        }
        var next = missions
        next[m].steps[s].evidence.append(link); next[m].updated = now
        try persist(next)
    }

    func detach(_ id: UUID, step: UUID, evidenceID: String, root: ProjectFolderScope) throws {
        let (m, s) = try location(id, step: step, root: root)
        guard missions[m].steps[s].evidence.contains(where: { $0.id == evidenceID }) else { throw ProjectProblem("The evidence link is no longer present.") }
        var next = missions
        next[m].steps[s].evidence.removeAll { $0.id == evidenceID }
        next[m].updated = max(Date(), next[m].updated)
        try persist(next)
    }

    func delete(_ id: UUID, root: ProjectFolderScope) throws {
        try validateRoot(root)
        guard let i = missions.firstIndex(where: { $0.id == id && $0.projectIdentity == root.identity }) else {
            throw ProjectProblem("The mission is unavailable in this project.")
        }
        var next = missions; next.remove(at: i); try persist(next)
    }

    func reset() throws {
        if storage.directory != nil && writer == nil { writer = try storage.acquireWriter() }
        // Explicit whole-history reset may also repair a corrupt archive,
        // but must remove only the exact current bytes observed for reset.
        let expected = try readStamp()
        try storage.remove(expected: expected)
        let empty: WorkspaceArchiveStamp = storage.directory == nil ? .memory : .missing
        guard empty == (try readStamp()) else { throw ProjectProblem("Mission archive changed during reset. Existing history was not silently adopted.") }
        archiveStamp = empty; missions = []; issue = nil
    }
}
