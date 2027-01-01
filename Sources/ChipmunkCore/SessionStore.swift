import Foundation
import CryptoKit
import Darwin

/// A non-executable binding to the exact saved transcript immediately before
/// an assistant attempt. Retries bind the original user and the existing
/// failed/interrupted attempts, not a new parent prompt.
public struct StreamingDraftAnchor: Codable, Equatable, Sendable {
    public let sessionID: String
    public let parentUserID: UUID
    public let expectedNextEvent: Int
    public let transcriptDigest: String

    public init?(session: Session, parentUserID: UUID) {
        guard session.messages.last(where: { $0.role == .user })?.id == parentUserID,
              let parent = session.messages.lastIndex(where: { $0.id == parentUserID }),
              session.messages[parent].role == .user, session.messages[parent].state == .complete,
              session.nextEvent > 0, session.nextEvent < Int.max - 1,
              session.messages.allSatisfy({ $0.position < session.nextEvent }),
              Set(session.messages.map(\.id)).count == session.messages.count,
              session.messages.dropFirst(parent + 1).allSatisfy({ $0.role == .assistant && $0.state != .complete }),
              let digest = Self.digest(session.messages) else { return nil }
        self.sessionID = session.id
        self.parentUserID = parentUserID
        self.expectedNextEvent = session.nextEvent
        self.transcriptDigest = digest
    }

    public func matches(_ session: Session) -> Bool {
        Self(session: session, parentUserID: parentUserID) == self
    }

    /// The final reply might have been saved before journal deletion, and
    /// the user might already have continued. Verify the old exact prefix
    /// instead of treating any message with a coincidental ID as a receipt.
    fileprivate func matchesSavedPrefix(_ session: Session) -> Bool {
        guard session.nextEvent > expectedNextEvent else { return false }
        var prefix = session
        prefix.messages = session.messages.filter { $0.position < expectedNextEvent }
        prefix.nextEvent = expectedNextEvent
        return matches(prefix)
    }

