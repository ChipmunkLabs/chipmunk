import Combine
import Darwin
import Foundation

/// App-owned one-shot durable permission to begin a fixed provider mutation.
/// Adapter preflight may only read until this gate succeeds.
typealias PluginMutationGate = @MainActor @Sendable () throws -> Void

/// Compiled provider action identity only. No recipient, account, subject,
/// body, query, target URL, remote ID, token or provider response is retained.
enum PluginProviderWriteAction: String, Codable, Equatable, CaseIterable, Sendable {
    case githubIssue, gmailDraft, githubComment, gmailSend, slackPost, linearIssue, sentryComment

    init(_ kind: PluginWriteKind) {
        switch kind {
        case .githubComment: self = .githubComment
        case .gmailSend: self = .gmailSend
        case .slackPost: self = .slackPost
        case .linearIssue: self = .linearIssue
        case .sentryComment: self = .sentryComment
        }
    }

    var plugin: WorkspacePlugin {
        switch self {
        case .githubIssue, .githubComment: return .github
        case .gmailDraft, .gmailSend: return .gmail
        case .slackPost: return .slack
        case .linearIssue: return .linear
        case .sentryComment: return .sentry
        }
    }

    var title: String {
        switch self {
        case .githubIssue: return "Create GitHub issue"
        case .gmailDraft: return "Create Gmail draft"
        case .githubComment: return "Post GitHub issue/PR comment"
        case .gmailSend: return "Send email"
        case .slackPost: return "Post Slack channel message"
        case .linearIssue: return "Create Linear issue"
        case .sentryComment: return "Add Sentry issue comment"
        }
    }

    /// Bump for a changed write contract, destination or permission scope.
    var writeContractRevision: Int {
        3
    }
}

enum PluginProviderWriteState: String, Codable, Equatable, Sendable {
    case approved, dispatching, verified, notSent, uncertain
    var terminal: Bool { self != .approved && self != .dispatching }
    var label: String {
        switch self {
        case .approved: return "Approved, not dispatched"
        case .dispatching: return "Dispatch began"
        case .verified: return "Provider receipt verified"
        case .notSent: return "Not dispatched"
        case .uncertain: return "Outcome uncertain — check provider"
        }
    }
}

struct PluginProviderWriteRecord: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let project: UUID
    let action: PluginProviderWriteAction
    let pluginManifestRevision: Int
    let writeContractRevision: Int
    let approvedAt: Date
    var dispatchAt: Date?
    var finishedAt: Date?
    var state: PluginProviderWriteState

    init(id: UUID, project: UUID, action: PluginProviderWriteAction, at date: Date = Date()) {
        self.id = id; self.project = project; self.action = action
        pluginManifestRevision = action.plugin.manifestRevision
        writeContractRevision = action.writeContractRevision
        approvedAt = date; state = .approved
    }

    var valid: Bool {
        (1...1024).contains(pluginManifestRevision) && (1...1024).contains(writeContractRevision)
        && approvedAt.timeIntervalSinceReferenceDate.isFinite
        && (dispatchAt.map { $0.timeIntervalSinceReferenceDate.isFinite && $0 >= approvedAt } ?? true)
        && (finishedAt.map { $0.timeIntervalSinceReferenceDate.isFinite && $0 >= (dispatchAt ?? approvedAt) } ?? true)
        && state.terminal == (finishedAt != nil)
        && (state == .approved || state == .notSent ? dispatchAt == nil : dispatchAt != nil)
    }

    mutating func begin(at date: Date = Date()) {
        dispatchAt = max(date, approvedAt); state = .dispatching
    }

    mutating func finish(_ result: PluginProviderWriteState, at date: Date = Date()) {
        finishedAt = max(date, dispatchAt ?? approvedAt); state = result
    }
}

/// One shared durable provider-write lease across every compiled external
/// write. A claim must be on disk before dispatch; the writer stays held
/// during the provider call and verification. Recovery never sends or retries.
@MainActor
final class PluginProviderWriteJournal: ObservableObject {
    enum Issue: LocalizedError, Equatable {
        case busy, unavailable, duplicate, stale
        var errorDescription: String? {
            switch self {
            case .busy: return "Another reviewed provider write is still in progress."
            case .unavailable: return "Provider write receipt storage is unavailable; no further writes will be sent. Reload receipts or check local storage."
            case .duplicate: return "This provider write approval was already recorded. Do not resend it."
            case .stale: return "The provider write receipt changed. Review a fresh action."
            }
        }
    }
    private struct Archive: Codable, Equatable {
        var version = 1
        let records: [PluginProviderWriteRecord]
    }

