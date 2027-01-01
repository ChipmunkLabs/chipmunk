import Foundation
import Darwin
import CryptoKit
import SwiftUI

/// Workflow checkpoints restore *setup*, not past approvals, files, model
/// prompts, replacement text, or executable arguments. A fresh draft rebuilds
/// every capability from the user's current project scope.
struct CodingWorkflowRecoveryRecord: Codable, Identifiable, Equatable {
    enum Phase: String, Codable {
        case active, paused, interrupted, completed
        var label: String { rawValue.capitalized }
    }
    enum Step: String, Codable {
        case prepared, baselineStarted, baselineObserved, baselineUnconfirmed,
             suggestionStarted, suggestionReturned, suggestionUnconfirmed,
             editStarted, editObserved, editUnconfirmed, verificationStarted,
             verificationObserved, verificationUnconfirmed, additionalStarted, additionalObserved, additionalUnconfirmed, repairPrepared
        var label: String {
            switch self {
            case .prepared: return "Goal and source snapshots prepared"
            case .baselineStarted: return "Baseline approval consumed / dispatch attempted"
            case .baselineObserved: return "Baseline receipt recorded"
            case .baselineUnconfirmed: return "Baseline receipt unavailable or sources changed"
            case .suggestionStarted: return "Model request authorized / dispatch attempted"
            case .suggestionReturned: return "Model replacement returned (not applied)"
            case .suggestionUnconfirmed: return "Model request did not return reviewed replacements"
            case .editStarted: return "Edit approval consumed / write attempted"
            case .editObserved: return "Applied replacement contents observed"
            case .editUnconfirmed: return "Write outcome not confirmed; inspect recovery"
            case .verificationStarted: return "Verification approval consumed / dispatch attempted"
            case .verificationObserved: return "Verification receipt recorded"
            case .verificationUnconfirmed: return "Verification unavailable or sources changed"
            case .additionalStarted: return "Additional check approval consumed / dispatch attempted"
            case .additionalObserved: return "Additional check receipt recorded"
            case .additionalUnconfirmed: return "Additional check unavailable or sources changed"
            case .repairPrepared: return "Repair round prepared; no approval reused"
            }
        }
        var additional: Bool { [.additionalStarted, .additionalObserved, .additionalUnconfirmed].contains(self) }
        var primaryCheck: Bool { [.baselineStarted, .baselineObserved, .baselineUnconfirmed, .verificationStarted, .verificationObserved, .verificationUnconfirmed].contains(self) }
        var checkStarted: Bool { [.baselineStarted, .verificationStarted, .additionalStarted].contains(self) }
        var edit: Bool { [.editStarted, .editObserved, .editUnconfirmed].contains(self) }
        var observed: Bool { [.baselineObserved, .verificationObserved, .additionalObserved].contains(self) }
    }
    struct Snapshot: Codable, Equatable, Identifiable {
        let id: String
        let digest: Data
        init(_ file: ProjectFile) {
            id = file.id
            // Includes metadata so a same-text replacement is still a new
            // version. Never store or reconstruct the original source.
            var bytes = Data("\(file.device):\(file.inode):\(file.mode):\(file.modifiedSeconds):\(file.modifiedNanos):".utf8)
            bytes.append(contentsOf: file.text.utf8)
            digest = Data(SHA256.hash(data: bytes))
        }
        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.id.utf8.elementsEqual(rhs.id.utf8) && lhs.digest == rhs.digest
        }
        var valid: Bool { ProjectFolderScope.permitted(id) && digest.count == SHA256.byteCount }
    }
    struct AdditionalCheck: Codable, Equatable {
        let spec: CodingVerificationSpec
        let commandDigest: Data
        let wrapper: Snapshot?

        init(_ check: CodingVerificationCheck, exact: Bool = false) {
            spec = check.spec
            commandDigest = CodingWorkflowRecoveryRecord.hashCommand(check.command, exact: exact)
            wrapper = check.command.reviewedWrapper.map(Snapshot.init)
        }

        var valid: Bool { spec.valid && commandDigest.count == SHA256.byteCount && (wrapper?.valid ?? true) }
        func matches(in root: ProjectFolderScope, exact: Bool = false) -> Bool {
            guard let current = try? CodingVerificationCheck(spec, in: root) else { return false }
            return commandDigest == CodingWorkflowRecoveryRecord.hashCommand(current.command, exact: exact) && wrapper == current.command.reviewedWrapper.map(Snapshot.init)
        }
    }

    struct Event: Codable, Equatable {
        let step: Step
        let time: Date
        let status: Int32?
        let execution: CodingWorkflowEvidence.TestExecution?
        /// Evidence correlation only. This UUID never restores an approval.
        let additionalIndex: Int?
        let requestID: UUID?
        /// Exact local transaction history pointer, never an undo or write approval.
        let batchRecordID: UUID?
        init(_ step: Step, status: Int32? = nil, execution: CodingWorkflowEvidence.TestExecution? = nil,
             additionalIndex: Int? = nil, requestID: UUID? = nil, batchRecordID: UUID? = nil, time: Date = Date()) {
            self.step = step; self.status = status; self.execution = execution; self.time = time
            self.additionalIndex = additionalIndex; self.requestID = requestID; self.batchRecordID = batchRecordID
        }
        var positive: Bool {
            guard status == 0, case .positive(let count)? = execution else { return false }
            return count > 0
        }
        var failed: Bool { status.map { $0 != 0 } == true && execution != .noTests && execution != .reviewedSourceChanged }
        var valid: Bool {
            (Date.distantPast...Date.distantFuture).contains(time) &&
            (step.observed == (status != nil)) &&
            (execution == nil || (status != nil && execution?.valid == true)) &&
            (step.additional == (additionalIndex != nil)) &&
            (!step.additional || requestID != nil) && (requestID == nil || step.additional || step.primaryCheck) &&
            (batchRecordID == nil || step.edit) &&
            (additionalIndex.map { (0..<CodingVerificationSuite.maxAdditional).contains($0) } ?? true)
        }
    }

    static let eventLimit = 64
    let id: UUID
    let rootIdentity: Data
    let created: Date
    let resumedFrom: UUID?
    let goal: String
    let runnerName: String
    let filter: String
    let primaryDeclaration: CodingGuidedDeclaration?
    /// Nil is the historical repair workflow; verification-only never permits a model/edit transition.
    let mode: CodingWorkflowMode?
    let original: [Snapshot]
    var latest: [Snapshot]
    let commandDigest: Data
    /// New sessions bind primary dispatches and terminal receipts to one-shot request IDs. Legacy archives do not.
    let evidenceBindingVersion: Int?
    /// Optional for older repair records whose single edit had no batch journal.
    let editBindingVersion: Int?
    let wrapper: Snapshot?
    /// Optional to preserve version-1 single-check archives.
    let additionalChecks: [AdditionalCheck]?
    /// Protected references never become editable or restore disclosure permission.
    let protectedSnapshots: [Snapshot]?
    /// A separate isolated-copy observation may close a setup without ordinary suite verification.
    var isolatedReceipt: CodingGuidedIsolatedReceipt? = nil
    var phase: Phase
    var events: [Event]
    var updated: Date

    init(draft: CodingWorkflowDraft, runner: ProjectCheck, filter: String, resumedFrom: UUID? = nil, bindPrimaryChecks: Bool = false, bindEdits: Bool = false) {
        let now = Date()
        id = UUID(); created = now; updated = now
        rootIdentity = draft.selection.root.identity
        self.resumedFrom = resumedFrom
        goal = draft.selection.question
        runnerName = runner.rawValue; self.filter = filter
        primaryDeclaration = draft.suite.primary.spec.declaration
        mode = draft.mode == .repair ? nil : draft.mode
        original = draft.selection.files.map(Snapshot.init)
        latest = original
        evidenceBindingVersion = bindPrimaryChecks ? 2 : nil
        editBindingVersion = bindEdits ? 1 : nil
        commandDigest = Self.hashCommand(draft.command, exact: bindPrimaryChecks)
        wrapper = draft.command.reviewedWrapper.map(Snapshot.init)
        additionalChecks = draft.suite.additional.isEmpty ? nil : draft.suite.additional.map { AdditionalCheck($0, exact: bindPrimaryChecks) }
        protectedSnapshots = draft.protectedSources.files.isEmpty ? nil : draft.protectedSources.files.map(Snapshot.init)
        phase = .active
        events = [Event(.prepared, time: now)]
    }

    var runner: ProjectCheck? { ProjectCheck(rawValue: runnerName) }
    var paths: [String] { original.map(\.id) }
    var bindsPrimaryChecks: Bool { evidenceBindingVersion == 2 }
    var bindsEdits: Bool { editBindingVersion == 1 }
    var verificationOnly: Bool { mode == .verifyOnly }
    var checks: [AdditionalCheck] { additionalChecks ?? [] }
    var protected: [Snapshot] { protectedSnapshots ?? [] }
    var primarySpec: CodingVerificationSpec? { runner.map { CodingVerificationSpec(runner: $0, filter: filter, declaration: primaryDeclaration) } }
    var valid: Bool {
        let dates = Date.distantPast...Date.distantFuture
        guard rootIdentity.count == SHA256.byteCount, commandDigest.count == SHA256.byteCount,
              evidenceBindingVersion == nil || evidenceBindingVersion == 2,
              editBindingVersion == nil || editBindingVersion == 1, !verificationOnly || !bindsEdits, !bindsEdits || bindsPrimaryChecks,
              id != resumedFrom, dates.contains(created), dates.contains(updated), updated >= created,
              (1...4096).contains(goal.utf8.count), let primarySpec, !primarySpec.isQualityCheck,
              primarySpec.valid, (1...ProjectBatchSelection.maxFiles).contains(original.count),
              original.allSatisfy(\.valid), latest.allSatisfy(\.valid),
              Set(paths).count == paths.count, paths.count == latest.count,
              zip(paths, latest).allSatisfy({ $0.0.utf8.elementsEqual($0.1.id.utf8) }) else { return false }
        let protectedPaths = Set(protected.map(\.id))
        guard protected.count <= CodingProtectedSources.maxFiles, protected.allSatisfy(\.valid),
              protectedPaths.count == protected.count, Set(paths).isDisjoint(with: protectedPaths),
              wrapper?.valid ?? true, (1...Self.eventLimit).contains(events.count),
              checks.allSatisfy(\.valid), CodingVerificationSuite.validSetup(primary: primarySpec, additional: checks.map(\.spec)),
              (verificationOnly || Set(paths).isDisjoint(with: Set(([primarySpec] + checks.map(\.spec)).compactMap { $0.declaration?.path }))),
              (!bindsEdits || Set(paths).isDisjoint(with: Set(([wrapper] + checks.map(\.wrapper)).compactMap { $0?.id }))),
              events.first?.step == .prepared, events.allSatisfy(\.valid) else { return false }
        for event in events {
            if event.step.primaryCheck, (event.requestID != nil) != bindsPrimaryChecks { return false }
            if event.step.edit, (event.batchRecordID != nil) != bindsEdits { return false }
            if bindsPrimaryChecks, event.step.observed, event.execution == nil { return false }
            if event.step == .additionalObserved {
                guard let i = event.additionalIndex, checks.indices.contains(i), checks[i].spec.accepts(event.execution) else { return false }
            } else if event.step == .baselineObserved || event.step == .verificationObserved {
                guard primarySpec.accepts(event.execution) else { return false }
            }
        }
        let dispatched = events.filter { $0.step.checkStarted }.compactMap(\.requestID)
        let transactions = events.filter { $0.step == .editStarted }.compactMap(\.batchRecordID)
        let specs = checks.map(\.spec)
        guard Set(dispatched).count == dispatched.count, Set(transactions).count == transactions.count, zip(events, events.dropFirst()).allSatisfy({
            Self.permits($0.1.step, additionalIndex: $0.1.additionalIndex, requestID: $0.1.requestID, batchRecordID: $0.1.batchRecordID,
                         after: $0.0, additionalSpecs: specs, bindPrimary: bindsPrimaryChecks, verificationOnly: verificationOnly, bindEdits: bindsEdits)
        }), events.allSatisfy({ $0.time >= created && $0.time <= updated }),
            zip(events, events.dropFirst()).allSatisfy({ $0.0.time <= $0.1.time }) else { return false }
        if let isolatedReceipt {
            guard phase == .paused, !terminalKnown, isolatedReceipt.valid,
                  isolatedReceipt.workflowID == id, isolatedReceipt.rootIdentity == rootIdentity,
                  primaryDeclaration?.path.utf8.elementsEqual(isolatedReceipt.selection.path.utf8) == true,
                  primaryDeclaration?.name == isolatedReceipt.selection.method, primaryDeclaration?.runner == .python,
                  latest.allSatisfy({ target in isolatedReceipt.required.contains(where: { CodingGuidedIsolatedBinding.sameSnapshot($0, target) }) }),
                  protected.allSatisfy({ target in isolatedReceipt.required.contains(where: { CodingGuidedIsolatedBinding.sameSnapshot($0, target) }) }),
                  let declaration = primaryDeclaration,
                  isolatedReceipt.required.contains(where: { $0.id.utf8.elementsEqual(declaration.path.utf8) && $0.digest == declaration.digest }),
                  let last = events.last, [.prepared, .editObserved, .verificationUnconfirmed].contains(last.step),
                  last.step != .prepared || verificationOnly,
                  isolatedReceipt.workflowUpdatedBefore >= last.time, isolatedReceipt.captured >= created,
                  isolatedReceipt.captured <= updated else { return false }
            // Rebuild the exact prior active checkpoint that authorized
            // only the separate copy observation. No ordinary event was
            // appended; the saved receipt cannot fabricate a passing suite.
            var prior = self; prior.isolatedReceipt = nil; prior.phase = .active; prior.updated = isolatedReceipt.workflowUpdatedBefore
            guard prior.valid, (try? CodingGuidedIsolatedBinding.fingerprint(prior)) == isolatedReceipt.workflowFingerprint else { return false }
        }
        return phase != .completed || (!verificationOnly && !bindsPrimaryChecks && additionalChecks == nil ? events.last?.step == .verificationObserved : terminalKnown)
    }

    /// A completed record means a known terminal outcome, not necessarily a
    /// successful suite. A primary failure or a failed additional check may
    /// end the round; unconfirmed/no-match/partially run suites do not.
    var terminalKnown: Bool {
        guard let last = events.last else { return false }
        if last.step == .verificationObserved { return last.failed || (last.positive && checks.isEmpty) }
        if last.step == .additionalObserved, let i = last.additionalIndex, checks.indices.contains(i) {
            return last.failed || (i == checks.count - 1 && checks[i].spec.confirms(status: last.status, execution: last.execution))
        }
        return false
    }

    static func permits(_ next: Step, additionalIndex: Int? = nil, requestID: UUID? = nil, batchRecordID: UUID? = nil,
                        after prior: Event, additionalSpecs: [CodingVerificationSpec] = [], bindPrimary: Bool = false, verificationOnly: Bool = false, bindEdits: Bool = false) -> Bool {
        guard prior.execution != .reviewedSourceChanged, next.additional == (additionalIndex != nil),
              (next.additional || (next.primaryCheck && bindPrimary)) == (requestID != nil),
              (next.edit && bindEdits) == (batchRecordID != nil) else { return false }
        if let i = additionalIndex {
            guard additionalSpecs.indices.contains(i) else { return false }
        }
        if verificationOnly && [.baselineStarted, .baselineObserved, .baselineUnconfirmed, .suggestionStarted,
            .suggestionReturned, .suggestionUnconfirmed, .editStarted, .editObserved, .editUnconfirmed, .repairPrepared].contains(next) {
            return false
        }
        switch next {
        case .prepared: return false
        case .baselineStarted: return [.prepared, .baselineUnconfirmed].contains(prior.step)
        case .baselineObserved, .baselineUnconfirmed: return prior.step == .baselineStarted && prior.requestID == requestID
        case .suggestionStarted: return [.baselineObserved, .suggestionReturned, .suggestionUnconfirmed, .repairPrepared].contains(prior.step)
        case .suggestionReturned, .suggestionUnconfirmed: return prior.step == .suggestionStarted
        case .editStarted: return [.baselineObserved, .suggestionReturned, .suggestionUnconfirmed, .repairPrepared, .editUnconfirmed].contains(prior.step)
        case .editObserved, .editUnconfirmed: return prior.step == .editStarted && prior.batchRecordID == batchRecordID
        case .verificationStarted: return verificationOnly ? [.prepared, .verificationUnconfirmed].contains(prior.step) : [.editObserved, .verificationUnconfirmed].contains(prior.step)
        case .verificationObserved, .verificationUnconfirmed: return prior.step == .verificationStarted && prior.requestID == requestID
        case .additionalStarted:
            if prior.step == .verificationObserved { return prior.positive && additionalIndex == 0 }
            guard prior.step == .additionalObserved, let previous = prior.additionalIndex,
                  additionalSpecs.indices.contains(previous), previous + 1 == additionalIndex else { return false }
            return additionalSpecs[previous].confirms(status: prior.status, execution: prior.execution)
        case .additionalObserved, .additionalUnconfirmed:
            return prior.step == .additionalStarted && prior.additionalIndex == additionalIndex && prior.requestID == requestID
        case .repairPrepared: return [.verificationObserved, .additionalObserved].contains(prior.step) && prior.failed
        }
    }

    static func hashCommand(_ command: ProjectProcess, exact: Bool = false) -> Data {
        guard exact else { return Data(SHA256.hash(data: Data(command.commandLine.utf8))) }
        // Length-delimited binary fields cover exact project-relative runner
        // capabilities, not just human display formatting. Wrapper bytes are
        // also fingerprinted independently, including the selected version.
        var bytes = Data("Chipmunk/check/v2".utf8)
        func field(_ value: Data) {
            var size = UInt64(value.count).bigEndian
            withUnsafeBytes(of: &size) { bytes.append(contentsOf: $0) }
            bytes.append(value)
        }
        func text(_ value: String) { field(Data(value.utf8)) }
        text(command.executable); text(String(command.arguments.count))
        for argument in command.arguments { text(argument) }
        text(command.directory.path); text(command.git ? "1" : "0")
        text(String(command.timeout.bitPattern)); text(String(command.byteLimit))
        text(command.offlineGo ? "1" : "0")
        text(command.javaHome == nil ? "0" : "1"); if let java = command.javaHome { text(java) }
        text(command.projectScope == nil ? "0" : "1"); if let scope = command.projectScope { field(scope.identity) }
        text(command.gitMetadataIdentity == nil ? "0" : "1")
        if let git = command.gitMetadataIdentity { text(String(git.device)); text(String(git.inode)) }
        text(command.reviewedWrapper == nil ? "0" : "1")
        if let wrapper = command.reviewedWrapper { let snapshot = Snapshot(wrapper); text(snapshot.id); field(snapshot.digest) }
        // Optional catalog extension, omitted for all legacy/manual v2
        // invocations so their exact digest remains byte-for-byte stable.
        if command.reviewedCheckSource != nil || command.reviewedCheckName != nil {
            text("catalog-declaration-v1")
            text(command.reviewedCheckName ?? "")
            if let source = command.reviewedCheckSource { let snapshot = Snapshot(source); text(snapshot.id); field(snapshot.digest) }
        }
        return Data(SHA256.hash(data: bytes))
    }

    enum SourceState: String {
        case unchanged = "Matches last recorded version"
        case changed = "Changed since checkpoint"
        case unavailable = "Unavailable or not in current index"
    }
    struct Inspection {
        let sources: [(String, SourceState)]
        let protectedSources: [(String, SourceState)]
        let runnerStatus: String
        let additionalRunnerStatus: [String]
        var hasChanges: Bool { (sources + protectedSources).contains { $0.1 != .unchanged } }
    }

    func matchesProtectedSources(in root: ProjectFolderScope) -> Bool {
        protected.allSatisfy { expected in
            guard let current = try? root.read(expected.id) else { return false }
            return Snapshot(current) == expected
        }
    }

    func matchesReviewedCommands(in root: ProjectFolderScope) -> Bool {
        guard let spec = primarySpec, let current = try? CodingVerificationCheck(spec, in: root) else { return false }
        return commandDigest == Self.hashCommand(current.command, exact: bindsPrimaryChecks) && wrapper == current.command.reviewedWrapper.map(Snapshot.init) &&
            checks.allSatisfy { $0.matches(in: root, exact: bindsPrimaryChecks) }
    }

    func inspect(index: ProjectIndex) throws -> Inspection {
        guard index.root.identity == rootIdentity, valid else {
            throw ProjectProblem("Open the original authorized project to inspect this saved setup.")
        }
        let entries = Set(index.entries.filter { !$0.missing }.map { Data($0.id.utf8) })
        func inspect(_ expected: Snapshot) -> (String, SourceState) {
            guard entries.contains(Data(expected.id.utf8)), let file = try? index.root.read(expected.id) else {
                return (expected.id, .unavailable)
            }
            return (expected.id, Snapshot(file) == expected ? .unchanged : .changed)
        }
        let states = latest.map(inspect)
        let protectedStates = protected.map(inspect)
        let runnerStatus: String
        if let command = primarySpec?.process(in: index.root) {
            let same = commandDigest == Self.hashCommand(command, exact: bindsPrimaryChecks) && wrapper == command.reviewedWrapper.map(Snapshot.init)
            runnerStatus = same ? (primaryDeclaration == nil ? "Current named check matches recorded command and wrapper." : "Current source-bound declaration, command and wrapper match recorded fingerprints.") :
                "Named check command or wrapper changed. Review the new command before running."
        } else {
            runnerStatus = primaryDeclaration == nil ? "Named test runner unavailable. Choose a supported runner in setup." : "Catalog declaration changed or is unavailable. Discover and review a fresh declaration before continuing."
        }
        return Inspection(sources: states, protectedSources: protectedStates, runnerStatus: runnerStatus, additionalRunnerStatus: checks.map { check in
            check.spec.label + (check.matches(in: index.root, exact: bindsPrimaryChecks) ? " · matches recorded check" : " · command changed or unavailable; review before running")
        })
    }
}

