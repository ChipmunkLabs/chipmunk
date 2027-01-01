import CryptoKit
import Foundation

/// Opaque operation IDs, timestamps, request fingerprints and acknowledgements
/// only; never part of library exports. The same process-local claim and
/// descriptor-backed exclusive writer span intent -> actual action -> receipt.
/// Another process must reload the exact durable archive before any action,
/// cannot recover a live writer as interrupted, and never replays an intent.
@MainActor
final class SyncLedger {
    private struct Row: Codable, Equatable {
        let id: UUID
        let device: UUID
        let fingerprint: Data
        let recorded: Date
        var response: SyncReceipt?
    }
    private struct Archive: Codable {
        var version = 1
        var library = UUID()
        var rows: [Row] = []
    }
    private let file: WorkspaceArchive
    private var archive = Archive()
    private var archiveStamp: WorkspaceArchiveStamp?
    private(set) var unavailable = false
    private(set) var writing = false
    private var prepared = false
    private let countLimit: Int
    var libraryID: String { archive.library.uuidString }

    init(directory: URL?, countLimit: Int = 4096) {
        file = WorkspaceArchive(directory: directory, filename: "device-operations.json", limit: 4 * 1024 * 1024)
        self.countLimit = countLimit
        do {
            let opening = try readStamp()
            // A fresh app launch must not create a device ledger/lock solely
            // to observe that none exists. First explicit prepare/action
            // acquires the exclusive writer and rechecks any concurrent file.
            if opening == .missing { archiveStamp = opening; return }
            let writer = try claimWriter()
            defer { WorkspaceArchiveStamp.releaseWriter(writer) }
            try refreshUnderWriter(create: false)
        } catch let problem as SyncProblem where problem == .busy {
            // A different process may be performing a real operation now.
            // It is not corruption, and no recovery or write is attempted.
        } catch { unavailable = true }
    }

    private func claimWriter() throws -> FileHandle? {
        do { return try file.acquireWriter() }
        catch let issue as CocoaError where issue.code == .fileLocking { throw SyncProblem.busy }
        catch { throw SyncProblem.unsaved }
    }

    private func readStamp() throws -> WorkspaceArchiveStamp {
        try WorkspaceArchiveStamp.read(directory: file.directory, filename: file.filename, limit: file.limit)
    }

    private func validate(_ value: Archive) throws {
        guard value.version == 1, value.rows.count <= countLimit,
              Set(value.rows.map(\.id)).count == value.rows.count,
              value.rows.allSatisfy({ $0.fingerprint.count == 32 && ($0.response == nil || $0.response?.id == $0.id) })
        else { throw SyncProblem.unsaved }
    }

    /// A legitimate second writer may add rows or retire old completed
    /// rows; it cannot erase/alter a retained operation or change libraries
    /// underneath this instance. A restored older archive must fail closed.
    private func preservesKnownRows(_ next: Archive, now: Date) -> Bool {
        guard !prepared || next.library == archive.library else { return false }
        guard prepared else { return true }
        let indexed = Dictionary(uniqueKeysWithValues: next.rows.map { ($0.id, $0) })
        for prior in archive.rows {
            if let current = indexed[prior.id] {
                guard prior.id == current.id, prior.device == current.device, prior.fingerprint == current.fingerprint,
                      prior.recorded == current.recorded,
                      prior.response == nil || prior.response == current.response else { return false }
            } else if now.timeIntervalSince(prior.recorded) <= 7 * 86400 { return false }
        }
        return true
    }

    /// Requires the exclusive writer. Compare before/after bounded load;
    /// every save also checks expected exact bytes+file identity inside the
    /// descriptor transaction and confirms the returned committed stamp.
    private func refreshUnderWriter(create: Bool, now: Date = Date()) throws {
        guard !unavailable else { throw SyncProblem.unsaved }
        do {
            let before = try readStamp()
            if before == .memory {
                archiveStamp = .memory; prepared = true; return
            }
            if prepared, before == archiveStamp { return }
            let loaded = try file.load(Archive.self)
            guard before == (try readStamp()) else { throw SyncProblem.unsaved }
            guard var current = loaded else {
                guard before == .missing, !prepared else { throw SyncProblem.unsaved }
                archiveStamp = before
                if create { try persist(archive, expected: before) }
                return
            }
            try validate(current)
            guard preservesKnownRows(current, now: now) else { throw SyncProblem.unsaved }
            var interrupted = false
            // No competing live writer can own these entries under this
            // lease. A prior process ended after intent, never replay it.
            for index in current.rows.indices where current.rows[index].response == nil {
                current.rows[index].response = SyncReceipt(id: current.rows[index].id, problem: .interrupted)
                interrupted = true
            }
            if interrupted { try persist(current, expected: before) }
            else { archive = current; archiveStamp = before; prepared = true }
        } catch {
            unavailable = true
            throw SyncProblem.unsaved
        }
    }