    private static func digest(_ messages: [ChatMessage]) -> String? {
        // Date precision is intentionally excluded (the storage codec rounds
        // to milliseconds). Everything about identity, text, review, role,
        // order and state is encoded, including exact Unicode bytes.
        let stable = messages.map { message in
            var value = message
            value.at = .distantPast
            return value
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(stable) else { return nil }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

/// Aggregate local recovery outcomes, never private transcript or paths.
public struct StreamingDraftRecoveryReport: Sendable, Equatable {
    public var recovered = 0
    public var quarantined = 0
    public var pending = 0
    public init() {}
}

public enum SessionStoreError: Error, LocalizedError {
    case invalidID
    case notFound(String)
    case corrupt(String)
    case unsupportedSchema(String, Int)
    case backupFailed(String)
    case restoreFailed(String)
    case permissionFailed(String, String)
    case writeOutcomeUncertain(String)
    case conflict(String)

    public var errorDescription: String? {
        switch self {
        case .invalidID: return "invalid session id"
        case .notFound(let id): return "session not found: \(id)"
        case .corrupt(let id): return "session file is unreadable: \(id)"
        case .unsupportedSchema(let id, let version):
            return "session \(id) uses schema version \(version), newer than supported"
        case .backupFailed(let reason):
            return "session backup failed: \(reason)"
        case .restoreFailed(let reason):
            return "session restore failed: \(reason)"
        case .permissionFailed(let path, let reason):
            return "could not set owner-only permissions on \(path): \(reason)"
        case .writeOutcomeUncertain(let reason):
            return "session write outcome is uncertain; final on-disk state may not match the returned error: \(reason)"
        case .conflict(let id): return "session changed while saving: \(id)"
        }
    }
}

/// What a restore placed in the fresh session directory. Every regular
/// `*.json` entry with a valid session filename is copied byte-for-byte:
/// readable entries load normally, while corrupt, identity-mismatched, and
/// newer-schema entries are preserved on disk and reported here rather than
/// rejected or dropped. Invalidly named JSON files are preserved instead in
/// a separate quarantine directory so they never enter the active sessions.
public struct SessionRestoreReport: Sendable, Equatable {
    /// Entries decodable by this build (legacy schemas migrate on first load).
    public var readableIDs: [String]
    /// Unreadable entries preserved unchanged for manual recovery/inspection.
    public var corruptIDs: [String]
    /// Entries whose readable top-level ID does not match the filename,
    /// preserved unchanged but rejected by normal session access.
    public var identityMismatchIDs: [String]
    /// Newer-schema entries preserved unchanged, keyed by ID to schema version.
    public var unsupportedSchema: [String: Int]
    /// Invalidly named JSON files preserved byte-for-byte outside the active
    /// session directory, listed by original filename.
    public var quarantinedFilenames: [String]
    /// Sibling directory containing `quarantinedFilenames`, or `nil` when
    /// there were no invalidly named entries.
    public var quarantineDirectory: URL?

    public init(
        readableIDs: [String] = [],
        corruptIDs: [String] = [],
        identityMismatchIDs: [String] = [],
        unsupportedSchema: [String: Int] = [:],
        quarantinedFilenames: [String] = [],
        quarantineDirectory: URL? = nil
    ) {
        self.readableIDs = readableIDs
        self.corruptIDs = corruptIDs
        self.identityMismatchIDs = identityMismatchIDs
        self.unsupportedSchema = unsupportedSchema
        self.quarantinedFilenames = quarantinedFilenames
        self.quarantineDirectory = quarantineDirectory
    }
}

/// Durable session store: one JSON file per session, mirroring the
/// Stage-0 prototype (Legacy/prototype/src/store.js). Writes go to a temp file and are
/// then atomically replaced into place, so a crash mid-write never
/// leaves a torn session — and a crash during the swap cannot lose
/// the previous version either.
///
/// The shape (monotonic event positions, schema version, per-message
/// state) is chosen so a later move to SQLite with migrations is
/// mechanical, not a rewrite.
public actor SessionStore {
    /// Newest session schema this build can read. Files from a newer
    /// schema are refused (and never rewritten) rather than silently
    /// misread. Older schemas are migrated on load and rewritten through
    /// the same atomic write path.
    public static let supportedSchemaVersion = 1

    private let directory: URL
    private var sessionDirectoryLifetime: SessionRecordDirectory.Lifetime?
    private let encoder: JSONEncoder
    private let replaceItem: @Sendable (URL, URL) throws -> Void
    private let directoryLister: (@Sendable (URL) throws -> [String])?
    private let permissionSetter: (@Sendable (String, Int) throws -> Void)?
    private let recordCheckpoint: (@Sendable (SessionRecordTransaction.Phase) throws -> Void)?

    public init(directory: URL) {
        self.init(directory: directory, replaceItem: Self.defaultReplace, directoryLister: nil,
                  permissionSetter: nil, recordCheckpoint: nil, testing: false)
    }

    private static let defaultReplace: @Sendable (URL, URL) throws -> Void = { destination, replacement in
        _ = try FileManager.default.replaceItemAt(destination, withItemAt: replacement)
    }

    /// Test-only path permission/listing seams and explicit normal record
    /// transaction checkpoints. Production normal CRUD uses descriptors.
    init(directory: URL,
         replaceItem: @escaping @Sendable (URL, URL) throws -> Void = { destination, replacement in
             _ = try FileManager.default.replaceItemAt(destination, withItemAt: replacement)
         },
         directoryLister: (@Sendable (URL) throws -> [String])? = nil,
         recordCheckpoint: (@Sendable (SessionRecordTransaction.Phase) throws -> Void)? = nil,
         permissionSetter: @escaping @Sendable (String, Int) throws -> Void) {
        self.init(directory: directory, replaceItem: replaceItem, directoryLister: directoryLister,
                  permissionSetter: permissionSetter, recordCheckpoint: recordCheckpoint, testing: true)
    }

    private init(directory: URL,
                 replaceItem: @escaping @Sendable (URL, URL) throws -> Void,
                 directoryLister: (@Sendable (URL) throws -> [String])?,
                 permissionSetter: (@Sendable (String, Int) throws -> Void)?,
                 recordCheckpoint: (@Sendable (SessionRecordTransaction.Phase) throws -> Void)?, testing: Bool) {
        self.directory = directory
        self.replaceItem = replaceItem
        self.directoryLister = testing ? directoryLister : nil
        self.permissionSetter = testing ? permissionSetter : nil
        self.recordCheckpoint = testing ? recordCheckpoint : nil
        let enc = JSONEncoder()
        // Preserve sub-second ordering for rapid session updates and restarts.
        enc.dateEncodingStrategy = .custom { date, encoder in
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            var container = encoder.singleValueContainer()
            try container.encode(formatter.string(from: date))
        }
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        self.encoder = enc
    }

    /// ~/Library/Application Support/Chipmunk/sessions
    public static var defaultDirectory: URL {
        let support = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask
        ).first ?? URL(fileURLWithPath: NSHomeDirectory())
        return support.appendingPathComponent("Chipmunk/sessions", isDirectory: true)
    }

    // MARK: - CRUD

    public func listSessions() throws -> [SessionSummary] {
        let dir = try ensureDirectory()
        let files = try listNames(dir)
        var summaries: [SessionSummary] = []
        for file in files.sorted() where file.hasSuffix(".json") {
            let session: Session
            do {
                session = try load(id: String(file.dropLast(5)))
            } catch let error as SessionStoreError {
                switch error {
                case .corrupt, .unsupportedSchema, .notFound, .invalidID:
                    continue
                default:
                    throw error
                }
            }
            summaries.append(SessionSummary(
                id: session.id,
                title: session.title,
                model: session.model,
                messageCount: session.messages.count,
                updatedAt: session.updatedAt,
                firstPromptPreview: session.messages.first(where: { $0.role == .user })?
                    .content.prefix(96).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            ))
        }
        summaries.sort {
            if $0.updatedAt != $1.updatedAt { return $0.updatedAt > $1.updatedAt }
            return $0.id < $1.id
        }
        return summaries
    }

    public func load(id: String) throws -> Session {
        try loadRecord(id: id).session
    }

    private func loadRecord(id: String) throws -> (session: Session, directory: SessionRecordIdentity, fingerprint: SessionRecordFingerprint) {
        let url = try path(for: id)
        let dir = try ensureDirectory()
        let name = url.lastPathComponent
        let reviewed: (decoded: SessionFileCodec.Decoded, fingerprint: SessionRecordFingerprint)
        do {
            reviewed = try dir.withReader {
                let record: SessionRecordEntry
                do {
                    guard let found = try dir.read(name, limit: SessionRecordFilesystem.limit) else { throw SessionStoreError.notFound(id) }
                    record = found
                } catch let error as SessionStoreError { throw error }
                catch { throw SessionStoreError.permissionFailed(url.path, error.localizedDescription) }
                let prior = SessionRecordFingerprint(info: record.info, digest: Data(SHA256.hash(data: record.data)))
                let decoded: SessionFileCodec.Decoded
                do { decoded = try SessionFileCodec.decode(data: record.data, id: id) }
                catch let error as SessionStoreError { throw error }
                catch { throw SessionStoreError.corrupt(id) }
                if decoded.needsRewrite { return (decoded, prior) }
                do {
                    let hook = permissionSetter.map { callback in { try callback(url.path, 0o600) } }
                    return (decoded, try dir.tighten(name, expected: prior, testing: hook))
                } catch { throw SessionStoreError.permissionFailed(url.path, error.localizedDescription) }
            }
        } catch SessionRecordFailure.readerBusy { throw SessionStoreError.conflict(id) }
        catch SessionRecordFailure.changed { throw SessionStoreError.conflict(id) }
        if reviewed.decoded.needsRewrite {
            // The shared reader is no longer held. Migration is a distinct
            // exclusive write bound to the exact old record decoded above.
            let committed = try write(reviewed.decoded.session, updateTimestamp: false, expected: (dir.identity, reviewed.fingerprint))
            do {
                let observed = try dir.withReader { try dir.fingerprint(name, limit: SessionRecordFilesystem.limit) }
                guard observed == committed else { throw SessionRecordFailure.changed }
            } catch { throw SessionStoreError.writeOutcomeUncertain("The legacy session migration published a verified record, but the active record changed before it could be returned. Reopen the workspace and inspect the session.") }
            return (reviewed.decoded.session, dir.identity, committed)
        }
        return (reviewed.decoded.session, dir.identity, reviewed.fingerprint)
    }

    public func create(title: String = "New session", model: String? = nil) throws -> Session {
        try createRecord(title: title, model: model, lease: nil)
    }

    // Explicitly async so concrete callers cannot accidentally select the
    // SessionStoring default extension and lose the actor-local lease.
    public func create(
        title: String, model: String?, lease: SessionWriteLease?
    ) async throws -> Session {
        try createRecord(title: title, model: model, lease: lease)
    }
    private func createRecord(title: String, model: String?, lease: SessionWriteLease?) throws -> Session {
        try ensureWritable(lease)
        let session = Session(title: title, model: model)
        // Re-check immediately before touching disk: Stop on the main actor
        // can invalidate the lease while this actor method is running.
        try ensureWritable(lease)
        try write(session, updateTimestamp: false, requireNew: true, lease: lease)
        return session
    }

    /// Create a branch from an unchanged saved source, with fresh identities
    /// and a collision-safe destination. No original file is ever rewritten.
    public func createBranch(id: String, source: Session, through messageID: UUID,
                             mode: ChatBranchMode, title: String) async throws -> Session {
        try Task.checkCancellation()
        _ = try path(for: id)
        let dir = try ensureDirectory()
        guard try dir.named("\(id).json") == nil else { throw SessionStoreError.conflict(id) }
        let observed = try loadRecord(id: source.id)
        guard observed.directory == dir.identity, matches(observed.session, snapshot: source) else { throw SessionStoreError.conflict(source.id) }
        let branch = try ChatBranch.make(id: id, source: observed.session, through: messageID, mode: mode, title: title)
        try Task.checkCancellation()
        try write(branch, updateTimestamp: false, requireNew: true,
                  source: (observed.directory, source.id + ".json", observed.fingerprint))
        return branch
    }

    public func save(_ session: Session) throws {
        var updated = session
        updated.updatedAt = Date()
        try write(updated, updateTimestamp: false)
    }

    /// Unlike a sidebar listing, a portable snapshot must fail loudly on
    /// unreadable records instead of presenting a partial backup as complete.
    public func portableSnapshot() throws -> [Session] {
        let dir = try ensureDirectory()
        var result = [Session]()
        var total = 0
        for name in try listNames(dir).sorted() where name.hasSuffix(".json") {
            try Task.checkCancellation()
            guard let info = try dir.entryInfo(name), info.size <= SessionRecordFilesystem.limit - total else {
                throw SessionStoreError.backupFailed("Check for links or over 128 MB of sessions.")
            }
            let loaded = try loadRecord(id: String(name.dropLast(5)))
            guard loaded.directory == dir.identity,
                  let after = try dir.fingerprint(name, limit: SessionRecordFilesystem.limit), after == loaded.fingerprint,
                  after.info.size <= SessionRecordFilesystem.limit - total else { throw SessionStoreError.backupFailed("The session inventory changed while creating the snapshot.") }
            total += Int(after.info.size)
            result.append(loaded.session)
        }
        return result
    }

    /// The caller owns a private, disposable staging directory. Never merge
    /// with existing sessions, even on a case-insensitive volume.
    public func importSnapshot(_ sessions: [Session]) throws {
        try ensureDirectory()
        guard try listNames(ensureDirectory()).isEmpty else { throw SessionStoreError.restoreFailed("Destination is occupied.") }
        for session in sessions {
            try Task.checkCancellation()
            let destination = try path(for: session.id)
            guard !FileManager.default.fileExists(atPath: destination.path),
                  Set(session.messages.map(\.id)).count == session.messages.count,
                  session.branchOrigin?.valid(for: session.id, messageCount: session.messages.count) != false,
                  session.nextEvent > 0, session.nextEvent < Int.max - 1,
                  session.messages.allSatisfy({ $0.position >= 0 && $0.position < session.nextEvent }) else {
                throw SessionStoreError.restoreFailed("Invalid or duplicate conversation data.")
            }
            try write(session, updateTimestamp: false, requireNew: true)
            _ = try load(id: session.id)
        }
    }

    // MARK: - Streaming draft journal

    /// Checkpoints remain outside normal session JSON. A new file suffix
    /// prevents older app versions from treating a v2 checkpoint as an
    /// unbound legacy reply. Ambiguous or legacy bytes are preserved but
    /// never attached to a conversation automatically.
    private struct StreamingDraftRecord: Codable {
        let sessionID: String
        let messageID: UUID
        let content: String
        let updatedAt: TimeInterval
        let anchor: StreamingDraftAnchor?
        let receipt: InferenceReceipt?
    }

    private var draftsDirectory: URL {
        directory.appendingPathComponent(".streaming-drafts", isDirectory: true)
    }

    private func streamingDraftURL(for id: UUID) -> URL {
        draftsDirectory.appendingPathComponent("\(id.uuidString).checkpoint")
    }

    private func streamingTemporaryURL(for id: UUID) -> URL {
        draftsDirectory.appendingPathComponent(".\(id.uuidString).tmp")
    }

    /// Reserved names are owned by this journal, including partially written
    /// bytes. Nothing with an unrelated name is read or removed.
    private static func ownedDraftID(_ name: String) -> UUID? {
        let url = URL(fileURLWithPath: name)
        var stem = url.deletingPathExtension().lastPathComponent
        switch url.pathExtension {
        case "json", "checkpoint", "streaming", "quarantined": break
        case "tmp":
            guard stem.hasPrefix(".") else { return nil }
            stem.removeFirst()
        default: return nil
        }
        guard let id = UUID(uuidString: stem), id.uuidString.caseInsensitiveCompare(stem) == .orderedSame else { return nil }
        return id
    }

    private func regularDraft(_ url: URL) -> Bool {
        guard let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { return false }
        return info.isRegularFile == true && info.isSymbolicLink != true
            && (try? StreamingDraftFileIO.fingerprint(url).linkCount) == 1
    }

    private func ensureDraftsDirectory() throws {
        try ensureDirectory()
        let fm = FileManager.default
        if !fm.fileExists(atPath: draftsDirectory.path) {
            try fm.createDirectory(at: draftsDirectory, withIntermediateDirectories: false,
                                   attributes: [.posixPermissions: 0o700])
        }
        let info = try draftsDirectory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard info.isDirectory == true, info.isSymbolicLink != true else { throw CocoaError(.fileReadNoPermission) }
        try setPermissions(0o700, at: draftsDirectory)
    }

    private struct LiveStreamingDraft {
        let anchor: StreamingDraftAnchor
        var cursor: StreamingDraftCursor
        var digest: Data
        var receipt: InferenceReceipt?
        var journalStamp: StreamingDraftFileIO.Fingerprint
        var sourceStamp: StreamingDraftFileIO.Fingerprint
    }
    private var liveStreamingDrafts: [UUID: LiveStreamingDraft] = [:]
    /// A startup recovery call on the same actor must not mistake its own
    /// current generation for an orphan. A new actor after a crash has no
    /// such process-local IDs and recovers normally.
    private var activeStreamingDraftIDs: Set<UUID> = []

    private func streamingV3URL(for id: UUID) -> URL {
        draftsDirectory.appendingPathComponent("\(id.uuidString).streaming")
    }

    private func reviewedSessionStamp(_ anchor: StreamingDraftAnchor, messageID: UUID,
                                      previous: StreamingDraftFileIO.Fingerprint? = nil) throws -> StreamingDraftFileIO.Fingerprint {
        let url = try path(for: anchor.sessionID)
        let fingerprint: StreamingDraftFileIO.Fingerprint
        do { fingerprint = try StreamingDraftFileIO.fingerprint(url) }
        catch let error as POSIXError where error.code == .ENOENT || error.code == .ELOOP {
            throw SessionStoreError.conflict(anchor.sessionID)
        }
        catch StreamingDraftFrames.Failure.unsafeFile { throw SessionStoreError.conflict(anchor.sessionID) }
        if previous == fingerprint { return fingerprint }
        // Validate exact semantics only when creating or observing an actual
        // change to a session file. Atomic replacement changes inode; in-place
        // edits change ctime even if size and mtime were restored.
        let bytes: Data, stable: StreamingDraftFileIO.Fingerprint
        do { (bytes, stable) = try StreamingDraftFileIO.read(url, maximumBytes: 128 * 1024 * 1024) }
        catch StreamingDraftFrames.Failure.staleCursor { throw SessionStoreError.conflict(anchor.sessionID) }
        catch StreamingDraftFrames.Failure.unsafeFile { throw SessionStoreError.conflict(anchor.sessionID) }
        catch let error as POSIXError where error.code == .ENOENT || error.code == .ELOOP { throw SessionStoreError.conflict(anchor.sessionID) }
        let current: Session
        do { current = try SessionFileCodec.decode(data: bytes, id: anchor.sessionID).session }
        catch { throw SessionStoreError.conflict(anchor.sessionID) }
        guard anchor.matches(current), !current.messages.contains(where: { $0.id == messageID }) else {
            throw SessionStoreError.conflict(anchor.sessionID)
        }
        return stable
    }

    private func journalDirectoryIsSafe() -> Bool {
        guard let info = try? draftsDirectory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return false }
        return info.isDirectory == true && info.isSymbolicLink != true
    }

    private func publishStreamingFrames(_ bytes: Data, id: UUID,
                                        replacing: StreamingDraftFileIO.Fingerprint? = nil) throws -> StreamingDraftFileIO.Fingerprint {
        let fm = FileManager.default, destination = streamingV3URL(for: id), temp = streamingTemporaryURL(for: id)
        guard journalDirectoryIsSafe(), bytes.count <= StreamingDraftFrames.maximumFileBytes else { throw StreamingDraftFrames.Failure.unsafeFile }
        try StreamingDraftFileIO.writeNew(temp, bytes: bytes)
        do {
            if let replacing {
                guard try StreamingDraftFileIO.fingerprint(destination) == replacing else { throw StreamingDraftFrames.Failure.staleCursor }
                try replaceItem(destination, temp)
            } else {
                guard !fm.fileExists(atPath: destination.path) else { throw StreamingDraftFrames.Failure.staleCursor }
                try fm.moveItem(at: temp, to: destination)
            }
            try StreamingDraftFileIO.tightenOwnerOnly(destination)
            return try StreamingDraftFileIO.fingerprint(destination)
        } catch {
            // A complete but unpublished temp is uncertain private content;
            // retain it for quarantine rather than unlink a racing replacement.
            throw error
        }
    }

    /// Atomically install an exact anchor/header, once per generation; the
    /// returned cursor is used for all subsequent delta-only frames.
    public func beginStreamingDraft(anchor: StreamingDraftAnchor, messageID: UUID,
                                    receipt: InferenceReceipt?) async throws -> StreamingDraftCursor {
        try ensureDraftsDirectory()
        guard !activeStreamingDraftIDs.contains(messageID), !FileManager.default.fileExists(atPath: streamingV3URL(for: messageID).path),
              !FileManager.default.fileExists(atPath: streamingDraftURL(for: messageID).path) else {
            throw SessionStoreError.conflict(anchor.sessionID)
        }
        let sourceStamp = try reviewedSessionStamp(anchor, messageID: messageID)
        let header = StreamingDraftFrames.Header(anchor: anchor, messageID: messageID, receipt: receipt)
        let frame = try StreamingDraftFrames.begin(header)
        activeStreamingDraftIDs.insert(messageID)
        let journalStamp = try publishStreamingFrames(frame.bytes, id: messageID)
        let state = LiveStreamingDraft(anchor: anchor, cursor: frame.cursor, digest: frame.digest,
                                       receipt: receipt, journalStamp: journalStamp, sourceStamp: sourceStamp)
        liveStreamingDrafts[messageID] = state
        return frame.cursor
    }

    /// The model streams a new UTF-8 delta, never the whole prior answer.
    /// The actor binds the caller's cursor, exact session fingerprint, and
    /// current journal inode/size. A successful cursor follows a synchronized
    /// physical append. No frame authorizes inference or replay.
    public func appendStreamingDraft(anchor: StreamingDraftAnchor, messageID: UUID,
                                     cursor: StreamingDraftCursor, delta: String,
                                     receipt: InferenceReceipt?) async throws -> StreamingDraftCursor {
        guard journalDirectoryIsSafe(), var state = liveStreamingDrafts[messageID], state.anchor == anchor,
              state.cursor == cursor, activeStreamingDraftIDs.contains(messageID) else {
            throw StreamingDraftFrames.Failure.staleCursor
        }
        state.sourceStamp = try reviewedSessionStamp(anchor, messageID: messageID, previous: state.sourceStamp)
        let encoded = try StreamingDraftFrames.append(delta: delta, receipt: receipt, previousReceipt: state.receipt,
                                                       cursor: cursor, previousDigest: state.digest)
        if !encoded.bytes.isEmpty {
            state.journalStamp = try StreamingDraftFileIO.append(streamingV3URL(for: messageID), bytes: encoded.bytes,
                                                                 expected: state.journalStamp)
        }
        state.cursor = encoded.cursor; state.digest = encoded.digest; state.receipt = receipt
        liveStreamingDrafts[messageID] = state
        return state.cursor
    }

    /// Exceptional full-snapshot fallback (or legacy protocol fixtures), not
    /// the token hot path. Preserve any independently valid prior prefix,
    /// then atomically replace even a torn final frame with the exact visible
    /// text. A nonmatching, corrupt or orphaned checkpoint remains intact.
    public func saveStreamingDraft(anchor: StreamingDraftAnchor, messageID: UUID, content: String,
                                   receipt: InferenceReceipt?) async throws {
        try ensureDraftsDirectory()
        let sourceStamp = try reviewedSessionStamp(anchor, messageID: messageID)
        let path = streamingV3URL(for: messageID)
        var oldStamp: StreamingDraftFileIO.Fingerprint?
        if FileManager.default.fileExists(atPath: path.path) {
            guard activeStreamingDraftIDs.contains(messageID) else { throw SessionStoreError.conflict(anchor.sessionID) }
            let (bytes, stamp) = try StreamingDraftFileIO.read(path, maximumBytes: StreamingDraftFrames.maximumFileBytes)
            let prior = try StreamingDraftFrames.decode(bytes)
            guard prior.header.anchor == anchor, prior.header.messageID == messageID,
                  content.utf8.starts(with: prior.content.utf8) else { throw SessionStoreError.conflict(anchor.sessionID) }
            oldStamp = stamp
        } else if FileManager.default.fileExists(atPath: streamingDraftURL(for: messageID).path) {
            throw SessionStoreError.conflict(anchor.sessionID)
        }
        let header = StreamingDraftFrames.Header(anchor: anchor, messageID: messageID, receipt: receipt)
        let start = try StreamingDraftFrames.begin(header)
        let delta = try StreamingDraftFrames.append(delta: content, receipt: receipt, previousReceipt: receipt,
                                                     cursor: start.cursor, previousDigest: start.digest)
        var bytes = start.bytes
        bytes.append(delta.bytes)
        activeStreamingDraftIDs.insert(messageID)
        let journalStamp = try publishStreamingFrames(bytes, id: messageID, replacing: oldStamp)
        let state = LiveStreamingDraft(anchor: anchor, cursor: delta.cursor, digest: delta.digest,
                                       receipt: receipt, journalStamp: journalStamp, sourceStamp: sourceStamp)
        liveStreamingDrafts[messageID] = state
    }

    public func discardStreamingDraft(sessionID: String, messageID: UUID) async {
        guard journalDirectoryIsSafe() else { return }
        let fm = FileManager.default
        if let live = liveStreamingDrafts[messageID], live.anchor.sessionID != sessionID { return }
        liveStreamingDrafts[messageID] = nil
        activeStreamingDraftIDs.remove(messageID)
        let path = streamingV3URL(for: messageID)
        if regularDraft(path),
           let (data, _) = try? StreamingDraftFileIO.read(path, maximumBytes: StreamingDraftFrames.maximumFileBytes),
           let record = try? StreamingDraftFrames.decode(data), record.header.anchor.sessionID == sessionID,
           record.header.messageID == messageID { try? fm.removeItem(at: path) }
        for url in [streamingDraftURL(for: messageID), streamingTemporaryURL(for: messageID)] where regularDraft(url) {
            // V2 and older records use JSON; a V3 interruption can leave a
            // frame file at the same exact temp name. Never remove another
            // session's file merely because its filename was supplied.
            if let record = try? JSONDecoder().decode(StreamingDraftRecord.self, from: Data(contentsOf: url)),
               record.sessionID == sessionID, record.messageID == messageID { try? fm.removeItem(at: url) }
            else if let (data, _) = try? StreamingDraftFileIO.read(url, maximumBytes: StreamingDraftFrames.maximumFileBytes),
                    let record = try? StreamingDraftFrames.decode(data), record.header.anchor.sessionID == sessionID,
                    record.header.messageID == messageID { try? fm.removeItem(at: url) }
        }
    }

    /// Preserve uncertain data without granting it a new parent or making it
    /// visible as a different prompt's reply. Same-directory ownership and
    /// suffix make this quarantine backup-compatible and full-resettable.
    private func quarantineStreamingDraft(_ url: URL, id: UUID) throws {
        let fm = FileManager.default
        var target = draftsDirectory.appendingPathComponent("\(id.uuidString).quarantined")
        while fm.fileExists(atPath: target.path) {
            target = draftsDirectory.appendingPathComponent("\(UUID().uuidString).quarantined")
        }
        try StreamingDraftFileIO.tightenOwnerOnly(url)
        try fm.moveItem(at: url, to: target)
    }

    /// Recover only an exact, unambiguous before-reply checkpoint. This adds
    /// interrupted transcript evidence; it never restarts inference or sends
    /// anything. An older/ambiguous checkpoint is private quarantine instead.
    @discardableResult public func recoverStreamingDrafts() async -> StreamingDraftRecoveryReport {
        let fm = FileManager.default
        let dir = draftsDirectory
        var report = StreamingDraftRecoveryReport()
        guard fm.fileExists(atPath: dir.path) else { return report }
        do { try ensureDraftsDirectory() } catch { report.pending = 1; return report }
        guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { report.pending = 1; return report }
        let decoder = JSONDecoder()
        var candidates: [(url: URL, draft: StreamingDraftRecord, session: Session)] = []
        func quarantine(_ url: URL, id: UUID) {
            do { try quarantineStreamingDraft(url, id: id); report.quarantined += 1 }
            catch { report.pending += 1 }
        }
        for name in names.sorted() {
            guard let id = Self.ownedDraftID(name), !activeStreamingDraftIDs.contains(id) else { continue }
            let url = dir.appendingPathComponent(name)
            guard url.pathExtension != "quarantined" else { continue }
            guard regularDraft(url) else { report.pending += 1; continue }
            let draft: StreamingDraftRecord
            do {
                guard url.pathExtension != "tmp" else { throw StreamingDraftFrames.Failure.malformed }
                let (data, _) = try StreamingDraftFileIO.read(url, maximumBytes: StreamingDraftFrames.maximumFileBytes)
                if url.pathExtension == "streaming" {
                    let record = try StreamingDraftFrames.decode(data)
                    draft = StreamingDraftRecord(sessionID: record.header.anchor.sessionID, messageID: record.header.messageID,
                                                 content: record.content, updatedAt: 0, anchor: record.header.anchor, receipt: record.receipt)
                } else { draft = try decoder.decode(StreamingDraftRecord.self, from: data) }
            } catch { quarantine(url, id: id); continue }
            guard draft.messageID == id, Self.isValidSessionID(draft.sessionID),
                  let sessionURL = try? path(for: draft.sessionID) else { quarantine(url, id: id); continue }
            guard fm.fileExists(atPath: sessionURL.path) else {
                // Session was deleted; do not retain orphan private content.
                do { try fm.removeItem(at: url) } catch { report.pending += 1 }
                continue
            }
            guard let stamp = try? StreamingDraftFileIO.fingerprint(sessionURL), stamp.linkCount == 1,
                  let session = try? load(id: draft.sessionID) else { report.pending += 1; continue }
            guard ["checkpoint", "streaming"].contains(url.pathExtension), let anchor = draft.anchor, anchor.sessionID == draft.sessionID else {
                quarantine(url, id: id); continue
            }
            if let saved = session.messages.first(where: { $0.id == draft.messageID }) {
                if saved.role == .assistant, saved.position == anchor.expectedNextEvent,
                   anchor.matchesSavedPrefix(session), saved.content.utf8.starts(with: draft.content.utf8) {
                    do { try fm.removeItem(at: url) } catch { report.pending += 1 }
                } else { quarantine(url, id: id) }
                continue
            }
            guard anchor.matches(session) else { quarantine(url, id: id); continue }
            candidates.append((url, draft, session))
        }
        // Two independently surviving attempts at the same parent/position
        // cannot be ordered safely by wall clock. Quarantine both.
        let candidateCounts = Dictionary(grouping: candidates, by: { $0.draft.sessionID }).mapValues { $0.count }
        for item in candidates {
            let draft = item.draft
            guard candidateCounts[draft.sessionID] == 1 else {
                quarantine(item.url, id: draft.messageID); continue
            }
            let message = ChatMessage(id: draft.messageID, position: item.session.nextEvent, role: .assistant,
                                      content: draft.content, state: .interrupted, receipt: draft.receipt)
            do {
                _ = try appendMessage(message, to: item.session)
                report.recovered += 1
                do { try fm.removeItem(at: item.url) } catch { report.pending += 1 }
            } catch { report.pending += 1 }
        }
        return report
    }

    // MARK: - Explicit local recovery inspection (never attach or replay)

    private struct ReplyRecoveryBinding {
        let item: ReplyRecoveryItem
        let url: URL
        let stamp: StreamingDraftFileIO.Fingerprint
    }
    private var replyRecoveryBindings: [UUID: ReplyRecoveryBinding] = [:]
    private static let replyRecoveryListLimit = 100
    private static let replyRecoveryPreviewBytes = 512 * 1024

    /// Only metadata for app-owned regular quarantine entries. Never scan
    /// live drafts for previews, and never read private text during listing.
    public func replyRecoveryInventory() async throws -> ReplyRecoveryInventory {
        let fm = FileManager.default
        guard fm.fileExists(atPath: draftsDirectory.path) else {
            if (try? draftsDirectory.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
                replyRecoveryBindings = [:]; throw ReplyRecoveryError.unavailable
            }
            replyRecoveryBindings = [:]
            return .init(items: [], total: 0, skippedUnsafe: 0)
        }
        guard journalDirectoryIsSafe() else { replyRecoveryBindings = [:]; throw ReplyRecoveryError.unavailable }
        try ensureDraftsDirectory() // inspect only inside an owner-only journal
        let names = try fm.contentsOfDirectory(atPath: draftsDirectory.path)
        var byID: [UUID: [(URL, StreamingDraftFileIO.Fingerprint)]] = [:], skipped = 0
        for name in names {
            let url = draftsDirectory.appendingPathComponent(name)
            guard url.pathExtension == "quarantined", let id = Self.ownedDraftID(name) else { continue }
            guard regularDraft(url), let stamp = try? StreamingDraftFileIO.fingerprint(url), stamp.linkCount == 1 else {
                skipped += 1; continue
            }
            byID[id, default: []].append((url, stamp))
        }
        var rows: [ReplyRecoveryBinding] = []
        for (id, files) in byID {
            guard files.count == 1, let (url, stamp) = files.first else { skipped += files.count; continue }
            let revision: UUID
            if let prior = replyRecoveryBindings[id], prior.url == url, prior.stamp == stamp { revision = prior.item.revision }
            else { revision = UUID() }
            let modified = Date(timeIntervalSince1970: Double(stamp.modifiedSeconds) + Double(stamp.modifiedNanos) / 1_000_000_000)
            let item = ReplyRecoveryItem(id: id, revision: revision, bytes: stamp.size, modifiedAt: modified)
            rows.append(.init(item: item, url: url, stamp: stamp))
        }
        rows.sort {
            if $0.item.modifiedAt != $1.item.modifiedAt { return $0.item.modifiedAt > $1.item.modifiedAt }
            return $0.item.id.uuidString < $1.item.id.uuidString
        }
        let visible = Array(rows.prefix(Self.replyRecoveryListLimit))
        replyRecoveryBindings = Dictionary(uniqueKeysWithValues: visible.map { ($0.item.id, $0) })
        return .init(items: visible.map(\.item), total: rows.count, skippedUnsafe: skipped)
    }

    private func exactReplyRecovery(_ item: ReplyRecoveryItem) throws -> ReplyRecoveryBinding {
        guard journalDirectoryIsSafe(), let binding = replyRecoveryBindings[item.id], binding.item == item,
              binding.url.pathExtension == "quarantined", regularDraft(binding.url),
              (try? StreamingDraftFileIO.fingerprint(binding.url)) == binding.stamp else { throw ReplyRecoveryError.stale }
        return binding
    }

    private func exactReplyRecoveryBytes(_ item: ReplyRecoveryItem) throws -> Data {
        let binding = try exactReplyRecovery(item)
        guard binding.stamp.size <= StreamingDraftFrames.maximumFileBytes else { throw ReplyRecoveryError.tooLarge }
        let (data, stamp) = try StreamingDraftFileIO.read(binding.url, maximumBytes: StreamingDraftFrames.maximumFileBytes)
        guard stamp == binding.stamp else { throw ReplyRecoveryError.stale }
        return data
    }

    private func decodeReplyRecovery(_ data: Data) -> (ReplyRecoveryPreview.Format, String?) {
        if data.starts(with: StreamingDraftFrames.magic) {
            guard let record = try? StreamingDraftFrames.decode(data) else { return (.unreadable, nil) }
            return (record.tornTail ? .framedPrefix : .framed, record.content)
        }
        if let old = try? JSONDecoder().decode(StreamingDraftRecord.self, from: data) {
            return (old.anchor == nil ? .unboundLegacy : .boundLegacy, old.content)
        }
        return (.unreadable, nil)
    }

    /// Explicit owner-selected local preview. The text may be useful, but no
    /// decoded parent/receipt is treated as evidence of association or grant.
    public func previewReplyRecovery(_ item: ReplyRecoveryItem) async throws -> ReplyRecoveryPreview {
        try makeReplyRecoveryPreview(item)
    }

    private func makeReplyRecoveryPreview(_ item: ReplyRecoveryItem) throws -> ReplyRecoveryPreview {
        let (format, text) = decodeReplyRecovery(try exactReplyRecoveryBytes(item))
        guard let text else { return .init(item: item, format: format, text: nil, truncated: false) }
        if text.utf8.count <= Self.replyRecoveryPreviewBytes {
            return .init(item: item, format: format, text: text, truncated: false)
        }
        let bytes = Array(text.utf8.prefix(Self.replyRecoveryPreviewBytes + 4))
        var end = Self.replyRecoveryPreviewBytes
        while end > 0 && bytes[end] & 0xC0 == 0x80 { end -= 1 }
        let prefix = String(decoding: bytes[..<end], as: UTF8.self)
        return .init(item: item, format: format, text: prefix, truncated: true)
    }

    /// The copy operation revalidates the exact originally selected preview
    /// immediately before the owner-facing UI writes the local clipboard.
    public func copyReplyRecoveryPreview(_ preview: ReplyRecoveryPreview) async throws -> String {
        let current = try makeReplyRecoveryPreview(preview.item)
        guard current == preview else { throw ReplyRecoveryError.stale }
        guard let text = current.text else { throw ReplyRecoveryError.unreadable }
        return text
    }

    /// Exact raw export to an explicitly selected new outside-library file.
    /// No implicit replacement, upload, restore, or replay is supported.
    public func exportReplyRecovery(_ item: ReplyRecoveryItem, to destination: URL) async throws {
        let data = try exactReplyRecoveryBytes(item)
        let source = directory.standardizedFileURL.resolvingSymlinksInPath()
        let target = destination.standardizedFileURL
        let parent = target.deletingLastPathComponent().resolvingSymlinksInPath()
        let resolved = parent.appendingPathComponent(target.lastPathComponent)
        guard target.isFileURL, resolved.path != source.path,
              !resolved.path.hasPrefix(source.path + "/") else { throw ReplyRecoveryError.invalidDestination }
        guard !FileManager.default.fileExists(atPath: resolved.path) else { throw ReplyRecoveryError.existingDestination }
        do { try StreamingDraftFileIO.writeNew(resolved, bytes: data) }
        catch let issue as POSIXError where issue.code == .EEXIST { throw ReplyRecoveryError.existingDestination }
    }

    /// Explicit selected deletion. It never touches a live checkpoint, a
    /// quarantine with a different revision, or anything outside this store.
    public func deleteReplyRecovery(_ item: ReplyRecoveryItem) async throws {
        let binding = try exactReplyRecovery(item)
        guard unlink(binding.url.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        replyRecoveryBindings[item.id] = nil
    }

    public func delete(id: String) throws {
        let url = try path(for: id)
        guard let dir = try openSessionDirectory(create: false) else { throw SessionStoreError.notFound(id) }
        do {
            guard try SessionRecordTransaction.remove(directory: dir, originalURL: url, name: url.lastPathComponent,
                checkpoint: recordCheckpoint) else { throw SessionStoreError.notFound(id) }
        } catch SessionRecordFailure.changed { throw SessionStoreError.conflict(id) }
        catch SessionRecordFailure.unsafeEntry { throw SessionStoreError.permissionFailed(url.path, SessionRecordFailure.unsafeEntry.localizedDescription) }
        // Old builds could leave a non-active id.tmp. Only remove a stable
        // record whose embedded ID still belongs to this exact session;
        // arbitrary, linked or damaged siblings remain for inspection.
        let temp = temporaryURL(for: url)
        if let old = try? dir.read(temp.lastPathComponent, limit: SessionRecordFilesystem.limit),
           let parsed = try? JSONSerialization.jsonObject(with: old.data) as? [String: Any],
           let ownedID = parsed["id"] as? String, ownedID.utf8.elementsEqual(id.utf8),
           parsed["messages"] is [Any], parsed["nextEvent"] is NSNumber {
            let fingerprint = SessionRecordFingerprint(info: old.info, digest: Data(SHA256.hash(data: old.data)))
            _ = try? SessionRecordTransaction.remove(directory: dir, originalURL: temp, name: temp.lastPathComponent, expected: fingerprint)
        }
    }

    /// Full Reset only touches files owned by this store. Never recurse,
    /// follow a symlink, or delete a different app's JSON or backup folder.
    public func removeAllSessions() throws {
        liveStreamingDrafts.removeAll()
        activeStreamingDraftIDs.removeAll()
        replyRecoveryBindings.removeAll()
        let manager = FileManager.default
        guard let dir = try openSessionDirectory(create: false, tighten: false) else { return }
        let files: [(URL, SessionRecordFingerprint)] = try dir.withReader {
            var files: [(URL, SessionRecordFingerprint)] = []
            for name in try listNames(dir) {
                let url = directory.appendingPathComponent(name)
                guard url.lastPathComponent.utf8.elementsEqual(name.utf8) else { continue }
                let id: String?
                let compactPrefix = ".session-record-"
                if name.hasPrefix(compactPrefix), name.hasSuffix(".tmp"),
                   UUID(uuidString: String(name.dropFirst(compactPrefix.count).dropLast(4))) != nil {
                    // Long identifiers use a compiled UUID-only recovery name;
                    // the exact stored session shape still identifies ownership.
                    id = nil
                } else if name.hasPrefix("."), let marker = name.range(of: ".rollback-") {
                    var suffix = String(name[marker.upperBound...])
                    if suffix.hasSuffix(".tmp") { suffix.removeLast(4) }
                    guard UUID(uuidString: suffix) != nil else { continue }
                    let original = String(name[..<marker.lowerBound].dropFirst())
                    guard Self.isValidSessionID(original) else { continue }
                    id = original
                } else if ["json", "tmp"].contains(url.pathExtension) {
                    let original = url.deletingPathExtension().lastPathComponent
                    guard Self.isValidSessionID(original) else { continue }
                    id = original
                } else { continue }
                guard let named = try dir.named(name), named.regularOwned else { continue }
                guard let record = try dir.read(name, limit: SessionRecordFilesystem.limit), record.info == named else {
                    throw SessionStoreError.permissionFailed(url.path, "The session or recovery record changed during Full Reset.")
                }
                guard let object = try? JSONSerialization.jsonObject(with: record.data) as? [String: Any],
                      let storedID = object["id"] as? String, Self.isValidSessionID(storedID),
                      id.map({ storedID.utf8.elementsEqual($0.utf8) }) != false, object["messages"] is [Any],
                      object["nextEvent"] is NSNumber else { continue }
                files.append((url, SessionRecordFingerprint(info: record.info, digest: Data(SHA256.hash(data: record.data)))))
            }
            return files
        }
        if manager.fileExists(atPath: draftsDirectory.path) {
            let info = try draftsDirectory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard info.isDirectory == true, info.isSymbolicLink != true else {
                throw CocoaError(.fileReadNoPermission)
            }
            for name in try manager.contentsOfDirectory(atPath: draftsDirectory.path) {
                let url = draftsDirectory.appendingPathComponent(name)
                guard url.lastPathComponent == name, Self.ownedDraftID(name) != nil else { continue }
                let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard info.isRegularFile == true, info.isSymbolicLink != true else { continue }
                // Even torn/malformed owned checkpoints may contain private text.
                if unlink(url.path) != 0, errno != ENOENT {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
            }
        }
        for (file, expected) in files {
            guard try SessionRecordTransaction.remove(directory: dir, originalURL: file,
                name: file.lastPathComponent, expected: expected) else { throw SessionRecordFailure.changed }
        }
    }

    // MARK: - Backup and restore

    /// Preserve all owned checkpoint/quarantine/partial bytes in a private
    /// backup, but never recursively copy or chmod a linked journal tree.
    private static func copyOwnedStreamingJournal(from source: URL, to destination: URL) throws {
        let fm = FileManager.default
        let info = try source.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard info.isDirectory == true, info.isSymbolicLink != true else { throw CocoaError(.fileReadNoPermission) }
        try fm.createDirectory(at: destination, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        for name in try fm.contentsOfDirectory(atPath: source.path) where ownedDraftID(name) != nil {
            let item = source.appendingPathComponent(name), target = destination.appendingPathComponent(name)
            // An owned-looking link is an error, not a silently incomplete
            // backup or a reason to touch its destination.
            let (bytes, _) = try StreamingDraftFileIO.read(item, maximumBytes: StreamingDraftFrames.maximumFileBytes)
            try StreamingDraftFileIO.writeNew(target, bytes: bytes)
        }
    }

    /// Snapshot every regular session JSON file to a new directory, including
    /// hidden, corrupt, and newer-schema files (byte-for-byte) so nothing in
    /// the store is silently dropped. The destination must not exist yet, so
    /// an existing backup is never merged with a newer snapshot.
    public func backup(to destination: URL) throws {
        try ensureDirectory()
        let fm = FileManager.default
        let source = directory.standardizedFileURL
        let target = destination.standardizedFileURL
        guard target.path != source.path,
              !target.path.hasPrefix(source.path + "/")
        else {
            throw SessionStoreError.backupFailed("destination must be outside the session store")
        }
        guard !fm.fileExists(atPath: target.path) else {
            throw SessionStoreError.backupFailed("destination already exists")
        }
        let parent = target.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let stage = parent.appendingPathComponent(
            ".\(target.lastPathComponent).backup-\(UUID().uuidString)",
            isDirectory: true
        )
        do {
            try fm.createDirectory(
                at: stage, withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700]
            )
            try setPermissions(0o700, at: stage)
            let files = try fm.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: []
            )
            for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent })
            where file.pathExtension == "json" {
                let isRegular = try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile
                guard isRegular == true else { continue }
                let copy = stage.appendingPathComponent(file.lastPathComponent)
                try fm.copyItem(at: file, to: copy)
                try setPermissions(0o600, at: copy)
            }
            if fm.fileExists(atPath: draftsDirectory.path) {
                try Self.copyOwnedStreamingJournal(from: draftsDirectory, to: stage.appendingPathComponent(".streaming-drafts"))
            }
            try fm.moveItem(at: stage, to: target)
        } catch {
            try? fm.removeItem(at: stage)
            if let error = error as? SessionStoreError { throw error }
            throw SessionStoreError.backupFailed(error.localizedDescription)
        }
    }