@MainActor
final class CodingWorkflowRecovery: ObservableObject {
    private struct Archive: Codable { var version = 1; let records: [CodingWorkflowRecoveryRecord] }
    static let capacity = 32
    private let storage: WorkspaceArchive
    private var writer: FileHandle?
    private var archiveStamp: WorkspaceArchiveStamp?
    private func readStamp() throws -> WorkspaceArchiveStamp {
        try WorkspaceArchiveStamp.read(directory: storage.directory, filename: storage.filename, limit: storage.limit)
    }
    @Published private(set) var records: [CodingWorkflowRecoveryRecord] = []
    @Published private(set) var issue: String?

    init(directory: URL?) {
        storage = WorkspaceArchive(directory: directory, filename: "coding-workflows.json", limit: 4 * 1024 * 1024)
        do {
            writer = try storage.acquireWriter()
            let before = try readStamp()
            let loadedArchive = try storage.load(Archive.self)
            guard before == (try readStamp()) else { throw CocoaError(.fileReadCorruptFile) }
            archiveStamp = before
            guard let loaded = loadedArchive else { return }
            guard loaded.version == 1, loaded.records.count <= Self.capacity,
                  Set(loaded.records.map(\.id)).count == loaded.records.count,
                  loaded.records.allSatisfy(\.valid) else { throw CocoaError(.fileReadCorruptFile) }
            var recovered = loaded.records
            var changed = false
            for i in recovered.indices where recovered[i].phase == .active {
                recovered[i].phase = .interrupted
                recovered[i].updated = max(recovered[i].updated, Date())
                changed = true
            }
            if changed {
                guard let expected = archiveStamp, expected == (try readStamp()) else { throw CocoaError(.fileReadCorruptFile) }
                let committed = try storage.saveStamped(Archive(records: recovered), expected: expected)
                guard committed == (try readStamp()) else { throw CocoaError(.fileReadCorruptFile) }
                archiveStamp = committed
            }
            records = recovered
        } catch {
            issue = "Workflow checkpoints could not be opened safely. Existing data was left untouched."
        }
    }

