import Foundation
import SwiftUI
import ChipmunkCore

/// Owns UI state for the chat screen and drives the store + Ollama client.
/// Stream completion rules match the Stage-0 prototype: a reply is saved as
/// `complete` only after an explicit Ollama `done` record with no malformed
/// lines; truncated streams save as `interrupted`, errors as `failed`.
@MainActor
final class ChatViewModel: ObservableObject {
    @Published var sessions: [SessionSummary] = []
    @Published var current: Session?
    @Published var models: [OllamaModel] = []
    @Published var selectedModel: String = ""
    @Published var connection: ConnectionState = .checking
    @Published var isStreaming = false
    @Published var draftReply = ""
    @Published var statusMessage = ""

    @Published var showRenameAlert = false
    @Published var renameText = ""
    @Published var showDeleteConfirm = false

    private let store: SessionStore
    private let client: OllamaClient
    private var streamTask: Task<Void, Never>?
    private var pendingRenameID: String?
    private var pendingDeleteID: String?
    /// An assistant reply whose save failed. It stays visible in the
    /// transcript in memory and is retried on the next send to the
    /// same session, instead of being silently dropped.
    private var pendingUnsavedReply: (sessionID: String, content: String, state: MessageState)?

    init(
        store: SessionStore = SessionStore(directory: SessionStore.defaultDirectory),
        client: OllamaClient = OllamaClient()
    ) {
        self.store = store
        self.client = client
        Task { await loadAll() }
    }

    // MARK: - Loading

    func loadAll() async {
        await refreshConnection()
        await refreshSessions()
        if current == nil, let first = sessions.first {
            await openSession(id: first.id)
        }
    }

    func refreshConnection() async {
        connection = await client.health()
        do {
            models = try await client.listModels()
            if selectedModel.isEmpty || !models.contains(where: { $0.name == selectedModel }) {
                selectedModel = models.first?.name ?? ""
            }
        } catch {
            statusMessage = "Could not list models: \(error.localizedDescription)"
        }
    }

    func refreshSessions() async {
        sessions = (try? await store.listSessions()) ?? []
    }

    // MARK: - Sessions

    func newSession() async {
        // Creating a session mid-stream would move `current` away from
        // the session the stream is writing to.
        guard !isStreaming else {
            statusMessage = "Wait for the reply to finish, or stop it first."
            return
        }
        do {
            let session = try await store.create(
                title: "New session",
                model: selectedModel.isEmpty ? nil : selectedModel
            )
            current = session
            await refreshSessions()
        } catch {
            statusMessage = "Could not create session: \(error.localizedDescription)"
        }
    }

    func openSession(id: String) async {
        guard !isStreaming else { return }
        do {
            current = try await store.load(id: id)
            // Restore a reply whose save failed: it only exists in memory
            // until the next send to this session retries persisting it.
            if let pending = pendingUnsavedReply, pending.sessionID == id, var restored = current {
                restored.messages.append(ChatMessage(
                    position: restored.nextEvent, role: .assistant,
                    content: pending.content, state: pending.state
                ))
                restored.nextEvent += 1
                current = restored
            }
            if let model = current?.model, !model.isEmpty {
                selectedModel = model
            }
            await refreshSessions()
        } catch {
            statusMessage = "Could not open session: \(error.localizedDescription)"
        }
    }

    func requestRename(id: String) {
        pendingRenameID = id
        renameText = sessions.first(where: { $0.id == id })?.title ?? ""
        showRenameAlert = true
    }

    func confirmRename() {
        guard let id = pendingRenameID else { return }
        // Session changes while a reply is in flight would be overwritten
        // when the stream saves its captured snapshot.
        guard !isStreaming else {
            statusMessage = "Wait for the reply to finish, or stop it first."
            pendingRenameID = nil
            return
        }
        Task {
            do {
                let session = try await store.load(id: id)
                _ = try await store.rename(session, title: renameText)
                if current?.id == id {
                    current = try await store.load(id: id)
                }
                await refreshSessions()
            } catch {
                statusMessage = "Rename failed: \(error.localizedDescription)"
            }
        }
        pendingRenameID = nil
    }

    func requestDelete(id: String) {
        pendingDeleteID = id
        showDeleteConfirm = true
    }

    func confirmDelete() {
        guard let id = pendingDeleteID else { return }
        // Deleting the session a stream is writing to would resurrect it
        // when the stream saves its captured snapshot.
        guard !isStreaming else {
            statusMessage = "Wait for the reply to finish, or stop it first."
            pendingDeleteID = nil
            return
        }
        Task {
            do {
                try await store.delete(id: id)
                if current?.id == id { current = nil }
                await refreshSessions()
                if current == nil, let first = sessions.first {
                    await openSession(id: first.id)
                }
            } catch {
                statusMessage = "Delete failed: \(error.localizedDescription)"
            }
        }
        pendingDeleteID = nil
    }

