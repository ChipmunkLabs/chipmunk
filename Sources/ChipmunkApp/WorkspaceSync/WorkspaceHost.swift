#if os(macOS)
import Combine
import Foundation
import ChipmunkCore

@MainActor
final class WorkspaceHost: ObservableObject {
    let ledger: SyncLedger
    private let store: DeviceLinkStore
    @Published private(set) var transport: DeviceLinkHost
    @Published private(set) var issue: String?
    @Published private(set) var offer: Offer?
    @Published private(set) var reportGrant: ReportGrant?
    @Published private(set) var diagnosticGrant: DiagnosticGrant?
    @Published private(set) var guidedGrant: GuidedGrant?
    @Published private(set) var sourceGrant: SourceGrant?
    @Published private(set) var gitGrant: GitGrant?
    @Published private(set) var destination: SyncRef?
    weak var model: ChatViewModel?
    struct Offer: Equatable {
        let id = UUID()
        let request: UUID
        let device: UUID
    }
    /// Prepared on the Mac and consumed exactly once by its owner-facing
    /// confirmation. The body (if any) never comes from the device link.
    struct ReportSharePreview: Identifiable, Equatable {
        let id: UUID
        let peerID: UUID
        let peerGeneration: UUID
        let peerAccess: DeviceLinkAccess
        let peerName: String
        let recordID: UUID
        let scope: ProjectSubagentScope
        let localTitle: String
        let preparedAt: Date
        let fingerprint: String?
        let projection: SyncCodingReport
    }
    struct ReportGrant: Identifiable, Equatable {
        let id: UUID
        let device: UUID
        let generation: UUID
        let access: DeviceLinkAccess
        let recordID: UUID
        let scope: ProjectSubagentScope
        let mode: SyncCodingReport.Mode
        let roles: [SyncCodingReport.Worker.Role]
        let fingerprint: String?
        let exactSnapshot: SyncCodingReport?
        let expires: Date
    }
    static let reportShareLifetime: TimeInterval = 15 * 60
    private var sourcePreview: SourceSharePreview?
    private var sourceWatchers = Set<AnyCancellable>()
    private var sourceHeartbeat: Task<Void, Never>?
    private var guidedPreview: GuidedSharePreview?
    private var guidedWatchers = Set<AnyCancellable>()
    private var guidedExpiry: Task<Void, Never>?
    private var diagnosticPreview: DiagnosticSharePreview?
    private var diagnosticWatchers = Set<AnyCancellable>()
    private var diagnosticExpiry: Task<Void, Never>?
    private var reportPreview: ReportSharePreview?
    private var reportWatchers = Set<AnyCancellable>()
    private var reportExpiry: Task<Void, Never>?
    private var watchers = Set<AnyCancellable>()
    var writing: Bool { ledger.writing }

    init(directory: URL?, store: DeviceLinkStore) {
        self.store = store
        ledger = SyncLedger(directory: directory)
        transport = DeviceLinkHost(store: store, libraryID: ledger.libraryID)
        attach()
    }