    deinit { WorkspaceArchiveStamp.releaseWriter(writer) }

    func reports(in root: ProjectFolderScope) -> [CodingWorkflowRecoveryRecord] {
        records.filter { $0.rootIdentity == root.identity }.sorted { $0.updated > $1.updated }
    }

    /// A historical evidence attachment or external read cannot trust the
    /// in-memory copy after the archive was replaced. The owner store holds
    /// the writer lease; require the same exact bytes under that lease.
    func currentReportForEvidence(_ id: UUID, in root: ProjectFolderScope, allowActive: Bool = false) throws -> CodingWorkflowRecoveryRecord {
        guard issue == nil, let record = records.first(where: { $0.id == id && $0.rootIdentity == root.identity }),
              record.valid, allowActive || record.phase != .active else { throw ProjectProblem("The exact workflow checkpoint is unavailable.") }
        Darwin.close(try root.openRoot())
        try validateCurrentArchiveForEvidence()
        return record
    }

    func validateCurrentArchiveForEvidence() throws {
        do {
            guard issue == nil, let archiveStamp, archiveStamp == (try readStamp()) else { throw CocoaError(.fileReadCorruptFile) }
        } catch {
            issue = "Workflow checkpoint archive changed or is unavailable. Reopen before using historical evidence."
            throw ProjectProblem(issue!)
        }
    }

