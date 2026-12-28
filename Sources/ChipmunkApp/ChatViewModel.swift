import Foundation
import SwiftUI
import ChipmunkCore

/// User-facing error shown in the detail pane. Keeps the summary, helpful
/// guidance, and optional underlying detail separate so the UI can present
/// the failure without exposing a raw status string as the main message.
struct ChatErrorNotice: Equatable {
    enum Action: Equatable {
        case retryLastReply
        case retryConnection
        case reloadSessions
    }

    var title: String
    var message: String
    var detail: String?
    var action: Action?
}

/// Owns UI state for the chat screen and drives the store and local model client.
/// Stream completion rules match the Stage-0 prototype: a reply is saved as
/// `complete` only after an explicit finish record with no malformed
/// lines; truncated streams save as `interrupted`, errors as `failed`.
@MainActor
final class ChatViewModel: ObservableObject {
    @Published var sessions: [SessionSummary] = []
    @Published var projects: ChatProjects {
        didSet {
            if projects != oldValue { projects.save(to: preferences) }
        }
    }
    private let preferences: UserDefaults?
    @Published var current: Session?
    @Published var models: [ModelInfo] = []
    @Published var selectedModel: String = ""
    @Published private var effortByModel: [String: String] = [:]

    var selectedModelInfo: ModelInfo? { models.first { $0.name == selectedModel } }

    var selectedEffort: String? {
        guard let info = selectedModelInfo else { return nil }
        if let chosen = effortByModel[info.name], info.effortLevels.contains(chosen) { return chosen }
        return info.defaultEffort
    }

    func selectEffort(_ level: String) {
        guard canPickModel, selectedModelInfo?.effortLevels.contains(level) == true else { return }
        effortByModel[selectedModel] = level
    }

    @Published var connection: ConnectionState = .checking
    let chip = ChipConversation()
    @Published private var chipTask: Task<Void, Never>?
    var isChipStreaming: Bool { chipTask != nil }
    var isGenerating: Bool { isStreaming || isChipStreaming }
    @Published var isStreaming = false
    @Published var draftReply = ""
    /// Composer text. Owned by the view model so Stop during setup can put
    /// a Send prompt back when its user-message write never reached disk.
    @Published var draftPrompt = ""
    @Published var statusMessage = ""
    @Published private var activeNotice: ChatErrorNotice?
    @Published private var dismissedReplyID: UUID?

    // Keep actionable errors first. Once cleared, the current session's
    // in-memory reply still needs a warning until it reaches disk.
    var errorNotice: ChatErrorNotice? {
        if let activeNotice { return activeNotice }
        guard let current, let pending = pendingUnsavedReplies[current.id],
              pending.message.id != dismissedReplyID else { return nil }
        return ChatErrorNotice(
            title: "Couldn't save reply",
            message: "This reply is only in memory. Copy it before quitting. Your next message in this session will retry saving it.",
            detail: pending.detail,
            action: nil
        )
    }

    /// Incremented when the composer should receive keyboard focus, such as
    /// after a new session is created or the Send button is clicked. The
    /// view observes this instead of focusing on every session switch so
    /// sidebar keyboard navigation keeps focus.
    @Published private(set) var composerFocusRequest = 0

    @Published var showRenameAlert = false
    @Published var renameText = ""
    @Published var showDeleteConfirm = false

    private let store: any SessionStoring
    private static let endpointKey = "customLocalAPI.v1"
    private static let keyFileKey = "localAPIKeyFile.v1"
    private let credentials: LocalCredentials
    @Published private(set) var keyFile: APIKeyFile?
    @Published private(set) var hasAPIKey = false
    @Published private(set) var credentialIssue: String?
    @Published private(set) var changingProvider = false
    @Published private(set) var resetting = false
    @Published private(set) var resetEpoch = 0
    @Published private(set) var endpoint: LocalAPIEndpoint?
    @Published private(set) var discoveringModels = false
    private var discoveryEpoch = 0
    private var client: OMLXClient?
    /// The task running the whole generation: setup, streaming, and
    /// completion. Cancelling it at any phase makes Stop effective; setup
    /// and stream phases handle cancellation differently below.
    private var generationTask: Task<Void, Never>?
    /// Synchronous claim that only one generation (send or retry)
    /// runs at a time. Taken before the first await in `send` /
    /// `retryLastReply`, released by `finishGeneration(token:)` or by a
    /// synchronous setup stop.
    private var generationClaim = GenerationClaim()
    private var generationCounter = 0
    /// Token of the active generation, if any. A token guards setup and
    /// completion continuations so a stopped/stale generation cannot touch
    /// a newer generation's state.
    private var activeGeneration: Int?
    /// Lease passed to every store write of the active generation. Stop
    /// during setup invalidates it synchronously before releasing the claim.
    private var activeWriteLease: SessionWriteLease?
    private enum GenerationPhase {
        case idle
        case setup
        case streaming
    }
    private var generationPhase = GenerationPhase.idle
    /// Monotonic epoch for sidebar refreshes. Older refreshes that finish
    /// after a newer one are ignored instead of overwriting `sessions`.
    private var sessionsRefreshEpoch = 0
    /// Monotonic epoch for session navigation, deletes, and generation
    /// starts. Async open/new/rename/reconcile results check it before
    /// replacing `current`, so a late load cannot switch away from a newer
    /// choice, resurrect a deleted session, or disturb an active generation.
    private var sessionEpoch = 0
    /// True while a delete task is in flight. Starting a generation then
    /// could save a reply into a session that is about to be removed.
    private var isDeletingSession = false
    private var pendingRenameID: String?
    private var pendingDeleteID: String?
    /// Assistant replies whose save failed, keyed by session. Each stays
    /// visible in the transcript in memory and is retried on the next send
    /// to that session, instead of being silently dropped. The full message
    /// (including its ID) is kept so concurrent retry attempts can detect
    /// that it was already persisted instead of appending a duplicate.
    @Published private var pendingUnsavedReplies: [String: (message: ChatMessage, detail: String)] = [:]
    /// Prompt being sent by the active generation (nil for Retry), and
    /// whether that user-message write has been observed to succeed.
    private var activeSendPrompt: String?
    private var activeSendPromptPersisted = false
    /// A prompt restored into `draftPrompt` by a setup Stop. If the stopped
    /// write turns out to have reached disk, retract only this untouched
    /// restored text so the prompt is not duplicated in the transcript and
    /// composer.
    private var restoredDraftPrompt: (token: Int, text: String)?
    /// A streaming reply is checkpointed to a durable journal so abrupt app
    /// exit cannot lose the partial answer. The same message ID is reused
    /// for the final saved message, which makes recovery idempotent.
    private struct ActiveStreamingDraft {
        let token: Int
        let sessionID: String
        let messageID: UUID
        var lastCheckpointAt: Date?
        var lastAttemptedContent: String
        var lastSavedContent: String
    }
    private var activeStreamingDraft: ActiveStreamingDraft?

