import Combine
import Darwin
import Foundation

/// Durable local Calendar/Reminders creation metadata only. No item/calendar
/// identifier, account, event/reminder title, scheduled date or note is stored.
struct LocalAgendaWriteRecord: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let scope: CustomMCPScope
    let kind: LocalAgendaKind
    let contractRevision: Int
    let approvedAt: Date
    var dispatchAt: Date?
    var finishedAt: Date?
    var state: PluginProviderWriteState

    init(id: UUID, scope: CustomMCPScope, kind: LocalAgendaKind, at date: Date = Date()) {
        self.id = id; self.scope = scope; self.kind = kind; approvedAt = date; contractRevision = 1; state = .approved
    }
    var valid: Bool {
        contractRevision == 1 && approvedAt.timeIntervalSinceReferenceDate.isFinite
            && (dispatchAt.map { $0.timeIntervalSinceReferenceDate.isFinite && $0 >= approvedAt } ?? true)
            && (finishedAt.map { $0.timeIntervalSinceReferenceDate.isFinite && $0 >= (dispatchAt ?? approvedAt) } ?? true)
            && state.terminal == (finishedAt != nil)
            && (state == .approved || state == .notSent ? dispatchAt == nil : dispatchAt != nil)
    }
    mutating func begin(at date: Date = Date()) { dispatchAt = max(date, approvedAt); state = .dispatching }
    mutating func finish(_ result: PluginProviderWriteState, at date: Date = Date()) {
        finishedAt = max(date, dispatchAt ?? approvedAt); state = result
    }
}

/// Shared by every native agenda sheet in the same persistent library. An
/// abandoned write is recovered from metadata, never by calling EventKit.
@MainActor
final class LocalAgendaWriteJournal: ObservableObject {
    enum Issue: LocalizedError, Equatable { case busy, unavailable, stale, duplicate
        var errorDescription: String? {
            switch self {
            case .busy: return "Another Calendar or Reminders creation is still in progress."
            case .unavailable: return "Agenda receipt storage is unavailable; no new items can be created until it is reloaded."
            case .stale: return "The agenda receipt changed; review the new item again."
            case .duplicate: return "This agenda creation approval was already recorded. It cannot be replayed."
            }
        }
    }
    private struct Archive: Codable { var version = 1; let records: [LocalAgendaWriteRecord] }
    private static let limit = 100
    private let file: WorkspaceArchive
    private let beforeSave: @MainActor ([LocalAgendaWriteRecord]) throws -> Void
    private let beforeSync: @MainActor ([LocalAgendaWriteRecord]) throws -> Void
    @Published private(set) var records: [LocalAgendaWriteRecord] = []
    @Published private(set) var issue: String?
    @Published private(set) var activeID: UUID?
    private var writer: FileHandle?
    var busy: Bool { activeID != nil }
    var available: Bool { !busy && issue == nil }

    init(directory: URL? = nil, beforeSave: @escaping @MainActor ([LocalAgendaWriteRecord]) throws -> Void = { _ in },
         beforeSync: @escaping @MainActor ([LocalAgendaWriteRecord]) throws -> Void = { _ in }) {
        file = .init(directory: directory, filename: "local-agenda-write-audit.json", limit: 256 * 1024)
        self.beforeSave = beforeSave; self.beforeSync = beforeSync
        reload()
    }

    func entries(scope: CustomMCPScope) -> [LocalAgendaWriteRecord] { records.filter { $0.scope == scope } }
    func dispatched(_ id: UUID) -> Bool { activeID == id && records.contains(where: { $0.id == id && $0.state == .dispatching }) }