    /// Restore a backup into a fresh, non-existent directory. Files whose
    /// names satisfy session-ID rules are copied byte-for-byte into the
    /// destination, including corrupt, identity-mismatched, and newer-schema
    /// entries, and reported by category so healthy sessions remain
    /// accessible. Files with invalid session filenames (including hidden
    /// JSON files) are copied byte-for-byte into a separate sibling quarantine
    /// directory (`<destination>.quarantine`) and reported there, so they
    /// never enter the active session directory.
    ///
    /// Quarantine publication and destination publication are separate
    /// renames. Once a quarantine is published it is left in place even if
    /// publishing the destination fails or is interrupted. Retrying the same
    /// restore recognizes a complete quarantine whose entries match the
    /// backup byte-for-byte and finishes publishing the destination. An
    /// existing destination or a quarantine containing different data is
    /// never overwritten or deleted; restore refuses it and leaves it intact.
    @discardableResult
    public static func restore(from backup: URL, to destination: URL) throws -> SessionRestoreReport {
        try restore(from: backup, to: destination) { source, target in
            try FileManager.default.moveItem(at: source, to: target)
        }
    }

    /// Internal seam so tests can deterministically interrupt publication
    /// after the quarantine rename and before the destination rename.
    static func restore(
        from backup: URL,
        to destination: URL,
        moveItem: @escaping @Sendable (URL, URL) throws -> Void
    ) throws -> SessionRestoreReport {
        let fm = FileManager.default
        let source = backup.standardizedFileURL
        let target = destination.standardizedFileURL
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: source.path, isDirectory: &isDirectory),
              isDirectory.boolValue
        else {
            throw SessionStoreError.restoreFailed("backup directory not found")
        }
        guard target.path != source.path,
              !target.path.hasPrefix(source.path + "/")
        else {
            throw SessionStoreError.restoreFailed("destination must be outside the backup")
        }
        guard !fm.fileExists(atPath: target.path) else {
            throw SessionStoreError.restoreFailed("destination already exists")
        }

