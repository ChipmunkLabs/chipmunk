import CryptoKit
import Foundation

/// Local app-private index-only recovery metadata. It never persists source
/// contents, an absolute project path, a consent/approval ID or an executable
/// command. The selected raw index snapshots include Git path/object metadata
/// and must remain private to this workspace.
struct ProjectGitIndexRecoveryRecord: Codable, Equatable, Identifiable, Sendable {
    enum Phase: String, Codable, Sendable { case restorePending, restored, undoPending, undone }
    struct StoredBlob: Codable, Equatable, Sendable {
        let oid: String
        let mode: String
        init(_ blob: ProjectGitChanges.Blob) { oid = blob.oid; mode = blob.mode }
        var blob: ProjectGitChanges.Blob { ProjectGitChanges.Blob(oid: oid, mode: mode) }
        func valid(format: String) -> Bool {
            ProjectGitHistory.validOID(oid) && oid.utf8.count == (format == "sha256" ? 64 : 40) &&
                ["100644", "100755"].contains(mode)
        }
    }
    struct Selection: Codable, Equatable, Sendable {
        let path: String
        let head: StoredBlob?
        let staged: StoredBlob?
        var restore: ProjectGitIndexV2.Restore { .init(path: path, indexed: staged?.blob, head: head?.blob) }
    }

    let id: UUID
    let projectIdentity: Data
    let metadataDevice: Int64
    let metadataInode: UInt64
    let objectFormat: String
    let head: String?
    let headData: Data
    let selections: [Selection]
    let created: Date
    let beforeDigest: Data
    let afterDigest: Data
    var previous: Data
    var replacement: Data
    var phase: Phase

    init(projectIdentity: Data, metadataDevice: Int64, metadataInode: UInt64, objectFormat: String,
         head: String?, headData: Data, selections: [Selection], previous: Data, replacement: Data) {
        id = UUID(); created = Date(); phase = .restorePending
        self.projectIdentity = projectIdentity; self.metadataDevice = metadataDevice; self.metadataInode = metadataInode
        self.objectFormat = objectFormat; self.head = head; self.headData = headData; self.selections = selections
        self.previous = previous; self.replacement = replacement
        beforeDigest = Data(SHA256.hash(data: previous)); afterDigest = Data(SHA256.hash(data: replacement))
    }
    var rawBytes: Int { previous.count + replacement.count }

    /// Ensure even a tampered journal cannot substitute an arbitrary full
    /// index. The exact previous strict index, transformed only by the saved
    /// selected path records, must reproduce the stored replacement bytes.
    func validate() throws {
        let length = objectFormat == "sha256" ? 64 : 40
        guard projectIdentity.count == 32, metadataInode > 0, ["sha1", "sha256"].contains(objectFormat),
              head.map({ ProjectGitHistory.validOID($0) && $0.utf8.count == length }) ?? true,
              (1...4096).contains(headData.count), beforeDigest.count == 32, afterDigest.count == 32,
              beforeDigest != afterDigest, (Date.distantPast...Date.distantFuture).contains(created),
              (1...ProjectGitChanges.maxBundleRows).contains(selections.count),
              Set(selections.map(\.path)).count == selections.count,
              Set(selections.map { $0.path.lowercased() }).count == selections.count,
              selections.allSatisfy({ value in
                  ProjectFolderScope.permitted(value.path) && !value.path.contains(where: \.isNewline) &&
                  value.head != value.staged && (value.head?.valid(format: objectFormat) ?? true) &&
                  (value.staged?.valid(format: objectFormat) ?? true) && (head != nil || value.head == nil)
              }) else { throw Self.invalid }
        if phase == .undone {
            // Keep a bounded consumed receipt with digests, not its raw bytes.
            guard previous.isEmpty, replacement.isEmpty else { throw Self.invalid }
            return
        }
        guard (1...ProjectGitChanges.maxIndexBytes).contains(previous.count),
              (1...ProjectGitChanges.maxIndexBytes).contains(replacement.count),
              beforeDigest == Data(SHA256.hash(data: previous)), afterDigest == Data(SHA256.hash(data: replacement)),
              previous != replacement,
              try ProjectGitIndexV2(previous, format: objectFormat).restored(selections.map(\.restore)) == replacement else {
            throw Self.invalid
        }
    }
    private static var invalid: ProjectProblem { ProjectProblem("The private saved index recovery record is invalid or unsupported. No index was changed.") }
}