    // MARK: - Chat

    func send(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isStreaming else { return }
        // Claim the stream synchronously: `isStreaming` must be true before
        // the first await, or two quick sends both start from the same
        // session snapshot and share draftReply / streamTask.
        isStreaming = true
        Task { await sendAsync(trimmed) }
    }

    private func sendAsync(_ text: String) async {
        do {
            var session: Session
            if let current {
                // Reload so a session deleted since the snapshot is not
                // resurrected by the append.
                session = try await store.load(id: current.id)
                // A previous reply may only exist in memory if its save
                // failed. Retry persisting it before sending anything new.
                if let pending = pendingUnsavedReply, pending.sessionID == session.id {
                    var retry = session
                    retry.messages.append(ChatMessage(
                        position: retry.nextEvent, role: .assistant,
                        content: pending.content, state: pending.state
                    ))
                    retry.nextEvent += 1
                    do {
                        try await store.save(retry)
                        pendingUnsavedReply = nil
                        session = retry
                    } catch {
                        isStreaming = false
                        statusMessage = "Previous reply could not be saved: \(error.localizedDescription)"
                        return
                    }
                }
            } else {
                session = try await store.create(
                    title: "New session",
                    model: selectedModel.isEmpty ? nil : selectedModel
                )
            }
            session = try await store.appendUserMessage(to: session, content: text)
            current = session
            await refreshSessions()

            let model = selectedModel.isEmpty ? (session.model ?? "") : selectedModel
            guard !model.isEmpty else {
                statusMessage = "Pick a model first."
                isStreaming = false
                return
            }
            session.model = model
            draftReply = ""
            statusMessage = "streaming…"
            streamTask = Task { [weak self] in
                await self?.streamReply(session: session, model: model)
            }
        } catch {
            isStreaming = false
            statusMessage = "Could not save message: \(error.localizedDescription)"
        }
    }

    /// Persist the assistant reply. If the write fails, keep the reply
    /// visible in the transcript in memory and surface the error instead
    /// of silently dropping the generated answer.
    private func saveAssistantMessage(
        to session: Session, content: String, state: MessageState
    ) async -> Bool {
        do {
            _ = try await store.appendAssistantMessage(
                to: session, content: content, state: state
            )
            if pendingUnsavedReply?.sessionID == session.id {
                pendingUnsavedReply = nil
            }
            return true
        } catch {
            pendingUnsavedReply = (session.id, content, state)
            statusMessage = "Reply could not be saved: \(error.localizedDescription)"
            if current?.id == session.id {
                var updated = current!
                updated.messages.append(ChatMessage(
                    position: updated.nextEvent, role: .assistant,
                    content: content, state: state
                ))
                updated.nextEvent += 1
                current = updated
            }
            return false
        }
    }

    private func streamReply(session: Session, model: String) async {
        var saveFailed = false
        do {
            let result = try await client.streamChat(
                model: model,
                messages: session.messages
            ) { token in
                await MainActor.run { [weak self] in
                    self?.draftReply += token
                }
            }
            // streamChat only returns after a `done` record.
            let finalText = draftReply
            if result.malformed > 0 {
                saveFailed = !(await saveAssistantMessage(
                    to: session, content: finalText, state: .failed
                ))
                if !saveFailed {
                    statusMessage = "stream contained \(result.malformed) malformed line(s)"
                }
            } else {
                saveFailed = !(await saveAssistantMessage(
                    to: session, content: finalText, state: .complete
                ))
                if !saveFailed { statusMessage = "done" }
            }
        } catch is CancellationError {
            saveFailed = !(await saveAssistantMessage(
                to: session, content: draftReply, state: .interrupted
            ))
            if !saveFailed { statusMessage = "stopped" }
        } catch let ollamaError as OllamaError {
            if case .incomplete = ollamaError {
                saveFailed = !(await saveAssistantMessage(
                    to: session, content: draftReply, state: .interrupted
                ))
                if !saveFailed {
                    statusMessage = "stream ended without completion record"
                }
            } else {
                saveFailed = !(await saveAssistantMessage(
                    to: session, content: draftReply, state: .failed
                ))
                if !saveFailed { statusMessage = ollamaError.localizedDescription }
            }
        } catch {
            saveFailed = !(await saveAssistantMessage(
                to: session, content: draftReply, state: .failed
            ))
            if !saveFailed { statusMessage = error.localizedDescription }
        }
        draftReply = ""
        isStreaming = false
        streamTask = nil
        await refreshSessions()
        // Only reload from disk when the save succeeded; on failure the
        // reply is kept in `current` in memory (see saveAssistantMessage).
        if !saveFailed, let fresh = try? await store.load(id: session.id) {
            current = fresh
        }
    }

    func stop() {
        streamTask?.cancel()
    }
}
