import Foundation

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
/// Stage-0 prototype (src/store.js). Writes go to a temp file and are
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
    private let encoder: JSONEncoder
    private let replaceItem: @Sendable (URL, URL) throws -> Void
    private let directoryLister: @Sendable (URL) throws -> [String]
    private let permissionSetter: @Sendable (String, Int) throws -> Void

    public init(directory: URL) {
        self.init(
            directory: directory,
            replaceItem: { destination, replacement in
                _ = try FileManager.default.replaceItemAt(
                    destination, withItemAt: replacement
                )
            },
            directoryLister: { directory in
                try FileManager.default.contentsOfDirectory(atPath: directory.path)
            },
            permissionSetter: { path, permissions in
                try FileManager.default.setAttributes(
                    [.posixPermissions: permissions], ofItemAtPath: path
                )
            }
        )
    }

    /// Internal seams for tests that need to verify permission, rollback,
    /// and directory-enumeration failures are surfaced instead of silently
    /// ignored.
    init(
        directory: URL,
        replaceItem: @escaping @Sendable (URL, URL) throws -> Void = { destination, replacement in
            _ = try FileManager.default.replaceItemAt(
                destination, withItemAt: replacement
            )
        },
        directoryLister: @escaping @Sendable (URL) throws -> [String] = { directory in
            try FileManager.default.contentsOfDirectory(atPath: directory.path)
        },
        permissionSetter: @escaping @Sendable (String, Int) throws -> Void
    ) {
        self.directory = directory
        self.replaceItem = replaceItem
        self.directoryLister = directoryLister
        self.permissionSetter = permissionSetter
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
        try ensureDirectory()
        let files = try directoryLister(directory)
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
        try ensureDirectory()
        let url = try path(for: id)
        guard let data = try? Data(contentsOf: url) else {
            throw SessionStoreError.notFound(id)
        }
        let decoded: SessionFileCodec.Decoded
        do {
            decoded = try SessionFileCodec.decode(data: data, id: id)
        } catch let error as SessionStoreError {
            throw error
        } catch {
            throw SessionStoreError.corrupt(id)
        }
        if decoded.needsRewrite {
            // Migrate legacy files through the same atomic replace path;
            // preserve original timestamps so migration does not reorder
            // the sidebar.
            try write(decoded.session, updateTimestamp: false)
        } else {
            // Existing current-schema files are tightened to owner-only as
            // they are loaded; a permission failure is an error, not ignored.
            try setPermissions(0o600, at: url)
        }
        return decoded.session
    }

    public func create(title: String = "New session", model: String? = nil) throws -> Session {
        try create(title: title, model: model, lease: nil)
    }

    public func create(
        title: String, model: String?, lease: SessionWriteLease?
    ) throws -> Session {
        try ensureWritable(lease)
        let session = Session(title: title, model: model)
        // Re-check immediately before touching disk: Stop on the main actor
        // can invalidate the lease while this actor method is running.
        try ensureWritable(lease)
        try save(session)
        return session
    }

    public func save(_ session: Session) throws {
        var updated = session
        updated.updatedAt = Date()
        try write(updated, updateTimestamp: false)
    }

    // MARK: - Streaming draft journal

    /// Durable checkpoints for an assistant reply that is still streaming.
    /// Kept outside the session JSON (a hidden subdirectory), so normal
    /// session reads, backups, and restores are unaffected until recovery.
    private struct StreamingDraftRecord: Codable {
        let sessionID: String
        let messageID: UUID
        let content: String
        let updatedAt: TimeInterval
    }

    private var draftsDirectory: URL {
        directory.appendingPathComponent(".streaming-drafts", isDirectory: true)
    }

    private func streamingDraftURL(for id: UUID) -> URL {
        draftsDirectory.appendingPathComponent("\(id.uuidString).json")
    }

    private func ensureDraftsDirectory() throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: draftsDirectory.path) {
            try fm.createDirectory(
                at: draftsDirectory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        }
        try setPermissions(0o700, at: draftsDirectory)
    }

    /// Atomically replace the checkpoint for one in-progress assistant reply.
    public func saveStreamingDraft(
        sessionID: String, messageID: UUID, content: String
    ) async throws {
        guard Self.isValidSessionID(sessionID) else {
            throw SessionStoreError.invalidID
        }
        try ensureDraftsDirectory()
        let record = StreamingDraftRecord(
            sessionID: sessionID,
            messageID: messageID,
            content: content,
            updatedAt: Date().timeIntervalSince1970
        )
        let data = try encoder.encode(record)
        let destination = streamingDraftURL(for: messageID)
        let temp = draftsDirectory.appendingPathComponent(
            ".\(messageID.uuidString).tmp"
        )
        let fm = FileManager.default
        do {
            try data.write(to: temp, options: .atomic)
            try setPermissions(0o600, at: temp)
            if fm.fileExists(atPath: destination.path) {
                try replaceItem(destination, temp)
            } else {
                try fm.moveItem(at: temp, to: destination)
            }
        } catch {
            try? fm.removeItem(at: temp)
            throw error
        }
    }

    public func discardStreamingDraft(sessionID: String, messageID: UUID) async {
        let fm = FileManager.default
        let destination = streamingDraftURL(for: messageID)
        try? fm.removeItem(at: destination)
        let temp = draftsDirectory.appendingPathComponent(
            ".\(messageID.uuidString).tmp"
        )
        try? fm.removeItem(at: temp)
        _ = sessionID
    }

    /// Convert any orphaned streaming checkpoints (left by an abrupt quit or
    /// crash) into interrupted assistant replies, preserving both the prompt
    /// and the partial text. Already-saved replies and deleted sessions have
    /// their stale journal entries removed instead of duplicating data.
    public func recoverStreamingDrafts() async {
        let fm = FileManager.default
        let dir = draftsDirectory
        guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else {
            return
        }
        let decoder = JSONDecoder()
        var records: [(url: URL, draft: StreamingDraftRecord)] = []
        for name in names.sorted() where name.hasSuffix(".json") {
            let url = dir.appendingPathComponent(name)
            guard let data = try? Data(contentsOf: url),
                  let draft = try? decoder.decode(StreamingDraftRecord.self, from: data)
            else { continue }
            records.append((url, draft))
        }
        records.sort {
            if $0.draft.updatedAt != $1.draft.updatedAt {
                return $0.draft.updatedAt < $1.draft.updatedAt
            }
            return $0.draft.messageID.uuidString < $1.draft.messageID.uuidString
        }
        for item in records {
            let draft = item.draft
            guard Self.isValidSessionID(draft.sessionID),
                  let sessionURL = try? path(for: draft.sessionID)
            else {
                try? fm.removeItem(at: item.url)
                continue
            }
            guard fm.fileExists(atPath: sessionURL.path) else {
                // The session was deleted while the draft was still around.
                try? fm.removeItem(at: item.url)
                continue
            }
            guard let session = try? load(id: draft.sessionID) else {
                // Keep the checkpoint if the session is temporarily unreadable.
                continue
            }
            if session.messages.contains(where: { $0.id == draft.messageID }) {
                // The reply reached disk before the app exited; just drop the journal.
                try? fm.removeItem(at: item.url)
                continue
            }
            let message = ChatMessage(
                id: draft.messageID,
                position: session.nextEvent,
                role: .assistant,
                content: draft.content,
                state: .interrupted
            )
            if (try? appendMessage(message, to: session)) != nil {
                try? fm.removeItem(at: item.url)
            }
        }
    }

    public func delete(id: String) throws {
        let url = try path(for: id)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw SessionStoreError.notFound(id)
        }
        try FileManager.default.removeItem(at: url)
        // A leftover temp file is not a session and must not be restored.
        try? FileManager.default.removeItem(at: temporaryURL(for: url))
    }

    /// Full Reset only touches files owned by this store. Never recurse,
    /// follow a symlink, or delete a different app's JSON or backup folder.
    public func removeAllSessions() throws {
        let manager = FileManager.default
        guard manager.fileExists(atPath: directory.path) else { return }
        let root = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard root.isDirectory == true, root.isSymbolicLink != true else {
            throw CocoaError(.fileReadNoPermission)
        }
        var files: [URL] = []
        for name in try directoryLister(directory) {
            let url = directory.appendingPathComponent(name)
            guard url.lastPathComponent == name else { continue }
            let id: String
            if ["json", "tmp"].contains(url.pathExtension) {
                id = url.deletingPathExtension().lastPathComponent
            } else if name.hasPrefix("."), let marker = name.range(of: ".rollback-"),
                      UUID(uuidString: String(name[marker.upperBound...])) != nil {
                // An interrupted atomic replacement can leave a copy of the chat.
                id = String(name[..<marker.lowerBound].dropFirst())
            } else { continue }
            guard Self.isValidSessionID(id) else { continue }
            let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard info.isRegularFile == true, info.isSymbolicLink != true else { continue }
            let data = try Data(contentsOf: url)
            guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  object["id"] as? String == id, object["messages"] is [Any],
                  object["nextEvent"] is NSNumber else { continue }
            files.append(url)
        }
        if manager.fileExists(atPath: draftsDirectory.path) {
            let info = try draftsDirectory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard info.isDirectory == true, info.isSymbolicLink != true else {
                throw CocoaError(.fileReadNoPermission)
            }
            for name in try manager.contentsOfDirectory(atPath: draftsDirectory.path) {
                let url = draftsDirectory.appendingPathComponent(name)
                guard url.lastPathComponent == name, url.pathExtension == "json",
                      let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent) else { continue }
                let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard info.isRegularFile == true, info.isSymbolicLink != true else { continue }
                let record = try JSONDecoder().decode(StreamingDraftRecord.self, from: Data(contentsOf: url))
                guard record.messageID == id else { continue }
                if unlink(url.path) != 0, errno != ENOENT {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
            }
        }
        for file in files {
            // Unlike removeItem, unlink cannot recursively delete a directory.
            if unlink(file.path) != 0, errno != ENOENT {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
    }

    // MARK: - Backup and restore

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
                try fm.copyItem(at: draftsDirectory, to: stage.appendingPathComponent(".streaming-drafts"))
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
                try fm.copyItem(at: savedDrafts, to: restoredDrafts)
                try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: restoredDrafts.path)
                for file in try fm.contentsOfDirectory(at: restoredDrafts, includingPropertiesForKeys: nil) {
                    try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
                }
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
        try appendMessage(message, to: session, lease: nil)
    }

    public func appendMessage(
        _ message: ChatMessage, to session: Session, lease: SessionWriteLease?
    ) throws -> Session {
        try ensureWritable(lease)
        let current = try load(id: session.id)
        if let existing = current.messages.first(where: { $0.id == message.id }) {
            guard existing.role == message.role,
                  existing.content == message.content,
                  existing.state == message.state
            else {
                throw SessionStoreError.conflict(session.id)
            }
            return current
        }
        guard matches(current, snapshot: session) else {
            throw SessionStoreError.conflict(session.id)
        }
        var updated = session
        var appended = message
        appended.position = updated.nextEvent
        updated.messages.append(appended)
        updated.nextEvent += 1
        // Re-check immediately before touching disk: Stop on the main actor
        // can invalidate the lease while this actor method is running.
        try ensureWritable(lease)
        try save(updated)
        return updated
    }

    public func appendUserMessage(to session: Session, content: String) throws -> Session {
        try appendUserMessage(to: session, content: content, lease: nil)
    }

    public func appendUserMessage(
        to session: Session, content: String, lease: SessionWriteLease?
    ) throws -> Session {
        try appendMessage(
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
        try appendAssistantMessage(to: session, content: content, state: state, lease: nil)
    }

    public func appendAssistantMessage(
        to session: Session,
        content: String,
        state: MessageState,
        lease: SessionWriteLease?
    ) throws -> Session {
        try appendMessage(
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

    /// Reject writes from a snapshot that no longer matches the stored
    /// session (next event position, title, or message identities).
    private func ensureUnchanged(_ session: Session) throws {
        let current = try load(id: session.id)
        guard matches(current, snapshot: session) else {
            throw SessionStoreError.conflict(session.id)
        }
    }

    private func matches(_ current: Session, snapshot: Session) -> Bool {
        current.nextEvent == snapshot.nextEvent
            && current.title == snapshot.title
            && current.messages.map(\.id) == snapshot.messages.map(\.id)
    }

    public func rename(_ session: Session, title: String) throws -> Session {
        // Renaming a stale snapshot must not erase messages appended while
        // the new title was being prepared.
        try ensureUnchanged(session)
        var updated = session
        updated.title = title
        try save(updated)
        return updated
    }

    // MARK: - Helpers

    private func write(_ session: Session, updateTimestamp: Bool) throws {
        guard session.schemaVersion >= 0 else {
            throw SessionStoreError.corrupt(session.id)
        }
        guard session.schemaVersion <= Self.supportedSchemaVersion else {
            throw SessionStoreError.unsupportedSchema(session.id, session.schemaVersion)
        }
        try ensureDirectory()
        var normalized = session
        normalized.schemaVersion = Self.supportedSchemaVersion
        if updateTimestamp { normalized.updatedAt = Date() }
        let data = try encoder.encode(normalized)
        let destination = try path(for: normalized.id)
        let temp = temporaryURL(for: destination)
        let fm = FileManager.default
        let destinationExisted = fm.fileExists(atPath: destination.path)
        var rollbackURL: URL?
        do {
            if destinationExisted {
                // Keep the previous version available until the final
                // permission check succeeds, so a post-replace permission
                // failure can roll back instead of reporting failure while
                // leaving the new bytes committed.
                let rollback = directory.appendingPathComponent(
                    ".\(normalized.id).rollback-\(UUID().uuidString)"
                )
                try fm.copyItem(at: destination, to: rollback)
                rollbackURL = rollback
            }
            try data.write(to: temp, options: .atomic)
            try setPermissions(0o600, at: temp)
            // Replace the destination atomically: a remove-then-move leaves a
            // window where a crash loses the previous version entirely.
            if destinationExisted {
                try replaceItem(destination, temp)
            } else {
                try fm.moveItem(at: temp, to: destination)
            }
        } catch {
            try? fm.removeItem(at: temp)
            if let rollbackURL { try? fm.removeItem(at: rollbackURL) }
            throw error
        }
        do {
            try setPermissions(0o600, at: destination)
        } catch let permissionError {
            do {
                if let rollbackURL {
                    try replaceItem(destination, rollbackURL)
                } else {
                    try fm.removeItem(at: destination)
                }
            } catch let rollbackError {
                let previous = rollbackURL.map {
                    "previous copy retained at \($0.path)"
                } ?? "no previous copy existed"
                throw SessionStoreError.writeOutcomeUncertain(
                    "\(destination.path): \(permissionError.localizedDescription); "
                        + "rollback failed: \(rollbackError.localizedDescription); "
                        + "\(previous)"
                )
            }
            try? fm.removeItem(at: temp)
            if let rollbackURL { try? fm.removeItem(at: rollbackURL) }
            throw permissionError
        }
        try? fm.removeItem(at: temp)
        if let rollbackURL { try? fm.removeItem(at: rollbackURL) }
    }

    private func ensureDirectory() throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: directory.path) {
            try fm.createDirectory(
                at: directory, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        }
        // Tighten pre-existing directories too, and surface failure instead of
        // silently claiming owner-only storage.
        try setPermissions(0o700, at: directory)
    }

    private func setPermissions(_ permissions: Int, at url: URL) throws {
        do {
            try permissionSetter(url.path, permissions)
        } catch {
            throw SessionStoreError.permissionFailed(
                url.path, error.localizedDescription
            )
        }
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
        guard Self.isValidSessionID(id) else {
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
            guard let sessionID = rawID as? String, sessionID == id else {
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
    }

    private struct RawMessage: Decodable {
        var id: UUID?
        var position: Int?
        var role: String?
        var content: String?
        var state: String?
        var at: String?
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
        guard let sessionID = raw.id, sessionID == id,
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
                at: at
            ))
            previousPosition = position
        }
        guard nextEvent > previousPosition else {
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
            messages: messages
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
    func appendUserMessage(
        to session: Session, content: String, lease: SessionWriteLease?
    ) async throws -> Session
    func appendAssistantMessage(
        to session: Session, content: String, state: MessageState,
        lease: SessionWriteLease?
    ) async throws -> Session
    func saveStreamingDraft(
        sessionID: String, messageID: UUID, content: String
    ) async throws
    func discardStreamingDraft(sessionID: String, messageID: UUID) async
    func recoverStreamingDrafts() async
}

extension SessionStoring {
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

    public func saveStreamingDraft(
        sessionID: String, messageID: UUID, content: String
    ) async throws {}

    public func discardStreamingDraft(sessionID: String, messageID: UUID) async {}

    public func recoverStreamingDrafts() async {}
}

private func ensureLeaseAllowsWrite(_ lease: SessionWriteLease?) throws {
    if let lease, !lease.isValid {
        throw CancellationError()
    }
}

extension SessionStore: SessionStoring {}