    private func persist(_ next: Archive, expected: WorkspaceArchiveStamp) throws {
        try validate(next)
        let committed = try file.saveStamped(next, expected: expected)
        guard committed == (try readStamp()) else { throw SyncProblem.unsaved }
        archive = next; archiveStamp = committed; prepared = true
    }

    func prepare() throws {
        guard !unavailable else { throw SyncProblem.unsaved }
        if prepared || writing { return }
        let writer = try claimWriter()
        defer { WorkspaceArchiveStamp.releaseWriter(writer) }
        try refreshUnderWriter(create: true)
    }

    func reset() throws {
        guard !writing else { throw SyncProblem.busy }
        let writer = try claimWriter()
        defer { WorkspaceArchiveStamp.releaseWriter(writer) }
        let before = try readStamp()
        try file.remove(expected: before)
        let after = try readStamp()
        guard after == .missing || after == .memory else { throw SyncProblem.unsaved }
        archive = Archive(); archiveStamp = after
        prepared = false; unavailable = false
    }

    /// A fresh ID is absent from a current exact prepared archive, with no
    /// competing active writer, and its age excludes the retirement window.
    /// This proves no mutation entered the ledger for the rejected request;
    /// an unavailable or stale archive cannot certify non-dispatch.
    func canProveNeverRecorded(_ command: SyncCommand, now: Date = Date()) -> Bool {
        guard !writing, !unavailable, (-120...600).contains(now.timeIntervalSince(command.created)) else { return false }
        do {
            let writer = try claimWriter()
            defer { WorkspaceArchiveStamp.releaseWriter(writer) }
            try refreshUnderWriter(create: false, now: now)
            guard prepared, archiveStamp == (try readStamp()) else { return false }
            return !archive.rows.contains { $0.id == command.id }
        } catch { return false }
    }

    private func observedReceipt(_ id: UUID, device: UUID) throws -> SyncReceipt {
        guard let record = archive.rows.first(where: { $0.id == id && $0.device == device }) else { throw SyncProblem.uncertain }
        guard let response = record.response else { throw SyncProblem.busy }
        return response
    }

    func receipt(_ id: UUID, device: UUID) throws -> SyncReceipt {
        guard !unavailable else { throw SyncProblem.unsaved }
        if writing {
            guard archiveStamp == (try? readStamp()) else { unavailable = true; throw SyncProblem.unsaved }
            return try observedReceipt(id, device: device)
        }
        let writer = try claimWriter()
        defer { WorkspaceArchiveStamp.releaseWriter(writer) }
        try refreshUnderWriter(create: false)
        return try observedReceipt(id, device: device)
    }

    func perform(_ command: SyncCommand, device: UUID, now: Date = Date(),
                 action: @MainActor () async throws -> SyncRef?) async throws -> SyncReceipt {
        guard !unavailable else { throw SyncProblem.unsaved }
        guard !writing else { throw SyncProblem.busy }
        let writer = try claimWriter()
        defer { WorkspaceArchiveStamp.releaseWriter(writer) }
        try refreshUnderWriter(create: true, now: now)
        let fingerprint = Data(SHA256.hash(data: try SyncCodec.encode(command)))
        if let prior = archive.rows.first(where: { $0.id == command.id }) {
            guard prior.device == device, fingerprint == prior.fingerprint else { throw SyncProblem.invalid }
            return try observedReceipt(command.id, device: device)
        }
        let age = now.timeIntervalSince(command.created)
        guard (-120...600).contains(age) else { throw SyncProblem.expired }
        guard let before = archiveStamp else { throw SyncProblem.unsaved }
        var next = archive
        // Retain longer than the acceptance window. Never evict a live ID
        // solely to admit another request.
        next.rows.removeAll { now.timeIntervalSince($0.recorded) > 7 * 86400 }
        guard next.rows.count < countLimit else { throw SyncProblem.busy }
        next.rows.append(Row(id: command.id, device: device, fingerprint: fingerprint, recorded: now))
        do { try persist(next, expected: before) }
        catch { unavailable = true; throw SyncProblem.unsaved }
        guard let intentStamp = archiveStamp else { unavailable = true; throw SyncProblem.uncertain }
        writing = true
        defer { writing = false }
        let response: SyncReceipt
        do {
            try Task.checkCancellation()
            response = SyncReceipt(id: command.id, target: try await action())
        } catch let error as SyncProblem { response = SyncReceipt(id: command.id, problem: error) }
        catch { response = SyncReceipt(id: command.id, problem: .uncertain) }
        next.rows[next.rows.count - 1].response = response
        do { try persist(next, expected: intentStamp) }
        catch {
            // Durable intent may outlive this process. No second mutation
            // is allowed while terminal receipt storage is uncertain.
            unavailable = true; throw SyncProblem.uncertain
        }
        return response
    }
}
