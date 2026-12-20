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
        Task {
            do {
                if let session = try await store.load(id: id) {
                    _ = try await store.rename(session, title: renameText)
                    if current?.id == id {
                        current = try await store.load(id: id)
                    }
                    await refreshSessions()
                }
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
        Task { await sendAsync(trimmed) }
    }

    private func sendAsync(_ text: String) async {
        do {
            var session: Session
            if let current {
                session = current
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
                return
            }
            session.model = model
            isStreaming = true
            draftReply = ""
            statusMessage = "streaming…"
            streamTask = Task { [weak self] in
                await self?.streamReply(session: session, model: model)
            }
        } catch {
            statusMessage = "Could not save message: \(error.localizedDescription)"
        }
    }

    private func streamReply(session: Session, model: String) async {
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
                _ = try? await store.appendAssistantMessage(
                    to: session, content: finalText, state: .failed
                )
                statusMessage = "stream contained \(result.malformed) malformed line(s)"
            } else {
                _ = try? await store.appendAssistantMessage(
                    to: session, content: finalText, state: .complete
                )
                statusMessage = "done"
            }
        } catch is CancellationError {
            _ = try? await store.appendAssistantMessage(
                to: session, content: draftReply, state: .interrupted
            )
            statusMessage = "stopped"
        } catch let ollamaError as OllamaError {
            if case .incomplete = ollamaError {
                _ = try? await store.appendAssistantMessage(
                    to: session, content: draftReply, state: .interrupted
                )
                statusMessage = "stream ended without completion record"
            } else {
                _ = try? await store.appendAssistantMessage(
                    to: session, content: draftReply, state: .failed
                )
                statusMessage = ollamaError.localizedDescription
            }
        } catch {
            _ = try? await store.appendAssistantMessage(
                to: session, content: draftReply, state: .failed
            )
            statusMessage = error.localizedDescription
        }
        draftReply = ""
        isStreaming = false
        streamTask = nil
        await refreshSessions()
        if let fresh = try? await store.load(id: session.id) {
            current = fresh
        }
    }

    func stop() {
        streamTask?.cancel()
    }
}