    private func attach() {
        transport.handler = { [weak self, weak transport] bytes, device in
            guard let self, let transport, let model, self.transport === transport else { throw DeviceLinkError.denied }
            return try await self.handle(bytes, from: device, in: model) {
                self.transport === transport && transport.isAuthorized(device)
            }
        }
        transport.onRevoke = { [weak self] id in
            guard let self else { return }
            if offer?.device == id { offer = nil }
            if reportGrant?.device == id { withdrawReport() }
            if reportPreview?.peerID == id { reportPreview = nil }
            if diagnosticGrant?.device == id { withdrawDiagnostics() }
            if diagnosticPreview?.peerID == id { diagnosticPreview = nil }
            if guidedGrant?.device == id { withdrawGuided() }
            if guidedPreview?.peerID == id { guidedPreview = nil }
            if sourceGrant?.device == id { withdrawSource() }
            if sourcePreview?.peerID == id { sourcePreview = nil }
            if gitGrant?.device == id { withdrawGit() }
            if let preview = gitPreview, preview.peerID == id { cancelGitShare(preview.id) }
            model?.stopLinkedGeneration(from: id)
        }
        transport.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &watchers)
    }

    func prepare() {
        do { try ledger.prepare(); issue = nil }
        catch { issue = "Can’t open the device history. Check the active library before hosting." }
    }

    func reset() throws {
        guard !writing else { throw SyncProblem.busy }
        offer = nil
        withdrawReport()
        reportPreview = nil
        withdrawDiagnostics()
        diagnosticPreview = nil
        withdrawGuided()
        guidedPreview = nil
        withdrawSource()
        sourcePreview = nil
        withdrawGit()
        destination = nil
        transport.forgetAll()
        guard transport.issue == nil else { throw SyncProblem.unsaved }
        try ledger.reset()
        watchers.removeAll()
        transport = DeviceLinkHost(store: store, libraryID: ledger.libraryID)
        attach()
        issue = nil
    }

    func withdraw() { offer = nil }
    func dismissDestination() { destination = nil }

    func shareEdit(_ request: UUID, with device: DeviceLinkPeer) throws {
        guard let model, transport.isAuthorized(device), device.access == .control,
              let item = model.projectActions.pending, item.id == request,
              item.expires > Date(), case .edit(let edit) = item.action,
              edit.patch.text.utf8.count <= 256 * 1024,
              item.root == model.coding.root, item.session == model.current?.id else { throw SyncProblem.stale }
        try model.projectActions.recordSharing(request)
        offer = Offer(request: request, device: device.id)
    }

    private func currentReportScope() -> ProjectSubagentScope? {
        guard let model, !model.resetting, !model.changingProvider,
              model.subagentHistory.issue == nil,
              let root = model.coding.root, let endpoint = model.endpoint else { return nil }
        return ProjectSubagentScope(root: root, endpoint: endpoint)
    }

    /// Project only fixed role and state labels in progress-only mode. For a
    /// snapshot the caller has separately reviewed every exact byte.
    private static func reportProjection(_ record: ProjectSubagentRecord, id: UUID,
                                         mode: SyncCodingReport.Mode, expires: Date) throws -> SyncCodingReport {
        guard record.valid else { throw SyncProblem.invalid }
        let phase: SyncCodingReport.Phase
        switch record.phase {
        case .working: phase = .working
        case .interrupted: phase = .interrupted
        case .finished: phase = record.completedCount == record.results.count ? .complete : .partial
        }
        if mode == .exactSnapshot && phase == .working { throw SyncProblem.busy }
        let workers = record.results.compactMap { result -> SyncCodingReport.Worker? in
            guard let role = SyncCodingReport.Worker.Role(rawValue: result.title),
                  let state = SyncCodingReport.Worker.State(rawValue: result.state.rawValue) else { return nil }
            return .init(role: role, state: state)
        }
        guard workers.count == record.results.count else { throw SyncProblem.invalid }
        let snapshot = mode == .exactSnapshot ? record.report : nil
        if (snapshot?.utf8.count ?? 0) > SyncCodingReport.maximumSnapshotBytes { throw SyncProblem.large }
        let projection = SyncCodingReport(grantID: id, mode: mode, phase: phase, updated: record.updated,
                                         expires: expires, workers: workers,
                                         snapshotTitle: mode == .exactSnapshot ? record.title : nil,
                                         snapshot: snapshot)
        guard projection.valid else { throw SyncProblem.invalid }
        var wire = SyncDocument(entry: projection.entry, blocks: projection.blocks)
        wire.codingReport = projection
        guard try SyncCodec.encode(wire).count <= SyncCodec.maxReply - 4096 else { throw SyncProblem.large }
        return projection
    }

    func prepareReportShare(_ recordID: UUID, mode: SyncCodingReport.Mode, with device: DeviceLinkPeer,
                            now: Date = Date()) throws -> ReportSharePreview {
        guard let model, let scope = currentReportScope(), transport.isAuthorized(device), device.expires > now,
              let record = model.subagentHistory.report(recordID, in: scope) else { throw SyncProblem.stale }
        let id = UUID(), expires = min(device.expires, now.addingTimeInterval(Self.reportShareLifetime))
        let projection = try Self.reportProjection(record, id: id, mode: mode, expires: expires)
        let preview = ReportSharePreview(id: id, peerID: device.id, peerGeneration: device.generation,
            peerAccess: device.access, peerName: device.name, recordID: recordID, scope: scope,
            localTitle: record.title, preparedAt: now,
            fingerprint: mode == .exactSnapshot ? try SyncCodec.fingerprint(record) : nil,
            projection: projection)
        reportPreview = preview
        return preview
    }

    func cancelReportShare(_ id: UUID) {
        if reportPreview?.id == id { reportPreview = nil }
    }

    /// Consume the preview even if validation fails. The previous grant stays
    /// untouched unless an entirely new, exact preview is confirmed.
    func confirmReportShare(_ id: UUID, now: Date = Date()) throws {
        guard let preview = reportPreview, preview.id == id else { throw SyncProblem.stale }
        reportPreview = nil
        guard now >= preview.preparedAt, now.timeIntervalSince(preview.preparedAt) <= 300,
              let model, currentReportScope() == preview.scope,
              let peer = transport.devices.first(where: { $0.id == preview.peerID }),
              peer.generation == preview.peerGeneration, peer.access == preview.peerAccess,
              transport.isAuthorized(peer), peer.expires > now,
              let record = model.subagentHistory.report(preview.recordID, in: preview.scope) else { throw SyncProblem.stale }
        let expires = min(peer.expires, now.addingTimeInterval(Self.reportShareLifetime))
        let current = try Self.reportProjection(record, id: id, mode: preview.projection.mode, expires: expires)
        let roles = preview.projection.workers.map(\.role)
        guard current.workers.map(\.role) == roles else { throw SyncProblem.stale }
        if preview.projection.mode == .exactSnapshot {
            guard let before = preview.projection.snapshot, let after = current.snapshot,
                  before.utf8.elementsEqual(after.utf8),
                  let beforeTitle = preview.projection.snapshotTitle, let afterTitle = current.snapshotTitle,
                  beforeTitle.utf8.elementsEqual(afterTitle.utf8),
                  let fingerprint = preview.fingerprint, try SyncCodec.fingerprint(record) == fingerprint else {
                throw SyncProblem.stale
            }
        }
        withdrawReport()
        let grant = ReportGrant(id: id, device: peer.id, generation: peer.generation, access: peer.access,
                                recordID: preview.recordID, scope: preview.scope, mode: current.mode, roles: roles,
                                fingerprint: preview.fingerprint, exactSnapshot: current.mode == .exactSnapshot ? current : nil,
                                expires: expires)
        reportGrant = grant
        watchReportGrant(grant, in: model)
        reportExpiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(0, expires.timeIntervalSinceNow))) } catch { return }
            guard self?.reportGrant?.id == grant.id else { return }
            self?.withdrawReport()
        }
    }

    func withdrawReport() {
        reportGrant = nil
        reportWatchers.removeAll()
        reportExpiry?.cancel()
        reportExpiry = nil
    }

    /// Observe scope transitions, not just a later incoming request. Opening
    /// another project/provider and returning may never resurrect an offer.
    private func watchReportGrant(_ grant: ReportGrant, in model: ChatViewModel) {
        model.coding.$index.sink { [weak self] index in
            guard let self, self.reportGrant?.id == grant.id else { return }
            if index?.root.identity != grant.scope.project { self.withdrawReport() }
        }.store(in: &reportWatchers)
        model.$endpoint.sink { [weak self, weak model] endpoint in
            guard let self, self.reportGrant?.id == grant.id else { return }
            guard let root = model?.coding.root, let endpoint,
                  ProjectSubagentScope(root: root, endpoint: endpoint) == grant.scope else {
                self.withdrawReport(); return
            }
        }.store(in: &reportWatchers)
        model.$changingProvider.sink { [weak self] changing in
            guard let self, self.reportGrant?.id == grant.id, changing else { return }
            self.withdrawReport()
        }.store(in: &reportWatchers)
        model.$resetting.sink { [weak self] resetting in
            guard let self, self.reportGrant?.id == grant.id, resetting else { return }
            self.withdrawReport()
        }.store(in: &reportWatchers)
        model.subagentHistory.$issue.sink { [weak self] issue in
            guard let self, self.reportGrant?.id == grant.id, issue != nil else { return }
            self.withdrawReport()
        }.store(in: &reportWatchers)
        model.subagentHistory.$records.sink { [weak self] records in
            guard let self, self.reportGrant?.id == grant.id else { return }
            guard let record = records.first(where: { $0.id == grant.recordID && $0.scope == grant.scope }),
                  record.valid else { self.withdrawReport(); return }
            if let fingerprint = grant.fingerprint, (try? SyncCodec.fingerprint(record)) != fingerprint {
                self.withdrawReport()
            }
        }.store(in: &reportWatchers)
    }

    /// The authenticated peer must match the one-time grant and its current
    /// generation. Other peers learn no report identity or text. Progress
    /// updates disclose only role state for the same approved record.
    func sharedReport(for peer: DeviceLinkPeer, now: Date = Date()) -> SyncCodingReport? {
        guard let grant = reportGrant, grant.device == peer.id, grant.generation == peer.generation,
              grant.access == peer.access, transport.isAuthorized(peer) else { return nil }
        guard now < grant.expires, currentReportScope() == grant.scope, let model,
              let record = model.subagentHistory.report(grant.recordID, in: grant.scope), record.valid else {
            withdrawReport(); return nil
        }
        if let snapshot = grant.exactSnapshot {
            guard snapshot.available(at: now), let fingerprint = grant.fingerprint,
                  (try? SyncCodec.fingerprint(record)) == fingerprint else { withdrawReport(); return nil }
            return snapshot
        }
        guard let projection = try? Self.reportProjection(record, id: grant.id, mode: .progressOnly, expires: grant.expires),
              projection.available(at: now), projection.workers.map(\.role) == grant.roles else {
            withdrawReport(); return nil
        }
        return projection
    }

    /// Local-only input for the owner picker. Never encode or publish this
    /// object to a linked peer; it identifies the exact output and scope.
    struct DiagnosticSource: Equatable {
        let root: ProjectFolderScope
        let session: String?
        let endpoint: LocalAPIEndpoint?
        let indexID: UUID?
        let reportID: UUID
        let outputHash: String
        let eventID: UUID
        let requestID: UUID
        let evidence: SyncCodingCheckEvidence
        let observedAt: Date
        let parserLimited: Bool
        let rows: [SyncCodingDiagnostics.Row]
    }
    struct DiagnosticSharePreview: Identifiable {
        let id: UUID
        let peerID: UUID
        let peerGeneration: UUID
        let peerAccess: DeviceLinkAccess
        let peerName: String
        let source: DiagnosticSource
        let preparedAt: Date
        let projection: SyncCodingDiagnostics
        let selected: Set<Int>
    }
    struct DiagnosticGrant: Identifiable {
        let id: UUID
        let device: UUID
        let generation: UUID
        let access: DeviceLinkAccess
        let root: ProjectFolderScope
        let session: String?
        let endpoint: LocalAPIEndpoint?
        let outputHash: String
        let eventID: UUID
        let reportID: UUID
        let snapshot: SyncCodingDiagnostics
        var expires: Date { snapshot.expires }
    }

    /// A recognized parser result is historical tool output; it is not proof
    /// a current source file still contains a reported problem. Never open a
    /// reported path. Only the already indexed relative name can be included.
    func diagnosticSource() throws -> DiagnosticSource {
        guard let model, transport.hosting, !model.resetting, !model.changingProvider,
              !model.projectActions.busy, let root = model.coding.root,
              model.projectActions.outputRoot == root,
              model.projectActions.outputSession == model.current?.id,
              let observation = model.projectActions.lastTestObservation,
              let event = model.projectActions.events.first(where: { $0.requestID == observation.requestID }),
              let evidence = event.checkEvidence, evidence.valid, evidence.actualExit == observation.actualExit,
              let capture = model.projectActions.outputDiagnosticsReceipt,
              capture.matches(requestID: observation.requestID, root: root, session: model.current?.id,
                              output: model.projectActions.output),
              !model.projectActions.output.isEmpty,
              model.projectActions.output.utf8.count <= 512 * 1024 else { throw SyncProblem.stale }
        let expectedLabel = evidence.actualExit != 0 ? "Failed" : (evidence.observation == .noTests || evidence.reviewedSourceChanged == true) ? "Needs attention" : "Finished"
        guard event.label == expectedLabel else { throw SyncProblem.stale }
        close(try root.openRoot())
        let output = model.projectActions.output
        // The parser used the exact pre-dispatch index, not a file that
        // merely appeared in the refreshed project after the process.
        // No historical receipt means no phone diagnostics grant.
        let report = capture.report
        guard report.rawOutput.utf8.elementsEqual(output.utf8) else { throw SyncProblem.stale }
        let grouped = report.grouped
        let rows = grouped.compactMap { group -> SyncCodingDiagnostics.Row? in
            let item = group.diagnostic
            guard let severity = SyncCodingDiagnostics.Row.Severity(rawValue: item.severity.rawValue),
                  let format = SyncCodingDiagnostics.Row.Format(rawValue: item.format.rawValue) else { return nil }
            let row = SyncCodingDiagnostics.Row(id: item.id, source: item.entryID,
                line: item.line, column: item.column, severity: severity, format: format,
                message: item.message, context: item.context, occurrences: group.occurrences.count)
            return row.valid ? row : nil
        }
        guard !rows.isEmpty else { throw SyncProblem.missing }
        return DiagnosticSource(root: root, session: model.current?.id, endpoint: model.endpoint,
            indexID: capture.indexSnapshot, reportID: report.id,
            outputHash: try SyncCodec.fingerprint(output), eventID: event.id, requestID: observation.requestID,
            evidence: evidence, observedAt: event.time, parserLimited: report.truncated || rows.count != grouped.count, rows: rows)
    }

    private static func diagnosticProjection(_ source: DiagnosticSource, selected: Set<Int>, id: UUID, expires: Date) throws -> SyncCodingDiagnostics {
        guard !selected.isEmpty, selected.count <= 100 else { throw SyncProblem.invalid }
        let rows = source.rows.filter { selected.contains($0.id) }
        guard rows.count == selected.count else { throw SyncProblem.stale }
        let projection = SyncCodingDiagnostics(grantID: id, requestID: source.requestID, evidence: source.evidence,
            observedAt: source.observedAt, expires: expires, parserLimited: source.parserLimited, rows: rows)
        guard projection.valid else { throw SyncProblem.large }
        var wire = SyncDocument(entry: projection.entry, blocks: projection.blocks)
        wire.codingDiagnostics = projection
        guard try SyncCodec.encode(wire).count <= SyncCodec.maxReply - 4096 else { throw SyncProblem.large }
        return projection
    }

    func prepareDiagnosticShare(_ source: DiagnosticSource, selected: Set<Int>, with peer: DeviceLinkPeer,
                                now: Date = Date()) throws -> DiagnosticSharePreview {
        // A local snapshot ID prevents a selection by numeric log row from
        // ever being applied to a different output or newly refreshed index.
        guard transport.isAuthorized(peer), peer.expires > now,
              let current = try? diagnosticSource(), current == source,
              current.outputHash == source.outputHash,
              try SyncCodec.fingerprint(current.rows) == SyncCodec.fingerprint(source.rows),
              now >= source.observedAt else { throw SyncProblem.stale }
        let id = UUID(), expires = min(peer.expires, now.addingTimeInterval(Self.reportShareLifetime))
        let projection = try Self.diagnosticProjection(current, selected: selected, id: id, expires: expires)
        let preview = DiagnosticSharePreview(id: id, peerID: peer.id, peerGeneration: peer.generation,
            peerAccess: peer.access, peerName: peer.name, source: current, preparedAt: now, projection: projection, selected: selected)
        diagnosticPreview = preview
        return preview
    }

    func cancelDiagnosticShare(_ id: UUID) {
        if diagnosticPreview?.id == id { diagnosticPreview = nil }
    }

    /// Review is one-shot, and consumed even if the check, output, selection
    /// or peer changes. Only the exact reviewed rows can become a grant.
    func confirmDiagnosticShare(_ id: UUID, now: Date = Date()) throws {
        guard let preview = diagnosticPreview, preview.id == id else { throw SyncProblem.stale }
        diagnosticPreview = nil
        guard let model, let current = try? diagnosticSource(), current == preview.source,
              current.outputHash == preview.source.outputHash,
              now >= preview.preparedAt, now.timeIntervalSince(preview.preparedAt) <= 300,
              let peer = transport.devices.first(where: { $0.id == preview.peerID }),
              peer.generation == preview.peerGeneration, peer.access == preview.peerAccess,
              transport.isAuthorized(peer), peer.expires > now else { throw SyncProblem.stale }
        let expires = min(peer.expires, now.addingTimeInterval(Self.reportShareLifetime))
        let projection = try Self.diagnosticProjection(current, selected: preview.selected, id: id, expires: expires)
        guard try SyncCodec.fingerprint(projection.rows) == SyncCodec.fingerprint(preview.projection.rows) else {
            throw SyncProblem.stale
        }
        withdrawDiagnostics()
        let grant = DiagnosticGrant(id: id, device: peer.id, generation: peer.generation, access: peer.access,
            root: current.root, session: current.session, endpoint: current.endpoint, outputHash: current.outputHash,
            eventID: current.eventID, reportID: current.reportID, snapshot: projection)
        diagnosticGrant = grant
        watchDiagnostics(grant, in: model)
        diagnosticExpiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, expires.timeIntervalSinceNow)))
            guard !Task.isCancelled, let self, self.diagnosticGrant?.id == id else { return }
            self.withdrawDiagnostics()
        }
    }

    func withdrawDiagnostics() {
        diagnosticGrant = nil
        diagnosticWatchers.removeAll()
        diagnosticExpiry?.cancel()
        diagnosticExpiry = nil
    }

    /// Revoke eagerly on scope transitions or a new action; a previously
    /// granted check result must not silently revive after switching back.
    private func watchDiagnostics(_ grant: DiagnosticGrant, in model: ChatViewModel) {
        model.coding.$index.sink { [weak self] index in
            guard let self, self.diagnosticGrant?.id == grant.id else { return }
            if index?.root != grant.root { self.withdrawDiagnostics() }
        }.store(in: &diagnosticWatchers)
        model.$current.sink { [weak self] session in
            guard let self, self.diagnosticGrant?.id == grant.id else { return }
            if session?.id != grant.session { self.withdrawDiagnostics() }
        }.store(in: &diagnosticWatchers)
        model.$endpoint.sink { [weak self] endpoint in
            guard let self, self.diagnosticGrant?.id == grant.id else { return }
            if endpoint != grant.endpoint { self.withdrawDiagnostics() }
        }.store(in: &diagnosticWatchers)
        model.$changingProvider.sink { [weak self] changing in
            guard changing, let self, self.diagnosticGrant?.id == grant.id else { return }
            self.withdrawDiagnostics()
        }.store(in: &diagnosticWatchers)
        model.$resetting.sink { [weak self] resetting in
            guard resetting, let self, self.diagnosticGrant?.id == grant.id else { return }
            self.withdrawDiagnostics()
        }.store(in: &diagnosticWatchers)
        model.projectActions.$checking.sink { [weak self] checking in
            guard checking != nil, let self, self.diagnosticGrant?.id == grant.id else { return }
            self.withdrawDiagnostics()
        }.store(in: &diagnosticWatchers)
        model.projectActions.$editing.sink { [weak self] editing in
            guard editing, let self, self.diagnosticGrant?.id == grant.id else { return }
            self.withdrawDiagnostics()
        }.store(in: &diagnosticWatchers)
        model.projectActions.$output.sink { [weak self] output in
            guard let self, self.diagnosticGrant?.id == grant.id else { return }
            if (try? SyncCodec.fingerprint(output)) != grant.outputHash { self.withdrawDiagnostics() }
        }.store(in: &diagnosticWatchers)
        model.projectActions.$outputDiagnosticsReceipt.sink { [weak self, weak model] capture in
            guard let self, self.diagnosticGrant?.id == grant.id else { return }
            guard let model, let capture, capture.report.id == grant.reportID,
                  capture.matches(requestID: grant.snapshot.requestID, root: grant.root, session: grant.session,
                                  output: model.projectActions.output) else { self.withdrawDiagnostics(); return }
        }.store(in: &diagnosticWatchers)
        model.projectActions.$lastTestObservation.sink { [weak self] observation in
            guard let self, self.diagnosticGrant?.id == grant.id else { return }
            if observation?.requestID != grant.snapshot.requestID || observation?.actualExit != grant.snapshot.evidence.actualExit {
                self.withdrawDiagnostics()
            }
        }.store(in: &diagnosticWatchers)
        model.projectActions.$events.sink { [weak self] events in
            guard let self, self.diagnosticGrant?.id == grant.id else { return }
            guard let first = events.first(where: { $0.requestID == grant.snapshot.requestID }),
                  first.id == grant.eventID, first.checkEvidence == grant.snapshot.evidence else {
                self.withdrawDiagnostics(); return
            }
        }.store(in: &diagnosticWatchers)
        model.projectActions.$outputRoot.sink { [weak self] root in
            guard let self, self.diagnosticGrant?.id == grant.id else { return }
            if root != grant.root { self.withdrawDiagnostics() }
        }.store(in: &diagnosticWatchers)
        model.projectActions.$outputSession.sink { [weak self] session in
            guard let self, self.diagnosticGrant?.id == grant.id else { return }
            if session != grant.session { self.withdrawDiagnostics() }
        }.store(in: &diagnosticWatchers)
    }

    func sharedDiagnostics(for peer: DeviceLinkPeer, now: Date = Date()) -> SyncCodingDiagnostics? {
        guard let grant = diagnosticGrant, grant.device == peer.id, grant.generation == peer.generation,
              grant.access == peer.access, transport.isAuthorized(peer) else { return nil }
        guard let model, grant.snapshot.available(at: now), !model.resetting, !model.changingProvider,
              !model.projectActions.busy, model.coding.root == grant.root,
              model.current?.id == grant.session, model.endpoint == grant.endpoint,
              model.projectActions.outputRoot == grant.root, model.projectActions.outputSession == grant.session,
              model.projectActions.lastTestObservation?.requestID == grant.snapshot.requestID,
              model.projectActions.lastTestObservation?.actualExit == grant.snapshot.evidence.actualExit,
              let capture = model.projectActions.outputDiagnosticsReceipt, capture.report.id == grant.reportID,
              capture.matches(requestID: grant.snapshot.requestID, root: grant.root, session: grant.session,
                              output: model.projectActions.output),
              model.projectActions.events.first(where: { $0.requestID == grant.snapshot.requestID })?.id == grant.eventID,
              (try? SyncCodec.fingerprint(model.projectActions.output)) == grant.outputHash,
              let fd = try? grant.root.openRoot() else { withdrawDiagnostics(); return nil }
        close(fd)
        return grant.snapshot
    }

    struct GuidedSharePreview: Identifiable {
        let id: UUID
        let peerID: UUID
        let peerGeneration: UUID
        let peerAccess: DeviceLinkAccess
        let peerName: String
        let root: ProjectFolderScope
        let endpoint: LocalAPIEndpoint?
        let recordID: UUID
        let setupHash: String
        let preparedAt: Date
        let rawEventHashes: [String]
        let projection: SyncGuidedProgress
    }
    struct GuidedGrant: Identifiable {
        let id: UUID
        let device: UUID
        let generation: UUID
        let access: DeviceLinkAccess
        let root: ProjectFolderScope
        let endpoint: LocalAPIEndpoint?
        let recordID: UUID
        let setupHash: String
        var rawEventHashes: [String]
        var projection: SyncGuidedProgress
        var expires: Date { projection.expires }
    }

    /// Hash only locally; the wire never includes setup, goal, root, paths
    /// or the persisted checkpoint ID. Mutable timeline fields are omitted.
    private static func guidedSetupHash(_ record: CodingWorkflowRecoveryRecord) throws -> String {
        var fixed = record
        fixed.latest = fixed.original
        fixed.phase = .active
        fixed.events = []
        fixed.updated = fixed.created
        return try SyncCodec.fingerprint(fixed)
    }

    private static func guidedEventHashes(_ record: CodingWorkflowRecoveryRecord) throws -> [String] {
        try record.events.map { try SyncCodec.fingerprint($0) }
    }

    private static func guidedProjection(_ record: CodingWorkflowRecoveryRecord, id: UUID,
                                         expires: Date) throws -> SyncGuidedProgress {
        guard record.valid, let phase = SyncGuidedProgress.Phase(rawValue: record.phase.rawValue) else {
            throw SyncProblem.invalid
        }
        let events = record.events.enumerated().compactMap { index, event -> SyncGuidedProgress.Event? in
            guard let step = SyncGuidedProgress.Step(rawValue: event.step.rawValue) else { return nil }
            var execution: SyncGuidedProgress.Execution?
            var observedCount: Int?
            if event.status != nil {
                switch event.execution {
                case .positive(let count):
                    if (1...1_000_000).contains(count) { execution = .testsObserved; observedCount = count }
                    else { execution = .unconfirmed }
                case .noTests: execution = .noTests
                case .unconfirmed, nil: execution = .unconfirmed
                case .buildOnly: execution = .buildOnly
                case .qualityOnly: execution = .qualityOnly
                case .reviewedSourceChanged: execution = .reviewedSourceChanged
                }
            }
            return .init(id: index, step: step, date: event.time, actualExit: event.status,
                         execution: execution, observedCount: observedCount, additionalSlot: event.additionalIndex)
        }
        let result = SyncGuidedProgress(grantID: id, phase: phase, created: record.created, updated: record.updated,
            expires: expires, additionalCount: record.checks.count, terminalKnown: record.terminalKnown, events: events)
        guard events.count == record.events.count, result.valid else { throw SyncProblem.invalid }
        return result
    }

    private static func guidedContinues(_ current: SyncGuidedProgress, from previous: SyncGuidedProgress) -> Bool {
        guard current.grantID == previous.grantID, current.created == previous.created,
              current.additionalCount == previous.additionalCount, current.updated >= previous.updated,
              current.events.count >= previous.events.count,
              Array(current.events.prefix(previous.events.count)) == previous.events else { return false }
        switch previous.phase {
        case .active: return true
        case .paused, .interrupted, .completed: return current.phase == previous.phase && current.events == previous.events
        }
    }

    private func currentGuidedRecord(_ id: UUID, root: ProjectFolderScope, endpoint: LocalAPIEndpoint?) -> CodingWorkflowRecoveryRecord? {
        guard let model, !model.resetting, !model.changingProvider,
              model.workflowRecovery.issue == nil, model.coding.root == root, model.endpoint == endpoint,
              let record = try? model.workflowRecovery.currentReportForEvidence(id, in: root, allowActive: true),
              record.valid, let fd = try? root.openRoot() else { return nil }
        close(fd)
        return record
    }

    func prepareGuidedShare(_ id: UUID, with peer: DeviceLinkPeer, now: Date = Date()) throws -> GuidedSharePreview {
        guard let model, let root = model.coding.root, transport.isAuthorized(peer), peer.expires > now,
              let record = currentGuidedRecord(id, root: root, endpoint: model.endpoint),
              now >= record.created else { throw SyncProblem.stale }
        let grantID = UUID(), expires = min(peer.expires, now.addingTimeInterval(Self.reportShareLifetime))
        let projection = try Self.guidedProjection(record, id: grantID, expires: expires)
        let preview = GuidedSharePreview(id: grantID, peerID: peer.id, peerGeneration: peer.generation,
            peerAccess: peer.access, peerName: peer.name, root: root, endpoint: model.endpoint,
            recordID: id, setupHash: try Self.guidedSetupHash(record), preparedAt: now,
            rawEventHashes: try Self.guidedEventHashes(record), projection: projection)
        guidedPreview = preview
        return preview
    }

    func cancelGuidedShare(_ id: UUID) {
        if guidedPreview?.id == id { guidedPreview = nil }
    }

    func confirmGuidedShare(_ id: UUID, now: Date = Date()) throws {
        guard let preview = guidedPreview, preview.id == id else { throw SyncProblem.stale }
        guidedPreview = nil
        guard let model, now >= preview.preparedAt, now.timeIntervalSince(preview.preparedAt) <= 300,
              let peer = transport.devices.first(where: { $0.id == preview.peerID }),
              peer.generation == preview.peerGeneration, peer.access == preview.peerAccess,
              transport.isAuthorized(peer), peer.expires > now,
              let record = currentGuidedRecord(preview.recordID, root: preview.root, endpoint: preview.endpoint),
              try Self.guidedSetupHash(record) == preview.setupHash else { throw SyncProblem.stale }
        let expires = min(peer.expires, now.addingTimeInterval(Self.reportShareLifetime))
        let projection = try Self.guidedProjection(record, id: id, expires: expires)
        let rawHashes = try Self.guidedEventHashes(record)
        guard Self.guidedContinues(projection, from: preview.projection),
              Array(rawHashes.prefix(preview.rawEventHashes.count)) == preview.rawEventHashes else { throw SyncProblem.stale }
        withdrawGuided()
        let grant = GuidedGrant(id: id, device: peer.id, generation: peer.generation, access: peer.access,
            root: preview.root, endpoint: preview.endpoint, recordID: record.id, setupHash: preview.setupHash,
            rawEventHashes: rawHashes, projection: projection)
        guidedGrant = grant
        watchGuided(grant, in: model)
        guidedExpiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, expires.timeIntervalSinceNow)))
            guard !Task.isCancelled, let self, self.guidedGrant?.id == id else { return }
            self.withdrawGuided()
        }
    }

    func withdrawGuided() {
        guidedGrant = nil
        guidedWatchers.removeAll()
        guidedExpiry?.cancel()
        guidedExpiry = nil
    }

    /// A persisted checkpoint's timeline may append or close normally; it
    /// cannot be substituted or rewound under an existing owner selection.
    private func updateGuided(_ record: CodingWorkflowRecoveryRecord, grantID: UUID) -> SyncGuidedProgress? {
        guard var grant = guidedGrant, grant.id == grantID else { return nil }
        guard record.id == grant.recordID, record.rootIdentity == grant.root.identity,
              (try? Self.guidedSetupHash(record)) == grant.setupHash,
              let rawHashes = try? Self.guidedEventHashes(record),
              Array(rawHashes.prefix(grant.rawEventHashes.count)) == grant.rawEventHashes,
              let current = try? Self.guidedProjection(record, id: grant.id, expires: grant.expires),
              Self.guidedContinues(current, from: grant.projection) else {
            withdrawGuided(); return nil
        }
        if current != grant.projection || rawHashes != grant.rawEventHashes {
            grant.rawEventHashes = rawHashes; grant.projection = current; guidedGrant = grant
        }
        return current
    }

    private func watchGuided(_ grant: GuidedGrant, in model: ChatViewModel) {
        model.coding.$index.sink { [weak self] index in
            guard let self, self.guidedGrant?.id == grant.id else { return }
            if index?.root != grant.root { self.withdrawGuided() }
        }.store(in: &guidedWatchers)
        model.$endpoint.sink { [weak self] endpoint in
            guard let self, self.guidedGrant?.id == grant.id else { return }
            if endpoint != grant.endpoint { self.withdrawGuided() }
        }.store(in: &guidedWatchers)
        model.$changingProvider.sink { [weak self] changing in
            guard changing, let self, self.guidedGrant?.id == grant.id else { return }
            self.withdrawGuided()
        }.store(in: &guidedWatchers)
        model.$resetting.sink { [weak self] resetting in
            guard resetting, let self, self.guidedGrant?.id == grant.id else { return }
            self.withdrawGuided()
        }.store(in: &guidedWatchers)
        model.workflowRecovery.$issue.sink { [weak self] issue in
            guard issue != nil, let self, self.guidedGrant?.id == grant.id else { return }
            self.withdrawGuided()
        }.store(in: &guidedWatchers)
        model.workflowRecovery.$records.sink { [weak self] records in
            guard let self, self.guidedGrant?.id == grant.id else { return }
            guard let current = records.first(where: { $0.id == grant.recordID }) else { self.withdrawGuided(); return }
            _ = self.updateGuided(current, grantID: grant.id)
        }.store(in: &guidedWatchers)
    }

    func sharedGuided(for peer: DeviceLinkPeer, now: Date = Date()) -> SyncGuidedProgress? {
        guard let grant = guidedGrant, grant.device == peer.id, grant.generation == peer.generation,
              grant.access == peer.access, transport.isAuthorized(peer) else { return nil }
        guard grant.projection.available(at: now),
              let record = currentGuidedRecord(grant.recordID, root: grant.root, endpoint: grant.endpoint),
              let projection = updateGuided(record, grantID: grant.id), projection.available(at: now) else {
            withdrawGuided(); return nil
        }
        return projection
    }

    /// Local selection metadata only; no entire source file or digest crosses
    /// the device link. A new selected file/index/version needs fresh review.
    struct SourceSelection: Equatable {
        let root: ProjectFolderScope
        let session: String?
        let endpoint: LocalAPIEndpoint?
        let indexID: UUID
        let version: CodingSourceVersion
        let lineCount: Int
        var path: String { version.path }
    }
    struct SourceSharePreview: Identifiable {
        let id: UUID
        let peerID: UUID
        let peerGeneration: UUID
        let peerAccess: DeviceLinkAccess
        let peerName: String
        let selection: SourceSelection
        let preparedAt: Date
        let projection: SyncCodingSourceExcerpt
    }
    struct SourceGrant: Identifiable {
        let id: UUID
        let device: UUID
        let generation: UUID
        let access: DeviceLinkAccess
        let root: ProjectFolderScope
        let session: String?
        let endpoint: LocalAPIEndpoint?
        let version: CodingSourceVersion
        let snapshot: SyncCodingSourceExcerpt
        var expires: Date { snapshot.expires }
    }

    /// Only an already opened exact current source can be selected by the
    /// Mac owner. A remote request never supplies a source path or line range.
    func sourceSelection() throws -> SourceSelection {
        guard let model, transport.hosting, !model.resetting, !model.changingProvider,
              !model.coding.reading, !model.coding.showDiff, let index = model.coding.index,
              let root = model.coding.root, index.root == root, let displayed = model.coding.file,
              model.coding.entry?.id == displayed.id,
              index.entries.contains(where: { $0.id == displayed.id && !$0.missing }),
              ProjectFolderScope.permitted(displayed.id), SyncCodingSourceExcerpt.safeRelative(displayed.id) else {
            throw SyncProblem.stale
        }
        let file = try root.read(displayed.id)
        guard file.sameVersion(as: displayed) else { throw SyncProblem.stale }
        let count = CodingFocusedSourceContext.lineRanges(file.text).count
        guard count > 0 else { throw SyncProblem.missing }
        return SourceSelection(root: root, session: model.current?.id, endpoint: model.endpoint,
            indexID: index.snapshot, version: CodingSourceVersion(file), lineCount: count)
    }

    private static func sourceProjection(_ selected: SourceSelection, first: Int, last: Int, id: UUID,
                                         reviewedAt: Date, expires: Date) throws -> SyncCodingSourceExcerpt {
        guard first > 0, last >= first, last <= selected.lineCount,
              last - first + 1 <= SyncCodingSourceExcerpt.maximumLines else { throw SyncProblem.invalid }
        let file = try selected.root.read(selected.path)
        guard CodingSourceVersion(file) == selected.version else { throw SyncProblem.stale }
        let ranges = CodingFocusedSourceContext.lineRanges(file.text)
        guard ranges.count == selected.lineCount, last <= ranges.count else { throw SyncProblem.stale }
        let data = Data(file.text.utf8)
        let selectedRanges = Array(ranges[(first - 1)..<last])
        let count = selectedRanges.reduce(0) { $0 + $1.count }
        guard count > 0, count <= SyncCodingSourceExcerpt.maximumBytes else { throw SyncProblem.large }
        var lines: [SyncCodingSourceExcerpt.Line] = []
        for (offset, range) in selectedRanges.enumerated() {
            guard let row = SyncCodingSourceExcerpt.Line(number: first + offset, bytes: data.subdata(in: range)) else {
                // Incomplete UTF-8, invisible controls or nonconventional
                // line separators cannot be silently hidden or normalized.
                throw SyncProblem.invalid
            }
            lines.append(row)
        }
        let projection = SyncCodingSourceExcerpt(grantID: id, path: file.id, reviewedAt: reviewedAt,
                                                   expires: expires, lines: lines)
        let exactRange = selectedRanges[0].lowerBound..<selectedRanges[selectedRanges.count - 1].upperBound
        guard projection.valid, projection.exactText.utf8.elementsEqual(data.subdata(in: exactRange)) else {
            throw SyncProblem.stale
        }
        var wire = SyncDocument(entry: projection.entry, blocks: projection.blocks)
        wire.sourceExcerpt = projection
        guard try SyncCodec.encode(wire).count <= SyncCodec.maxReply - 4096 else { throw SyncProblem.large }
        return projection
    }

    func prepareSourceShare(_ selection: SourceSelection, first: Int, last: Int, with peer: DeviceLinkPeer,
                            now: Date = Date()) throws -> SourceSharePreview {
        guard transport.isAuthorized(peer), peer.expires > now,
              let current = try? sourceSelection(), current == selection else { throw SyncProblem.stale }
        let id = UUID(), expires = min(peer.expires, now.addingTimeInterval(Self.reportShareLifetime))
        let projection = try Self.sourceProjection(current, first: first, last: last, id: id,
                                                   reviewedAt: now, expires: expires)
        let preview = SourceSharePreview(id: id, peerID: peer.id, peerGeneration: peer.generation,
            peerAccess: peer.access, peerName: peer.name, selection: current, preparedAt: now, projection: projection)
        sourcePreview = preview
        return preview
    }

    func cancelSourceShare(_ id: UUID) {
        if sourcePreview?.id == id { sourcePreview = nil }
    }

    func confirmSourceShare(_ id: UUID, now: Date = Date()) throws {
        guard let preview = sourcePreview, preview.id == id else { throw SyncProblem.stale }
        sourcePreview = nil
        guard let model, now >= preview.preparedAt, now.timeIntervalSince(preview.preparedAt) <= 300,
              let current = try? sourceSelection(), current == preview.selection,
              let peer = transport.devices.first(where: { $0.id == preview.peerID }),
              peer.generation == preview.peerGeneration, peer.access == preview.peerAccess,
              transport.isAuthorized(peer), peer.expires > now,
              let first = preview.projection.firstLine, let last = preview.projection.lastLine else { throw SyncProblem.stale }
        let expires = min(peer.expires, now.addingTimeInterval(Self.reportShareLifetime))
        let projection = try Self.sourceProjection(current, first: first, last: last, id: id,
                                                   reviewedAt: preview.projection.reviewedAt, expires: expires)
        guard projection.path.utf8.elementsEqual(preview.projection.path.utf8),
              projection.exactText.utf8.elementsEqual(preview.projection.exactText.utf8),
              try SyncCodec.fingerprint(projection.lines) == SyncCodec.fingerprint(preview.projection.lines) else {
            throw SyncProblem.stale
        }
        withdrawSource()
        let grant = SourceGrant(id: id, device: peer.id, generation: peer.generation, access: peer.access,
            root: current.root, session: current.session, endpoint: current.endpoint,
            version: current.version, snapshot: projection)
        sourceGrant = grant
        watchSource(grant, in: model)
        // Only one bounded owner-selected file is checked periodically. On
        // any observed version/scope drift the grant disappears permanently.
        // Each delivery also independently revalidates before returning.
        sourceHeartbeat = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(2500))
                guard !Task.isCancelled, let self, self.sourceGrant?.id == id else { return }
                guard self.sourceStillCurrent(grant, now: Date()) else { self.withdrawSource(); return }
            }
        }
    }

    func withdrawSource() {
        sourceGrant = nil
        sourceWatchers.removeAll()
        sourceHeartbeat?.cancel()
        sourceHeartbeat = nil
    }

    private func sourceStillCurrent(_ grant: SourceGrant, now: Date) -> Bool {
        guard let model, !model.resetting, !model.changingProvider,
              model.current?.id == grant.session, model.endpoint == grant.endpoint,
              model.coding.root == grant.root, let index = model.coding.index,
              index.root == grant.root, index.entries.contains(where: { $0.id == grant.version.path && !$0.missing }),
              grant.snapshot.available(at: now),
              let file = try? grant.root.read(grant.version.path),
              CodingSourceVersion(file) == grant.version else { return false }
        return true
    }

    private func watchSource(_ grant: SourceGrant, in model: ChatViewModel) {
        model.coding.$index.sink { [weak self] index in
            guard let self, self.sourceGrant?.id == grant.id else { return }
            guard let index, index.root == grant.root,
                  index.entries.contains(where: { $0.id == grant.version.path && !$0.missing }) else {
                self.withdrawSource(); return
            }
        }.store(in: &sourceWatchers)
        model.$current.sink { [weak self] session in
            guard let self, self.sourceGrant?.id == grant.id else { return }
            if session?.id != grant.session { self.withdrawSource() }
        }.store(in: &sourceWatchers)
        model.$endpoint.sink { [weak self] endpoint in
            guard let self, self.sourceGrant?.id == grant.id else { return }
            if endpoint != grant.endpoint { self.withdrawSource() }
        }.store(in: &sourceWatchers)
        model.$changingProvider.sink { [weak self] changing in
            guard changing, let self, self.sourceGrant?.id == grant.id else { return }
            self.withdrawSource()
        }.store(in: &sourceWatchers)
        model.$resetting.sink { [weak self] resetting in
            guard resetting, let self, self.sourceGrant?.id == grant.id else { return }
            self.withdrawSource()
        }.store(in: &sourceWatchers)
        model.projectActions.$events.sink { [weak self] _ in
            guard let self, self.sourceGrant?.id == grant.id else { return }
            if !self.sourceStillCurrent(grant, now: Date()) { self.withdrawSource() }
        }.store(in: &sourceWatchers)
    }

    func sharedSource(for peer: DeviceLinkPeer, now: Date = Date()) -> SyncCodingSourceExcerpt? {
        guard let grant = sourceGrant, grant.device == peer.id, grant.generation == peer.generation,
              grant.access == peer.access, transport.isAuthorized(peer) else { return nil }
        guard sourceStillCurrent(grant, now: now) else { withdrawSource(); return nil }
        return grant.snapshot
    }

    // MARK: - Explicit selected Git status (local observation, never mutation)
    struct GitSharePreview: Identifiable {
        let id: UUID
        let peerID: UUID
        let generation: UUID
        let access: DeviceLinkAccess
        let peerName: String
        let root: ProjectFolderScope
        let session: String?
        let endpoint: LocalAPIEndpoint?
        let preparedAt: Date
        // These exact receipts are deliberately host-only. Never encode
        // ProjectGitChanges.Snapshot/Row or StatusObservation onto the wire.
        let service: ProjectGitChanges
        let source: ProjectGitChanges.Snapshot
        let selection: [ProjectGitChanges.Row]
        let includeBranch: Bool
        let observation: ProjectGitChanges.StatusObservation
        let projection: SyncGitStatus
    }
    struct GitGrant: Identifiable {
        let id: UUID
        let device: UUID
        let generation: UUID
        let access: DeviceLinkAccess
        let root: ProjectFolderScope
        let session: String?
        let endpoint: LocalAPIEndpoint?
        let service: ProjectGitChanges
        let source: ProjectGitChanges.Snapshot
        let selection: [ProjectGitChanges.Row]
        let includeBranch: Bool
        let observation: ProjectGitChanges.StatusObservation
        let snapshot: SyncGitStatus
        var expires: Date { snapshot.expires }
    }
    private var gitPreview: GitSharePreview?
    private var gitReviewEpoch = UUID()
    private var gitConfirmingID: UUID?
    private var gitWatchers = Set<AnyCancellable>()
    private var gitHeartbeat: Task<Void, Never>?
    private var gitValidation: (id: UUID, token: UUID, task: Task<Bool, Never>)?

    private static func gitProjection(_ observed: ProjectGitChanges.StatusObservation, id: UUID,
                                      reviewedAt: Date, expires: Date) throws -> SyncGitStatus {
        let rows = observed.rows.enumerated().compactMap { order, row -> SyncGitStatus.Row? in
            guard let layer = SyncGitStatus.Row.Layer(rawValue: row.layer.rawValue),
                  let kind = SyncGitStatus.Row.Kind(rawValue: row.kind.rawValue) else { return nil }
            return .init(id: order, path: row.path, layer: layer, kind: kind)
        }
        let result = SyncGitStatus(grantID: id, observedAt: observed.observedAt, reviewedAt: reviewedAt,
                                   expires: expires, branch: observed.branch, partial: observed.partial, rows: rows)
        guard rows.count == observed.rows.count, result.valid else { throw SyncProblem.invalid }
        return result
    }

    private func matchesGitOwnerScope(root: ProjectFolderScope, session: String?, endpoint: LocalAPIEndpoint?) -> Bool {
        guard let model, !model.resetting, !model.changingProvider,
              model.coding.root == root, model.current?.id == session, model.endpoint == endpoint else { return false }
        return true
    }

    func prepareGitShare(service: ProjectGitChanges, source: ProjectGitChanges.Snapshot,
                         selection: [ProjectGitChanges.Row], includeBranch: Bool, with peer: DeviceLinkPeer,
                         now: Date = Date()) async throws -> GitSharePreview {
        guard let model, let root = model.coding.root, root == service.root,
              transport.isAuthorized(peer), peer.expires > now,
              !model.resetting, !model.changingProvider,
              (1...SyncGitStatus.maximumRows).contains(selection.count) else { throw SyncProblem.stale }
        // Clear only an unconfirmed review; an already shared exact grant
        // remains available until the owner confirms a different one.
        gitPreview = nil
        let epoch = UUID(); gitReviewEpoch = epoch
        let session = model.current?.id, endpoint = model.endpoint
        let observed = try await service.observedStatus(selection, in: source, includeBranch: includeBranch)
        guard !Task.isCancelled, gitReviewEpoch == epoch, observed.snapshotID == source.id, matchesGitOwnerScope(root: root, session: session, endpoint: endpoint),
              transport.isAuthorized(peer), peer.expires > Date() else { throw SyncProblem.stale }
        let id = UUID(), reviewed = Date()
        let projection = try Self.gitProjection(observed, id: id, reviewedAt: reviewed,
                                                expires: min(peer.expires, reviewed.addingTimeInterval(Self.reportShareLifetime)))
        let preview = GitSharePreview(id: id, peerID: peer.id, generation: peer.generation, access: peer.access,
            peerName: peer.name, root: root, session: session, endpoint: endpoint, preparedAt: reviewed,
            service: service, source: source, selection: selection, includeBranch: includeBranch,
            observation: observed, projection: projection)
        gitPreview = preview
        return preview
    }

    func cancelGitShare(_ id: UUID) {
        if gitPreview?.id == id || gitConfirmingID == id {
            gitPreview = nil; gitConfirmingID = nil; gitReviewEpoch = UUID()
        }
    }

    func confirmGitShare(_ id: UUID, now: Date = Date()) async throws {
        guard let preview = gitPreview, preview.id == id else { throw SyncProblem.stale }
        gitPreview = nil
        let epoch = UUID(); gitReviewEpoch = epoch; gitConfirmingID = id
        defer { if gitConfirmingID == id { gitConfirmingID = nil } }
        guard let model, now >= preview.preparedAt, now.timeIntervalSince(preview.preparedAt) <= 300,
              let peer = transport.devices.first(where: { $0.id == preview.peerID }),
              peer.generation == preview.generation, peer.access == preview.access,
              transport.isAuthorized(peer), peer.expires > now,
              matchesGitOwnerScope(root: preview.root, session: preview.session, endpoint: preview.endpoint) else {
            throw SyncProblem.stale
        }
        try await preview.service.revalidateObservedStatus(preview.observation, selection: preview.selection,
                                                           in: preview.source, includeBranch: preview.includeBranch)
        let confirmedAt = Date()
        guard !Task.isCancelled, gitReviewEpoch == epoch, transport.isAuthorized(peer), peer.expires > confirmedAt,
              matchesGitOwnerScope(root: preview.root, session: preview.session, endpoint: preview.endpoint) else { throw SyncProblem.stale }
        let projection = try Self.gitProjection(preview.observation, id: preview.id, reviewedAt: confirmedAt,
            expires: min(peer.expires, confirmedAt.addingTimeInterval(Self.reportShareLifetime)))
        // The owner reviewed exact labels/rows; only the duration is measured
        // from confirmed time. Never silently replace selected status content.
        guard projection.rows == preview.projection.rows, SyncGitStatus.sameBranch(projection.branch, preview.projection.branch),
              projection.partial == preview.projection.partial, projection.observedAt == preview.projection.observedAt else { throw SyncProblem.stale }
        withdrawGit()
        let grant = GitGrant(id: id, device: peer.id, generation: peer.generation, access: peer.access,
            root: preview.root, session: preview.session, endpoint: preview.endpoint,
            service: preview.service, source: preview.source, selection: preview.selection,
            includeBranch: preview.includeBranch, observation: preview.observation, snapshot: projection)
        gitGrant = grant
        watchGit(grant, in: model)
        gitHeartbeat = Task { [weak self] in
            while !Task.isCancelled {
                let delay = max(0, min(5, grant.expires.timeIntervalSinceNow))
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled, let self, self.gitGrant?.id == grant.id else { return }
                if !(await self.revalidateGitGrant(grant)) { return }
            }
        }
    }

    func withdrawGit() {
        gitPreview = nil; gitReviewEpoch = UUID(); gitConfirmingID = nil
        gitGrant = nil
        gitWatchers.removeAll()
        gitHeartbeat?.cancel(); gitHeartbeat = nil
        gitValidation?.task.cancel(); gitValidation = nil
    }

    private func gitStillScoped(_ grant: GitGrant, at now: Date) -> Bool {
        guard grant.snapshot.available(at: now), matchesGitOwnerScope(root: grant.root, session: grant.session, endpoint: grant.endpoint),
              let peer = transport.devices.first(where: { $0.id == grant.device }), peer.generation == grant.generation,
              peer.access == grant.access, peer.expires > now, transport.isAuthorized(peer) else { return false }
        return true
    }

    /// The selected observation is rechecked through local read-only Git
    /// plumbing and selected raw working-file versions. Coalesce concurrent
    /// heartbeat/read checks; a peer request can never choose paths or run an
    /// arbitrary command. A changed receipt revokes instead of refreshing.
    private func revalidateGitGrant(_ grant: GitGrant) async -> Bool {
        guard gitGrant?.id == grant.id, gitStillScoped(grant, at: Date()) else {
            if gitGrant?.id == grant.id { withdrawGit() }
            return false
        }
        let token: UUID, task: Task<Bool, Never>
        if let existing = gitValidation, existing.id == grant.id {
            token = existing.token; task = existing.task
        } else {
            token = UUID()
            task = Task {
                do {
                    try await grant.service.revalidateObservedStatus(grant.observation, selection: grant.selection,
                                                                    in: grant.source, includeBranch: grant.includeBranch)
                    return !Task.isCancelled
                } catch { return false }
            }
            gitValidation = (grant.id, token, task)
        }
        let matches = await task.value
        if gitValidation?.token == token { gitValidation = nil }
        guard gitGrant?.id == grant.id else { return false }
        guard matches, gitStillScoped(grant, at: Date()) else { withdrawGit(); return false }
        return true
    }

    private func watchGit(_ grant: GitGrant, in model: ChatViewModel) {
        model.coding.$index.sink { [weak self] index in
            guard let self, self.gitGrant?.id == grant.id else { return }
            if index?.root != grant.root { self.withdrawGit() }
        }.store(in: &gitWatchers)
        model.$current.sink { [weak self] session in
            guard let self, self.gitGrant?.id == grant.id else { return }
            if session?.id != grant.session { self.withdrawGit() }
        }.store(in: &gitWatchers)
        model.$endpoint.sink { [weak self] endpoint in
            guard let self, self.gitGrant?.id == grant.id else { return }
            if endpoint != grant.endpoint { self.withdrawGit() }
        }.store(in: &gitWatchers)
        model.$changingProvider.sink { [weak self] changing in
            guard changing, let self, self.gitGrant?.id == grant.id else { return }
            self.withdrawGit()
        }.store(in: &gitWatchers)
        model.$resetting.sink { [weak self] resetting in
            guard resetting, let self, self.gitGrant?.id == grant.id else { return }
            self.withdrawGit()
        }.store(in: &gitWatchers)
    }

    /// Awaited immediately before a catalog/search/Git document disclosure.
    func verifiedGitStatus(for peer: DeviceLinkPeer) async -> SyncGitStatus? {
        guard let grant = gitGrant, grant.device == peer.id, grant.generation == peer.generation,
              grant.access == peer.access, transport.isAuthorized(peer), await revalidateGitGrant(grant) else { return nil }
        return gitStatusStillDisclosed(grant.snapshot, to: peer)
    }

    /// Keep the async-preflight result bound to the *same* current grant and
    /// authentication while a request is building a synchronous projection.
    func gitStatusStillDisclosed(_ snapshot: SyncGitStatus, to peer: DeviceLinkPeer) -> SyncGitStatus? {
        guard let grant = gitGrant, grant.snapshot == snapshot, grant.device == peer.id,
              grant.generation == peer.generation, grant.access == peer.access, transport.isAuthorized(peer) else { return nil }
        guard gitStillScoped(grant, at: Date()) else { withdrawGit(); return nil }
        return snapshot
    }

    func handle(_ bytes: Data, from peer: DeviceLinkPeer, in model: ChatViewModel,
                authorized: @MainActor () -> Bool) async throws -> Data {
        let request = try SyncCodec.request(bytes)
        let context = SyncContext(model: model, host: self, peer: peer,
                                  supportsLiveCodingShares: request.liveCodingShares == true,
                                  supportsLiveCodingDiagnostics: request.liveCodingDiagnostics == true,
                                  supportsGuidedCodingProgress: request.liveGuidedCodingProgress == true,
                                  supportsCodingEvidenceV2: request.codingEvidenceV2 == true,
                                  supportsSourceExcerpts: request.liveSourceExcerpts == true)
        func check() throws {
            try Task.checkCancellation()
            guard authorized(), peer.hostGrantValid, peer.expires > Date() else { throw DeviceLinkError.denied }
            guard !model.resetting else { throw SyncProblem.busy }
        }
        func readContext(includeGit: Bool) async throws -> SyncContext {
            var scoped = context
            if includeGit, request.liveCodingShares == true, request.liveGitStatus == true {
                scoped.gitSnapshot = await verifiedGitStatus(for: peer)
                try check() // recheck authenticated peer/root after async local observation
            }
            return scoped
        }
        var response = SyncResponse(id: request.id)
        var enteredMutationLedger = false
        do {
            try check()
            try ledger.prepare()
            guard request.version == SyncRequest.current else { throw SyncProblem.incompatible }
            switch request.operation {
            case .catalog:
                let read = try await readContext(includeGit: true)
                let full = try read.catalog()
                if let cursor = request.cursor {
                    guard request.since == full.revision, let start = Int(cursor), start >= 0,
                          start < full.entries.count else { throw SyncProblem.stale }
                    (response.catalog, response.next) = read.page(full, start: start)
                } else if request.since == full.revision { response.unchanged = true }
                else { (response.catalog, response.next) = read.page(full, start: 0) }
            case .document:
                guard let ref = request.ref else { throw SyncProblem.invalid }
                let read = try await readContext(includeGit: ref.area == .code && ref.id.hasPrefix("git:") && gitGrant?.snapshot.ref == ref)
                let doc = try await read.document(ref, cursor: request.cursor)
                if request.cursor != nil, request.since != doc.revision { throw SyncProblem.stale }
                if request.cursor == nil, request.since == doc.revision { response.unchanged = true }
                else { response.document = doc }
            case .search:
                guard let query = request.query, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw SyncProblem.invalid
                }
                if peer.isCodingMonitor {
                    // Do not search private conversations at all, even if a
                    // legacy phone requests the general workspace query.
                    let read = try await readContext(includeGit: true)
                    let visible = try read.catalog().entries.filter {
                        $0.title.localizedStandardContains(query) || $0.subtitle.localizedStandardContains(query)
                    }
                    response.matches = Array(visible.prefix(80))
                } else {
                    let chats = await model.searchConversations(query, limit: 80)
                    try check()
                    let results = chats.map { match -> SyncEntry in
                        var entry = context.chatEntry(match.session)
                        if let excerpt = match.excerpt { entry.subtitle = excerpt }
                        return entry
                    }
                    let read = try await readContext(includeGit: true)
                    let extra = try read.catalog().entries.filter {
                        $0.ref.area != .chats && ($0.title.localizedStandardContains(query) || $0.subtitle.localizedStandardContains(query))
                    }
                    response.matches = results + extra.prefix(80)
                }
            case .receipt:
                guard !peer.isCodingMonitor else { throw SyncProblem.denied }
                guard let id = request.receipt else { throw SyncProblem.invalid }
                response.receipt = try ledger.receipt(id, device: peer.id)
            case .perform:
                guard !peer.isCodingMonitor, peer.access == .control, let command = request.command else { throw SyncProblem.denied }
                guard !model.branchingChat else { throw SyncProblem.busy }
                try context.validate(command)
                enteredMutationLedger = true
                response.receipt = try await ledger.perform(command, device: peer.id) {
                    try check()
                    if let target = command.target {
                        let current = try await context.document(target)
                        try check()
                        guard current.revision == command.revision else { throw SyncProblem.stale }
                        guard current.actions.contains(command.action) else { throw SyncProblem.denied }
                    } else {
                        guard command.action.creates, try context.catalog().actions.contains(command.action) else {
                            throw SyncProblem.denied
                        }
                    }
                    if command.action == .openOnMac {
                        self.destination = command.target
                        return command.target
                    }
                    return try await context.apply(command, authorized: authorized)
                }
            }
            try check()
        } catch let problem as SyncProblem {
            if request.operation == .perform {
                // A generic error after entering the ledger (including a
                // post-action reset/busy gate) must not authorize replay.
                // Even pre-ledger errors need a current authoritative absence
                // proof: the same ID may already have a historical receipt.
                if !enteredMutationLedger && (peer.isCodingMonitor || peer.access != .control || request.command == nil) {
                    // Uniform authorization denial; a restricted device
                    // must not learn whether any guessed operation ID exists.
                    response = SyncResponse(id: request.id, problem: .denied)
                } else if !enteredMutationLedger, let command = request.command,
                   SyncVerifiedNonDispatch.eligible(problem), ledger.canProveNeverRecorded(command) {
                    response = SyncResponse(id: request.id, problem: problem,
                        notDispatched: request.outboxProofV2 == true ? command.id : nil)
                } else {
                    response = SyncResponse(id: request.id, problem: .uncertain)
                }
            } else { response = SyncResponse(id: request.id, problem: problem) }
        }
        guard authorized() else { throw DeviceLinkError.denied }
        let result = try SyncCodec.encode(response)
        guard result.count <= SyncCodec.maxReply else {
            return try SyncCodec.encode(SyncResponse(id: request.id, problem: request.operation == .perform ? .uncertain : .large))
        }
        return result
    }
}

