import ChipmunkCore
import Combine
import Foundation

/// One-shot, in-memory approvals. A token refers to an exact snapshot,
/// project, chat and command, and cannot be reconstructed from a model reply.
@MainActor
final class ProjectActions: ObservableObject {
    enum Action {
        case edit(ProjectEdit)
        case check(ProjectProcess)
    }
    struct Request: Identifiable {
        let id = UUID()
        let root: ProjectFolderScope
        let session: String?
        let action: Action
        let expires: Date
        private let monotonicDeadline = ContinuousClock.now.advanced(by: .seconds(300))
        func isUnexpired(at now: Date, monotonicNow: ContinuousClock.Instant = .now) -> Bool {
            now < expires && monotonicNow < monotonicDeadline
        }
        var reviewedSources: [ProjectFile] = []
        var requiredEndpoint: LocalAPIEndpoint? = nil
        var candidateOrigin: ProjectSubagentCandidateOrigin? = nil
        /// Exact local recovery parent for an explicitly reviewed single-file undo.
        var reversingBatchID: UUID? = nil
        var name: String {
            switch action {
            case .edit(let edit): return edit.file.id
            case .check(let process): return process.commandLine
            }
        }
    }
    struct Event: Codable, Identifiable {
        var id = UUID()
        var time = Date()
        var requestID: UUID
        var label: String
        var detail: String
        /// Optional backwards-compatible receipt from an actually completed
        /// process. The companion never receives the potentially sensitive
        /// command line in detail or raw output.
        var checkEvidence: SyncCodingCheckEvidence? = nil
        var candidateOrigin: ProjectSubagentCandidateOrigin? = nil
        /// Same exact request/transaction ID. Optional for legacy activity and checks.
        var transactionRecordID: UUID? = nil
    }
    struct Undo {
        let root: ProjectFolderScope
        let session: String?
        let file: ProjectFile
        let original: String
        var recordID: UUID? = nil
    }

    @Published private(set) var pending: Request?
    @Published private(set) var editing = false
    @Published private(set) var checking: Request?
    @Published private(set) var validatingApproval = false
    @Published private(set) var issue: String?
    @Published private(set) var output = ""
    @Published private(set) var outputDiagnosticsReceipt: CodingDiagnosticsReceipt?
    @Published private(set) var lastTestObservation: ProjectTestObservation?
    @Published private(set) var outputRoot: ProjectFolderScope?
    @Published private(set) var outputSession: String?
    @Published private(set) var batchRecords: [ProjectBatchRecord] = []
    // Historical snapshot for a competing read-only observer, never authority.
    @Published private(set) var batchInspectionRecords: [ProjectBatchRecord] = []
    @Published private(set) var batchJournalIssue: String?
    @Published private(set) var creationRecords: [ProjectCreationRecord] = []
    @Published private(set) var creationInspectionRecords: [ProjectCreationRecord] = []
    @Published private(set) var creationJournalIssue: String?
    @Published private(set) var status = ""
    @Published private(set) var lastUndo: Undo?
    @Published private(set) var events: [Event] = []
    struct Brief {
        let author: String
        let body: String
    }

    @Published private(set) var brief: Brief?
    @Published var instruction = ""
    @Published var editorText = ""
    @Published private(set) var showingEditor = false
    @Published private(set) var editorLease: ProjectEditorLease?
    @Published private(set) var editorStaleReason: String?
    @Published var showingActivity = false
    @Published var activityTarget: UUID?
    private let disk: WorkspaceArchive
    private var activityWriter: FileHandle?
    private var activityStamp: WorkspaceArchiveStamp?
    private var activityReadOnly = false
    private let batchJournal: ProjectBatchJournal
    private let creationJournal: ProjectCreationJournal
    private var invalidLog = false
    private var usedBatchIDs = Set<UUID>()
    private var worker: Task<Void, Never>?
    private var expiry: Task<Void, Never>?
    private var revision = 0
    private var eligibilityClaim: UUID?
    private var eligibilityWorker: Task<Void, Error>?
    /// Fixture scheduling checkpoint only. Real source inventory always follows.
    var approvalEligibilityCheckpoint: (@MainActor () async -> Void)?
    var busy: Bool { editing || checking != nil || validatingApproval }
    var waiting: Bool { pending != nil || showingEditor }

    init(directory: URL? = nil) {
        let activityArchive = WorkspaceArchive(directory: directory, filename: "activity.json")
        disk = activityArchive
        var readOnly = false, readOnlyReason: String?
        do { activityWriter = try activityArchive.acquireWriter() }
        catch {
            readOnly = true
            if let cocoa = error as? CocoaError, cocoa.code == .fileLocking {
                readOnlyReason = "Project activity is open in another workspace."
            } else {
                readOnlyReason = "A safe writable project activity lease is unavailable."
            }
        }
        activityReadOnly = readOnly
        // Maintain one acquisition order. A read-only activity observer must
        // never claim the other writer leases or convert live records.
        batchJournal = ProjectBatchJournal(directory: directory, readOnly: readOnly)
        creationJournal = ProjectCreationJournal(directory: directory, readOnly: readOnly)
        if readOnly {
            batchInspectionRecords = batchJournal.records
            creationInspectionRecords = creationJournal.records
        } else {
            batchRecords = batchJournal.records
            creationRecords = creationJournal.records
        }
        batchJournalIssue = batchJournal.issue; creationJournalIssue = creationJournal.issue
        do {
            let before = try readActivityStamp()
            let loaded = try (readOnly ? disk.loadReadOnly([Event].self) : disk.load([Event].self)) ?? []
            guard before == (try readActivityStamp()), loaded.count <= 200, Set(loaded.map(\.id)).count == loaded.count,
                  loaded.allSatisfy({ event in
                      (event.checkEvidence?.valid ?? true) && (event.candidateOrigin?.valid ?? true) &&
                          !(event.checkEvidence != nil && event.candidateOrigin != nil) &&
                          Self.validTransactionLink(event.transactionRecordID, request: event.requestID, label: event.label, check: event.checkEvidence)
                  }) else { throw CocoaError(.fileReadCorruptFile) }
            events = loaded; activityStamp = before
            if readOnly {
                invalidLog = true
                issue = (readOnlyReason ?? "Writable project activity is unavailable.") + " Stable history is read-only; no checks, changes or recovery writes can start here."
                return
            }
            if let first = events.first {
                if first.label == "Started" {
                    try log(first.requestID, "Interrupted", "Check the previous action before retrying.", candidateOrigin: first.candidateOrigin, transactionRecordID: first.transactionRecordID)
                } else if ["Review requested", "Shared for review"].contains(first.label) {
                    try log(first.requestID, "Expired", "The app quit before approval. No action was taken.", candidateOrigin: first.candidateOrigin)
                }
            }
        } catch { invalidLog = true; issue = "Activity history can’t be read safely. Changes and checks are paused." }
    }