    private static let maxRecords = 200
    private let file: WorkspaceArchive
    private let beforeSave: @MainActor ([PluginProviderWriteRecord]) throws -> Void
    private let beforeSync: @MainActor ([PluginProviderWriteRecord]) throws -> Void
    @Published private(set) var records: [PluginProviderWriteRecord] = []
    @Published private(set) var issue: String?
    @Published private(set) var activeID: UUID?
    private var writer: FileHandle?

    init(directory: URL? = nil, beforeSave: @escaping @MainActor ([PluginProviderWriteRecord]) throws -> Void = { _ in },
         beforeSync: @escaping @MainActor ([PluginProviderWriteRecord]) throws -> Void = { _ in }) {
        file = .init(directory: directory, filename: "provider-write-audit.json", limit: 512 * 1024)
        self.beforeSave = beforeSave
        self.beforeSync = beforeSync
        reload()
    }

    var busy: Bool { activeID != nil }
    var available: Bool { issue == nil && !busy }
    var blockedMessage: String? {
        if let issue { return issue }
        return busy ? Issue.busy.localizedDescription : nil
    }

    func entries(project: UUID) -> [PluginProviderWriteRecord] { records.filter { $0.project == project } }

    private func read() throws -> [PluginProviderWriteRecord] {
        guard file.directory != nil else { return records }
        guard let archive = try file.load(Archive.self) else { return [] }
        guard archive.version == 1, archive.records.count <= Self.maxRecords,
              Set(archive.records.map(\.id)).count == archive.records.count,
              archive.records.allSatisfy(\.valid),
              archive.records.filter({ !$0.state.terminal }).count <= 1
        else { throw Issue.unavailable }
        return archive.records
    }

    private func save(_ next: [PluginProviderWriteRecord], compareCurrent: Bool = true) throws {
        if compareCurrent, file.directory != nil, try read() != records { throw Issue.stale }
        try beforeSave(next)
        try file.save(Archive(records: next))
        try beforeSync(next)
        try syncDirectory()
        // Do not expose a gate or terminal state merely because a rename
        // and directory sync succeeded. The exact target rows must still
        // be present at the reviewed archive path.
        if file.directory != nil, try read() != next { throw Issue.stale }
        records = next
    }