    init(
        store: any SessionStoring = SessionStore(directory: SessionStore.defaultDirectory),
        client: OMLXClient? = nil,
        preferences: UserDefaults? = nil,
        credentials: LocalCredentials = LocalCredentials(),
        autoLoad: Bool = true
    ) {
        self.store = store
        let saved = preferences?.string(forKey: Self.endpointKey).flatMap(LocalAPIEndpoint.init)
        self.credentials = credentials
        let reference = preferences?.data(forKey: Self.keyFileKey)
        self.keyFile = reference.flatMap { try? PropertyListDecoder().decode(APIKeyFile.self, from: $0) }
        self.hasAPIKey = reference != nil
        self.endpoint = saved
        // Defer Keychain access until discovery. Never silently downgrade
        // to keyless access if the saved file cannot be opened.
        self.client = reference == nil ? (saved.map { OMLXClient(endpoint: $0) } ?? client) : nil
        self.preferences = preferences
        projects = ChatProjects.load(from: preferences)
        if self.client == nil { connection = .unavailable }
        if autoLoad {
            Task { await loadAll() }
        }
    }

    // MARK: - Loading

    func loadAll() async {
        let epoch = sessionEpoch
        await store.recoverStreamingDrafts()
        await refreshConnection()
        await refreshSessions()
        // If the user already started a navigation or generation while the
        // initial load was in flight, that newer action owns the session.
        guard epoch == sessionEpoch, current == nil, let first = sessions.first else {
            return
        }
        await openSession(id: first.id)
    }

    /// A nil token refreshes this endpoint, an empty one explicitly forgets
    /// its credential. Switching addresses never reuses the previous token.
    func applyEndpoint(
        _ newValue: LocalAPIEndpoint?, apiKey: String? = nil, saveIn folder: URL? = nil,
        session: URLSession? = nil
    ) async {
        guard !isGenerating, activeGeneration == nil, !changingProvider, !resetting else { return }
        if newValue != endpoint || apiKey != nil || newValue == nil {
            changingProvider = true
            discoveryEpoch += 1
            discoveringModels = false
            var replacement: APIKeyFile?
            let token = newValue == nil || apiKey?.isEmpty == true ? nil : apiKey
            do {
                if let token, let newValue {
                    try LocalCredentials.validate(token)
                    if let folder {
                        replacement = try await credentials.save(token, for: newValue, in: folder)
                    }
                }
                let encoded = try replacement.map { try PropertyListEncoder().encode($0) }
                if let keyFile { try await credentials.forget(keyFile) }
                preferences?.set(encoded, forKey: Self.keyFileKey)
            } catch {
                if let replacement { try? await credentials.forget(replacement) }
                credentialIssue = error.localizedDescription
                changingProvider = false
                return
            }
            keyFile = replacement
            hasAPIKey = token != nil
            credentialIssue = nil
            if newValue != endpoint {
                effortByModel.removeAll()
                // Never carry a Chip conversation into a different provider.
                // Keep a draft typed before the first connection.
                if endpoint != nil { chip.clear() }
                chip.modelID = ""
            }
            endpoint = newValue
            preferences?.set(newValue?.url.absoluteString, forKey: Self.endpointKey)
            client = newValue.map { OMLXClient(endpoint: $0, apiKey: token, session: session) }
            models = []
            selectedModel = ""
            connection = .checking
            clearErrorNotice(matching: .retryConnection)
            changingProvider = false
        }
        await refreshConnection(session: session)
    }

    func refreshConnection(session: URLSession? = nil) async {
        guard !resetting, !changingProvider else { return }
        discoveryEpoch += 1
        let epoch = discoveryEpoch
        if client == nil, let endpoint, hasAPIKey {
            discoveringModels = true
            do {
                guard let keyFile else { throw CredentialError.unavailable }
                let token = try await credentials.load(keyFile, for: endpoint)
                guard epoch == discoveryEpoch else { return }
                client = OMLXClient(endpoint: endpoint, apiKey: token, session: session)
                credentialIssue = nil
            } catch {
                guard epoch == discoveryEpoch else { return }
                discoveringModels = false
                connection = .unavailable
                credentialIssue = error.localizedDescription
                reportError(title: "Couldn’t open API key", message: error.localizedDescription,
                            action: .retryConnection, status: "")
                return
            }
        }
        guard let client else {
            discoveringModels = false
            connection = .unavailable
            return
        }
        discoveringModels = true
        defer { if epoch == discoveryEpoch { discoveringModels = false } }
        if endpoint == nil {
            let health = await client.health()
            guard epoch == discoveryEpoch else { return }
            connection = health
        }
        do {
            let discovered = try await client.listModels()
            guard epoch == discoveryEpoch else { return }
            credentialIssue = nil
            var names = Set<String>()
            models = discovered.filter { !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && names.insert($0.name).inserted }
            if endpoint != nil || !connection.isConnected {
                connection = .connected(model: models.first?.name ?? "")
            }
            if selectedModel.isEmpty || !models.contains(where: { $0.name == selectedModel }) {
                selectedModel = models.first?.name ?? ""
            }
            // Pin the initial choice. A refresh must not silently switch Chip
            // to another model if the chosen one disappears.
            if endpoint != nil, chip.modelID.isEmpty { chip.modelID = selectedModel }
            clearErrorNotice(matching: .retryConnection)
        } catch {
            guard epoch == discoveryEpoch else { return }
            if endpoint != nil {
                connection = .unavailable
                models = []
                selectedModel = ""
            }
            let failure = modelFailureNotice(for: error)
            reportError(
                title: "Couldn't load models",
                message: failure.message,
                detail: failure.detail,
                action: .retryConnection,
                status: "Could not list models: \(error.localizedDescription)"
            )
        }
    }

    var canReset: Bool {
        !resetting && !changingProvider && !isGenerating && activeGeneration == nil && !isDeletingSession
    }