        let parent = target.deletingLastPathComponent()
        let quarantineURL = parent.appendingPathComponent(
            "\(target.lastPathComponent).quarantine",
            isDirectory: true
        )
        let allFiles: [URL]
        do {
            allFiles = try fm.contentsOfDirectory(
                at: source,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: []
            )
        } catch {
            throw SessionStoreError.restoreFailed(error.localizedDescription)
        }
        let jsonFiles = allFiles.filter { file in
            file.pathExtension == "json"
                && (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        let validFiles = jsonFiles.filter {
            SessionStore.isValidSessionID(
                $0.deletingPathExtension().lastPathComponent
            )
        }
        let invalidFiles = jsonFiles.filter {
            !SessionStore.isValidSessionID(
                $0.deletingPathExtension().lastPathComponent
            )
        }
        let needsQuarantine = !invalidFiles.isEmpty
        var quarantineAlreadyPublished = false
        if needsQuarantine, fm.fileExists(atPath: quarantineURL.path) {
            // A prior attempt may have stopped after publishing quarantine
            // but before publishing the active destination. Reuse it only
            // when it exactly matches this backup; never alter user data.
            guard Self.quarantine(quarantineURL, matches: invalidFiles) else {
                throw SessionStoreError.restoreFailed(
                    "quarantine destination already exists: \(quarantineURL.path)"
                )
            }
            quarantineAlreadyPublished = true
        }

        let stage = parent.appendingPathComponent(
            ".\(target.lastPathComponent).restore-\(UUID().uuidString)",
            isDirectory: true
        )
        let quarantineStage: URL? = needsQuarantine && !quarantineAlreadyPublished
            ? parent.appendingPathComponent(
                ".\(target.lastPathComponent).quarantine-\(UUID().uuidString)",
                isDirectory: true
            )
            : nil
        do {
            try fm.createDirectory(at: parent, withIntermediateDirectories: true)
            try fm.createDirectory(
                at: stage, withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700]
            )
            try fm.setAttributes(
                [.posixPermissions: 0o700], ofItemAtPath: stage.path
            )
            let savedDrafts = source.appendingPathComponent(".streaming-drafts", isDirectory: true)
            if fm.fileExists(atPath: savedDrafts.path) {
                let restoredDrafts = stage.appendingPathComponent(".streaming-drafts", isDirectory: true)
                try copyOwnedStreamingJournal(from: savedDrafts, to: restoredDrafts)
            }
            var report = SessionRestoreReport()
            for file in validFiles {
                let id = file.deletingPathExtension().lastPathComponent
                let copy = stage.appendingPathComponent(file.lastPathComponent)
                try fm.copyItem(at: file, to: copy)
                try fm.setAttributes(
                    [.posixPermissions: 0o600], ofItemAtPath: copy.path
                )
                let kind = try SessionFileCodec.classifyForRestore(
                    data: Data(contentsOf: copy), id: id
                )
                switch kind {
                case .readable:
                    report.readableIDs.append(id)
                case .corrupt:
                    report.corruptIDs.append(id)
                case .identityMismatch:
                    report.identityMismatchIDs.append(id)
                case .unsupportedSchema(let version):
                    report.unsupportedSchema[id] = version
                }
            }
            if let quarantineStage {
                try fm.createDirectory(
                    at: quarantineStage, withIntermediateDirectories: false,
                    attributes: [.posixPermissions: 0o700]
                )
                try fm.setAttributes(
                    [.posixPermissions: 0o700], ofItemAtPath: quarantineStage.path
                )
                for file in invalidFiles {
                    let copy = quarantineStage.appendingPathComponent(file.lastPathComponent)
                    try fm.copyItem(at: file, to: copy)
                    try fm.setAttributes(
                        [.posixPermissions: 0o600], ofItemAtPath: copy.path
                    )
                }
                try moveItem(quarantineStage, quarantineURL)
            }
            if needsQuarantine {
                // Report the preserved quarantine whether it was reused from
                // an interrupted attempt or just published now.
                report.quarantinedFilenames = invalidFiles.map(\.lastPathComponent)
                report.quarantineDirectory = quarantineURL
            }
            try moveItem(stage, target)
            return report
        } catch {
            try? fm.removeItem(at: stage)
            if let quarantineStage { try? fm.removeItem(at: quarantineStage) }
            if let error = error as? SessionStoreError { throw error }
            throw SessionStoreError.restoreFailed(error.localizedDescription)
        }
    }