    /// WorkspaceArchive syncs the temporary file before atomic rename.
    /// Also flush the containing directory before allowing dispatch, so
    /// the durable claim is not merely an in-memory/rename acknowledgement.
    private func syncDirectory() throws {
        guard let directory = file.directory else { return }
        let fd = Darwin.open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw Issue.unavailable }
        defer { _ = Darwin.close(fd) }
        guard Darwin.fsync(fd) == 0 else { throw Issue.unavailable }
    }

    /// Called only while a durable writer is held (or an isolated in-memory
    /// registry has no file). An abandoned approval is not sent; an abandoned
    /// dispatched request is uncertain, never automatically retried.
    private func recoverLocked() throws {
        let latest = try read()
        records = latest
        guard latest.contains(where: { !$0.state.terminal }) else { return }
        let recovered = latest.map { row -> PluginProviderWriteRecord in
            var entry = row
            if entry.state == .approved { entry.finish(.notSent) }
            else if entry.state == .dispatching { entry.finish(.uncertain) }
            return entry
        }
        try save(recovered)
    }

    /// Harmless explicit reload may recover a crashed process's metadata.
    /// If another live app holds the writer, leave its pending entry intact.
    func reload() {
        guard !busy else { return }
        do {
            records = try read()
            if records.contains(where: { !$0.state.terminal }) {
                let lease = try file.acquireWriter()
                defer { WorkspaceArchiveStamp.releaseWriter(lease) }
                try recoverLocked()
            }
            issue = nil
        } catch {
            issue = Issue.unavailable.localizedDescription
        }
    }

    func claim(id: UUID, project: UUID, action: PluginProviderWriteAction) throws {
        guard !busy else { throw Issue.busy }
        guard issue == nil else { throw Issue.unavailable }
        var lease: FileHandle?
        do {
            lease = try file.acquireWriter()
            try recoverLocked()
            guard !records.contains(where: { $0.id == id }) else { throw Issue.duplicate }
            guard records.allSatisfy({ $0.state.terminal }) else { throw Issue.unavailable }
            let row = PluginProviderWriteRecord(id: id, project: project, action: action)
            try save([row] + Array(records.prefix(Self.maxRecords - 1)))
            writer = lease; activeID = id
        } catch {
            WorkspaceArchiveStamp.releaseWriter(lease)
            if let error = error as? Issue, error == .duplicate { throw error }
            issue = Issue.unavailable.localizedDescription
            throw Issue.unavailable
        }
    }

    /// The caller must not invoke a provider if this exact durable transition
    /// fails. The writer remains held until finish/abandon.
    func beginDispatch(_ id: UUID) -> Bool {
        guard activeID == id, issue == nil, let index = records.firstIndex(where: { $0.id == id && $0.state == .approved }) else { return false }
        var next = records
        next[index].begin()
        do { try save(next); return true }
        catch { issue = Issue.unavailable.localizedDescription; return false }
    }

    /// Verified success is reported only when the terminal receipt is
    /// durably persisted. If saving fails, release the writer and preserve
    /// the pending bytes; relaunch recovers conservatively as uncertain.
    @discardableResult
    func finish(_ id: UUID, state: PluginProviderWriteState) -> Bool {
        guard activeID == id else { return false }
        defer { WorkspaceArchiveStamp.releaseWriter(writer); writer = nil; activeID = nil }
        guard let index = records.firstIndex(where: { $0.id == id }),
              (records[index].state == .approved && state == .notSent) ||
              (records[index].state == .dispatching && (state == .verified || state == .uncertain))
        else { issue = Issue.unavailable.localizedDescription; return false }
        var next = records
        next[index].finish(state)
        do { try save(next); issue = nil; return true }
        catch { issue = Issue.unavailable.localizedDescription; return false }
    }

    private func selectedExportRows(project: UUID, selected: Set<UUID>) throws -> [PluginProviderWriteRecord] {
        guard !busy, issue == nil, !selected.isEmpty,
              try read() == records else { throw PluginProviderReceiptExportProblem.stale }
        let available = entries(project: project).filter { $0.state.terminal }
        guard selected.isSubset(of: Set(available.map(\.id))) else { throw PluginProviderReceiptExportProblem.stale }
        return available.filter { selected.contains($0.id) }
    }

    /// Snapshot selected terminal metadata with the same durable writer lock
    /// used by provider claims, then release. No network or receipt mutation.
    func reviewExport(project: UUID, selected: Set<UUID>) throws -> PluginProviderReceiptExportReview {
        guard !busy, issue == nil else { throw PluginProviderReceiptExportProblem.stale }
        let lease = try file.acquireWriter()
        defer { WorkspaceArchiveStamp.releaseWriter(lease) }
        let source = try selectedExportRows(project: project, selected: selected)
        return .init(project: project, selected: selected, source: source, export: try .init(records: source))
    }

    /// Revalidate the current scope and exact selected source under the writer
    /// through private file publication. No old review can export a replaced,
    /// cleared or otherwise changed journal row; no provider request is sent.
    func publishExport(_ review: PluginProviderReceiptExportReview, project: UUID,
                       destination: PluginProviderReceiptExportDestination) throws {
        guard !busy, issue == nil, review.project == project, review.expires > Date() else { throw PluginProviderReceiptExportProblem.stale }
        let lease = try file.acquireWriter()
        defer { WorkspaceArchiveStamp.releaseWriter(lease) }
        let source = try selectedExportRows(project: project, selected: review.selected)
        guard source == review.source, try PluginProviderReceiptExport(records: source) == review.export else { throw PluginProviderReceiptExportProblem.stale }
        try destination.requireOutside(file.directory)
        try destination.publish(review.export.bytes, beforePublish: {
            let latest = try selectedExportRows(project: project, selected: review.selected)
            guard latest == review.source, try PluginProviderReceiptExport(records: latest) == review.export else { throw PluginProviderReceiptExportProblem.stale }
            try destination.requireOutside(file.directory)
        })
    }

    /// A project receipt clear never touches another project's metadata.
    func clear(project: UUID) throws {
        guard !busy else { throw Issue.busy }
        guard issue == nil else { throw Issue.unavailable }
        do {
            let lease = try file.acquireWriter()
            defer { WorkspaceArchiveStamp.releaseWriter(lease) }
            try recoverLocked()
            try save(records.filter { $0.project != project })
        } catch { issue = Issue.unavailable.localizedDescription; throw Issue.unavailable }
    }

    /// Explicit full workspace reset only; no pending provider write is
    /// allowed to lose its recovery evidence while the app still owns it.
    func reset() throws {
        guard !busy else { throw Issue.busy }
        do {
            let lease = try file.acquireWriter()
            defer { WorkspaceArchiveStamp.releaseWriter(lease) }
            try file.remove()
            try syncDirectory()
            records = []; issue = nil
        } catch { issue = Issue.unavailable.localizedDescription; throw Issue.unavailable }
    }
}