    deinit { WorkspaceArchiveStamp.releaseWriter(activityWriter) }

    private func readActivityStamp() throws -> WorkspaceArchiveStamp {
        try WorkspaceArchiveStamp.read(directory: disk.directory, filename: disk.filename, limit: disk.limit)
    }

    private static func validTransactionLink(_ transaction: UUID?, request: UUID, label: String, check: SyncCodingCheckEvidence?) -> Bool {
        guard let transaction else { return true }
        return transaction == request && check == nil &&
            ["Started", "Applied", "Stopped", "Needs attention", "Declined", "Interrupted"].contains(label)
    }

    private func log(_ id: UUID, _ label: String, _ detail: String, checkEvidence: SyncCodingCheckEvidence? = nil,
                     candidateOrigin: ProjectSubagentCandidateOrigin? = nil, transactionRecordID: UUID? = nil) throws {
        guard !invalidLog, disk.directory == nil || activityWriter != nil else { throw ProjectProblem("Repair or reopen the writable activity history before running tools.") }
        guard checkEvidence?.valid ?? true, candidateOrigin?.valid ?? true,
              !(checkEvidence != nil && candidateOrigin != nil),
              Self.validTransactionLink(transactionRecordID, request: id, label: label, check: checkEvidence) else { throw ProjectProblem("Could not record exact action evidence.") }
        let updated = [Event(requestID: id, label: label, detail: detail, checkEvidence: checkEvidence, candidateOrigin: candidateOrigin, transactionRecordID: transactionRecordID)] + Array(events.prefix(199))
        do {
            guard let activityStamp, activityStamp == (try readActivityStamp()) else { throw ProjectProblem("Activity bytes changed outside this writer.") }
            let committed = try disk.saveStamped(updated, expected: activityStamp)
            guard committed == (try readActivityStamp()) else { throw CocoaError(.fileReadCorruptFile) }
            self.activityStamp = committed
            events = updated
        } catch {
            invalidLog = true
            issue = "Activity history could not be saved safely. Inspect current project evidence and reopen before running tools."
            throw ProjectProblem(issue!)
        }
    }

    func clearHistory() throws {
        guard !busy, !waiting else { throw LibraryBackup.Issue.busy }
        guard !activityReadOnly, disk.directory == nil || activityWriter != nil else {
            throw ProjectProblem("Close the other workspace and reopen project activity before clearing history.")
        }
        let expected = try readActivityStamp()
        try disk.remove(expected: expected)
        let empty: WorkspaceArchiveStamp = disk.directory == nil ? .memory : .missing
        guard empty == (try readActivityStamp()) else { throw ProjectProblem("Activity archive changed during explicit reset.") }
        activityStamp = empty
        events = []
        issue = nil
        invalidLog = false
    }

    func reset() throws {
        guard !busy else { throw LibraryBackup.Issue.busy }
        discard()
        try clearHistory()
        try batchJournal.reset()
        batchRecords = []
        batchJournalIssue = nil
        try creationJournal.reset()
        creationRecords = []
        creationJournalIssue = nil
        output = ""
        outputDiagnosticsReceipt = nil
        lastTestObservation = nil
        outputRoot = nil
        outputSession = nil
        status = ""
        lastUndo = nil
        brief = nil
        showingActivity = false
        activityTarget = nil
    }

    @discardableResult
    func stage(_ turn: MiniAssignment.Turn) -> Bool {
        guard turn.state == .complete, !turn.text.isEmpty, !busy, !waiting, brief == nil else { return false }
        brief = Brief(author: turn.name, body: turn.text)
        return true
    }

    func clearBrief() { brief = nil }

    /// The owner still chooses a file, edits the prompt and requests a
    /// preview. The teammate never chooses a target or an operation.
    func prepareBrief(for file: ProjectFile, root: ProjectFolderScope, session: String?) {
        guard let brief, !busy, !waiting, beginEditing(file, root: root, session: session) else { return }
        instruction = "Consider the following feedback. Make only relevant changes to the selected file.\n\n"
            + ComposerReference.quoted(name: brief.author, content: brief.body)
        self.brief = nil
    }

    @discardableResult
    func beginEditing(_ file: ProjectFile, root: ProjectFolderScope, session: String?) -> Bool {
        guard !busy && !waiting else { return false }
        do {
            let lease = try ProjectEditorLease(file: file, root: root, session: session)
            issue = nil
            editorLease = lease
            editorStaleReason = nil
            editorText = file.text
            instruction = ""
            showingEditor = true
            return true
        } catch { issue = error.localizedDescription; return false }
    }

    func editorMatches(_ file: ProjectFile, root: ProjectFolderScope, session: String?) -> Bool {
        showingEditor && editorStaleReason == nil && editorLease?.matches(file: file, root: root, session: session) == true
    }
 
    private func validateEditorSource(_ lease: ProjectEditorLease, file: ProjectFile, root: ProjectFolderScope, session: String?) throws {
        if let editorStaleReason { throw ProjectProblem(editorStaleReason) }
        do { try lease.validate(file: file, root: root, session: session) }
        catch {
            // An unrelated/forged request cannot poison a still-current
            // draft. Actual version drift of this exact lease is sticky.
            if lease.matches(file: file, root: root, session: session) {
                editorStaleReason = error.localizedDescription
            }
            throw error
        }
    }

    func prepareSuggestion(_ file: ProjectFile, model: ChatViewModel) async throws -> ManualSuggestionReview {
        guard !busy, showingEditor, pending == nil, let lease = editorLease, editorStaleReason == nil,
              let index = model.coding.index, !index.sourceScopeBlocked, index.root == lease.root,
              let entry = index.entries.first(where: { !$0.missing && $0.id.utf8.elementsEqual(file.id.utf8) }),
              let endpoint = model.endpoint, let clientID = model.reviewedLocalClientID, model.canPickModel, model.canUseEndpoint,
              editorText.utf8.elementsEqual(file.text.utf8), model.coding.file?.sameVersion(as: file) == true else {
            throw ProjectProblem("Open the exact unchanged working copy and choose a ready model first.")
        }
        let review = try ManualSuggestionReview(lease: lease, index: index, entry: entry, instruction: instruction,
                                                 endpoint: endpoint, model: model.selectedModel, effort: model.selectedEffort, clientID: clientID)
        do {
            try await index.validateCurrentEligibility([entry])
            try Task.checkCancellation()
            guard review.current(actions: self, model: model) else {
                throw ProjectProblem("The project, working copy, instructions or model route changed. Review again.")
            }
            try validateEditorSource(lease, file: file, root: lease.root, session: lease.session)
            return review
        } catch {
            if !Task.isCancelled, editorLease?.id == lease.id { issue = error.localizedDescription }
            throw error
        }
    }