    private func read() throws -> [LocalAgendaWriteRecord] {
        guard file.directory != nil else { return records }
        guard let archive = try file.load(Archive.self) else { return [] }
        guard archive.version == 1, archive.records.count <= Self.limit,
              archive.records.allSatisfy(\.valid), Set(archive.records.map(\.id)).count == archive.records.count,
              archive.records.filter({ !$0.state.terminal }).count <= 1 else { throw Issue.unavailable }
        return archive.records
    }
    private func syncDirectory() throws {
        guard let directory = file.directory else { return }
        let fd = Darwin.open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw Issue.unavailable }
        defer { _ = Darwin.close(fd) }
        guard Darwin.fsync(fd) == 0 else { throw Issue.unavailable }
    }
    private func save(_ next: [LocalAgendaWriteRecord]) throws {
        guard next.count <= Self.limit, next.allSatisfy(\.valid), Set(next.map(\.id)).count == next.count,
              next.filter({ !$0.state.terminal }).count <= 1, try read() == records else { throw Issue.stale }
        try beforeSave(next); try file.save(Archive(records: next)); try beforeSync(next); try syncDirectory()
        if file.directory != nil, try read() != next { throw Issue.stale }
        records = next
    }
    private func recoverLocked() throws {
        records = try read()
        guard records.contains(where: { !$0.state.terminal }) else { return }
        let resolved = records.map { row -> LocalAgendaWriteRecord in
            var row = row
            if row.state == .approved { row.finish(.notSent) }
            else if row.state == .dispatching { row.finish(.uncertain) }
            return row
        }
        try save(resolved)
    }
    func reload() {
        guard !busy else { return }
        do {
            records = try read()
            if records.contains(where: { !$0.state.terminal }) {
                let lease = try file.acquireWriter(); defer { WorkspaceArchiveStamp.releaseWriter(lease) }
                try recoverLocked()
            }
            issue = nil
        } catch { issue = Issue.unavailable.localizedDescription }
    }
    func claim(_ plan: LocalAgendaCreatePlan) throws {
        guard !busy else { throw Issue.busy }
        guard issue == nil else { throw Issue.unavailable }
        var lease: FileHandle?
        do {
            lease = try file.acquireWriter(); try recoverLocked()
            guard !records.contains(where: { $0.id == plan.id }) else { throw Issue.duplicate }
            let row = LocalAgendaWriteRecord(id: plan.id, scope: plan.scope, kind: plan.destination.kind)
            try save([row] + Array(records.prefix(Self.limit - 1)))
            writer = lease; activeID = plan.id
        } catch {
            WorkspaceArchiveStamp.releaseWriter(lease)
            if let problem = error as? Issue, problem == .duplicate { throw problem }
            issue = Issue.unavailable.localizedDescription; throw Issue.unavailable
        }
    }
    func begin(_ id: UUID) -> Bool {
        guard activeID == id, issue == nil, let index = records.firstIndex(where: { $0.id == id && $0.state == .approved }) else { return false }
        var next = records; next[index].begin()
        do { try save(next); return true } catch { issue = Issue.unavailable.localizedDescription; return false }
    }
    @discardableResult
    func finish(_ id: UUID, state: PluginProviderWriteState) -> Bool {
        guard activeID == id else { return false }
        defer { WorkspaceArchiveStamp.releaseWriter(writer); writer = nil; activeID = nil }
        guard let index = records.firstIndex(where: { $0.id == id }),
              (records[index].state == .approved && state == .notSent) ||
              (records[index].state == .dispatching && (state == .verified || state == .uncertain)) else {
            issue = Issue.unavailable.localizedDescription; return false
        }
        var next = records; next[index].finish(state)
        do { try save(next); issue = nil; return true } catch { issue = Issue.unavailable.localizedDescription; return false }
    }
    func clear(scope: CustomMCPScope) throws {
        guard !busy, issue == nil else { throw Issue.unavailable }
        do {
            let lease = try file.acquireWriter(); defer { WorkspaceArchiveStamp.releaseWriter(lease) }
            try recoverLocked(); try save(records.filter { $0.scope != scope })
        } catch { issue = Issue.unavailable.localizedDescription; throw Issue.unavailable }
    }

    func reset() throws {
        guard !busy else { throw Issue.busy }
        do {
            let lease = try file.acquireWriter(); defer { WorkspaceArchiveStamp.releaseWriter(lease) }
            try file.remove(); try syncDirectory(); records = []; issue = nil
        } catch { issue = Issue.unavailable.localizedDescription; throw Issue.unavailable }
    }
}