struct ProjectGitIndexRecoveryStore {
    static let filename = "git-index-recovery.json"
    static let maxRecords = 3
    static let maxRawBytes = 32 * 1024 * 1024
    static let maxArchiveBytes = 48 * 1024 * 1024
    let archive: WorkspaceArchive
    var persistent: Bool { archive.directory != nil }

    fileprivate struct Document: Codable, Equatable {
        var version = 1
        var records: [ProjectGitIndexRecoveryRecord] = []
        func validate() throws {
            guard version == 1, records.count <= ProjectGitIndexRecoveryStore.maxRecords,
                  Set(records.map(\.id)).count == records.count, Set(records.map(\.projectIdentity)).count == records.count,
                  records.reduce(0, { $0 + $1.rawBytes }) <= ProjectGitIndexRecoveryStore.maxRawBytes else {
                throw ProjectProblem("The private index recovery journal exceeded its supported limits or is invalid.")
            }
            for record in records { try record.validate() }
        }
    }

    init(directory: URL?) {
        archive = WorkspaceArchive(directory: directory, filename: Self.filename, limit: Self.maxArchiveBytes)
    }

    /// Writer lease stays held across the async Git exchange. The pending
    /// intent must be durably stored and exactly read back before the caller
    /// can execute an already-approved mutation.
    final class Transaction {
        private let store: ProjectGitIndexRecoveryStore
        private let writer: FileHandle?
        private var document: Document
        private var stamp: WorkspaceArchiveStamp
        let recordID: UUID
        private var finished = false

        fileprivate init(store: ProjectGitIndexRecoveryStore, writer: FileHandle?, document: Document,
                         stamp: WorkspaceArchiveStamp, recordID: UUID) {
            self.store = store; self.writer = writer; self.document = document; self.stamp = stamp; self.recordID = recordID
        }
        deinit { WorkspaceArchiveStamp.releaseWriter(writer) }

        func complete(undo: Bool) throws {
            guard !finished, let index = document.records.firstIndex(where: { $0.id == recordID }),
                  document.records[index].phase == (undo ? .undoPending : .restorePending) else {
                throw ProjectProblem("The saved recovery transaction is no longer the exact pending record.")
            }
            var updated = document
            updated.records[index].phase = undo ? .undone : .restored
            if undo {
                updated.records[index].previous = Data()
                updated.records[index].replacement = Data()
            }
            stamp = try store.persist(updated, expected: stamp)
            document = updated; finished = true
        }
    }

    func record(for identity: Data) throws -> ProjectGitIndexRecoveryRecord? {
        guard persistent else { return nil }
        let writer = try archive.acquireWriter()
        defer { WorkspaceArchiveStamp.releaseWriter(writer) }
        let (document, _) = try loadLocked()
        return document.records.first { $0.projectIdentity == identity }
    }

    /// One active record per project. The owner may discard old recovery
    /// metadata explicitly; a new operation never silently erases it.
    func beginRestore(_ record: ProjectGitIndexRecoveryRecord) throws -> Transaction {
        try requirePersistent()
        try record.validate()
        guard record.phase == .restorePending else { throw ProjectProblem("Only a new pending index restore can be saved.") }
        let writer = try archive.acquireWriter()
        var retained = false
        defer { if !retained { WorkspaceArchiveStamp.releaseWriter(writer) } }
        var (document, stamp) = try loadLocked()
        if let prior = document.records.first(where: { $0.projectIdentity == record.projectIdentity }) {
            guard prior.phase == .undone else {
                throw ProjectProblem("A saved index recovery record already exists for this project. Inspect, undo or explicitly discard it before another reviewed restore.")
            }
            document.records.removeAll { $0.id == prior.id }
        }
        if document.records.count >= Self.maxRecords {
            // Only consumed tombstones without raw bytes may be evicted.
            document.records.removeAll { $0.phase == .undone }
        }
        document.records.append(record)
        guard document.records.count <= Self.maxRecords,
              document.records.reduce(0, { $0 + $1.rawBytes }) <= Self.maxRawBytes else {
            throw ProjectProblem("Saved index recovery is full. Discard an existing recovery record from its project before approving a new restore.")
        }
        stamp = try persist(document, expected: stamp)
        retained = true
        return Transaction(store: self, writer: writer, document: document, stamp: stamp, recordID: record.id)
    }