    private func persist(_ next: [CodingWorkflowRecoveryRecord]) throws {
        guard issue == nil, next.count <= Self.capacity, next.allSatisfy(\.valid),
              Set(next.map(\.id)).count == next.count else {
            throw ProjectProblem(issue ?? "Workflow checkpoint history is outside its storage limits.")
        }
        do {
            guard let archiveStamp, archiveStamp == (try readStamp()) else { throw ProjectProblem("Workflow checkpoint history changed outside this writer.") }
            let committed = try storage.saveStamped(Archive(records: next), expected: archiveStamp)
            guard committed == (try readStamp()) else { throw CocoaError(.fileReadCorruptFile) }
            self.archiveStamp = committed; records = next
        } catch {
            issue = "Workflow checkpoint storage could not be saved. No further recorded actions will start until the archive can be reopened."
            throw ProjectProblem(issue!)
        }
    }

    func begin(_ record: CodingWorkflowRecoveryRecord) throws {
        guard record.phase == .active, record.events.count == 1,
              !records.contains(where: { $0.id == record.id || $0.phase == .active }),
              record.resumedFrom == nil || records.contains(where: { $0.id == record.resumedFrom && $0.rootIdentity == record.rootIdentity && $0.phase != .active }) else {
            throw ProjectProblem("A saved workflow is already active or the selected setup changed.")
        }
        guard records.count < Self.capacity else {
            throw ProjectProblem("32 saved workflow setups are retained. Delete an unused checkpoint before creating another.")
        }
        try persist([record] + records)
    }