    func suggest(_ review: ManualSuggestionReview, model: ChatViewModel) {
        guard !busy, model.canPickModel, model.canUseEndpoint, review.current(actions: self, model: model),
              let authorized = review.authorize(actions: self, model: model) else {
            review.reject()
            issue = "The exact suggestion review was already used or changed. Review a fresh model request."
            return
        }
        let lease = review.lease, file = lease.file, root = lease.root, session = lease.session
        let ticket = revision
        guard model.runWorkspaceTask(for: .code, operation: { [weak self, weak model] client in
            guard let self, let model else { return }
            defer { self.editing = false }
            do {
                let response = try await authorized.stream(client: client, stillCurrent: {
                    guard self.revision == ticket, review.current(actions: self, model: model) else {
                        throw ProjectProblem("The working copy, instructions or model route changed. Review again.")
                    }
                    try await review.index.validateCurrentEligibility([review.entry])
                    try Task.checkCancellation()
                    guard self.revision == ticket, review.current(actions: self, model: model) else {
                        throw ProjectProblem("The working copy, instructions or model route changed. Review again.")
                    }
                    try self.validateEditorSource(lease, file: file, root: root, session: session)
                })
                guard self.revision == ticket, review.current(actions: self, model: model) else {
                    throw ProjectProblem("The reviewed working copy changed before suggestion staging.")
                }
                let edit = try ManualSuggestionReview.reviewedEdit(response: response, file: file)
                self.editorText = edit.replacement
                try self.request(.edit(edit), root: root, session: session,
                                 requiredEndpoint: review.request.endpoint)
            } catch {
                guard self.revision == ticket else { return }
                self.issue = error is ProjectProblem || error is ReviewIssue ? error.localizedDescription : WorkspaceReply.problem(error)
            }
        }) else {
            issue = "The reviewed model could not start. Review a new request."
            return
        }
        issue = nil
        editing = true
    }

