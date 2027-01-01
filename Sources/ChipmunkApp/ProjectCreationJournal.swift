import Foundation
import CryptoKit
import Darwin

/// Metadata-only local recovery for an owner-approved exclusive creation.
/// It never stores source bytes or grants deletion/replay authority. A crash
/// between publication and terminal receipt is explicitly interrupted.
struct ProjectCreationRecord: Codable, Identifiable, Equatable {
    enum State: String, Codable {
        case preparing, interrupted, created, notCreated, needsInspection, acknowledged
        var unresolved: Bool { [.preparing, .interrupted, .needsInspection].contains(self) }
    }
    enum Inspection: String, Equatable {
        case exactCreatedVersion = "Current file matches the exact recorded publication"
        case matchingContentsOnly = "Contents match the intended bytes, but the exact publication version is unconfirmed"
        case changed = "Current file differs from the recorded or intended version"
        case unavailable = "Current path is absent or cannot be safely read"
    }
    struct InspectionReceipt: Equatable {
        let status: Inspection
        let currentVersion: ProjectSubagentSourceReceipt?
    }
    let id: UUID
    let rootIdentity: Data
    let path: String
    let intendedDigest: Data
    let intendedBytes: Int
    let created: Date
    var updated: Date
    var state: State
    var written: ProjectSubagentSourceReceipt?

    init(plan: ProjectNewFilePlan, now: Date = Date()) {
        id = plan.id; rootIdentity = plan.root.identity; path = plan.path
        intendedDigest = Self.contentDigest(plan.text); intendedBytes = plan.text.utf8.count
        created = now; updated = now; state = .preparing; written = nil
    }

    static func contentDigest(_ text: String) -> Data { Data(SHA256.hash(data: Data(text.utf8))) }
    var valid: Bool {
        let dates = Date.distantPast...Date.distantFuture
        return rootIdentity.count == SHA256.byteCount && ProjectFolderScope.permitted(path) &&
            intendedDigest.count == SHA256.byteCount && (0...ProjectFolderScope.maxBytes).contains(intendedBytes) &&
            dates.contains(created) && dates.contains(updated) && updated >= created &&
            (written.map { $0.valid && $0.path.utf8.elementsEqual(path.utf8) } ?? true) &&
            (state != .created || written != nil) && (state != .notCreated || written == nil)
    }

    func matchesIntended(_ file: ProjectFile) -> Bool {
        file.id.utf8.elementsEqual(path.utf8) && file.byteCount == intendedBytes && Self.contentDigest(file.text) == intendedDigest
    }

    func inspect(in root: ProjectFolderScope) throws -> Inspection { try inspectReceipt(in: root).status }

    func inspectReceipt(in root: ProjectFolderScope) throws -> InspectionReceipt {
        guard root.identity == rootIdentity else { throw ProjectProblem("Open the exact original project to inspect this creation receipt.") }
        guard let file = try? root.read(path) else { return .init(status: .unavailable, currentVersion: nil) }
        let version = ProjectSubagentSourceReceipt(file)
        if let written, written == version, matchesIntended(file) { return .init(status: .exactCreatedVersion, currentVersion: version) }
        if matchesIntended(file) { return .init(status: .matchingContentsOnly, currentVersion: version) }
        return .init(status: .changed, currentVersion: version)
    }
}

@MainActor
final class ProjectCreationJournal {
    private struct Archive: Codable { var version = 1; let records: [ProjectCreationRecord] }
    static let capacity = 32
    private let storage: WorkspaceArchive
    private let readOnly: Bool
    private var writer: FileHandle?
    private var stamp: WorkspaceArchiveStamp?
    private(set) var records: [ProjectCreationRecord] = []
    private(set) var issue: String?

    init(directory: URL?, readOnly: Bool = false) {
        storage = WorkspaceArchive(directory: directory, filename: "creation-recovery.json", limit: 512 * 1024)
        self.readOnly = readOnly
        do {
            if !readOnly { writer = try storage.acquireWriter() }
            let before = try readStamp()
            let value = try readOnly ? storage.loadReadOnly(Archive.self) : storage.load(Archive.self)
            guard before == (try readStamp()) else { throw CocoaError(.fileReadCorruptFile) }
            stamp = before
            if let value {
                guard value.version == 1, value.records.count <= Self.capacity,
                      Set(value.records.map(\.id)).count == value.records.count,
                      value.records.allSatisfy(\.valid) else { throw CocoaError(.fileReadCorruptFile) }
                records = value.records
            }
            if readOnly { issue = "Creation history is read-only while writable project activity is unavailable."; return }
            var recovered = records
            for i in recovered.indices where recovered[i].state == .preparing {
                recovered[i].state = .interrupted; recovered[i].updated = max(recovered[i].updated, Date())
            }
            if recovered != records { try persist(recovered) }
        } catch { issue = "Creation recovery history is unavailable. New project writes are paused until recovery can be inspected." }
    }