    /// True only when an existing quarantine directory has exactly the
    /// expected invalidly named files, each a regular file byte-for-byte
    /// identical to the backup entry. Existing data is never modified.
    private static func quarantine(
        _ quarantineURL: URL, matches expectedFiles: [URL]
    ) -> Bool {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(
            atPath: quarantineURL.path, isDirectory: &isDirectory
        ), isDirectory.boolValue else {
            return false
        }
        let existingFiles: [URL]
        do {
            existingFiles = try fm.contentsOfDirectory(
                at: quarantineURL,
                includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                options: []
            )
        } catch {
            return false
        }
        let expectedNames = expectedFiles.map(\.lastPathComponent).sorted()
        let existingNames = existingFiles.map(\.lastPathComponent).sorted()
        guard expectedNames == existingNames else { return false }
        for expected in expectedFiles {
            let existing = quarantineURL.appendingPathComponent(
                expected.lastPathComponent
            )
            guard let values = try? existing.resourceValues(
                forKeys: [.isRegularFileKey, .isSymbolicLinkKey]
            ), values.isRegularFile == true, values.isSymbolicLink != true
            else {
                return false
            }
            guard let expectedData = try? Data(contentsOf: expected),
                  let existingData = try? Data(contentsOf: existing),
                  expectedData == existingData
            else {
                return false
            }
        }
        return true
    }