    func beginUndo(_ record: ProjectGitIndexRecoveryRecord) throws -> Transaction {
        try requirePersistent()
        let writer = try archive.acquireWriter()
        var retained = false
        defer { if !retained { WorkspaceArchiveStamp.releaseWriter(writer) } }
        var (document, stamp) = try loadLocked()
        guard let index = document.records.firstIndex(where: { $0.id == record.id }),
              document.records[index] == record, record.phase == .restored || record.phase == .restorePending else {
            throw ProjectProblem("The exact saved undo record changed or is already consumed. Prepare a fresh review.")
        }
        // Persist this tombstone BEFORE the undo mutation. If the app stops
        // or metadata cannot be finalized, this approval cannot be replayed.
        document.records[index].phase = .undoPending
        stamp = try persist(document, expected: stamp)
        retained = true
        return Transaction(store: self, writer: writer, document: document, stamp: stamp, recordID: record.id)
    }

    func discard(_ record: ProjectGitIndexRecoveryRecord) throws {
        try requirePersistent()
        let writer = try archive.acquireWriter()
        defer { WorkspaceArchiveStamp.releaseWriter(writer) }
        var (document, stamp) = try loadLocked()
        guard document.records.contains(where: { $0 == record }) else {
            throw ProjectProblem("The saved recovery record changed. Refresh before discarding.")
        }
        document.records.removeAll { $0.id == record.id }
        _ = try persist(document, expected: stamp)
    }

    func reset() throws {
        guard persistent else { return }
        let writer = try archive.acquireWriter()
        defer { WorkspaceArchiveStamp.releaseWriter(writer) }
        try archive.remove()
    }

    private func requirePersistent() throws {
        guard persistent else {
            throw ProjectProblem("A persistent workspace is required for reviewed index mutations and durable recovery. Read-only Git inspection is still available.")
        }
    }

    private func readStamp() throws -> WorkspaceArchiveStamp {
        try WorkspaceArchiveStamp.read(directory: archive.directory, filename: archive.filename, limit: archive.limit)
    }

    private func loadLocked() throws -> (Document, WorkspaceArchiveStamp) {
        do {
            let before = try readStamp()
            let document = try archive.load(Document.self) ?? Document()
            try document.validate()
            guard try readStamp() == before else { throw ProjectProblem("Saved index recovery changed while reading.") }
            return (document, before)
        } catch let problem as ProjectProblem { throw problem }
        catch { throw ProjectProblem("The private saved index recovery journal could not be safely read. No Git action was taken.") }
    }

    private func persist(_ document: Document, expected: WorkspaceArchiveStamp) throws -> WorkspaceArchiveStamp {
        try document.validate()
        guard try readStamp() == expected else { throw ProjectProblem("The private index recovery journal changed. Prepare a fresh review.") }
        do {
            // The descriptor-safe archive transaction synchronizes the exact
            // containing directory before returning its committed receipt.
            let after = try archive.saveStamped(document, expected: expected)
            guard case .digest = after, try archive.load(Document.self) == document, try readStamp() == after else {
                throw ProjectProblem("The saved index recovery intent could not be verified after writing.")
            }
            return after
        } catch let problem as ProjectProblem { throw problem }
        catch { throw ProjectProblem("The private index recovery journal could not be safely written and verified.") }
    }
}