    /// Call before dispatch to retain the in-flight boundary. A failed
    /// checkpoint must never lead to execution using old approval.
    func checkpoint(_ id: UUID, root: ProjectFolderScope, step: CodingWorkflowRecoveryRecord.Step,
                    status: Int32? = nil, execution: CodingWorkflowEvidence.TestExecution? = nil, sources: [ProjectFile]? = nil,
                    additionalIndex: Int? = nil, requestID: UUID? = nil, batchRecordID: UUID? = nil, batchReceipt: ProjectBatchRecord? = nil) throws {
        guard let i = records.firstIndex(where: { $0.id == id && $0.rootIdentity == root.identity && $0.phase == .active }),
              step != .prepared, records[i].events.count < CodingWorkflowRecoveryRecord.eventLimit else {
            throw ProjectProblem("The workflow checkpoint is unavailable or full. Start a new reviewed setup.")
        }
        var next = records
        let previous = next[i]
        guard let last = previous.events.last,
              CodingWorkflowRecoveryRecord.permits(step, additionalIndex: additionalIndex, requestID: requestID, batchRecordID: batchRecordID,
                                                   after: last, additionalSpecs: previous.checks.map(\.spec), bindPrimary: previous.bindsPrimaryChecks, verificationOnly: previous.verificationOnly, bindEdits: previous.bindsEdits) else {
            throw ProjectProblem("The requested workflow step does not follow the saved checkpoint.")
        }
        if step == .editStarted, let batchRecordID,
           previous.events.contains(where: { $0.step == .editStarted && $0.batchRecordID == batchRecordID }) {
            throw ProjectProblem("A previously recorded edit transaction cannot be reused.")
        }
        let sourceDrift = step.observed && execution == .reviewedSourceChanged
        if sourceDrift {
            let spec: CodingVerificationSpec?
            if let index = additionalIndex, previous.checks.indices.contains(index) { spec = previous.checks[index].spec }
            else { spec = previous.primarySpec }
            guard spec?.declaration != nil else { throw ProjectProblem("Only a catalog-bound check can record declaration-source drift.") }
        }
        // A typed source-drift terminal is negative evidence only: retain its
        // real exit even though freshness failed, never claim tests executed,
        // and the transition table forbids every subsequent workflow action.
        // Protected references are a separate read-only invariant. A drift
        // must prevent every new approved dispatch or positive observation,
        // but a conservative unconfirmed checkpoint remains recordable.
        if !sourceDrift, [CodingWorkflowRecoveryRecord.Step.baselineStarted, .baselineObserved, .suggestionStarted, .suggestionReturned,
            .editStarted, .editObserved, .verificationStarted, .verificationObserved, .additionalStarted,
            .additionalObserved, .repairPrepared].contains(step), !previous.matchesProtectedSources(in: root) {
            throw ProjectProblem("A protected read-only source changed. Inspect the current files and start a fresh reviewed setup.")
        }
        if !sourceDrift, step == .additionalStarted || step == .additionalObserved {
            guard let index = additionalIndex, previous.checks.indices.contains(index), previous.matchesReviewedCommands(in: root),
                  try previous.latest.allSatisfy({ CodingWorkflowRecoveryRecord.Snapshot(try root.read($0.id)) == $0 }) else {
                throw ProjectProblem("The selected source versions or additional check changed. No verified receipt can be recorded.")
            }
        }
        if step == .additionalObserved {
            guard let index = additionalIndex, previous.checks.indices.contains(index), previous.checks[index].spec.accepts(execution), !previous.bindsPrimaryChecks || execution != nil else {
                throw ProjectProblem("The receipt does not report the reviewed test or non-test check kind.")
            }
        }
        if previous.bindsPrimaryChecks {
            if step.checkStarted, let requestID,
               previous.events.contains(where: { $0.step.checkStarted && $0.requestID == requestID }) {
                throw ProjectProblem("A previously consumed check request cannot be reused.")
            }
            if !sourceDrift, [.baselineStarted, .baselineObserved, .suggestionStarted, .suggestionReturned,
                .editStarted, .verificationStarted, .verificationObserved, .repairPrepared].contains(step) {
                guard previous.matchesReviewedCommands(in: root),
                      try previous.latest.allSatisfy({ CodingWorkflowRecoveryRecord.Snapshot(try root.read($0.id)) == $0 }) else {
                    throw ProjectProblem("The selected source versions or reviewed checks changed. No action or verified receipt can be recorded.")
                }
            }
            if step == .baselineObserved || step == .verificationObserved {
                guard execution != nil, previous.primarySpec?.accepts(execution) == true else {
                    throw ProjectProblem("The primary receipt must record a named test observation.")
                }
            }
        }
        if previous.bindsEdits && step == .editObserved {
            guard let receipt = batchReceipt, receipt.id == batchRecordID, receipt.rootIdentity == root.identity,
                  receipt.valid, receipt.state == .applied, receipt.reversing == nil,
                  let sources, previous.matchesReviewedCommands(in: root) else {
                throw ProjectProblem("A successful Guided edit requires its exact durable batch transaction receipt.")
            }
            let edited = Set(receipt.entries.map { Data($0.id.utf8) })
            guard edited.isSubset(of: Set(previous.paths.map { Data($0.utf8) })), !edited.isEmpty,
                  receipt.entries.allSatisfy({ entry in
                      guard let before = previous.latest.first(where: { $0.id.utf8.elementsEqual(entry.id.utf8) }),
                            let written = entry.written, let current = sources.first(where: { $0.id.utf8.elementsEqual(entry.id.utf8) }) else { return false }
                      return CodingWorkflowRecoveryRecord.Snapshot(entry.original.file) == before &&
                          written.file.sameVersion(as: current)
                  }), sources.filter({ !edited.contains(Data($0.id.utf8)) }).allSatisfy({ file in
                      previous.latest.contains(CodingWorkflowRecoveryRecord.Snapshot(file))
                  }) else {
                throw ProjectProblem("The durable transaction or untouched source versions do not match the recorded Guided edit.")
            }
        } else if batchReceipt != nil {
            throw ProjectProblem("A batch receipt is valid only for its bound observed edit.")
        }
        let now = max(previous.updated, Date())
        next[i].events.append(.init(step, status: status, execution: execution, additionalIndex: additionalIndex, requestID: requestID, batchRecordID: batchRecordID, time: now))
        next[i].updated = now
        if let sources {
            guard step == .editObserved || step == .repairPrepared,
                  sources.count == previous.paths.count,
                  zip(sources, previous.paths).allSatisfy({ $0.0.id.utf8.elementsEqual($0.1.utf8) }),
                  try sources.allSatisfy({ try root.read($0.id).sameVersion(as: $0) }) else {
                throw ProjectProblem("The selected files changed before the workflow checkpoint could be saved.")
            }
            next[i].latest = sources.map(CodingWorkflowRecoveryRecord.Snapshot.init)
        } else if step == .editObserved || step == .repairPrepared {
            throw ProjectProblem("Record the complete current file set before continuing.")
        }
        try persist(next)
    }