    // MARK: - Message helpers (persist the whole session, return updated copy)

    /// Appends an existing message (preserving its ID) to `session`, but only
    /// if the stored session still matches that snapshot. A stale snapshot
    /// (for example a stopped setup write racing with a newer action) is
    /// rejected with `conflict` instead of overwriting newer transcript
    /// state. Re-appending a message ID that is already stored with the same
    /// role/content/state returns the stored session unchanged, so retried
    /// saves cannot duplicate a reply.
    public func appendMessage(_ message: ChatMessage, to session: Session) throws -> Session {
        try appendRecord(message, to: session, lease: nil)
    }

    public func appendMessage(
        _ message: ChatMessage, to session: Session, lease: SessionWriteLease?
    ) async throws -> Session {
        try appendRecord(message, to: session, lease: lease)
    }
    /// An explicit owner-selected model change belongs to this append, not
    /// an amending of the exact snapshot provided as the CAS expectation.
    public func appendMessage(
        _ message: ChatMessage, to session: Session, selectingModel: String?, lease: SessionWriteLease?
    ) async throws -> Session {
        try appendRecord(message, to: session, selectingModel: selectingModel, lease: lease)
    }
    private func appendRecord(_ message: ChatMessage, to session: Session, selectingModel: String? = nil,
                              lease: SessionWriteLease?) throws -> Session {
        try ensureWritable(lease)
        let observed = try loadRecord(id: session.id)
        let current = observed.session
        if let existing = current.messages.first(where: { $0.id == message.id }) {
            var retry = message
            retry.position = existing.position
            guard matches(existing, retry: retry) else { throw SessionStoreError.conflict(session.id) }
            return current
        }
        guard matches(current, snapshot: session), current.nextEvent < Int.max else { throw SessionStoreError.conflict(session.id) }
        // Apply only the new message to the exact on-disk snapshot rather
        // than reserializing old caller timestamps or stale message fields.
        var updated = current
        if let selectingModel {
            guard !selectingModel.isEmpty else { throw SessionStoreError.conflict(session.id) }
            updated.model = selectingModel
        }
        var appended = message
        appended.position = updated.nextEvent
        updated.messages.append(appended)
        updated.nextEvent += 1
        updated.updatedAt = Date()
        try ensureWritable(lease)
        try write(updated, updateTimestamp: false, expected: (observed.directory, observed.fingerprint), lease: lease)
        return updated
    }

    public func appendUserMessage(to session: Session, content: String) throws -> Session {
        try appendUserRecord(to: session, content: content, lease: nil)
    }

    public func appendUserMessage(
        to session: Session, content: String, lease: SessionWriteLease?
    ) async throws -> Session {
        try appendUserRecord(to: session, content: content, lease: lease)
    }
    private func appendUserRecord(to session: Session, content: String, lease: SessionWriteLease?) throws -> Session {
        try appendRecord(
            ChatMessage(
                position: session.nextEvent,
                role: .user,
                content: content,
                state: .complete
            ),
            to: session,
            lease: lease
        )
    }