    deinit { WorkspaceArchiveStamp.releaseWriter(writer) }
    private func readStamp() throws -> WorkspaceArchiveStamp {
        try WorkspaceArchiveStamp.read(directory: storage.directory, filename: storage.filename, limit: storage.limit)
    }

    /// Cross-journal prior-write gate: stale creation evidence may not
    /// authorize a fresh ordinary edit or batch even when no record is
    /// presently marked unresolved in the cached list.
    func validateCurrent() throws {
        do {
            guard issue == nil, storage.directory == nil || writer != nil, let stamp, stamp == (try readStamp()) else {
                throw CocoaError(.fileReadCorruptFile)
            }
        } catch {
            issue = issue ?? "Creation recovery history changed outside this writer. Reopen before new project writes."
            throw ProjectProblem(issue!)
        }
    }

    private func persist(_ next: [ProjectCreationRecord]) throws {
        guard issue == nil, storage.directory == nil || writer != nil,
              next.count <= Self.capacity, Set(next.map(\.id)).count == next.count, next.allSatisfy(\.valid) else {
            throw ProjectProblem(issue ?? "Creation recovery history is outside its safe storage limits.")
        }
        do {
            guard let stamp, stamp == (try readStamp()) else { throw CocoaError(.fileReadCorruptFile) }
            let committed = try storage.saveStamped(Archive(records: next), expected: stamp)
            guard committed == (try readStamp()) else { throw CocoaError(.fileReadCorruptFile) }
            self.stamp = committed; records = next
        } catch {
            issue = "Creation history could not be saved safely. Inspect current files and reopen before another write."
            throw ProjectProblem(issue!)
        }
    }

    func begin(_ plan: ProjectNewFilePlan) throws {
        guard !records.contains(where: { $0.id == plan.id }),
              !records.contains(where: { $0.rootIdentity == plan.root.identity && $0.state.unresolved }) else {
            throw ProjectProblem("Inspect unresolved creation recovery before another project write.")
        }
        var next = records
        while next.count >= Self.capacity {
            guard let i = next.lastIndex(where: { !$0.state.unresolved }) else { throw ProjectProblem("Creation history has no safe resolved record to retire.") }
            next.remove(at: i)
        }
        next.insert(.init(plan: plan), at: 0)
        try persist(next)
    }

    func checkpointWritten(_ id: UUID, root: ProjectFolderScope, file: ProjectFile) throws {
        var next = records
        guard let i = next.firstIndex(where: { $0.id == id && $0.rootIdentity == root.identity && $0.state == .preparing }),
              next[i].written == nil, next[i].matchesIntended(file), try root.read(file.id).sameVersion(as: file) else {
            throw ProjectProblem("The exact created file version could not be recorded.")
        }
        next[i].written = .init(file); next[i].updated = max(next[i].updated, Date()); try persist(next)
    }

    func finish(_ id: UUID, root: ProjectFolderScope, outcome: ProjectNewFilePlan.Outcome) throws {
        var next = records
        guard let i = next.firstIndex(where: { $0.id == id && $0.rootIdentity == root.identity && $0.state == .preparing }) else {
            throw ProjectProblem("The creation recovery transaction is missing or already terminal.")
        }
        switch outcome {
        case .created(let file):
            guard next[i].written == ProjectSubagentSourceReceipt(file), next[i].matchesIntended(file),
                  try root.read(file.id).sameVersion(as: file) else { throw ProjectProblem("Creation success lacks exact current publication evidence.") }
            next[i].state = .created
        case .notCreated:
            guard next[i].written == nil else { throw ProjectProblem("A recorded publication cannot be marked not created.") }
            next[i].state = .notCreated
        case .needsInspection: next[i].state = .needsInspection
        }
        next[i].updated = max(next[i].updated, Date()); try persist(next)
    }

    func acknowledge(_ id: UUID, root: ProjectFolderScope, inspected: ProjectCreationRecord.InspectionReceipt) throws {
        var next = records
        guard let i = next.firstIndex(where: { $0.id == id && $0.rootIdentity == root.identity && $0.state.unresolved }),
              try next[i].inspectReceipt(in: root) == inspected else {
            throw ProjectProblem("This creation receipt or its inspected current path changed; review it again.")
        }
        // Explicit owner review only. Never remove or modify the path.
        next[i].state = .acknowledged; next[i].updated = max(next[i].updated, Date()); try persist(next)
    }

    func reset() throws {
        guard !readOnly else { throw ProjectProblem("Reopen the owning project activity before clearing creation history.") }
        if storage.directory != nil && writer == nil { writer = try storage.acquireWriter() }
        let expected = try readStamp()
        try storage.remove(expected: expected)
        let empty: WorkspaceArchiveStamp = storage.directory == nil ? .memory : .missing
        guard empty == (try readStamp()) else { throw ProjectProblem("Creation receipt archive changed during explicit reset.") }
        stamp = empty; records = []; issue = nil
    }
}