/// A host creates this facade from the authenticated peer on each request.
/// The wire format cannot provide a role, a folder path or an executable.
@MainActor
struct SyncContext {
    let model: ChatViewModel
    let host: WorkspaceHost
    let peer: DeviceLinkPeer
    var supportsLiveCodingShares = false
    var supportsLiveCodingDiagnostics = false
    var supportsGuidedCodingProgress = false
    var supportsCodingEvidenceV2 = false
    var supportsSourceExcerpts = false
    var gitSnapshot: SyncGitStatus? = nil
    var writable: Bool { peer.hostGrantValid && !peer.isCodingMonitor && peer.access == .control && !model.branchingChat }
    var ready: Bool { model.canPickModel && model.canUseEndpoint && !model.selectedModel.isEmpty }

    func page(_ full: SyncCatalog, start: Int) -> (SyncCatalog, String?) {
        var page = full
        let end = min(start + 250, full.entries.count)
        page.entries = Array(full.entries[start..<end])
        return (page, end == full.entries.count ? nil : String(end))
    }

    func validate(_ command: SyncCommand) throws {
        guard command.action.creates == (command.target == nil),
              (command.target?.id.utf8.count ?? 0) <= 256, command.revision.utf8.count <= 128,
              command.title.count <= 160, command.title.utf8.count <= 1024,
              !command.title.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              (command.option?.utf8.count ?? 0) <= 1024, (command.projectID?.utf8.count ?? 0) <= 64,
              (command.modelID?.utf8.count ?? 0) <= 1024, !command.text.utf8.contains(0) else { throw SyncProblem.invalid }
        guard command.text.utf8.count <= command.action.textByteLimit else { throw SyncProblem.large }
        if command.action == .send || command.action == .newSchedule {
            guard !command.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw SyncProblem.invalid }
        }
        if [.newProject, .rename, .newSchedule, .newArtifact].contains(command.action) {
            guard !command.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw SyncProblem.invalid }
        }
    }

    func checkModel(_ id: String?) throws -> String {
        let resolved = id ?? model.selectedModel
        guard !resolved.isEmpty, model.models.contains(where: { $0.name == resolved }) else { throw SyncProblem.invalid }
        return resolved
    }

    func checkProject(_ key: String?) throws -> UUID? {
        guard let key, !key.isEmpty else { return nil }
        guard let project = model.projects.folders.first(where: { $0.id.uuidString == key }) else { throw SyncProblem.missing }
        return project.id
    }
}

#endif