    public func appendAssistantMessage(
        to session: Session,
        content: String,
        state: MessageState
    ) throws -> Session {
        try appendAssistantRecord(to: session, content: content, state: state, lease: nil)
    }

    public func appendAssistantMessage(
        to session: Session,
        content: String,
        state: MessageState,
        lease: SessionWriteLease?
    ) async throws -> Session {
        try appendAssistantRecord(to: session, content: content, state: state, lease: lease)
    }
    private func appendAssistantRecord(to session: Session, content: String, state: MessageState, lease: SessionWriteLease?) throws -> Session {
        try appendRecord(
            ChatMessage(
                position: session.nextEvent,
                role: .assistant,
                content: content,
                state: state
            ),
            to: session,
            lease: lease
        )
    }

    /// Reject a write whose setup generation was stopped before it reached
    /// the store.
    private func ensureWritable(_ lease: SessionWriteLease?) throws {
        if let lease, !lease.isValid {
            throw CancellationError()
        }
    }

    /// Dates can differ only because the storage codec rounds them. Compare
    /// complete semantic bytes (IDs, ordering, role/state, receipt/context,
    /// model, branch metadata and exact Unicode) and preserve the stored
    /// timestamps in the new mutation. A stale same-ID edit cannot be lost.
    private func stableBytes<T: Encodable>(_ value: T) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(value)
    }
    private func matches(_ current: Session, snapshot: Session) -> Bool {
        // Compare exactly the stable storage representation, including dates
        // at its actual millisecond precision. Arbitrary timestamp-only
        // changes are stale too; unrepresentable submillisecond noise is not.
        guard let a = try? encoder.encode(current), let b = try? encoder.encode(snapshot) else { return false }
        return a == b
    }
    private func matches(_ existing: ChatMessage, retry: ChatMessage) -> Bool {
        var a = existing, b = retry
        a.at = .distantPast; b.at = .distantPast
        guard let left = stableBytes(a), let right = stableBytes(b) else { return false }
        return left == right
    }

    public func rename(_ session: Session, title: String) throws -> Session {
        let observed = try loadRecord(id: session.id)
        guard matches(observed.session, snapshot: session) else { throw SessionStoreError.conflict(session.id) }
        var updated = observed.session
        updated.title = title
        updated.updatedAt = Date()
        try write(updated, updateTimestamp: false, expected: (observed.directory, observed.fingerprint))
        return updated
    }

    // MARK: - Helpers

    @discardableResult
    private func write(_ session: Session, updateTimestamp: Bool, requireNew: Bool = false,
                       expected: (SessionRecordIdentity, SessionRecordFingerprint)? = nil,
                       source: (SessionRecordIdentity, String, SessionRecordFingerprint)? = nil,
                       lease: SessionWriteLease? = nil) throws -> SessionRecordFingerprint {
        guard session.schemaVersion >= 0 else { throw SessionStoreError.corrupt(session.id) }
        guard session.schemaVersion <= Self.supportedSchemaVersion else {
            throw SessionStoreError.unsupportedSchema(session.id, session.schemaVersion)
        }
        let destination = try path(for: session.id)
        let dir = try ensureDirectory()
        if let expected, expected.0 != dir.identity { throw SessionStoreError.conflict(session.id) }
        if let source, source.0 != dir.identity { throw SessionStoreError.conflict(session.id) }
        var normalized = session
        normalized.schemaVersion = Self.supportedSchemaVersion
        if updateTimestamp { normalized.updatedAt = Date() }
        let data = try encoder.encode(normalized)
        do {
            return try SessionRecordTransaction.write(directory: dir, originalURL: destination, name: destination.lastPathComponent,
                bytes: data, requireNew: requireNew, expected: expected?.1, source: source.map { ($0.1, $0.2) }, permission: { descriptor, name, mode in
                    try self.setRecordPermissions(mode, descriptor: descriptor, url: self.directory.appendingPathComponent(name))
                }, checkpoint: recordCheckpoint, beforeCommit: { try self.ensureWritable(lease); if source != nil { try Task.checkCancellation() } })
        } catch SessionRecordFailure.changed { throw SessionStoreError.conflict(session.id) }
        catch SessionRecordFailure.unsafeEntry { throw SessionStoreError.permissionFailed(destination.path, SessionRecordFailure.unsafeEntry.localizedDescription) }
    }

    @discardableResult
    private func ensureDirectory() throws -> SessionRecordDirectory {
        guard let dir = try openSessionDirectory(create: true) else { throw SessionStoreError.permissionFailed(directory.path, "The session directory could not be opened.") }
        return dir
    }

    private func openSessionDirectory(create: Bool, tighten: Bool = true) throws -> SessionRecordDirectory? {
        do {
            let path = try SessionRecordFilesystem.path(directory)
            let existing = try SessionRecordDirectory.openPath(path, create: false)
            let dir: SessionRecordDirectory
            if let expected = sessionDirectoryLifetime {
                guard let existing, existing.lifetime == expected else {
                    throw SessionRecordFailure.changed
                }
                dir = existing
            } else if let existing { dir = existing }
            else {
                guard create else { return nil }
                guard let created = try SessionRecordDirectory.openPath(path, create: true) else { throw SessionRecordFailure.changed }
                dir = created
            }
            if tighten {
                let hook = permissionSetter.map { callback in { try callback(self.directory.path, 0o700) } }
                try dir.ensurePrivate(testing: hook)
            } else { try dir.ensureNamed() }
            sessionDirectoryLifetime = dir.lifetime
            return dir
        } catch { throw SessionStoreError.permissionFailed(directory.path, error.localizedDescription) }
    }

    private func listNames(_ dir: SessionRecordDirectory) throws -> [String] {
        let hook = directoryLister.map { callback in { try callback(self.directory) } }
        return try dir.names(testing: hook)
    }

    private func setRecordPermissions(_ permissions: Int, descriptor: Int32, url: URL) throws {
        do {
            if let permissionSetter { try permissionSetter(url.path, permissions) }
            else {
                var info = stat()
                guard fstat(descriptor, &info) == 0 else { throw SessionRecordFilesystem.error() }
                if info.st_mode & 0o7777 != mode_t(permissions) {
                    guard fchmod(descriptor, mode_t(permissions)) == 0 else { throw SessionRecordFilesystem.error() }
                }
            }
        } catch { throw SessionStoreError.permissionFailed(url.path, error.localizedDescription) }
    }

    /// Legacy backup/streaming methods still use their existing permission
    /// seam. Normal JSON CRUD never takes this pathname-based route.
    private func setPermissions(_ permissions: Int, at url: URL) throws {
        do {
            if let permissionSetter { try permissionSetter(url.path, permissions) }
            else { try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: url.path) }
        } catch { throw SessionStoreError.permissionFailed(url.path, error.localizedDescription) }
    }

    private func temporaryURL(for destination: URL) -> URL {
        destination.deletingPathExtension().appendingPathExtension("tmp")
    }

    private static func isValidSessionID(_ id: String) -> Bool {
        !id.isEmpty
            && id.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
    }

    private func path(for id: String) throws -> URL {
        // IDs are generated; guard against path traversal anyway. Restore
        // validates filenames with this same rule.
        guard Self.isValidSessionID(id), id.utf8.count <= 250 else {
            throw SessionStoreError.invalidID
        }
        return directory.appendingPathComponent("\(id).json")
    }
}

/// Decodes stored session JSON, validates identity/order, and upgrades legacy
/// schema-version-0 files (or v1 files missing message IDs, such as sessions
/// written by the Stage-0 Node prototype) to the current shape.
private enum SessionFileCodec {
    struct Decoded {
        var session: Session
        var needsRewrite: Bool
    }

    enum RestoreKind {
        case readable
        case corrupt
        case identityMismatch
        case unsupportedSchema(Int)
    }

    /// Classify an entry for restore without rejecting recoverable data.
    /// Malformed entries, mismatched identities, and newer schemas are
    /// preserved and reported instead of aborting a restore that also
    /// contains healthy sessions. Normal access still rejects each of them.
    static func classifyForRestore(data: Data, id: String) throws -> RestoreKind {
        if let parsed = try? JSONSerialization.jsonObject(with: data),
           let object = parsed as? [String: Any],
           let rawID = object["id"] {
            guard let sessionID = rawID as? String, sessionID.utf8.elementsEqual(id.utf8) else {
                return .identityMismatch
            }
        }
        do {
            _ = try decode(data: data, id: id)
            return .readable
        } catch let error as SessionStoreError {
            switch error {
            case .corrupt:
                return .corrupt
            case .unsupportedSchema(_, let version):
                return .unsupportedSchema(version)
            default:
                throw error
            }
        } catch {
            return .corrupt
        }
    }

    private struct SchemaProbe: Decodable {
        var schemaVersion: Int?
    }

    private struct RawSession: Decodable {
        var id: String?
        var schemaVersion: Int?
        var title: String?
        var model: String?
        var createdAt: String?
        var updatedAt: String?
        var nextEvent: Int?
        var messages: [RawMessage]?
        var branchOrigin: ChatBranchOrigin?
    }

    private struct RawMessage: Decodable {
        var id: UUID?
        var position: Int?
        var role: String?
        var content: String?
        var state: String?
        var at: String?
        var receipt: InferenceReceipt?
        var reviewedContext: Bool?
        var reviewedImageCount: Int?
        var reviewedLocalContext: ReviewedLocalContext?
    }