    /// The settings view confirms intent before invoking this operation.
    /// Invalidate in-flight reads so stale results cannot repopulate the UI.
    func fullReset() async throws {
        guard canReset, let store = store as? SessionStore else { throw CocoaError(.fileWriteUnknown) }
        resetting = true
        defer { resetting = false }
        sessionEpoch += 1
        sessionsRefreshEpoch += 1
        discoveryEpoch += 1
        discoveringModels = false
        if let keyFile { try await credentials.forget(keyFile) }
        client = nil
        endpoint = nil
        chip.clear()
        chip.modelID = ""
        effortByModel.removeAll()
        keyFile = nil
        hasAPIKey = false
        credentialIssue = nil
        preferences?.removeObject(forKey: Self.keyFileKey)
        preferences?.removeObject(forKey: Self.endpointKey)
        models = []
        selectedModel = ""
        connection = .unavailable
        do {
            try await store.removeAllSessions()
        } catch {
            current = nil
            await refreshSessions()
            throw error
        }
        sessions = []
        current = nil
        projects = ChatProjects()
        for key in [ChatProjects.key, "appearance", "accentTheme",
                    WorkspaceLogo.manualKey, WorkspaceLogo.automaticKey] {
            preferences?.removeObject(forKey: key)
        }
        pendingUnsavedReplies = [:]
        pendingRenameID = nil
        pendingDeleteID = nil
        showDeleteConfirm = false
        showRenameAlert = false
        renameText = ""
        activeSendPrompt = nil
        restoredDraftPrompt = nil
        draftPrompt = ""
        draftReply = ""
        dismissedReplyID = nil
        activeNotice = nil
        statusMessage = ""
        resetEpoch += 1
    }

    /// Refresh sidebar summaries. Refreshes are ordered by a monotonic epoch
    /// so a late-returning list from an older generation's completion cannot
    /// overwrite a newer session open/send/retry refresh.
    func refreshSessions() async {
        sessionsRefreshEpoch += 1
        let epoch = sessionsRefreshEpoch
        do {
            let list = try await store.listSessions()
            guard epoch == sessionsRefreshEpoch else { return }
            sessions = list
            clearErrorNotice(matching: .reloadSessions)
        } catch {
            // Keep the last known sidebar instead of replacing it with an
            // empty list when listing fails (for example, a permission error).
            guard epoch == sessionsRefreshEpoch else { return }
            reportError(
                title: "Couldn't load sessions",
                message: "The session list may be out of date. Check access to the session folder and try again.",
                detail: error.localizedDescription,
                action: .reloadSessions,
                status: "Could not load sessions: \(error.localizedDescription)"
            )
        }
    }

