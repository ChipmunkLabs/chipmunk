import Foundation

public enum SessionStoreError: Error, LocalizedError {
    case invalidID
    case notFound(String)
    case corrupt(String)
    case unsupportedSchema(String, Int)

    public var errorDescription: String? {
        switch self {
        case .invalidID: return "invalid session id"
        case .notFound(let id): return "session not found: \(id)"
        case .corrupt(let id): return "session file is unreadable: \(id)"
        case .unsupportedSchema(let id, let version):
            return "session \(id) uses schema version \(version), newer than supported"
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
        let session = Session(title: title, model: model)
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

    public func appendUserMessage(to session: Session, content: String) throws -> Session {
        var updated = session
        updated.messages.append(ChatMessage(
            position: updated.nextEvent,
            role: .user,
            content: content,
            state: .complete
        ))
        updated.nextEvent += 1
        try save(updated)
        return updated
    }

    public func appendAssistantMessage(
        to session: Session,
        content: String,
        state: MessageState
    ) throws -> Session {
        var updated = session
        updated.messages.append(ChatMessage(
            position: updated.nextEvent,
            role: .assistant,
            content: content,
            state: state
        ))
        updated.nextEvent += 1
        try save(updated)
        return updated
    }

    public func rename(_ session: Session, title: String) throws -> Session {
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