    static func decode(data: Data, id: String) throws -> Decoded {
        let decoder = JSONDecoder()
        let probe: SchemaProbe
        do {
            probe = try decoder.decode(SchemaProbe.self, from: data)
        } catch {
            throw SessionStoreError.corrupt(id)
        }
        let rawVersion = probe.schemaVersion ?? 0
        guard rawVersion >= 0 else {
            throw SessionStoreError.corrupt(id)
        }
        guard rawVersion <= SessionStore.supportedSchemaVersion else {
            throw SessionStoreError.unsupportedSchema(id, rawVersion)
        }
        let raw: RawSession
        do {
            raw = try decoder.decode(RawSession.self, from: data)
        } catch {
            throw SessionStoreError.corrupt(id)
        }
        guard let sessionID = raw.id, sessionID.utf8.elementsEqual(id.utf8),
              let title = raw.title,
              let nextEvent = raw.nextEvent, nextEvent >= 1,
              let createdAtText = raw.createdAt,
              let createdAt = parseDate(createdAtText),
              let updatedAtText = raw.updatedAt,
              let updatedAt = parseDate(updatedAtText),
              let rawMessages = raw.messages
        else {
            throw SessionStoreError.corrupt(id)
        }

        var needsRewrite = rawVersion != SessionStore.supportedSchemaVersion
        var messages: [ChatMessage] = []
        var seenIDs = Set<UUID>()
        var previousPosition = 0
        for rawMessage in rawMessages {
            guard let position = rawMessage.position, position > previousPosition,
                  let roleText = rawMessage.role,
                  let role = MessageRole(rawValue: roleText),
                  let content = rawMessage.content,
                  let stateText = rawMessage.state,
                  let state = MessageState(rawValue: stateText),
                  let atText = rawMessage.at,
                  let at = parseDate(atText)
            else {
                throw SessionStoreError.corrupt(id)
            }
            let messageID: UUID
            if let existingID = rawMessage.id {
                messageID = existingID
            } else {
                messageID = UUID()
                needsRewrite = true
            }
            guard seenIDs.insert(messageID).inserted else {
                throw SessionStoreError.corrupt(id)
            }
            messages.append(ChatMessage(
                id: messageID,
                position: position,
                role: role,
                content: content,
                state: state,
                at: at, receipt: rawMessage.receipt, reviewedContext: rawMessage.reviewedContext,
                reviewedImageCount: rawMessage.reviewedImageCount, reviewedLocalContext: rawMessage.reviewedLocalContext
            ))
            previousPosition = position
        }
        guard nextEvent > previousPosition else {
            throw SessionStoreError.corrupt(id)
        }
        if let origin = raw.branchOrigin, !origin.valid(for: sessionID, messageCount: messages.count) {
            throw SessionStoreError.corrupt(id)
        }
        let session = Session(
            id: sessionID,
            schemaVersion: SessionStore.supportedSchemaVersion,
            title: title,
            model: raw.model,
            createdAt: createdAt,
            updatedAt: updatedAt,
            nextEvent: nextEvent,
            messages: messages,
            branchOrigin: raw.branchOrigin
        )
        return Decoded(session: session, needsRewrite: needsRewrite)
    }

    private static func parseDate(_ text: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: text) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: text)
    }
}

/// Storage operations used by the chat view model. `SessionStore` is the
/// durable implementation; the protocol lets tests inject a store that can
/// pause or delay specific operations deterministically.
public protocol SessionStoring: Sendable {
    func listSessions() async throws -> [SessionSummary]
    func load(id: String) async throws -> Session
    func create(title: String, model: String?) async throws -> Session
    func save(_ session: Session) async throws
    func createBranch(id: String, source: Session, through messageID: UUID,
                      mode: ChatBranchMode, title: String) async throws -> Session
    func delete(id: String) async throws
    func appendMessage(_ message: ChatMessage, to session: Session) async throws -> Session
    func appendUserMessage(to session: Session, content: String) async throws -> Session
    func appendAssistantMessage(
        to session: Session, content: String, state: MessageState
    ) async throws -> Session
    func rename(_ session: Session, title: String) async throws -> Session

    // Generation writes carry a lease that Stop during setup invalidates
    // synchronously. Stores that do not implement these get a pre-call check;
    // SessionStore checks inside the actor immediately before writing.
    func create(
        title: String, model: String?, lease: SessionWriteLease?
    ) async throws -> Session
    func appendMessage(
        _ message: ChatMessage, to session: Session, lease: SessionWriteLease?
    ) async throws -> Session
    func appendMessage(
        _ message: ChatMessage, to session: Session, selectingModel: String?, lease: SessionWriteLease?
    ) async throws -> Session
    func appendUserMessage(
        to session: Session, content: String, lease: SessionWriteLease?
    ) async throws -> Session
    func appendAssistantMessage(
        to session: Session, content: String, state: MessageState,
        lease: SessionWriteLease?
    ) async throws -> Session
    func beginStreamingDraft(anchor: StreamingDraftAnchor, messageID: UUID, receipt: InferenceReceipt?) async throws -> StreamingDraftCursor
    func appendStreamingDraft(anchor: StreamingDraftAnchor, messageID: UUID, cursor: StreamingDraftCursor,
                              delta: String, receipt: InferenceReceipt?) async throws -> StreamingDraftCursor
    func saveStreamingDraft(
        anchor: StreamingDraftAnchor, messageID: UUID, content: String, receipt: InferenceReceipt?
    ) async throws
    func discardStreamingDraft(sessionID: String, messageID: UUID) async
    @discardableResult func recoverStreamingDrafts() async -> StreamingDraftRecoveryReport
    func replyRecoveryInventory() async throws -> ReplyRecoveryInventory
    func previewReplyRecovery(_ item: ReplyRecoveryItem) async throws -> ReplyRecoveryPreview
    func copyReplyRecoveryPreview(_ preview: ReplyRecoveryPreview) async throws -> String
    func exportReplyRecovery(_ item: ReplyRecoveryItem, to destination: URL) async throws
    func deleteReplyRecovery(_ item: ReplyRecoveryItem) async throws
}

extension SessionStoring {
    /// Isolated test stores can use the same pure construction path. The
    /// production actor override performs the collision check + write while
    /// holding its actor, without a suspending read between them.
    public func createBranch(id: String, source: Session, through messageID: UUID,
                             mode: ChatBranchMode, title: String) async throws -> Session {
        try Task.checkCancellation()
        do {
            _ = try await load(id: id)
            throw SessionStoreError.conflict(id)
        } catch SessionStoreError.notFound(_) { }
        let stored = try await load(id: source.id)
        guard ChatBranch.matches(stored, snapshot: source) else { throw SessionStoreError.conflict(source.id) }
        let branch = try ChatBranch.make(id: id, source: stored, through: messageID, mode: mode, title: title)
        try Task.checkCancellation()
        try await save(branch)
        return branch
    }

    public func create(
        title: String, model: String?, lease: SessionWriteLease?
    ) async throws -> Session {
        try ensureLeaseAllowsWrite(lease)
        return try await create(title: title, model: model)
    }

    public func appendMessage(
        _ message: ChatMessage, to session: Session, lease: SessionWriteLease?
    ) async throws -> Session {
        try ensureLeaseAllowsWrite(lease)
        return try await appendMessage(message, to: session)
    }

    public func appendMessage(
        _ message: ChatMessage, to session: Session, selectingModel: String?, lease: SessionWriteLease?
    ) async throws -> Session {
        try ensureLeaseAllowsWrite(lease)
        // A generic dependency cannot implement atomic read/CAS/append by
        // rewriting a local snapshot. Only stores that support explicit
        // model transition may change a persisted model through this API.
        if let selectingModel {
            guard let model = session.model, model.utf8.elementsEqual(selectingModel.utf8) else {
                throw SessionStoreError.conflict(session.id)
            }
        }
        return try await appendMessage(message, to: session, lease: lease)
    }

    public func appendUserMessage(
        to session: Session, content: String, lease: SessionWriteLease?
    ) async throws -> Session {
        try ensureLeaseAllowsWrite(lease)
        return try await appendUserMessage(to: session, content: content)
    }

    public func appendAssistantMessage(
        to session: Session, content: String, state: MessageState,
        lease: SessionWriteLease?
    ) async throws -> Session {
        try ensureLeaseAllowsWrite(lease)
        return try await appendAssistantMessage(to: session, content: content, state: state)
    }

    public func beginStreamingDraft(anchor: StreamingDraftAnchor, messageID: UUID, receipt: InferenceReceipt?) async throws -> StreamingDraftCursor {
        .init(nextOrdinal: 1, utf8Count: 0)
    }
    public func appendStreamingDraft(anchor: StreamingDraftAnchor, messageID: UUID, cursor: StreamingDraftCursor,
                                     delta: String, receipt: InferenceReceipt?) async throws -> StreamingDraftCursor {
        .init(nextOrdinal: cursor.nextOrdinal + 1, utf8Count: cursor.utf8Count + delta.utf8.count)
    }
    public func saveStreamingDraft(
        anchor: StreamingDraftAnchor, messageID: UUID, content: String, receipt: InferenceReceipt?
    ) async throws {}

    public func discardStreamingDraft(sessionID: String, messageID: UUID) async {}

    @discardableResult public func recoverStreamingDrafts() async -> StreamingDraftRecoveryReport { .init() }
    public func replyRecoveryInventory() async throws -> ReplyRecoveryInventory { throw ReplyRecoveryError.unavailable }
    public func previewReplyRecovery(_ item: ReplyRecoveryItem) async throws -> ReplyRecoveryPreview { throw ReplyRecoveryError.unavailable }
    public func copyReplyRecoveryPreview(_ preview: ReplyRecoveryPreview) async throws -> String { throw ReplyRecoveryError.unavailable }
    public func exportReplyRecovery(_ item: ReplyRecoveryItem, to destination: URL) async throws { throw ReplyRecoveryError.unavailable }
    public func deleteReplyRecovery(_ item: ReplyRecoveryItem) async throws { throw ReplyRecoveryError.unavailable }
}

private func ensureLeaseAllowsWrite(_ lease: SessionWriteLease?) throws {
    if let lease, !lease.isValid {
        throw CancellationError()
    }
}

extension SessionStore: SessionStoring {}