    /// Suggestions are drafts. Preserve anything the user has already typed.
    func insertSuggestion(_ prompt: String) {
        guard !isStreaming, !resetting, current?.messages.isEmpty ?? true else { return }
        if draftPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            draftPrompt = prompt
        } else if !draftPrompt.hasSuffix(prompt) {
            draftPrompt += "\n\n" + prompt
        }
        requestComposerFocus()
    }

    func requestComposerFocus() {
        composerFocusRequest += 1
    }

    func dismissError() {
        if activeNotice == nil {
            dismissedReplyID = current.flatMap { pendingUnsavedReplies[$0.id]?.message.id }
        }
        activeNotice = nil
        statusMessage = ""
    }

    /// Update a non-error status line. Errors are presented separately via
    /// `reportError` so the UI can give them stronger visual treatment.
    /// A model-discovery error stays relevant through streaming/stop status
    /// changes until it is dismissed or refreshed successfully.
    private func setStatus(
        _ message: String, preserving actionToKeep: ChatErrorNotice.Action? = nil
    ) {
        if let actionToKeep {
            clearErrorNotice(preserving: actionToKeep)
        } else {
            activeNotice = nil
        }
        statusMessage = message
    }

    private func reportError(
        title: String,
        message: String,
        detail: String? = nil,
        action: ChatErrorNotice.Action? = nil,
        status: String
    ) {
        let trimmedDetail = detail?.trimmingCharacters(in: .whitespacesAndNewlines)
        activeNotice = ChatErrorNotice(
            title: title,
            message: message,
            detail: (trimmedDetail?.isEmpty ?? true) ? nil : trimmedDetail,
            action: action
        )
        statusMessage = status
    }

    /// Clear the active error after an unrelated action completed, except for
    /// a model-discovery error that remains relevant until it is dismissed or
    /// refreshed successfully.
    private func clearErrorNotice(preserving actionToKeep: ChatErrorNotice.Action) {
        guard let errorNotice, errorNotice.action != actionToKeep else { return }
        self.activeNotice = nil
        statusMessage = ""
    }

    private func clearErrorNotice(matching action: ChatErrorNotice.Action? = nil) {
        guard let activeNotice else { return }
        if let action, activeNotice.action != action { return }
        self.activeNotice = nil
        statusMessage = ""
    }

    private func modelFailureNotice(
        for error: Error
    ) -> (title: String, message: String, detail: String?) {
        guard let serverError = error as? ModelServerError else {
            return (
                "Model request failed",
                "The local model request couldn't be completed. Try again.",
                error.localizedDescription
            )
        }
        switch serverError {
        case .httpStatus(let code, let detail):
            let technicalDetail = detail.isEmpty ? "HTTP \(code)" : "HTTP \(code): \(detail)"
            switch code {
            case 401, 403:
                return (
                    endpoint == nil ? "oMLX rejected the request" : "Local API rejected the request",
                    endpoint == nil
                        ? "Check the API key in ~/.omlx/settings.json, then retry."
                        : "Check the API key in Settings → Local API, then reconnect.",
                    technicalDetail
                )
            case 404:
                return (
                    "Model not found",
                    "The selected model isn't available from the local API. Choose another model, then retry.",
                    technicalDetail
                )
            case 500...599:
                return (
                    endpoint == nil ? "oMLX server error" : "Local API server error",
                    "The local model server reported an error. Check its logs, then retry.",
                    technicalDetail
                )
            default:
                return (
                    "Model request failed",
                    "The local model server couldn't complete the request. Try again.",
                    technicalDetail
                )
            }
        case .transport(let message):
            return (
                endpoint == nil ? "Couldn't reach oMLX" : "Couldn't reach the local API",
                "Make sure the local model server is running, then retry.",
                message
            )
        case .incomplete:
            return (
                "Reply interrupted",
                "The local server closed the stream before finishing. Partial text was kept; retry to generate a new reply.",
                nil
            )
        }
    }

    // MARK: - Sessions

    func newSession(in projectID: UUID? = nil, folder: ProjectFolder? = nil) async {
        guard !resetting else { return }
        // Creating a session mid-stream would move `current` away from
        // the session the stream is writing to.
        guard !isStreaming, activeGeneration == nil else {
            setStatus("Wait for the reply to finish, or stop it first.", preserving: .retryConnection)
            return
        }
        sessionEpoch += 1
        let epoch = sessionEpoch
        do {
            let session = try await store.create(
                title: "New session",
                model: selectedModel.isEmpty ? nil : selectedModel
            )
            guard epoch == sessionEpoch, !isStreaming, activeGeneration == nil else {
                // A newer navigation or generation superseded this create:
                // remove the unused empty session instead of leaving it behind.
                try? await store.delete(id: session.id)
                await refreshSessions()
                return
            }
            clearErrorNotice(preserving: .retryConnection)
            if let projectID { projects.move(session.id, to: projectID) }
            else if let folder { projects.assign(folder, toChat: session.id) }
            current = session
            requestComposerFocus()
            await refreshSessions()
        } catch {
            guard epoch == sessionEpoch, !isStreaming, activeGeneration == nil else { return }
            reportError(
                title: "Couldn't create session",
                message: "The session wasn't created. Check that the sessions folder is writable, then try again.",
                detail: error.localizedDescription,
                status: "Could not create session: \(error.localizedDescription)"
            )
        }
    }

    func openSession(id: String) async {
        guard !resetting, !isDeletingSession, !isStreaming, activeGeneration == nil else { return }
        sessionEpoch += 1
        let epoch = sessionEpoch
        do {
            let loaded = try await store.load(id: id)
            guard epoch == sessionEpoch, !isStreaming, activeGeneration == nil else { return }
            // Restore a reply whose save failed: it only exists in memory
            // until the next send to this session retries persisting it.
            clearErrorNotice(preserving: .retryConnection)
            dismissedReplyID = nil
            current = restoringPendingReply(into: loaded)
            if client != nil, let model = current?.model, !model.isEmpty,
               (endpoint == nil && models.isEmpty) || models.contains(where: { $0.name == model }) {
                selectedModel = model
            }
            await refreshSessions()
        } catch {
            guard epoch == sessionEpoch, !isStreaming, activeGeneration == nil else { return }
            reportError(
                title: "Couldn't open session",
                message: "The conversation couldn't be loaded. It may have moved or become unreadable.",
                detail: error.localizedDescription,
                status: "Could not open session: \(error.localizedDescription)"
            )
        }
    }

    func requestRename(id: String) {
        pendingRenameID = id
        renameText = sessions.first(where: { $0.id == id })?.title ?? ""
        showRenameAlert = true
    }

    func confirmRename() {
        guard !resetting, let id = pendingRenameID else { return }
        // Session changes while a reply is in flight would be overwritten
        // when the stream saves its captured snapshot.
        guard !isStreaming, activeGeneration == nil else {
            setStatus("Wait for the reply to finish, or stop it first.", preserving: .retryConnection)
            pendingRenameID = nil
            return
        }
        let epoch = sessionEpoch
        let title = renameText
        Task {
            do {
                let session = try await store.load(id: id)
                // A send or retry may have started while the rename task was loading.
                guard !isStreaming, activeGeneration == nil else {
                    if epoch == sessionEpoch {
                        setStatus("Wait for the reply to finish, or stop it first.", preserving: .retryConnection)
                    }
                    return
                }
                _ = try await store.rename(session, title: title)
                clearErrorNotice(preserving: .retryConnection)
                if epoch == sessionEpoch, !isStreaming, activeGeneration == nil,
                   current?.id == id {
                    let reloaded = try await store.load(id: id)
                    if epoch == sessionEpoch, !isStreaming, activeGeneration == nil,
                       current?.id == id {
                        current = restoringPendingReply(into: reloaded)
                    }
                }
                await refreshSessions()
            } catch {
                guard !isStreaming, activeGeneration == nil else { return }
                reportError(
                    title: "Couldn't rename session",
                    message: "The session title wasn't changed. Check that the sessions folder is writable, then try again.",
                    detail: error.localizedDescription,
                    status: "Rename failed: \(error.localizedDescription)"
                )
            }
        }
        pendingRenameID = nil
    }

    func requestDelete(id: String) {
        pendingDeleteID = id
        showDeleteConfirm = true
    }

    func confirmDelete() {
        guard !resetting, let id = pendingDeleteID else { return }
        // Deleting the session a stream is writing to would resurrect it
        // when the stream saves its captured snapshot.
        guard !isStreaming, activeGeneration == nil else {
            setStatus("Wait for the reply to finish, or stop it first.", preserving: .retryConnection)
            pendingDeleteID = nil
            return
        }
        guard !isDeletingSession else {
            setStatus("Wait for the previous delete to finish.", preserving: .retryConnection)
            pendingDeleteID = nil
            return
        }
        // Invalidate any in-flight session load created before this delete:
        // its snapshot may still contain the session being deleted.
        sessionEpoch += 1
        isDeletingSession = true
        pendingDeleteID = nil
        Task {
            do {
                try await store.delete(id: id)
            } catch {
                isDeletingSession = false
                reportError(
                    title: "Couldn't delete session",
                    message: "The conversation wasn't removed. Check that the sessions folder is writable, then try again.",
                    detail: error.localizedDescription,
                    status: "Delete failed: \(error.localizedDescription)"
                )
                return
            }
            clearErrorNotice(preserving: .retryConnection)
            if current?.id == id { current = nil }
            if let pendingID = pendingUnsavedReplies[id]?.message.id {
                pendingUnsavedReplies[id] = nil
                Task { [store] in
                    await store.discardStreamingDraft(sessionID: id, messageID: pendingID)
                }
            }
            projects.move(id, to: nil)
            sessions.removeAll { $0.id == id }
            let epoch = sessionEpoch
            isDeletingSession = false
            await refreshSessions()
            if activeGeneration == nil, !isStreaming, !isDeletingSession,
               epoch == sessionEpoch, current == nil, let first = sessions.first {
                await openSession(id: first.id)
            }
        }
    }

    // MARK: - Chip

    var canSendToChip: Bool {
        canPickModel && client != nil && models.contains { $0.name == chip.modelID }
    }

    func sendToChip(retry: Bool = false) {
        guard canSendToChip, let client, let context = chip.begin(retry: retry) else { return }
        let model = chip.modelID
        // Claim the local model before suspending. Stop keeps the claim until
        // the stream unwinds, so a late delta cannot land in a newer bubble.
        chipTask = Task { [weak self, chip] in
            defer { self?.chipTask = nil }
            do {
                try Task.checkCancellation()
                let result = try await client.streamChat(
                    model: model, messages: context, systemPrompt: ChipConversation.instructions
                ) { delta in
                    await chip.receive(delta)
                }
                try Task.checkCancellation()
                if result.malformed > 0 {
                    chip.finish(.failed, problem: "The model returned an incomplete reply.")
                } else if result.fullText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    chip.finish(.failed, problem: "The model returned an empty reply.")
                } else {
                    chip.finish(.complete)
                }
            } catch {
                if Task.isCancelled || error is CancellationError {
                    chip.finish(.interrupted, problem: "Reply stopped")
                } else if case ModelServerError.incomplete = error {
                    chip.finish(.interrupted, problem: "The connection closed before Chip finished.")
                } else {
                    chip.finish(.failed, problem: self?.modelFailureNotice(for: error).message)
                }
            }
        }
    }

    func stopChip() { chipTask?.cancel() }

    // MARK: - Chat

    /// Claim a generation synchronously and return its token and write
    /// lease. Only one send or retry can hold the claim at a time.
    private func beginGeneration(
        prompt: String? = nil
    ) -> (token: Int, lease: SessionWriteLease)? {
        guard !isDeletingSession, generationClaim.claim() else { return nil }
        sessionEpoch += 1
        generationCounter += 1
        let token = generationCounter
        let lease = SessionWriteLease()
        activeGeneration = token
        activeWriteLease = lease
        generationPhase = .setup
        activeSendPrompt = prompt
        activeSendPromptPersisted = prompt == nil
        clearErrorNotice(preserving: .retryConnection)
        draftReply = ""
        isStreaming = true
        return (token, lease)
    }

    /// End a claimed generation: clear streaming UI state and release the
    /// claim so the next send or retry can start.
    private func finishGeneration(token: Int) {
        guard activeGeneration == token else { return }
        if activeStreamingDraft?.token == token {
            activeStreamingDraft = nil
        }
        activeGeneration = nil
        activeWriteLease = nil
        generationPhase = .idle
        activeSendPrompt = nil
        activeSendPromptPersisted = false
        generationTask = nil
        isStreaming = false
        generationClaim.release()
    }

    /// Record that a generation's user-message write returned successfully
    /// from the store. If Stop already restored that prompt into the
    /// composer while the write was in flight, withdraw the restored draft
    /// when the untouched text is still there.
    private func noteUserMessagePersisted(token: Int) {
        if activeGeneration == token {
            activeSendPromptPersisted = true
        }
        guard let restored = restoredDraftPrompt, restored.token == token else {
            return
        }
        restoredDraftPrompt = nil
        if draftPrompt == restored.text {
            draftPrompt = ""
        }
    }

    /// Put a stopped Send prompt back into the composer without overwriting
    /// a draft the user already has there. The restored text is tracked so
    /// a late successful write can withdraw it instead of duplicating the
    /// prompt.
    private func restoreDraftPrompt(_ text: String, token: Int) {
        guard draftPrompt.isEmpty else { return }
        draftPrompt = text
        restoredDraftPrompt = (token, text)
    }

    /// Setup continuations call this after every await: if Stop invalidated
    /// this token or cancelled the task, abort without touching state.
    private func ensureCurrent(_ token: Int) throws {
        try Task.checkCancellation()
        guard activeGeneration == token else { throw CancellationError() }
    }

    /// Switch the generation from setup to streaming only while it is still
    /// current and not cancelled.
    private func beginStreaming(token: Int) throws {
        try ensureCurrent(token)
        generationPhase = .streaming
    }

    @discardableResult
    func send(_ text: String) -> Bool {
        guard canUseEndpoint else { return false }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let generation = beginGeneration(prompt: trimmed) else {
            return false
        }
        // Claim the stream synchronously: the claim must be taken
        // before the first await, or two quick sends both start from
        // the same session snapshot and share draftReply / generation state.
        generationTask = Task { [weak self] in
            await self?.sendAsync(trimmed, token: generation.token, lease: generation.lease)
        }
        return true
    }

    /// Send the composer's current text and clear it, matching the UI flow.
    func sendDraft() {
        let text = draftPrompt
        guard send(text) else { return }
        draftPrompt = ""
    }

    private struct PendingReplySaveError: Error {
        let underlying: Error
    }

    private func clearPendingReply(for sessionID: String, ifMatching id: UUID) {
        if pendingUnsavedReplies[sessionID]?.message.id == id {
            pendingUnsavedReplies[sessionID] = nil
            Task { [store] in
                await store.discardStreamingDraft(sessionID: sessionID, messageID: id)
            }
        }
    }

    /// Reapply an in-memory pending reply after reloading a session from disk,
    /// so reconciliation never hides a reply whose save previously failed.
    private func restoringPendingReply(into session: Session) -> Session {
        guard let pending = pendingUnsavedReplies[session.id]?.message else { return session }
        if session.messages.contains(where: { $0.id == pending.id }) {
            // A save whose return was lost/ignored already persisted it.
            pendingUnsavedReplies[session.id] = nil
            return session
        }
        var restored = session
        var message = pending
        message.position = restored.nextEvent
        restored.messages.append(message)
        restored.nextEvent += 1
        return restored
    }

    private func setupWasInvalidated(token: Int, lease: SessionWriteLease) -> Bool {
        Task.isCancelled || activeGeneration != token || !lease.isValid
    }

    /// A write from a stopped setup may already have succeeded just before
    /// Stop. If no newer generation is running, reload the displayed session
    /// so the on-disk transcript and sidebar agree with what is shown.
    private func reconcileStoredSessionIfIdle(sessionID: String? = nil) async {
        guard activeGeneration == nil, !isStreaming, !isDeletingSession else { return }
        let epoch = sessionEpoch
        guard let id = sessionID ?? current?.id, current?.id == id else { return }
        guard let fresh = try? await store.load(id: id) else { return }
        guard activeGeneration == nil, !isStreaming, !isDeletingSession,
              epoch == sessionEpoch, current?.id == id else { return }
        current = restoringPendingReply(into: fresh)
        await refreshSessions()
    }

    /// A newly created session belongs entirely to the generation that created
    /// it until setup finishes. If setup is cancelled, discard it instead of
    /// leaving an orphan session, unless the user has already opened it.
    private func discardCreatedSessionIfUnused(_ id: String) async {
        if current?.id == id {
            let epoch = sessionEpoch
            guard activeGeneration == nil, !isStreaming, !isDeletingSession,
                  let fresh = try? await store.load(id: id),
                  activeGeneration == nil, !isStreaming, !isDeletingSession,
                  epoch == sessionEpoch, current?.id == id
            else { return }
            current = restoringPendingReply(into: fresh)
            await refreshSessions()
            return
        }
        do {
            try await store.delete(id: id)
            await refreshSessions()
        } catch {
            // Already gone; nothing to reconcile.
        }
    }

    /// Load a session and persist any pending failed-save reply first. Store
    /// conflicts retry from the latest snapshot, so a stopped predecessor's
    /// late write can neither make the newer action fail nor duplicate the
    /// pending reply.
    private func loadSessionPersistingPending(
        sessionID: String, token: Int, lease: SessionWriteLease
    ) async throws -> Session {
        while true {
            try ensureCurrent(token)
            var session = try await store.load(id: sessionID)
            if setupWasInvalidated(token: token, lease: lease) {
                throw CancellationError()
            }
            if let pending = pendingUnsavedReplies[sessionID]?.message {
                if session.messages.contains(where: { $0.id == pending.id }) {
                    clearPendingReply(for: sessionID, ifMatching: pending.id)
                } else {
                    do {
                        session = try await store.appendMessage(
                            pending, to: session, lease: lease
                        )
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch SessionStoreError.conflict {
                        if setupWasInvalidated(token: token, lease: lease) {
                            throw CancellationError()
                        }
                        continue
                    } catch {
                        throw PendingReplySaveError(underlying: error)
                    }
                    clearPendingReply(for: sessionID, ifMatching: pending.id)
                    if setupWasInvalidated(token: token, lease: lease) {
                        throw CancellationError()
                    }
                }
            }
            try ensureCurrent(token)
            return session
        }
    }

    private func appendUserMessageWithRetry(
        to session: Session, content: String, token: Int, lease: SessionWriteLease
    ) async throws -> Session {
        var snapshot = session
        while true {
            try ensureCurrent(token)
            do {
                let updated = try await store.appendUserMessage(
                    to: snapshot, content: content, lease: lease
                )
                // The store returned a saved snapshot: the user message is
                // on disk even if Stop invalidated the lease while the call
                // was returning, so retract any restored composer draft.
                noteUserMessagePersisted(token: token)
                if setupWasInvalidated(token: token, lease: lease) {
                    throw CancellationError()
                }
                return updated
            } catch is CancellationError {
                throw CancellationError()
            } catch SessionStoreError.conflict {
                if setupWasInvalidated(token: token, lease: lease) {
                    throw CancellationError()
                }
                snapshot = try await loadSessionPersistingPending(
                    sessionID: snapshot.id, token: token, lease: lease
                )
            }
        }
    }

    private func createSessionAndAppendUserMessage(
        text: String, token: Int, lease: SessionWriteLease
    ) async throws -> Session {
        try ensureCurrent(token)
        let created = try await store.create(
            title: "New session",
            model: selectedModel.isEmpty ? nil : selectedModel,
            lease: lease
        )
        if setupWasInvalidated(token: token, lease: lease) {
            await discardCreatedSessionIfUnused(created.id)
            throw CancellationError()
        }
        var snapshot = created
        while true {
            try ensureCurrent(token)
            do {
                let updated = try await store.appendUserMessage(
                    to: snapshot, content: text, lease: lease
                )
                if setupWasInvalidated(token: token, lease: lease) {
                    await discardCreatedSessionIfUnused(created.id)
                    throw CancellationError()
                }
                // Only mark the prompt persisted once the new session will
                // be kept; a cancelled setup discards it as an orphan and
                // leaves the restored composer prompt intact.
                noteUserMessagePersisted(token: token)
                return updated
            } catch is CancellationError {
                await discardCreatedSessionIfUnused(created.id)
                throw CancellationError()
            } catch SessionStoreError.conflict {
                if setupWasInvalidated(token: token, lease: lease) {
                    await discardCreatedSessionIfUnused(created.id)
                    throw CancellationError()
                }
                do {
                    snapshot = try await store.load(id: created.id)
                } catch {
                    await discardCreatedSessionIfUnused(created.id)
                    throw error
                }
            } catch {
                await discardCreatedSessionIfUnused(created.id)
                throw error
            }
        }
    }

    private func sendAsync(
        _ text: String, token: Int, lease: SessionWriteLease
    ) async {
        do {
            try ensureCurrent(token)
            var session: Session
            if let current {
                session = try await loadSessionPersistingPending(
                    sessionID: current.id, token: token, lease: lease
                )
                session = try await appendUserMessageWithRetry(
                    to: session, content: text, token: token, lease: lease
                )
            } else {
                session = try await createSessionAndAppendUserMessage(
                    text: text, token: token, lease: lease
                )
            }
            try ensureCurrent(token)
            current = session
            await refreshSessions()
            try ensureCurrent(token)

            let model = selectedModel.isEmpty ? (session.model ?? "") : selectedModel
            guard !model.isEmpty else {
                if activeGeneration == token {
                    reportMissingModel()
                    finishGeneration(token: token)
                }
                return
            }
            session.model = model
            // Ordinary sends send the full visible conversation minus
            // discarded failed/interrupted attempts: every user prompt and
            // only complete assistant replies.
            let context = ChatContext.messages(for: session.messages)
            draftReply = ""
            setStatus("streaming…", preserving: .retryConnection)
            try beginStreaming(token: token)
            await streamReply(
                session: session, model: model, context: context,
                token: token, lease: lease
            )
        } catch is CancellationError {
            // Stop during setup invalidated the token synchronously; if the
            // token is still current, finalize here.
            if activeGeneration == token {
                draftReply = ""
                setStatus("stopped", preserving: .retryConnection)
                finishGeneration(token: token)
            }
            // A setup write that reached disk before Stop still belongs in
            // the displayed transcript while no newer action has taken over.
            await reconcileStoredSessionIfIdle()
        } catch let pendingError as PendingReplySaveError {
            let wasCurrent = activeGeneration == token
            finishGeneration(token: token)
            if wasCurrent {
                reportError(
                    title: "Couldn't save previous reply",
                    message: "Your message wasn't sent because the previous reply couldn't be saved. Check that the sessions folder is writable, then try again.",
                    detail: pendingError.underlying.localizedDescription,
                    status: "Previous reply could not be saved: \(pendingError.underlying.localizedDescription)"
                )
            }
        } catch {
            let wasCurrent = activeGeneration == token
            finishGeneration(token: token)
            if wasCurrent {
                reportError(
                    title: "Couldn't save your message",
                    message: "The message wasn't sent. Check that the sessions folder is writable, then try again.",
                    detail: error.localizedDescription,
                    status: "Could not save message: \(error.localizedDescription)"
                )
            }
        }
    }

    /// Whether the latest message is a failed or interrupted assistant
    /// reply that can be retried.
    var canRetryLastReply: Bool {
        guard !isGenerating, let current else { return false }
        return ChatContext.retryMessages(for: current.messages) != nil
    }

    /// Retry the latest failed or interrupted attempt: start a new
    /// generation from the original prompt, without duplicating the
    /// user message and without the failed or partial reply in the
    /// model context. The earlier attempt stays in the transcript.
    func retryLastReply() {
        guard canUseEndpoint else { return }
        guard let current,
              ChatContext.retryMessages(for: current.messages) != nil,
              let generation = beginGeneration(prompt: nil) else { return }
        // Claim the stream synchronously, exactly like send(): a
        // second rapid tap must not start a second generation.
        generationTask = Task { [weak self] in
            await self?.retryAsync(
                sessionID: current.id,
                token: generation.token,
                lease: generation.lease
            )
        }
    }

    private func retryAsync(
        sessionID: String, token: Int, lease: SessionWriteLease
    ) async {
        do {
            var session = try await loadSessionPersistingPending(
                sessionID: sessionID, token: token, lease: lease
            )
            // Reflect a reconciled transcript (a pending save or a stopped
            // setup write that reached disk) before streaming starts.
            if current?.id == sessionID {
                current = session
            }
            guard let context = ChatContext.retryMessages(for: session.messages) else {
                finishGeneration(token: token)
                await refreshSessions()
                return
            }
            let model = selectedModel.isEmpty ? (session.model ?? "") : selectedModel
            guard !model.isEmpty else {
                if activeGeneration == token {
                    reportMissingModel()
                    finishGeneration(token: token)
                }
                await refreshSessions()
                return
            }
            session.model = model
            draftReply = ""
            setStatus("streaming…", preserving: .retryConnection)
            try beginStreaming(token: token)
            await streamReply(
                session: session, model: model, context: context,
                token: token, lease: lease
            )
        } catch is CancellationError {
            if activeGeneration == token {
                draftReply = ""
                setStatus("stopped", preserving: .retryConnection)
                finishGeneration(token: token)
            }
            await reconcileStoredSessionIfIdle(sessionID: sessionID)
        } catch let pendingError as PendingReplySaveError {
            let wasCurrent = activeGeneration == token
            finishGeneration(token: token)
            if wasCurrent {
                reportError(
                    title: "Couldn't save previous reply",
                    message: "Your message wasn't sent because the previous reply couldn't be saved. Check that the sessions folder is writable, then try again.",
                    detail: pendingError.underlying.localizedDescription,
                    status: "Previous reply could not be saved: \(pendingError.underlying.localizedDescription)"
                )
            }
        } catch {
            let wasCurrent = activeGeneration == token
            finishGeneration(token: token)
            if wasCurrent {
                reportError(
                    title: "Couldn't save your message",
                    message: "The message wasn't sent. Check that the sessions folder is writable, then try again.",
                    detail: error.localizedDescription,
                    status: "Could not save message: \(error.localizedDescription)"
                )
            }
        }
    }

    var canPickModel: Bool {
        endpoint != nil && !resetting && !changingProvider && !discoveringModels && !isGenerating
    }

    /// A previously saved chat may refer to a different server's model.
    var canUseEndpoint: Bool {
        guard !isChipStreaming, !resetting, !changingProvider, client != nil,
              !discoveringModels || !models.isEmpty else { return false }
        return endpoint == nil || models.contains(where: { $0.name == selectedModel })
    }

    private func reportMissingModel() {
        reportError(
            title: "Pick a model first",
            message: "Choose a model below the message field so the next message can get a reply.",
            status: "Pick a model first."
        )
    }

    /// Persist the assistant reply. If the write fails, keep the reply
    /// visible in the transcript in memory and surface the error instead
    /// of silently dropping the generated answer.
    private func saveAssistantMessage(
        to session: Session, content: String, state: MessageState,
        messageID: UUID = UUID(), lease: SessionWriteLease
    ) async -> Bool {
        let message = ChatMessage(
            id: messageID,
            position: session.nextEvent,
            role: .assistant,
            content: content,
            state: state
        )
        do {
            _ = try await store.appendMessage(message, to: session, lease: lease)
            pendingUnsavedReplies[session.id] = nil
            return true
        } catch {
            pendingUnsavedReplies[session.id] = (message, error.localizedDescription)
            statusMessage = "Reply could not be saved: \(error.localizedDescription)"
            if current?.id == session.id {
                var updated = current!
                if !updated.messages.contains(where: { $0.id == message.id }) {
                    var shown = message
                    shown.position = updated.nextEvent
                    updated.messages.append(shown)
                    updated.nextEvent += 1
                    current = updated
                }
            }
            return false
        }
    }

    private func startStreamingDraft(
        sessionID: String, token: Int, draftID: UUID
    ) async {
        activeStreamingDraft = ActiveStreamingDraft(
            token: token,
            sessionID: sessionID,
            messageID: draftID,
            lastCheckpointAt: nil,
            lastAttemptedContent: "",
            lastSavedContent: ""
        )
        do {
            try await store.saveStreamingDraft(
                sessionID: sessionID, messageID: draftID, content: ""
            )
            if activeStreamingDraft?.messageID == draftID {
                activeStreamingDraft?.lastCheckpointAt = Date()
            }
        } catch {
            reportError(title: "Couldn't save reply checkpoint", message: "The reply may be lost if the app closes before it finishes. Copy it if needed.", detail: error.localizedDescription, status: "Reply checkpoint could not be saved.")
        }
    }

    private func receiveStreamingToken(
        _ delta: String, generationToken: Int, draftID: UUID
    ) async {
        guard var draft = activeStreamingDraft,
              draft.token == generationToken,
              draft.messageID == draftID else { return }
        let next = draftReply + delta
        let now = Date()
        if next != draft.lastAttemptedContent {
            draft.lastCheckpointAt = now
            draft.lastAttemptedContent = next
            activeStreamingDraft = draft
            // Persist the checkpoint before exposing this token in the UI so
            // an abrupt kill cannot leave the visible draft ahead of the journal.
            do {
                try await store.saveStreamingDraft(
                    sessionID: draft.sessionID,
                    messageID: draftID,
                    content: next
                )
                if activeStreamingDraft?.messageID == draftID {
                    activeStreamingDraft?.lastSavedContent = next
                }
            } catch {
                reportError(title: "Couldn't save reply checkpoint", message: "The reply may be lost if the app closes before it finishes. Copy it if needed.", detail: error.localizedDescription, status: "Reply checkpoint could not be saved.")
            }
        }
        guard activeStreamingDraft?.messageID == draftID else { return }
        draftReply = next
    }

    private func flushStreamingDraft(
        content: String, token: Int, draftID: UUID
    ) async {
        guard var draft = activeStreamingDraft,
              draft.token == token,
              draft.messageID == draftID,
              content != draft.lastSavedContent else { return }
        let now = Date()
        draft.lastCheckpointAt = now
        draft.lastAttemptedContent = content
        activeStreamingDraft = draft
        do {
            try await store.saveStreamingDraft(
                sessionID: draft.sessionID, messageID: draftID, content: content
            )
            if activeStreamingDraft?.messageID == draftID {
                activeStreamingDraft?.lastSavedContent = content
            }
        } catch {
            // The final session save is attempted next.
        }
    }

    private func persistAssistantReply(
        to session: Session, content: String, state: MessageState,
        token: Int, draftID: UUID, lease: SessionWriteLease
    ) async -> Bool {
        await flushStreamingDraft(content: content, token: token, draftID: draftID)
        let saved = await saveAssistantMessage(
            to: session, content: content, state: state,
            messageID: draftID, lease: lease
        )
        if saved {
            await store.discardStreamingDraft(
                sessionID: session.id, messageID: draftID
            )
        }
        return saved
    }

    private func streamReply(
        session: Session, model: String, context: [ChatMessage], token: Int,
        lease: SessionWriteLease
    ) async {
        var saveFailed = false
        let draftID = UUID()
        let initialDiscoveryEpoch = discoveryEpoch
        do {
            await startStreamingDraft(
                sessionID: session.id, token: token, draftID: draftID
            )
            // `context` excludes discarded failed/interrupted attempts and,
            // for a retry, ends at the original prompt without duplicating
            // the user message. The session transcript itself keeps every
            // attempt visible and is what gets saved.
            guard let client else { throw ModelServerError.transport("Set a local API in Settings.") }
            let result = try await client.streamChat(
                model: model,
                messages: context,
                reasoningEffort: model == selectedModel ? selectedEffort : nil
            ) { [weak self] delta in
                await self?.receiveStreamingToken(
                    delta, generationToken: token, draftID: draftID
                )
            }
            // streamChat only returns after a `done` record.
            let finalText = draftReply
            if result.malformed > 0 {
                saveFailed = !(await persistAssistantReply(
                    to: session, content: finalText, state: .failed,
                    token: token, draftID: draftID, lease: lease
                ))
                if !saveFailed {
                    let count = result.malformed
                    reportError(
                        title: "Reply failed",
                        message: "The model server sent incomplete streaming data. This reply is kept for reference and left out of later context; retry to generate a new response.",
                        detail: "\(count) malformed stream \(count == 1 ? "line" : "lines").",
                        action: .retryLastReply,
                        status: "stream contained \(result.malformed) malformed line(s)"
                    )
                }
            } else {
                if connection == .unavailable && discoveryEpoch == initialDiscoveryEpoch {
                    connection = .connected(model: model)
                }
                saveFailed = !(await persistAssistantReply(
                    to: session, content: finalText, state: .complete,
                    token: token, draftID: draftID, lease: lease
                ))
                if !saveFailed { setStatus("done", preserving: .retryConnection) }
            }
        } catch is CancellationError {
            saveFailed = !(await persistAssistantReply(
                to: session, content: draftReply, state: .interrupted,
                token: token, draftID: draftID, lease: lease
            ))
            if !saveFailed { setStatus("stopped", preserving: .retryConnection) }
        } catch let serverError as ModelServerError {
            if case .incomplete = serverError {
                saveFailed = !(await persistAssistantReply(
                    to: session, content: draftReply, state: .interrupted,
                    token: token, draftID: draftID, lease: lease
                ))
                if !saveFailed {
                    reportError(
                        title: "Reply interrupted",
                        message: "The local server ended the stream before sending a completion marker. Partial text was kept; retry to generate a new response.",
                        action: .retryLastReply,
                        status: "stream ended without completion record"
                    )
                }
            } else {
                saveFailed = !(await persistAssistantReply(
                    to: session, content: draftReply, state: .failed,
                    token: token, draftID: draftID, lease: lease
                ))
                if !saveFailed {
                    let failure = modelFailureNotice(for: serverError)
                    reportError(
                        title: failure.title,
                        message: failure.message,
                        detail: failure.detail,
                        action: .retryLastReply,
                        status: serverError.localizedDescription
                    )
                }
            }
        } catch {
            saveFailed = !(await persistAssistantReply(
                to: session, content: draftReply, state: .failed,
                token: token, draftID: draftID, lease: lease
            ))
            if !saveFailed {
                reportError(
                    title: "Reply failed",
                    message: "An unexpected error stopped this reply. Retry to generate a new response.",
                    detail: error.localizedDescription,
                    action: .retryLastReply,
                    status: error.localizedDescription
                )
            }
        }
        if activeStreamingDraft?.messageID == draftID {
            activeStreamingDraft = nil
        }
        // Reload before releasing the claim: while this generation still
        // holds the claim, no session switch or new generation can happen,
        // so this reload cannot replace a newly opened session. Keep the
        // streamed draft visible until the fresh transcript replaces it, so
        // completion does not briefly flash an empty streaming row.
        if !saveFailed, let fresh = try? await store.load(id: session.id) {
            if activeGeneration == token, current?.id == session.id {
                current = restoringPendingReply(into: fresh)
            }
        }
        guard activeGeneration == token else { return }
        draftReply = ""
        finishGeneration(token: token)
        // Sidebar refresh runs after the claim is released so a long refresh
        // does not block the next action. Its epoch guard keeps this stale
        // refresh from overwriting a newer refresh's session list.
        await refreshSessions()
    }

    /// Stop the active generation at any phase.
    ///
    /// Before streaming starts there is no partial reply to save, so setup
    /// is invalidated and released synchronously: Stop works even
    /// immediately after Send/Retry or while setup is suspended on a store
    /// call. During streaming the task is cancelled so the partial reply is
    /// saved as interrupted before the claim is released.
    func stop() {
        if activeGeneration != nil, generationPhase == .setup {
            let token = activeGeneration!
            let task = generationTask
            // Invalidate before releasing the claim: any setup write that
            // has not yet reached the store must be rejected, even if a
            // newer action starts immediately.
            activeWriteLease?.invalidate()
            activeWriteLease = nil
            activeGeneration = nil
            generationPhase = .idle
            generationTask = nil
            draftReply = ""
            setStatus("stopped", preserving: .retryConnection)
            isStreaming = false
            // If Send's user-message write has not been observed on disk,
            // keep the prompt in the composer. A write that still returns
            // successfully later will retract this restored draft.
            if let prompt = activeSendPrompt, !activeSendPromptPersisted {
                restoreDraftPrompt(prompt, token: token)
            }
            activeSendPrompt = nil
            activeSendPromptPersisted = false
            generationClaim.release()
            task?.cancel()
        } else {
            generationTask?.cancel()
        }
    }
}