    func request(_ action: Action, root: ProjectFolderScope, session: String?, now: Date = Date(),
                 reviewedSources: [ProjectFile] = [], requiredEndpoint: LocalAPIEndpoint? = nil,
                 candidateOrigin: ProjectSubagentCandidateOrigin? = nil, reversingBatchID: UUID? = nil) throws {
        guard pending == nil, checking == nil, !validatingApproval else { throw ProjectProblem("Finish the current decision first.") }
        if showingEditor {
            guard let lease = editorLease, case .edit(let edit) = action,
                  reviewedSources.isEmpty, candidateOrigin == nil, reversingBatchID == nil else {
                throw ProjectProblem("Finish or copy the open working copy before starting another action.")
            }
            try validateEditorSource(lease, file: edit.file, root: root, session: session)
            try lease.validateDraft(edit, draft: editorText)
        }
        if !reviewedSources.isEmpty {
            guard case .edit(let edit) = action,
                  (1...ProjectBatchSelection.maxFiles).contains(reviewedSources.count),
                  Set(reviewedSources.map(\.id)).count == reviewedSources.count,
                  reviewedSources.reduce(0, { $0 + $1.byteCount + $1.id.utf8.count }) <= ProjectBatchSelection.maxBytes,
                  reviewedSources.contains(where: { $0.sameVersion(as: edit.file) }) else {
                throw ProjectProblem("The reviewed candidate source manifest is invalid.")
            }
            try Self.validateReviewedSources(reviewedSources, root: root)
        }
        if let candidateOrigin {
            guard case .edit(let edit) = action, let requiredEndpoint,
                  candidateOrigin.matches(root: root, endpoint: requiredEndpoint, originals: reviewedSources, edits: [edit]) else {
                throw ProjectProblem("The candidate origin does not match this exact pending edit.")
            }
        }
        if case .edit(let edit) = action {
            guard batchJournalIssue == nil else { throw ProjectProblem(batchJournalIssue!) }
            if reversingBatchID == nil { try validateCreationRecovery(root) }
            if let reversingBatchID {
                guard candidateOrigin == nil, reviewedSources.isEmpty,
                      let previous = batchRecords.first(where: { $0.id == reversingBatchID && $0.rootIdentity == root.identity }),
                      previous.entries.count == 1 else { throw ProjectProblem("The exact single-edit recovery record is unavailable.") }
                let reverse = try previous.recoveryPreview(in: root)
                guard reverse.edits.count == 1, reverse.sources.count == 1,
                      reverse.edits[0].file.sameVersion(as: edit.file),
                      reverse.edits[0].replacement.utf8.elementsEqual(edit.replacement.utf8) else {
                    throw ProjectProblem("The saved undo or current file version changed. Review recovery again.")
                }
            } else if batchRecords.contains(where: { $0.rootIdentity == root.identity && $0.state.unresolved }) {
                throw ProjectProblem("Inspect unresolved edit recovery in this project before starting a new edit.")
            }
        } else if reversingBatchID != nil { throw ProjectProblem("Only an exact reviewed single-file edit can reverse a recovery record.") }
        let record = Request(root: root, session: session, action: action, expires: now.addingTimeInterval(300),
                             reviewedSources: reviewedSources, requiredEndpoint: requiredEndpoint, candidateOrigin: candidateOrigin,
                             reversingBatchID: reversingBatchID)
        let detail: String
        switch action {
        case .edit: detail = reversingBatchID == nil ? "Single-file edit · local recovery journal" : "Reviewed single-file undo"
        case .check(let process):
            guard ProjectCheck.permits(process, in: root) else { throw ProjectProblem("Choose a supported check for this project.") }
            detail = process.commandLine
        }
        try log(record.id, "Review requested", detail, candidateOrigin: candidateOrigin)
        issue = nil
        pending = record
        showingEditor = false
        editorLease = nil
        editorStaleReason = nil
        expiry?.cancel()
        expiry = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000_000)
            guard !Task.isCancelled, self?.pending?.id == record.id else { return }
            self?.discard(expired: true)
        }
    }

    private static func validateReviewedSources(_ sources: [ProjectFile], root: ProjectFolderScope) throws {
        for source in sources {
            guard try root.read(source.id).sameVersion(as: source) else {
                throw ProjectProblem("A candidate’s reviewed source changed. Reopen and review the original context: " + source.id)
            }
        }
    }

    func recordRead(_ id: UUID, count: Int) throws {
        guard !busy, !waiting else { throw ProjectProblem("Finish the current action first.") }
        try log(id, "Read files", "Approved local question · \(count) source(s)")
    }

    func recordSharing(_ id: UUID) throws {
        guard !validatingApproval, pending?.id == id, let pending, case .edit = pending.action else { throw MacWire.Issue.stale }
        try log(id, "Shared for review", "One pending edit shared with a paired Mac.", candidateOrigin: pending.candidateOrigin)
    }

    func discard(expired: Bool = false, paired: Bool = false, invalidated: Bool = false) {
        cancelEligibility()
        revision += 1
        expiry?.cancel()
        if let prior = pending {
            let label = expired ? "Expired" : invalidated ? "Stopped" : "Declined"
            let detail = invalidated ? "Approval stopped before any action began; review again." :
                paired ? "Declined on paired Mac." : "No action taken."
            try? log(prior.id, label, detail, candidateOrigin: prior.candidateOrigin)
        }
        pending = nil
        editorText = ""
        instruction = ""
        showingEditor = false
        editorLease = nil
        editorStaleReason = nil
        issue = expired ? "This request expired. Preview it again to proceed." : nil
    }

    func invalidate() {
        discard(invalidated: true)
        lastUndo = nil
        if checking != nil { stop() }
        status = ""
        output = ""
        outputDiagnosticsReceipt = nil
        lastTestObservation = nil
        outputRoot = nil
        outputSession = nil
    }

    /// One exact, cancellable read-only inventory claim before an actual
    /// action. A second click/device cannot dispatch while it is in flight.
    private func beginEligibility() -> UUID? {
        guard !busy, eligibilityClaim == nil else { return nil }
        let token = UUID()
        eligibilityClaim = token; validatingApproval = true
        return token
    }
    private func releaseEligibility(_ token: UUID) -> Bool {
        guard eligibilityClaim == token else { return false }
        eligibilityWorker = nil; eligibilityClaim = nil; validatingApproval = false
        return true
    }
    private func cancelEligibility() {
        eligibilityWorker?.cancel(); eligibilityWorker = nil
        eligibilityClaim = nil; validatingApproval = false
    }

    private func validateEligibility(_ paths: [String], index: ProjectIndex, token: UUID) async throws {
        guard eligibilityClaim == token, !index.sourceScopeBlocked else {
            throw ProjectProblem("Project indexing is paused. Choose a supported folder before approving a coding action.")
        }
        if let checkpoint = approvalEligibilityCheckpoint { await checkpoint() }
        try Task.checkCancellation()
        guard eligibilityClaim == token else { throw CancellationError() }
        let requested = Set(paths.map { Data($0.utf8) })
        let entries = index.entries.filter { !$0.missing && requested.contains(Data($0.id.utf8)) }
        guard Set(entries.map { Data($0.id.utf8) }) == requested, entries.count == requested.count else {
            throw ProjectProblem("A reviewed source or wrapper is outside the current indexed project. Refresh and review again.")
        }
        let worker = Task.detached(priority: .userInitiated) {
            if entries.isEmpty {
                // Broader checks still validate current repository ownership
                // and inventory, without pretending a source declaration
                // was reviewed or restricting the process's Mac access.
                _ = try await index.currentEligibleEntries()
            } else { try await index.validateCurrentEligibility(entries) }
        }
        eligibilityWorker = worker
        try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
        try Task.checkCancellation()
        guard eligibilityClaim == token else { throw CancellationError() }
    }

    @discardableResult
    func approve(_ id: UUID, model: ChatViewModel, now: Date? = nil, paired: Bool = false,
                 stillAuthorized: @MainActor () -> Bool = { true },
                 afterJournalCheckpoint: (() -> Void)? = nil) async -> Bool {
        guard let item = pending, item.id == id, !busy, stillAuthorized() else { return false }
        if paired, case .check = item.action { return false }
        guard item.isUnexpired(at: now ?? Date()) else { discard(expired: true); return false }
        guard !model.coding.reading, !model.resetting, model.current?.id == item.session, item.root == model.coding.root,
              item.requiredEndpoint.map({ model.endpoint == $0 }) ?? true,
              let index = model.coding.index, !index.sourceScopeBlocked else {
            abandonStaleApproval()
            issue = "The active chat, project, source scope or reviewed provider changed. Request a fresh preview."
            return false
        }
        var paths = item.reviewedSources.map(\.id)
        switch item.action {
        case .edit(let edit): paths.append(edit.file.id)
        case .check(let command):
            if let source = command.reviewedCheckSource { paths.append(source.id) }
            if let wrapper = command.reviewedWrapper { paths.append(wrapper.id) }
        }
        guard let token = beginEligibility() else { return false }
        do {
            try await validateEligibility(paths, index: index, token: token)
            guard !Task.isCancelled, eligibilityClaim == token, stillAuthorized(),
                  pending?.id == id, model.coding.index?.snapshot == index.snapshot,
                  model.coding.root == item.root, model.current?.id == item.session,
                  !model.coding.reading, !model.resetting, item.requiredEndpoint.map({ model.endpoint == $0 }) ?? true else {
                throw ProjectProblem("The approval, grant or project changed while checking source eligibility. Review again.")
            }
            guard releaseEligibility(token) else { return false }
            // No suspension between the final claim/grant check and the
            // existing one-shot exact-version/journal authority below.
            return approveAfterEligibility(id, model: model, now: now ?? Date(), paired: paired,
                                           afterJournalCheckpoint: afterJournalCheckpoint)
        } catch {
            guard releaseEligibility(token), pending?.id == id else { return false }
            abandonStaleApproval()
            issue = error is CancellationError ? "Approval canceled before starting." : error.localizedDescription
            return false
        }
    }

    private func abandonStaleApproval() {
        // This helper is deliberately separate so future memory-only
        // interrupted-draft recovery can preserve an unapplied manual copy.
        discard(invalidated: true)
    }

    private func approveAfterEligibility(_ id: UUID, model: ChatViewModel, now: Date, paired: Bool,
                                         afterJournalCheckpoint: (() -> Void)?) -> Bool {
        guard let item = pending, item.id == id, !busy else { return false }
        if paired, case .check = item.action { return false }
        guard item.isUnexpired(at: now) else { discard(expired: true); return false }
        guard model.coding.index?.sourceScopeBlocked == false else {
            abandonStaleApproval()
            issue = "Project indexing is paused. Choose a supported project folder before applying an edit or running a check."
            return false
        }
        guard !model.coding.reading, !model.resetting, model.current?.id == item.session, item.root == model.coding.root,
              item.requiredEndpoint.map({ model.endpoint == $0 }) ?? true else {
            abandonStaleApproval()
            issue = "The active chat, project or reviewed provider changed. Request a new preview."
            return false
        }
        do {
            try Self.validateReviewedSources(item.reviewedSources, root: item.root)
        } catch {
            abandonStaleApproval()
            issue = error.localizedDescription
            return false
        }
        pending = nil
        expiry?.cancel()
        editorLease = nil
        editorStaleReason = nil
        editorText = ""
        instruction = ""
        status = ""
        output = ""
        outputDiagnosticsReceipt = nil
        lastTestObservation = nil
        outputRoot = nil
        outputSession = nil
        var started = false
        func recordStart(transactionRecordID: UUID? = nil) throws {
            try log(id, "Started", paired ? "Approved once on a paired Mac." : "Approved once on this Mac.", candidateOrigin: item.candidateOrigin,
                    transactionRecordID: transactionRecordID)
            started = true
        }
        do {
            switch item.action {
            case .edit(let edit):
                if item.reversingBatchID == nil { try validateCreationRecovery(item.root) }
                func replaceReviewedFile() throws -> ProjectFile {
                    try Self.validateReviewedSources(item.reviewedSources, root: item.root)
                    guard let index = model.coding.index, index.root == item.root else {
                        throw ProjectProblem("Refresh the exact current project before editing.")
                    }
                    let plan = try ProjectBatchPlan(reviewedSingleEdit: edit, id: id, root: item.root,
                        session: item.session, source: index.snapshot, expires: item.expires, now: now,
                        additionalReviewedSources: item.reviewedSources, reversing: item.reversingBatchID)
                    let outcome = try performJournaledPlan(plan, model: model, afterJournalCheckpoint: afterJournalCheckpoint) { try recordStart(transactionRecordID: id) }
                    guard case .applied = outcome,
                          let receipt = batchRecords.first(where: { $0.id == id }), let written = receipt.entries.first?.written else {
                        throw ProjectProblem(outcome.message)
                    }
                    return written.file
                }
                let updated: ProjectFile
                if let origin = item.candidateOrigin {
                    updated = try model.subagentHistory.withCandidateActionAuthorization(id, origin: origin, perform: replaceReviewedFile)
                } else {
                    updated = try replaceReviewedFile()
                }
                // The exact transaction has been durably completed and read
                // back. Do not publish success or an undo handle until the
                // existing one-shot activity terminal has saved as well.
                try log(id, "Applied", "File verified and durable recovery receipt recorded.", candidateOrigin: item.candidateOrigin, transactionRecordID: id)
                lastUndo = Undo(root: item.root, session: item.session, file: updated, original: edit.file.text, recordID: id)
                status = "Written and read back · \(updated.id)"
            case .check(let command):
                try recordStart()
                guard let runner = ProjectCheck.matchingPreset(command, in: item.root) else {
                    throw ProjectProblem("The test runner changed. Preview this check again.")
                }
                close(try item.root.openRoot())
                checking = item
                outputRoot = item.root
                outputSession = item.session
                showingActivity = true
                // Only the exact dispatch-time project index can map an
                // output location. A later refresh must not invent mappings.
                let diagnosticIndex = model.coding.index
                worker = Task { [weak self, weak model] in
                    guard let self else { return }
                    defer { self.checking = nil; self.worker = nil }
                    do {
                        let result = try await command.run { [weak self] chunk in
                            Task { @MainActor in
                                // Late queued chunks cannot overwrite final observed output.
                                guard self?.checking?.id == id, self?.lastTestObservation == nil else { return }
                                self?.output = String(decoding: chunk, as: UTF8.self)
                            }
                        }
                        self.output = result.text
                        self.status = "Exit \(result.status) · \(command.commandLine)"
                        let observed = ProjectTestObservation.examine(requestID: id, commandLine: command.commandLine,
                            runner: runner, actualExit: result.status, output: result.text,
                            reviewedSource: command.reviewedCheckSource, reviewedName: command.reviewedCheckName, reviewedMavenNamedCount: result.reviewedMavenNamedCount)
                        let sourceChanged = !runner.isQualityCheck && result.reviewedSourceUnchanged == false
                        let observation = sourceChanged ? ProjectTestObservation(requestID: id, commandLine: command.commandLine,
                            actualExit: result.status, execution: .unconfirmed) : observed
                        self.lastTestObservation = observation
                        if sourceChanged {
                            self.issue = "Reviewed test source changed during the check; execution evidence is unconfirmed."
                        } else if !runner.isQualityCheck && result.status == 0 && observation.execution == .noTests {
                            self.issue = "The process exited 0, but no matching executed tests were reported."
                        }
                        let needsAttention = !runner.isQualityCheck && (sourceChanged || observation.execution == .noTests)
                        let label = result.status != 0 ? "Failed" : needsAttention ? "Needs attention" : "Finished"
                        let sharedObservation: SyncCodingCheckEvidence.Observation
                        let observedCount: Int?
                        if runner.isQualityCheck {
                            sharedObservation = runner == .dotnetBuild || runner == .swiftBuild ? .buildOnly : .qualityOnly
                            observedCount = nil
                        } else {
                            switch observation.execution {
                            case .positive(let count):
                                if (1...1_000_000).contains(count) {
                                    sharedObservation = .testsObserved; observedCount = count
                                } else {
                                    sharedObservation = .unconfirmed; observedCount = nil
                                }
                            case .noTests: sharedObservation = .noTests; observedCount = nil
                            case .unconfirmed: sharedObservation = .unconfirmed; observedCount = nil
                            }
                        }
                        let evidence = SyncCodingCheckEvidence(runner: .init(rawValue: runner.rawValue) ?? .other,
                            actualExit: result.status, observation: sharedObservation, observedCount: observedCount,
                            reviewedSourceChanged: sourceChanged ? true : nil)
                        let observedLabel = runner.isQualityCheck || sourceChanged ? evidence.explanation : observation.evidenceLabel
                        try self.log(id, label, self.status + " · " + observedLabel, checkEvidence: evidence)
                        let terminalStatus = self.status
                        let scope = item.root, session = item.session
                        let source = command.reviewedCheckSource, unchanged = result.reviewedSourceUnchanged
                        let output = result.text, capturedAt = Date()
                        let diagnosticWorker = Task.detached(priority: .utility) {
                            await CodingDiagnosticsReceipt.captureReviewed(requestID: id, root: scope, session: session,
                                dispatchIndex: diagnosticIndex, status: terminalStatus, observationSummary: observedLabel,
                                output: output, reviewedSource: source, reviewedSourceUnchanged: unchanged, at: capturedAt)
                        }
                        let receipt = await withTaskCancellationHandler(operation: { await diagnosticWorker.value },
                                                                        onCancel: { diagnosticWorker.cancel() })
                        guard !Task.isCancelled, self.checking?.id == id, self.outputRoot == scope,
                              self.outputSession == session, self.lastTestObservation?.requestID == id,
                              receipt.outputDigest == CodingDiagnosticsReceipt.digest(self.output) else {
                            if model?.coding.root == item.root { model?.coding.refresh() }
                            return
                        }
                        self.outputDiagnosticsReceipt = receipt
                    } catch {
                        self.issue = Task.isCancelled ? "Check stopped." : error.localizedDescription
                        try? self.log(id, Task.isCancelled ? "Stopped" : "Failed", "Check didn’t finish normally.")
                    }
                    if model?.coding.root == item.root { model?.coding.refresh() }
                }
            }
            return true
        } catch {
            issue = error.localizedDescription
            try? log(id, started ? "Needs attention" : "Declined",
                     started ? "Review the status before retrying." : "No action was started.",
                     candidateOrigin: item.candidateOrigin,
                     transactionRecordID: batchRecords.contains(where: { $0.id == id && $0.rootIdentity == item.root.identity }) ? id : nil)
            return false
        }
    }

    /// Shared write transaction for ordinary one-shot edits, Guided and
    /// reviewed batches. Journal start precedes mutation; terminal archive
    /// persistence and exact current read-back precede an Applied outcome.
    private func performJournaledPlan(_ plan: ProjectBatchPlan, model: ChatViewModel,
                                      afterJournalCheckpoint: (() -> Void)? = nil,
                                      beforeWrite: () throws -> Void) throws -> ProjectBatchPlan.Outcome {
        guard batchJournalIssue == nil else { throw ProjectProblem(batchJournalIssue!) }
        do { try batchJournal.begin(plan) }
        catch { batchJournalIssue = batchJournal.issue; throw error }
        batchRecords = batchJournal.records
        do { try beforeWrite() }
        catch {
            do { try batchJournal.finish(plan.id, outcome: .notApplied("Approval activity was not recorded; no write started.")); batchRecords = batchJournal.records }
            catch { batchJournalIssue = batchJournal.issue ?? error.localizedDescription }
            throw error
        }
        lastUndo = nil
        defer { if model.coding.root == plan.root { model.coding.refresh() } }
        let outcome = plan.apply(checkpoint: { [self] file, restored in
            try batchJournal.checkpoint(plan.id, file: file, restored: restored)
            batchRecords = batchJournal.records
            if !restored { afterJournalCheckpoint?() }
        })
        do {
            try batchJournal.finish(plan.id, outcome: outcome)
            batchRecords = batchJournal.records
        } catch {
            batchRecords = batchJournal.records
            batchJournalIssue = batchJournal.issue ?? "Could not save the final edit recovery status."
            status = "Write outcome not durably confirmed. Inspect edit recovery before another write."
            throw ProjectProblem(status)
        }
        if case .applied(let paths) = outcome {
            guard let receipt = batchRecords.first(where: { $0.id == plan.id && $0.rootIdentity == plan.root.identity }),
                  receipt.valid, receipt.state == .applied, paths == plan.edits.map({ $0.file.id }),
                  receipt.entries.count == plan.edits.count else {
                status = "The exact durable edit receipt is unavailable. Inspect recovery."
                throw ProjectProblem(status)
            }
            for (entry, edit) in zip(receipt.entries, plan.edits) {
                guard entry.original.file.sameVersion(as: edit.file), entry.intended.utf8.elementsEqual(edit.replacement.utf8),
                      let recorded = entry.written, try plan.root.read(edit.file.id).sameVersion(as: recorded.file) else {
                    status = "The recorded edit's current file version changed. Inspect recovery before continuing."
                    throw ProjectProblem(status)
                }
            }
            let targets = Set(plan.edits.map { $0.file.id })
            for reference in plan.sources where !targets.contains(reference.id) {
                guard try plan.root.read(reference.id).sameVersion(as: reference) else {
                    status = "A reviewed read-only source changed after the edit. Inspect the current versions before continuing."
                    throw ProjectProblem(status)
                }
            }
        }
        return outcome
    }

    /// Local batch approval deliberately bypasses neither existing pending
    /// actions nor the activity log. No paired-device command can call this.
    func applyBatch(_ plan: ProjectBatchPlan, reviewed: Set<String>, model: ChatViewModel,
                    now: Date? = nil, candidateOrigin: ProjectSubagentCandidateOrigin? = nil,
                    stillAuthorized: @MainActor () -> Bool = { true }) async throws -> ProjectBatchPlan.Outcome {
        guard batchJournalIssue == nil, !busy, !waiting, !model.coding.reading, !model.resetting, stillAuthorized(),
              model.current?.id == plan.session, model.coding.root == plan.root,
              let index = model.coding.index, !index.sourceScopeBlocked, index.snapshot == plan.source,
              plan.isUnexpired(at: now ?? Date()), Self.matchesReviewedPaths(reviewed, plan: plan),
              !usedBatchIDs.contains(plan.id), let token = beginEligibility() else {
            throw ProjectProblem("Review every diff again in the active project before applying.")
        }
        // A direct reviewed batch is consumed at claim, even if the
        // inventory check fails or is cancelled. No same-plan replay.
        usedBatchIDs.insert(plan.id)
        do {
            try await validateEligibility(plan.sources.map(\.id) + plan.edits.map { $0.file.id }, index: index, token: token)
            guard !Task.isCancelled, eligibilityClaim == token, stillAuthorized(),
                  model.coding.index?.snapshot == index.snapshot, model.coding.root == plan.root,
                  model.current?.id == plan.session, !model.coding.reading, !model.resetting else {
                throw ProjectProblem("The reviewed batch or source scope changed. Review again.")
            }
            guard releaseEligibility(token) else { throw CancellationError() }
        } catch {
            // This path ran no journal or write. Only a still-exact durable
            // candidate association may acquire a terminal audit receipt.
            if releaseEligibility(token), let origin = candidateOrigin,
               model.current?.id == plan.session, model.coding.root == plan.root,
               let endpoint = model.endpoint,
               origin.matches(root: plan.root, endpoint: endpoint, originals: plan.sources, edits: plan.edits) {
                try? model.subagentHistory.withCandidateActionAuthorization(plan.id, origin: origin) {
                    try log(plan.id, "Stopped", "Approval stopped before any action began; review again.", candidateOrigin: origin)
                }
            }
            throw error
        }
        // Existing synchronous core remains the only dispatch path. It
        // cannot be invoked by an expired or unrelated async claim.
        return try applyBatchAfterEligibility(plan, reviewed: reviewed, model: model, now: now ?? Date(), candidateOrigin: candidateOrigin)
    }

    private static func matchesReviewedPaths(_ reviewed: Set<String>, plan: ProjectBatchPlan) -> Bool {
        let expected = Set(plan.edits.map { Data($0.file.id.utf8) })
        return reviewed.count == expected.count && Set(reviewed.map { Data($0.utf8) }) == expected
    }

    private func applyBatchAfterEligibility(_ plan: ProjectBatchPlan, reviewed: Set<String>, model: ChatViewModel,
                                            now: Date, candidateOrigin: ProjectSubagentCandidateOrigin?) throws -> ProjectBatchPlan.Outcome {
        guard batchJournalIssue == nil, !busy, !waiting, !model.coding.reading, !model.resetting, model.current?.id == plan.session,
              model.coding.root == plan.root, model.coding.index?.snapshot == plan.source,
              model.coding.index?.sourceScopeBlocked == false, plan.isUnexpired(at: now),
              Self.matchesReviewedPaths(reviewed, plan: plan), usedBatchIDs.contains(plan.id) else {
            throw ProjectProblem("Review every diff again in the active project before applying.")
        }
        if plan.reversing == nil { try validateCreationRecovery(plan.root) }
        if let candidateOrigin {
            guard let endpoint = model.endpoint,
                  candidateOrigin.matches(root: plan.root, endpoint: endpoint, originals: plan.sources, edits: plan.edits) else {
                throw ProjectProblem("The candidate origin does not match this exact reviewed batch.")
            }
        }
        func applyExactBatch() throws -> ProjectBatchPlan.Outcome {
            var started = false
            do {
                try log(plan.id, "Review requested", "Batch of \(plan.edits.count) files reviewed locally", candidateOrigin: candidateOrigin)
                let outcome = try performJournaledPlan(plan, model: model) {
                    try log(plan.id, "Started", "Approved once on this Mac.", candidateOrigin: candidateOrigin, transactionRecordID: plan.id)
                    started = true
                }
                switch outcome {
                case .applied:
                    try log(plan.id, "Applied", "Every file verified after replacement; durable recovery recorded.", candidateOrigin: candidateOrigin, transactionRecordID: plan.id)
                    issue = nil
                case .notApplied, .rolledBack:
                    try log(plan.id, "Stopped", "No batch replacements remain.", candidateOrigin: candidateOrigin, transactionRecordID: plan.id)
                    issue = nil
                case .needsRecovery:
                    try log(plan.id, "Needs attention", "Batch rollback incomplete. Inspect the selected files before retrying.", candidateOrigin: candidateOrigin, transactionRecordID: plan.id)
                    issue = outcome.message
                }
                status = outcome.message
                return outcome
            } catch {
                issue = error.localizedDescription
                try? log(plan.id, started ? "Needs attention" : "Declined",
                         started ? "Review the durable edit recovery before retrying." : "No write was started.",
                         candidateOrigin: candidateOrigin,
                         transactionRecordID: batchRecords.contains(where: { $0.id == plan.id && $0.rootIdentity == plan.root.identity }) ? plan.id : nil)
                throw error
            }
        }
        if let candidateOrigin {
            return try model.subagentHistory.withCandidateActionAuthorization(plan.id, origin: candidateOrigin, perform: applyExactBatch)
        }
        return try applyExactBatch()
    }

    func prepareBatchUndo(_ id: UUID, model: ChatViewModel) throws -> ProjectBatchPlan {
        guard !busy, !waiting, !model.resetting, let index = model.coding.index,
              let record = batchRecords.first(where: { $0.id == id }) else {
            throw ProjectProblem("Open the original project and select a saved batch.")
        }
        return try ProjectBatchPlan(recovery: record, index: index, session: model.current?.id)
    }

    func acknowledgeBatch(_ id: UUID, model: ChatViewModel) throws {
        guard !busy, !waiting, !model.resetting, let root = model.coding.root else {
            throw ProjectProblem("Open the same project and finish any other action.")
        }
        try batchJournal.acknowledge(id, root: root)
        batchRecords = batchJournal.records
        try? log(id, "Recovery reviewed", "Owner acknowledged recovery; no file changes were made.")
    }

    private func validateBatchRecoveryForCreation(_ root: ProjectFolderScope) throws {
        guard batchJournalIssue == nil else { throw ProjectProblem(batchJournalIssue!) }
        do { try batchJournal.validateCurrent() }
        catch { batchJournalIssue = batchJournal.issue ?? error.localizedDescription; throw error }
        guard !batchRecords.contains(where: { $0.rootIdentity == root.identity && $0.state.unresolved }) else {
            throw ProjectProblem("Inspect unresolved batch recovery in this project before a new creation.")
        }
    }

    private func validateCreationRecovery(_ root: ProjectFolderScope) throws {
        guard creationJournalIssue == nil else { throw ProjectProblem(creationJournalIssue!) }
        do { try creationJournal.validateCurrent() }
        catch { creationJournalIssue = creationJournal.issue ?? error.localizedDescription; throw error }
        guard !creationRecords.contains(where: { $0.rootIdentity == root.identity && $0.state.unresolved }) else {
            throw ProjectProblem("Inspect unresolved creation recovery in this project before a new write.")
        }
    }

    func acknowledgeCreation(_ id: UUID, inspected: ProjectCreationRecord.InspectionReceipt, model: ChatViewModel) throws {
        guard !busy, !waiting, !model.resetting, let root = model.coding.root else {
            throw ProjectProblem("Open the exact original project and finish current actions first.")
        }
        try creationJournal.acknowledge(id, root: root, inspected: inspected)
        creationRecords = creationJournal.records
        try? log(id, "Recovery reviewed", "Owner acknowledged creation recovery; no file changes were made.")
    }

    /// Explicit local creation of one previously nonexistent file. The
    /// reviewed plan owns its exact exclusive publication. The journal claims
    /// the request first; neither successful filesystem return nor an in-memory
    /// snapshot alone can publish Applied. No automatic delete or replay.
    func createFile(_ plan: ProjectNewFilePlan, model: ChatViewModel,
                    now: Date? = nil, stillAuthorized: @MainActor () -> Bool = { true },
                    afterCreationCheckpoint: (() -> Void)? = nil) async throws -> ProjectNewFilePlan.Outcome {
        guard !busy, !waiting, !model.coding.reading, !model.resetting, stillAuthorized(),
              model.current?.id == plan.session, model.coding.root == plan.root,
              let index = model.coding.index, !index.sourceScopeBlocked, index.snapshot == plan.source,
              let receipt = plan.destinationReceipt, plan.isUnexpired(at: now ?? Date()),
              !usedBatchIDs.contains(plan.id), batchJournalIssue == nil,
              !batchRecords.contains(where: { $0.rootIdentity == plan.root.identity && $0.state.unresolved }) else {
            throw ProjectProblem("Review the exact eligible destination again and inspect unresolved recovery first.")
        }
        try validateBatchRecoveryForCreation(plan.root)
        try validateCreationRecovery(plan.root)
        guard let token = beginEligibility() else { throw ProjectProblem("Another project action is awaiting approval.") }
        // A direct approval attempt consumes the preview even when current
        // destination eligibility changes before any write is dispatched.
        usedBatchIDs.insert(plan.id)
        do {
            try await validateEligibility(plan.reviewedReferences.map(\.id), index: index, token: token)
            let fresh = try await index.reviewNewDestination(plan.path)
            try Task.checkCancellation()
            guard eligibilityClaim == token, stillAuthorized(), fresh == receipt,
                  model.coding.index?.snapshot == index.snapshot, model.coding.root == plan.root,
                  model.current?.id == plan.session, !model.coding.reading, !model.resetting else {
                throw ProjectProblem("The exact reviewed destination or source scope changed. Review a fresh creation plan.")
            }
            try plan.validateReviewedReferences()
            try receipt.validateBeforePublication(root: plan.root, path: plan.path)
            guard releaseEligibility(token) else { throw CancellationError() }
        } catch {
            _ = releaseEligibility(token)
            throw error
        }
        return try createFileAfterEligibility(plan, model: model, now: now ?? Date(), afterCreationCheckpoint: afterCreationCheckpoint)
    }

    private func createFileAfterEligibility(_ plan: ProjectNewFilePlan, model: ChatViewModel,
                                            now: Date, afterCreationCheckpoint: (() -> Void)?) throws -> ProjectNewFilePlan.Outcome {
        guard !busy, !waiting, !model.coding.reading, !model.resetting, model.current?.id == plan.session,
              model.coding.root == plan.root, model.coding.index?.snapshot == plan.source,
              model.coding.index?.sourceScopeBlocked == false, plan.isUnexpired(at: now), usedBatchIDs.contains(plan.id),
              let receipt = plan.destinationReceipt, batchJournalIssue == nil,
              !batchRecords.contains(where: { $0.rootIdentity == plan.root.identity && $0.state.unresolved }) else {
            throw ProjectProblem("Review the exact new file and inspect unresolved project recovery first.")
        }
        try validateBatchRecoveryForCreation(plan.root)
        try validateCreationRecovery(plan.root)
        try plan.validateReviewedReferences()
        try receipt.validateBeforePublication(root: plan.root, path: plan.path)
        try log(plan.id, "Review requested", "Creation of one new text file")
        do { try creationJournal.begin(plan); creationRecords = creationJournal.records }
        catch {
            creationJournalIssue = creationJournal.issue ?? error.localizedDescription
            try? log(plan.id, "Stopped", "Creation recovery could not be recorded. No publication started.")
            throw error
        }
        do { try log(plan.id, "Started", "Approved once on this Mac.", transactionRecordID: plan.id) }
        catch {
            do {
                try creationJournal.finish(plan.id, root: plan.root, outcome: .notCreated("Approval activity was not recorded; no publication started."))
                creationRecords = creationJournal.records
            } catch { creationJournalIssue = creationJournal.issue ?? error.localizedDescription }
            throw error
        }
        lastUndo = nil
        let outcome = plan.apply(now: now)
        do {
            if case .created(let file) = outcome {
                try creationJournal.checkpointWritten(plan.id, root: plan.root, file: file)
                creationRecords = creationJournal.records
                afterCreationCheckpoint?() // deterministic disposable test seam only
            }
            try creationJournal.finish(plan.id, root: plan.root, outcome: outcome)
            creationRecords = creationJournal.records
            switch outcome {
            case .created(let file):
                guard let record = creationRecords.first(where: { $0.id == plan.id }), record.state == .created,
                      record.written == ProjectSubagentSourceReceipt(file), try plan.root.read(file.id).sameVersion(as: file) else {
                    throw ProjectProblem("Exact created-file receipt is no longer current. Inspect publication recovery.")
                }
                try log(plan.id, "Applied", "New file created exclusively; exact durable publication recorded.", transactionRecordID: plan.id)
                issue = nil; model.coding.refresh(selecting: plan.path)
            case .notCreated:
                try log(plan.id, "Stopped", "No file created.", transactionRecordID: plan.id); issue = nil
            case .needsInspection:
                try log(plan.id, "Needs attention", "New-file verification interrupted. Inspect creation recovery.", transactionRecordID: plan.id)
                issue = outcome.message; model.coding.refresh()
            }
            status = outcome.message
            return outcome
        } catch {
            // If publication succeeded but journaling failed, never report
            // Applied and never infer whether a competing edit is ours.
            if creationJournal.issue == nil,
               creationJournal.records.first(where: { $0.id == plan.id })?.state == .preparing {
                try? creationJournal.finish(plan.id, root: plan.root, outcome: .needsInspection("Publication outcome was not durably confirmed."))
            }
            creationRecords = creationJournal.records
            creationJournalIssue = creationJournal.issue
            let uncertain = ProjectNewFilePlan.Outcome.needsInspection("Exact durable creation or activity receipt was not confirmed; inspect the selected path and creation recovery before retrying.")
            status = uncertain.message; issue = uncertain.message
            try? log(plan.id, "Needs attention", "Inspect exact creation recovery before another write.", transactionRecordID: plan.id)
            model.coding.refresh()
            return uncertain
        }
    }

    func stop() { worker?.cancel() }
}
