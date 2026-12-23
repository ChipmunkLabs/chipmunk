import Foundation

public enum SessionStoreError: Error, LocalizedError {
    case invalidID
    case notFound(String)
    case corrupt(String)
    case unsupportedSchema(String, Int)
    case conflict(String)

    public var errorDescription: String? {
        switch self {
        case .invalidID: return "invalid session id"
        case .notFound(let id): return "session not found: \(id)"
        case .corrupt(let id): return "session file is unreadable: \(id)"
        case .unsupportedSchema(let id, let version):
            return "session \(id) uses schema version \(version), newer than supported"
        case .conflict(let id): return "session changed while saving: \(id)"
        }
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
    /// misread.
    public static let supportedSchemaVersion = 1

    private let directory: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(directory: URL) {
        self.directory = directory
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        self.encoder = enc
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        self.decoder = dec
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
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let files = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        var summaries: [SessionSummary] = []
        for file in files where file.hasSuffix(".json") {
            guard let session = try? load(id: String(file.dropLast(5))) else { continue }
            summaries.append(SessionSummary(
                id: session.id,
                title: session.title,
                model: session.model,
                messageCount: session.messages.count,
                updatedAt: session.updatedAt
            ))
        }
        summaries.sort { $0.updatedAt > $1.updatedAt }
        return summaries
    }

    public func load(id: String) throws -> Session {
        let url = try path(for: id)
        guard let data = try? Data(contentsOf: url) else {
            throw SessionStoreError.notFound(id)
        }
        do {
            let session = try decoder.decode(Session.self, from: data)
            guard session.schemaVersion <= Self.supportedSchemaVersion else {
                throw SessionStoreError.unsupportedSchema(id, session.schemaVersion)
            }
            return session
        } catch let error as SessionStoreError {
            throw error
        } catch {
            throw SessionStoreError.corrupt(id)
        }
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
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var updated = session
        updated.updatedAt = Date()
        let data = try encoder.encode(updated)
        let destination = try path(for: updated.id)
        let temp = destination.deletingPathExtension().appendingPathExtension("tmp")
        try data.write(to: temp, options: .atomic)
        // Replace the destination atomically: a remove-then-move leaves a
        // window where a crash loses the previous version entirely.
        do {
            if FileManager.default.fileExists(atPath: destination.path) {
                _ = try FileManager.default.replaceItemAt(destination, withItemAt: temp)
            } else {
                try FileManager.default.moveItem(at: temp, to: destination)
            }
        } catch {
            try? FileManager.default.removeItem(at: temp)
            throw error
        }
    }

    public func delete(id: String) throws {
        let url = try path(for: id)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw SessionStoreError.notFound(id)
        }
        try FileManager.default.removeItem(at: url)
    }

    // MARK: - Message helpers (persist the whole session, return updated copy)

    /// Appends an existing message (preserving its ID) to `session`, but only
    /// if the stored session still matches that snapshot. A stale snapshot
    /// (for example a stopped setup write racing with a newer action) is
    /// rejected with `conflict` instead of overwriting newer transcript
    /// state.
    public func appendMessage(_ message: ChatMessage, to session: Session) throws -> Session {
        try appendMessage(message, to: session, lease: nil)
    }

    public func appendMessage(
        _ message: ChatMessage, to session: Session, lease: SessionWriteLease?
    ) throws -> Session {
        try ensureWritable(lease)
        try ensureUnchanged(session)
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
        guard current.nextEvent == session.nextEvent,
              current.title == session.title,
              current.messages.map(\.id) == session.messages.map(\.id)
        else {
            throw SessionStoreError.conflict(session.id)
        }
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

    private func path(for id: String) throws -> URL {
        // IDs are generated; guard against path traversal anyway.
        guard !id.isEmpty,
              id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" })
        else {
            throw SessionStoreError.invalidID
        }
        return directory.appendingPathComponent("\(id).json")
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
}

private func ensureLeaseAllowsWrite(_ lease: SessionWriteLease?) throws {
    if let lease, !lease.isValid {
        throw CancellationError()
    }
}

extension SessionStore: SessionStoring {}