    /// Explicit owner decision to retain one isolated-copy receipt and
    /// close the setup without claiming any ordinary suite result.
    func saveIsolatedReceiptAndClose(_ receipt: CodingGuidedIsolatedReceipt, root: ProjectFolderScope) throws {
        let current = try currentReportForEvidence(receipt.workflowID, in: root, allowActive: true)
        guard current.phase == .active, current.isolatedReceipt == nil, receipt.valid, receipt.rootIdentity == root.identity,
              try CodingGuidedIsolatedBinding.fingerprint(current) == receipt.workflowFingerprint,
              let i = records.firstIndex(where: { $0.id == current.id && $0.rootIdentity == root.identity }) else {
            throw ProjectProblem("The exact active Guided checkpoint changed; no isolated receipt was attached.")
        }
        var next = records
        next[i].isolatedReceipt = receipt; next[i].phase = .paused
        next[i].updated = max(next[i].updated, max(Date(), receipt.captured))
        try persist(next)
    }

    func close(_ id: UUID, root: ProjectFolderScope, completed: Bool) throws {
        guard let i = records.firstIndex(where: { $0.id == id && $0.rootIdentity == root.identity && $0.phase == .active }) else { return }
        var next = records
        next[i].phase = completed && next[i].terminalKnown ? .completed : .paused
        next[i].updated = max(next[i].updated, Date())
        try persist(next)
    }

    func delete(_ id: UUID, root: ProjectFolderScope) throws {
        guard let i = records.firstIndex(where: { $0.id == id && $0.rootIdentity == root.identity && $0.phase != .active }) else {
            throw ProjectProblem("Close the workflow before deleting its saved setup.")
        }
        var next = records; next.remove(at: i); try persist(next)
    }

    func reset() throws {
        if storage.directory != nil && writer == nil { writer = try storage.acquireWriter() }
        let expected = try readStamp()
        try storage.remove(expected: expected)
        let empty: WorkspaceArchiveStamp = storage.directory == nil ? .memory : .missing
        guard empty == (try readStamp()) else { throw ProjectProblem("Workflow archive changed during reset. No stale checkpoint was adopted.") }
        archiveStamp = empty; records = []; issue = nil
    }
}

struct CodingWorkflowRecoveryView: View {
    @ObservedObject var history: CodingWorkflowRecovery
    let index: ProjectIndex
    var initialSelection: UUID? = nil
    var inspectBatch: ((UUID) -> Void)? = nil
    let load: (CodingWorkflowRecoveryRecord) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selected: UUID?
    @State private var confirmed = false
    @State private var confirmingDelete = false
    @State private var issue: String?

    private var records: [CodingWorkflowRecoveryRecord] { history.reports(in: index.root) }
    private var record: CodingWorkflowRecoveryRecord? { records.first { $0.id == selected } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SheetHeading(icon: "clock.arrow.circlepath", title: "Saved coding workflows",
                         detail: "Review and restart a previous setup")
            Text("Only plan details and file-version fingerprints are saved. Loading a setup does not run tests, send model requests, restore edits or reuse approvals. Every restarted workflow begins with a fresh source and baseline review.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 16) {
                List(selection: $selected) {
                    ForEach(records) { item in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: item.goal).lineLimit(2)
                            Text(item.phase.label + " · " + item.updated.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption).foregroundStyle(.secondary)
                        }.tag(item.id)
                    }
                }.frame(width: 230)
                if let record {
                    detail(record)
                } else {
                    Text(records.isEmpty ? "No saved workflows in this project." : "Select a setup to inspect the current file versions.")
                        .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            if let issue = issue ?? history.issue { Text(verbatim: issue).foregroundStyle(.orange).font(.callout) }
            HStack {
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet))
                if let record {
                    Button("Delete setup…") { confirmingDelete = true }.buttonStyle(ActionStyle(.danger))
                        .disabled(record.phase == .active || history.issue != nil)
                }
                Spacer()
                Button("Load setup for fresh review") {
                    if let record, confirmed, record.phase != .active, history.issue == nil {
                        do {
                            let fresh = try history.currentReportForEvidence(record.id, in: index.root)
                            load(fresh); dismiss()
                        } catch { issue = error.localizedDescription }
                    }
                }.buttonStyle(ActionStyle(.primary)).disabled(record == nil || record?.phase == .active || !confirmed || history.issue != nil)
            }
        }.padding(22).frame(width: 830, height: 600)
            .onAppear {
                do { try history.validateCurrentArchiveForEvidence() } catch { issue = error.localizedDescription }
                if let id = initialSelection {
                    selected = records.contains(where: { $0.id == id }) ? id : nil
                    if selected == nil { issue = "The selected checkpoint is no longer in this project." }
                } else { selected = records.first?.id }
            }
            .onChange(of: selected) { _ in confirmed = false; issue = nil }
            .confirmationDialog("Delete this saved setup?", isPresented: $confirmingDelete) {
                Button("Delete setup", role: .destructive) {
                    guard let record else { return }
                    do { try history.delete(record.id, root: index.root); selected = records.first?.id }
                    catch { issue = error.localizedDescription }
                }
            } message: { Text("This deletes only the local checkpoint, not any project file.") }
    }

    @ViewBuilder private func detail(_ record: CodingWorkflowRecoveryRecord) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 9) {
                Text(verbatim: record.goal).font(.headline).textSelection(.enabled)
                Text(record.verificationOnly ? "Purpose: Verification-only · no workflow edits or model requests" : "Purpose: Repair and verify").font(.caption).foregroundStyle(.secondary)
                Text("Primary named test: " + (record.primarySpec?.label ?? record.runnerName + " / " + record.filter)).font(.callout)
                ForEach(Array(record.checks.enumerated()), id: \.offset) { pair in
                    Text("Additional check \(pair.offset + 1): " + pair.element.spec.label).font(.caption)
                }
                if let isolated = record.isolatedReceipt {
                    VStack(alignment: .leading, spacing: 4) {
                        Label(isolated.label, systemImage: "shield.checkered").font(.headline)
                        Text("Separate reviewed isolated copy. No ordinary Guided suite verification is claimed; this receipt cannot resume or replay a check.").font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                        Text("\(isolated.copied.count) explicitly copied files · runtime " + isolated.runtime).font(.caption)
                        Text("Actual exit: " + (isolated.actualExit.map(String.init) ?? "unconfirmed") + " · Cleanup " + (isolated.cleanupConfirmed ? "confirmed" : "unconfirmed")).font(.caption)
                        Text(isolated.currentSourceAtCapture ? "Compared with original reviewed sources at capture, not proof they still match now." : "Historical copied result only; current original source was not confirmed.").font(.caption).foregroundStyle(.secondary)
                    }.padding(9).background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
                } else if record.phase == .interrupted || record.phase == .paused {
                    Text("A started operation without a terminal receipt may have had side effects. Inspect the files and any batch recovery before proceeding.").foregroundStyle(.orange)
                }
                if let inspected = try? record.inspect(index: index) {
                    Text("Current file versions").font(.headline)
                    ForEach(Array(inspected.sources.enumerated()), id: \.offset) { pair in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: pair.element.0).font(.caption.monospaced()).textSelection(.enabled)
                            Text(pair.element.1.rawValue).font(.caption)
                                .foregroundStyle(pair.element.1 == .unchanged ? Color.secondary : Color.orange)
                        }
                    }
                    if !inspected.protectedSources.isEmpty {
                        Text("Protected read-only versions").font(.headline)
                        ForEach(Array(inspected.protectedSources.enumerated()), id: \.offset) { pair in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: pair.element.0).font(.caption.monospaced()).textSelection(.enabled)
                                Text(pair.element.1.rawValue).font(.caption)
                                    .foregroundStyle(pair.element.1 == .unchanged ? Color.secondary : Color.orange)
                            }
                        }
                    }
                    Text(inspected.runnerStatus).font(.caption).foregroundStyle(.secondary)
                    ForEach(Array(inspected.additionalRunnerStatus.enumerated()), id: \.offset) { pair in
                        Text(pair.element).font(.caption).foregroundStyle(.secondary)
                    }
                } else { Text("Current versions could not be inspected.").foregroundStyle(.orange) }
                Divider()
                Text("Saved observations (historical)").font(.headline)
                ForEach(Array(record.events.enumerated()), id: \.offset) { pair in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(pair.element.step.label + (pair.element.additionalIndex.map { " · check \($0 + 1)" } ?? "") + (pair.element.status.map { " · exit \($0)" } ?? "") + (pair.element.execution.map { " · " + $0.summary } ?? (pair.element.status == nil ? "" : " · Test count not recorded"))).font(.callout)
                        Text(pair.element.time.formatted()).font(.caption2).foregroundStyle(.secondary)
                        if pair.element.step == .editStarted, let batchID = pair.element.batchRecordID, let inspectBatch {
                            Button("Inspect exact saved transaction…") {
                                do {
                                    _ = try history.currentReportForEvidence(record.id, in: index.root, allowActive: true)
                                    inspectBatch(batchID); dismiss()
                                } catch { issue = error.localizedDescription }
                            }
                                .buttonStyle(ActionStyle(.quiet, compact: true))
                        }
                    }
                }
                Toggle("I inspected the checkpoint and will review current sources and a new baseline.", isOn: $confirmed)
                    .fixedSize(horizontal: false, vertical: true)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(8)
        }.frame(maxWidth: .infinity)
    }
}
