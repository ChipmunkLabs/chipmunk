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
        case reviewPendingReply
    }

    var title: String
    var message: String
    var detail: String?
    var action: Action?
}

/// Immutable local preview for a retained reply. It is never prompt context
/// or an authorization to attach it to any conversation.
struct RetainedReplyPreview: Identifiable {
    let id: UUID
    let sessionID: String
    let text: String
    let state: MessageState
    let parentMatches: Bool
    let detail: String
    let reviewedMessage: ChatMessage
    let anchor: StreamingDraftAnchor?
    var byteCount: Int { text.utf8.count }
    var displayText: String {
        guard byteCount>64*1024 else{return text}
        var bytes=Data(text.utf8.prefix(64*1024))
        while String(data:bytes,encoding:.utf8)==nil && !bytes.isEmpty {bytes.removeLast()}
        return String(decoding:bytes,as:UTF8.self)
    }
}

/// Owns UI state for the chat screen and drives the store and local model client.
/// Stream completion rules match the Stage-0 prototype: a reply is saved as
/// `complete` only after an explicit finish record with no malformed
/// lines; truncated streams save as `interrupted`, errors as `failed`.
@MainActor
final class ChatViewModel: ObservableObject {
    @Published var sessions: [SessionSummary] = []
    /// Ephemeral exact-origin generation for a reviewed plugin result.
    /// Switching away/back within one project or toggling its privacy
    /// cannot resurrect an old source-bound approval.
    private(set) var pluginReviewEpoch: UInt64 = 0
    @Published var projects: ChatProjects {
        didSet {
            if projects != oldValue {
                if projects.project(for: current?.id) != oldValue.project(for: current?.id) {
                    pluginReviewEpoch &+= 1
                }
                projects.save(to: preferences, name: libraries?.projectsKey ?? ChatProjects.key)
                plugins.activateProject(projects.project(for: current?.id)?.id)
            }
        }
    }
    private let preferences: UserDefaults?
    @Published var current: Session? {
        didSet {
            if oldValue?.id != current?.id {
                pluginReviewEpoch &+= 1
                macHost.chatChanged()
                projectActions.clearBrief()
                plugins.activateProject(projects.project(for: current?.id)?.id)
            }
            if oldValue?.id != current?.id, projectActions.waiting { projectActions.discard() }
        }
    }
    @Published var models: [ModelInfo] = []
    @Published var selectedModel: String = "" {
        didSet {
            if selectedModelInfo != nil && !models.isEmpty { localCatalogMessage = nil }
            guard !selectedModel.utf8.elementsEqual(oldValue.utf8),
                  LocalModelCatalog.validIdentifier(selectedModel), let endpoint else { return }
            let record = RememberedModelSelection(endpoint: endpoint.url.absoluteString, model: selectedModel)
            if let data = try? PropertyListEncoder().encode(record) {
                preferences?.set(data, forKey: Self.modelSelectionKey)
            }
        }
    }
    @Published private(set) var localCatalogMessage: String?
    @Published private var effortByModel: [String: String] = [:]

    var selectedModelInfo: ModelInfo? { models.first { $0.name.utf8.elementsEqual(selectedModel.utf8) } }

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
    @Published var replyStyle = ReplyStyle.balanced {
        didSet { if oldValue != replyStyle { preferences?.set(replyStyle.rawValue, forKey: ChatBehaviorDefaults.replyStyleKey) } }
    }
    @Published var composerSendShortcut = ComposerSendShortcut.returnKey {
        didSet { if oldValue != composerSendShortcut { preferences?.set(composerSendShortcut.rawValue, forKey: ComposerSendShortcut.key) } }
    }
    @Published var chatStartup = ChatStartup.continueLast {
        didSet { if oldValue != chatStartup { preferences?.set(chatStartup.rawValue, forKey: ChatStartup.key) } }
    }
    @Published var followsLiveReply = true {
        didSet { if oldValue != followsLiveReply { preferences?.set(followsLiveReply, forKey: ChatBehaviorDefaults.followKey) } }
    }
    let chip: ChipConversation
    let pet: DesktopPet
    let scratch = ScratchPad()
    let macHost = MacHost()
    let macPeer = MacPeer()
    let workspaceHost: WorkspaceHost
    let workspaceClient: WorkspaceClient
    private var linkedGeneration: (device: UUID, token: Int)?
    private var linkedChipDevice: UUID?
    private var linkedTeamDevice: UUID?
    let miniChips: MiniChips
    let codeReview = CodeReview()
    let coding = CodingWorkspace()
    let isolatedPython = IsolatedPythonClient()
    let projectActions: ProjectActions
    let subagentHistory: ProjectSubagentHistory
    let workflowRecovery: CodingWorkflowRecovery
    let gitIndexRecovery: ProjectGitIndexRecoveryStore
    let codingMissions: CodingMissionStore
    let accounts: CloudAccounts
    let usage: UsageLedger
    private let usageHooks: ModelUsageHooks
    private var activeReceipt: InferenceReceipt?
    let plugins: PluginLibrary
    let artifacts: ArtifactLibrary
    let schedule: ScheduleBook
    let history: ChatHistory
    let libraries: LibraryLocations?
    @Published private(set) var workspaceGeneration: WorkspacePage?
    private var workspaceTask: Task<Void, Never>?
    @Published private var chipTask: Task<Void, Never>?
    var isChipStreaming: Bool { chipTask != nil }
    var isGenerating: Bool { isStreaming || isChipStreaming || workspaceGeneration != nil }
    @Published var isStreaming = false {
        didSet { if isStreaming && !oldValue { pluginReviewEpoch &+= 1 } }
    }
    @Published var draftReply = ""
    /// Composer text. Owned by the view model so Stop during setup can put
    /// a Send prompt back when its user-message write never reached disk.
    @Published var draftPrompt = "" {
        didSet { if oldValue != draftPrompt { history.setDraft(draftPrompt, for: current?.id) } }
    }
    @Published var statusMessage = ""
    @Published private var activeNotice: ChatErrorNotice?
    @Published private var dismissedReplyID: UUID?

    // Keep actionable errors first. Once cleared, the current session's
    // in-memory reply still needs a warning until it reaches disk.
    var errorNotice: ChatErrorNotice? {
        if let activeNotice { return activeNotice }
        guard let current, let pending = pendingUnsavedReplies[current.id],
              pending.message.id != dismissedReplyID else { return nil }
        let displayed=Self.exactSavedPending(pending.message,in:current,anchor:pending.anchor)
        return ChatErrorNotice(
            title: displayed ? "Couldn't save reply" : "Retained reply needs review",
            message: displayed
                ? "This reply is only in memory. Copy it before quitting. Your next message in this session will retry saving it."
                : "The saved conversation may have changed. The reply is retained separately, not attached to a newer prompt. Review or copy it before continuing.",
            detail: pending.detail,
            action: .reviewPendingReply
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
    private static let modelSelectionKey = "localModelSelection.v1"
    private struct RememberedModelSelection: Codable {
        let endpoint: String
        let model: String
    }
    private static let keyFileKey = "localAPIKeyFile.v1"
    private static let suspendedLocalKey = "suspendedLocalProvider.v1"
    private struct RememberedLocal: Codable {
        let endpoint: String
        let keyFile: APIKeyFile?
        let requiresKey: Bool
        let selectedModel: String
        var efforts: [String: String]? = nil
    }
    private var suspendedLocal: RememberedLocal?
    private var suspendedClient: OMLXClient?
    var savedLocalEndpoint: LocalAPIEndpoint? {
        suspendedLocal.flatMap { LocalAPIEndpoint($0.endpoint) }
    }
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
    /// Binds ephemeral reviewed model work to the live explicit client,
    /// even after a credential replacement at the same URL. No key is exposed.
    var reviewedLocalClientID: UUID? {
        guard let endpoint, let client, client.matchesReviewedEndpoint(endpoint) else { return nil }
        return client.reviewedClientID
    }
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
    // Consumed review IDs are retained only until expiry. A duplicate
    // confirmation cannot launch a second request even after a failure.
    private var usedLocalContextPlans: [UUID: ContinuousClock.Instant] = [:]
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
    @Published private var pendingUnsavedReplies: [String: (message: ChatMessage, detail: String, selectingModel: String?, expectedModel: String?, anchor: StreamingDraftAnchor?)] = [:]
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
        let anchor: StreamingDraftAnchor
        let messageID: UUID
        var cursor: StreamingDraftCursor?
        var visibleUTF8Count: Int
        var lastSavedReceipt: InferenceReceipt?
    }
    private var activeStreamingDraft: ActiveStreamingDraft?

    init(
        store: any SessionStoring = SessionStore(directory: SessionStore.defaultDirectory),
        client: OMLXClient? = nil,
        preferences: UserDefaults? = nil,
        miniChipsDirectory: URL? = nil,
        workspaceDirectory: URL? = nil,
        libraries: LibraryLocations? = nil,
        cloudSession: URLSession? = nil,
        plugins: PluginLibrary? = nil,
        credentials: LocalCredentials = LocalCredentials(),
        autoLoad: Bool = true
    ) {
        let configured = preferences?.string(forKey: Self.endpointKey).flatMap(LocalAPIEndpoint.stored)
        let saved = FirstLaunchPolicy.initialEndpoint(
            preferences: preferences, libraryDirectory: libraries?.directory, configured: configured,
            hasSavedCredential: preferences?.object(forKey: Self.keyFileKey) != nil,
            hasSuspendedProvider: preferences?.object(forKey: Self.suspendedLocalKey) != nil ||
                (configured == nil && preferences?.object(forKey: Self.endpointKey) != nil),
            appleAvailable: AppleOnDevice.available, autoLoad: autoLoad)
        if configured == nil, saved == .onDevice { preferences?.set(saved?.url.absoluteString, forKey: Self.endpointKey) }
        self.store = store
        let ledger = UsageLedger(directory: workspaceDirectory)
        usage = ledger
        let hooks = ModelUsageHooks(begin: { model, apple in
            do { return try await ledger.begin(route: apple ? .apple : .local, model: model) }
            catch { throw ModelUsagePolicyError(error.localizedDescription) }
        }, finish: { id, result, input, output in
            let outcome: UsageOutcome
            switch result {
            case .completed: outcome = .completed
            case .failed: outcome = .failed
            case .cancelled: outcome = .cancelled
            case .interrupted: outcome = .interrupted
            }
            await ledger.finish(id, outcome: outcome, inputTokens: input, outputTokens: output)
        }, localBudget: { await ledger.localBudget }, firstVisibleDelta: { id in await ledger.noteFirstVisibleDelta(id) })
        usageHooks = hooks
        let deviceStore: DeviceLinkStore = libraries == nil || libraries?.isTemporary == true ? .memory() : .keychain
        workspaceHost = WorkspaceHost(directory: workspaceDirectory, store: deviceStore)
        workspaceClient = WorkspaceClient(store: deviceStore,
            directory: workspaceDirectory?.appendingPathComponent("DeviceDrafts"))
        pet = DesktopPet(preferences: preferences, directory: workspaceDirectory)
        accounts = CloudAccounts(preferences: preferences, session: cloudSession, usage: ledger,
                                 keyVault: libraries == nil || libraries?.isTemporary == true ? CloudKeyVault.memory() : nil)
        projectActions = ProjectActions(directory: workspaceDirectory)
        subagentHistory = ProjectSubagentHistory(directory: workspaceDirectory)
        workflowRecovery = CodingWorkflowRecovery(directory: workspaceDirectory)
        gitIndexRecovery = ProjectGitIndexRecoveryStore(directory: workspaceDirectory)
        codingMissions = CodingMissionStore(directory: workspaceDirectory)
        self.libraries = libraries
        history = ChatHistory(directory: workspaceDirectory)
        chip = ChipConversation(directory: workspaceDirectory)
        self.plugins = plugins ?? PluginLibrary(preferences: libraries?.isTemporary == true ? nil : preferences, customDirectory: workspaceDirectory, allowProviderWrites: libraries?.isTemporary != true && workspaceDirectory != nil)
        artifacts = ArtifactLibrary(directory: workspaceDirectory)
        schedule = ScheduleBook(directory: workspaceDirectory, notificationCenter: libraries?.isTemporary == false && SystemScheduleNoticeCenter.supported ? SystemScheduleNoticeCenter() : nil)
        miniChips = MiniChips(directory: miniChipsDirectory)
        self.credentials = credentials
        let reference = saved?.isOnDevice == true ? nil : preferences?.data(forKey: Self.keyFileKey)
        if saved?.isOnDevice == true, let data = preferences?.data(forKey: Self.suspendedLocalKey),
           let decoded = try? PropertyListDecoder().decode(RememberedLocal.self, from: data),
           LocalAPIEndpoint(decoded.endpoint) != nil { suspendedLocal = decoded }
        self.keyFile = reference.flatMap { try? PropertyListDecoder().decode(APIKeyFile.self, from: $0) }
        self.hasAPIKey = reference != nil
        self.endpoint = saved
        // Defer Keychain access until discovery. Never silently downgrade
        // to keyless access if the saved file cannot be opened.
        self.client = reference == nil ? (saved.map { OMLXClient(endpoint: $0, usage: hooks) } ?? client) : nil
        self.preferences = preferences
        if let saved, let data = preferences?.data(forKey: Self.modelSelectionKey),
           let choice = try? PropertyListDecoder().decode(RememberedModelSelection.self, from: data),
           choice.endpoint == saved.url.absoluteString, LocalModelCatalog.validIdentifier(choice.model) {
            selectedModel = choice.model
        }
        replyStyle = ChatBehaviorDefaults.replyStyle(preferences)
        composerSendShortcut = ComposerSendShortcut.load(preferences)
        chatStartup = ChatStartup.load(preferences)
        followsLiveReply = ChatBehaviorDefaults.followsLiveReply(preferences)
        projects = ChatProjects.load(from: preferences, name: libraries?.projectsKey ?? ChatProjects.key)
        workspaceHost.model = self
        _ = chip.switchProvider(saved)
        if self.client == nil { connection = .unavailable }
        if autoLoad {
            Task {
                await loadAll()
                schedule.start(using: self)
            }
        }
    }

    // MARK: - Explicit local reply recovery
    func replyRecoveryInventory() async throws -> ReplyRecoveryInventory {
        guard !resetting else { throw ReplyRecoveryError.unavailable }
        return try await store.replyRecoveryInventory()
    }
    func previewReplyRecovery(_ item: ReplyRecoveryItem) async throws -> ReplyRecoveryPreview {
        guard !resetting else { throw ReplyRecoveryError.unavailable }
        return try await store.previewReplyRecovery(item)
    }
    func copyReplyRecoveryPreview(_ preview: ReplyRecoveryPreview) async throws -> String {
        guard !resetting else { throw ReplyRecoveryError.unavailable }
        return try await store.copyReplyRecoveryPreview(preview)
    }
    func exportReplyRecovery(_ item: ReplyRecoveryItem, to destination: URL) async throws {
        guard !resetting else { throw ReplyRecoveryError.unavailable }
        try await store.exportReplyRecovery(item, to: destination)
    }
    func deleteReplyRecovery(_ item: ReplyRecoveryItem) async throws {
        guard !resetting else { throw ReplyRecoveryError.unavailable }
        try await store.deleteReplyRecovery(item)
    }

    // MARK: - Loading

    func loadAll() async {
        let epoch = sessionEpoch
        // Section migration depends on the saved project mapping, never on a
        // session listing that may fail, be superseded, or omit damaged files.
        migrateLegacyProjectSections()
        let streamingRecovery = await store.recoverStreamingDrafts()
        await refreshConnection()
        await refreshSessions()
        // If the user already started a navigation or generation while the
        // initial load was in flight, that newer action owns the session.
        guard epoch == sessionEpoch, current == nil, draftPrompt.isEmpty else { return }
        let index = history.index
        let visible = sessions.filter { !index.archived.contains($0.id) }
        var expectedEpoch = epoch
        if chatStartup == .newChat || (index.recent == nil && !index.scratch.isEmpty) {
            draftPrompt = index.scratch
        } else if let first = visible.first(where: { $0.id == index.recent }) ?? visible.first {
            expectedEpoch += 1
            await openSession(id: first.id)
        } else {
            draftPrompt = index.scratch
        }
        guard sessionEpoch == expectedEpoch, activeGeneration == nil else { return }
        if streamingRecovery.quarantined > 0 || streamingRecovery.pending > 0 {
            reportError(title: "Reply recovery needs attention",
                        message: "\(streamingRecovery.quarantined) uncertain checkpoint(s) were kept separately; \(streamingRecovery.pending) could not be processed. They were not added to a different prompt. Exact recovered replies are marked interrupted.",
                        status: "Reply recovery: \(streamingRecovery.recovered) recovered, \(streamingRecovery.quarantined) quarantined, \(streamingRecovery.pending) pending.")
        } else if streamingRecovery.recovered > 0, activeNotice == nil {
            setStatus("Recovered \(streamingRecovery.recovered) interrupted reply/replies. No model request was restarted.")
        }
    }

    private func migrateLegacyProjectSections() {
        guard !history.index.projectSectionsMigrated, projects.valid else { return }
        let projectKey = libraries?.projectsKey ?? ChatProjects.key
        if let preferences, preferences.object(forKey: projectKey) != nil {
            // LibraryLaunch checks this too. Isolated or restored direct
            // model entry points must not mark a fallback empty project list
            // as authoritative when the stored project metadata is damaged.
            guard let data = preferences.data(forKey: projectKey),
                  let saved = try? PropertyListDecoder().decode(ChatProjects.self, from: data),
                  saved.valid, saved == projects else { return }
        }
        _ = history.migrateProjectSections(projects: projects)
    }

    func conversation(id: String) async throws -> Session {
        guard !resetting, id != pendingBranchID, !hiddenUnverifiedBranches.contains(id) else { throw CancellationError() }
        if let current, current.id == id { return current }
        return try await store.load(id: id)
    }

    /// Reference windows read only the exact durable conversation; they
    /// never select chats, restore drafts, or invoke a provider.
    func referenceChatSnapshot(id: String) async throws -> ReferenceChatSnapshot {
        guard !resetting, !changingProvider, !branchingChat, id != pendingBranchID,
              !hiddenUnverifiedBranches.contains(id), sessions.contains(where: { $0.id == id }),
              let scope = ReferenceChatScope(projects: projects, sessionID: id)
        else { throw ReferenceChatIssue.unavailable }
        let epoch = resetEpoch
        let route = endpoint
        let keyPresent = hasAPIKey
        let accountIDs = accounts.connections.mapValues(\.id)
        let savedKeys = accounts.savedKeys
        try Task.checkCancellation()
        let stored = try await store.load(id: id)
        try Task.checkCancellation()
        guard stored.id == id else { throw ReferenceChatIssue.wrongID }
        guard !resetting, !changingProvider, epoch == resetEpoch, endpoint == route, hasAPIKey == keyPresent,
              accounts.connections.mapValues(\.id) == accountIDs, accounts.savedKeys == savedKeys,
              id != pendingBranchID, !hiddenUnverifiedBranches.contains(id),
              sessions.contains(where: { $0.id == id }), ReferenceChatScope(projects: projects, sessionID: id) == scope
        else { throw ReferenceChatIssue.changed }
        return ReferenceChatSnapshot(session: stored, scope: scope)
    }

    /// Model chooser remains available even before a local server is connected.
    var canChooseProviderModel: Bool {
        !resetting && !changingProvider && !discoveringModels && !isGenerating && !branchingChat && activeGeneration == nil
    }

    /// Apple is an explicit, keyless on-device route. Suspend the previous
    /// local configuration instead of erasing its key or copying it to Apple.
    func chooseAppleModel(forChip: Bool = false) async {
        guard canChooseProviderModel, AppleOnDevice.available else { return }
        preferences?.set(true, forKey: FirstLaunchPolicy.evaluatedKey)
        if endpoint == .onDevice {
            await refreshConnection()
            if models.contains(where: { $0.name == AppleOnDevice.modelID }) {
                selectedModel = AppleOnDevice.modelID
                if forChip { chip.modelID = AppleOnDevice.modelID }
            }
            return
        }
        guard chip.switchProvider(.onDevice) || chip.loadFailed else { return }
        if let previous = endpoint, !previous.isOnDevice {
            let record = RememberedLocal(endpoint: previous.url.absoluteString, keyFile: keyFile,
                                         requiresKey: hasAPIKey, selectedModel: selectedModel, efforts: effortByModel)
            suspendedLocal = record
            suspendedClient = client
            if let encoded = try? PropertyListEncoder().encode(record) { preferences?.set(encoded, forKey: Self.suspendedLocalKey) }
        }
        macHost.chatChanged()
        discoveryEpoch += 1
        effortByModel.removeAll()
        endpoint = .onDevice
        // Persist route first. On launch, an Apple route never reads an active key.
        preferences?.set(LocalAPIEndpoint.onDevice.url.absoluteString, forKey: Self.endpointKey)
        preferences?.removeObject(forKey: Self.keyFileKey)
        keyFile = nil; hasAPIKey = false; credentialIssue = nil
        client = OMLXClient(endpoint: .onDevice, usage: usageHooks)
        models = []; selectedModel = ""; localCatalogMessage = nil; connection = .checking
        await refreshConnection()
        if forChip && models.contains(where: { $0.name == AppleOnDevice.modelID }) { chip.modelID = AppleOnDevice.modelID }
    }

    func chooseSavedLocalProvider(session: URLSession? = nil) async {
        guard canChooseProviderModel, let record = suspendedLocal,
              let target = LocalAPIEndpoint(record.endpoint) else { return }
        preferences?.set(true, forKey: FirstLaunchPolicy.evaluatedKey)
        if record.requiresKey, record.keyFile == nil, suspendedClient == nil {
            reportError(title: "Reconnect your local server", message: "The previous API key was session-only. Enter it again in Local API Settings.",
                        action: .retryConnection, status: "")
            return
        }
        guard chip.switchProvider(target) || chip.loadFailed else { return }
        macHost.chatChanged()
        discoveryEpoch += 1
        effortByModel = record.efforts ?? [:]
        keyFile = record.keyFile; hasAPIKey = record.requiresKey; credentialIssue = nil
        if let file = record.keyFile, let data = try? PropertyListEncoder().encode(file) {
            preferences?.set(data, forKey: Self.keyFileKey)
        } else { preferences?.removeObject(forKey: Self.keyFileKey) }
        endpoint = target
        preferences?.set(target.url.absoluteString, forKey: Self.endpointKey)
        client = suspendedClient ?? (record.requiresKey ? nil : OMLXClient(endpoint: target, session: session, usage: usageHooks))
        suspendedLocal = nil; suspendedClient = nil
        preferences?.removeObject(forKey: Self.suspendedLocalKey)
        selectedModel = record.selectedModel; models = []; localCatalogMessage = nil; connection = .checking
        await refreshConnection(session: session)
    }

    /// A nil token refreshes this endpoint, an empty one explicitly forgets
    /// its credential. Switching addresses never reuses the previous token.
    func applyEndpoint(
        _ newValue: LocalAPIEndpoint?, apiKey: String? = nil, saveIn folder: URL? = nil,
        session: URLSession? = nil
    ) async {
        guard !isGenerating, activeGeneration == nil, !changingProvider, !resetting else { return }
        guard newValue?.isOnDevice != true || (apiKey == nil && AppleOnDevice.available) else { return }
        guard libraries?.isTemporary != true || folder == nil else { return }
        preferences?.set(true, forKey: FirstLaunchPolicy.evaluatedKey)
        if newValue?.isOnDevice == true, AppleOnDevice.available {
            await chooseAppleModel()
            return
        }
        if endpoint?.isOnDevice == true, let previous = savedLocalEndpoint, newValue == previous, apiKey == nil, session == nil {
            await chooseSavedLocalProvider()
            return
        }
        if newValue != endpoint || apiKey != nil || newValue == nil {
            let oldEndpoint = endpoint, oldSelection = selectedModel
            guard chip.switchProvider(newValue) || chip.loadFailed else { return }
            macHost.chatChanged()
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
                if let file = suspendedLocal?.keyFile, file != keyFile { try await credentials.forget(file) }
                suspendedLocal = nil; suspendedClient = nil
                preferences?.removeObject(forKey: Self.suspendedLocalKey)
                preferences?.set(encoded, forKey: Self.keyFileKey)
            } catch {
                if let replacement { try? await credentials.forget(replacement) }
                credentialIssue = error.localizedDescription
                _ = chip.switchProvider(oldEndpoint)
                changingProvider = false
                return
            }
            keyFile = replacement
            hasAPIKey = token != nil
            credentialIssue = nil
            if newValue != endpoint {
                effortByModel.removeAll()
                // Chip selected the destination’s isolated saved conversation above.
            }
            endpoint = newValue
            preferences?.set(newValue?.url.absoluteString, forKey: Self.endpointKey)
            client = newValue.map { OMLXClient(endpoint: $0, apiKey: token, session: session, usage: usageHooks) }
            models = []
            localCatalogMessage = nil
            // A credentials-only refresh stays on the same selected model.
            selectedModel = newValue != nil && oldEndpoint == newValue ? oldSelection : ""
            if newValue == nil { preferences?.removeObject(forKey: Self.modelSelectionKey) }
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
                client = OMLXClient(endpoint: endpoint, apiKey: token, session: session, usage: usageHooks)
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
        await client.setUsageHooks(usageHooks)
        guard epoch == discoveryEpoch else { return }
        if endpoint == nil {
            let health = await client.health()
            guard epoch == discoveryEpoch else { return }
            connection = health
        }
        do {
            let catalog = try await client.listCatalog()
            guard epoch == discoveryEpoch else { return }
            credentialIssue = nil
            models = catalog.models
            // Initial discovery can choose the first advertised model. Once
            // an exact ID has been selected (including from a saved chat),
            // disappearance or a failed refresh never silently substitutes it.
            if selectedModel.isEmpty { selectedModel = models.first?.name ?? "" }
            if endpoint != nil || !connection.isConnected {
                connection = .connected(model: selectedModelInfo?.name ?? "")
            }
            switch catalog.kind {
            case .empty:
                localCatalogMessage = "The server is connected, but its catalog is empty. Load a chat model on that server, then refresh."
            case .nonChatOnly:
                localCatalogMessage = "The server advertises only non-chat models. Load a chat model, then refresh."
            case .usable:
                localCatalogMessage = selectedModelInfo == nil
                    ? "The previously selected model is not in the current catalog. Choose another model explicitly."
                    : nil
            }
            if endpoint != nil, chip.modelID.isEmpty, selectedModelInfo != nil { chip.modelID = selectedModel }
            clearErrorNotice(matching: .retryConnection)
        } catch {
            guard epoch == discoveryEpoch else { return }
            if endpoint != nil {
                connection = .unavailable
                models = []
                localCatalogMessage = "The local catalog could not be refreshed. Any saved model choice was kept; no alternate model was selected."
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
        !resetting && !changingProvider && !isGenerating && activeGeneration == nil && !isolatedPython.isBusy && !isDeletingSession && !branchingChat && !projectActions.busy && !workspaceHost.writing && !plugins.issueSending && !plugins.gmailDraftSending
            && !plugins.expandedSending && !plugins.localAgendaJournal.busy && !plugins.customPlugins.busy && accounts.loading == nil && !schedule.notifications.changing
    }

    func librarySnapshot() async throws -> LibraryBackup {
        guard canReset, let store = store as? SessionStore, pendingUnsavedReplies.isEmpty else {
            throw LibraryBackup.Issue.busy
        }
        resetting = true
        defer { resetting = false }
        history.flush()
        artifacts.flush()
        let chipBackup = try chip.backup()
        miniChips.flushDrafts()
        guard history.issue == nil, !artifacts.loadFailed, !artifacts.unsaved,
              !schedule.loadFailed, !schedule.needsFlush, !miniChips.loadFailed,
              miniChips.storageIssue == nil else { throw LibraryBackup.Issue.busy }
        var backup = LibraryBackup(sessions: [], projects: projects.unlinked(), chats: history.index,
                                   team: miniChips.archive, artifacts: artifacts.items, schedule: schedule.archive.withoutFileGrants(),
                                   chip: chipBackup)
        backup.sessions = try await store.portableSnapshot()
        try backup.validate()
        return backup
    }

    /// The settings view confirms intent before invoking this operation.
    /// Invalidate in-flight reads so stale results cannot repopulate the UI.
    func fullReset() async throws {
        guard canReset, let store = store as? SessionStore else { throw CocoaError(.fileWriteUnknown) }
        resetting = true
        defer { resetting = false }
        // Only disposable worker copies are cleared. Never touch an
        // original source folder, and refuse reset while a worker is active.
        if isolatedPython.included {
            guard try await isolatedPython.cleanupAbandoned() else { throw CocoaError(.fileWriteUnknown) }
        }
        try usage.reset()
        sessionEpoch += 1
        sessionsRefreshEpoch += 1
        discoveryEpoch += 1
        discoveringModels = false
        try pet.reset()
        scratch.reset()
        macHost.stop()
        try workspaceHost.reset()
        workspaceClient.disconnect()
        macPeer.disconnect()
        try await plugins.reset()
        try accounts.reset()
        try schedule.reset()
        try artifacts.reset()
        try history.reset()
        try projectActions.reset()
        try subagentHistory.reset()
        try workflowRecovery.reset()
        try gitIndexRecovery.reset()
        try codingMissions.reset()
        if let keyFile { try await credentials.forget(keyFile) }
        if let file = suspendedLocal?.keyFile, file != keyFile { try await credentials.forget(file) }
        suspendedLocal = nil; suspendedClient = nil
        preferences?.removeObject(forKey: Self.suspendedLocalKey)
        client = nil
        endpoint = nil
        replyStyle = .balanced
        composerSendShortcut = .returnKey
        chatStartup = .continueLast
        followsLiveReply = true
        codeReview.reset()
        coding.close()
        try chip.reset()
        effortByModel.removeAll()
        keyFile = nil
        hasAPIKey = false
        credentialIssue = nil
        preferences?.removeObject(forKey: Self.keyFileKey)
        preferences?.removeObject(forKey: Self.endpointKey)
        preferences?.removeObject(forKey: Self.modelSelectionKey)
        // A confirmed whole-library reset restores the first-launch policy;
        // an ordinary disconnect retains the evaluated marker.
        preferences?.removeObject(forKey: FirstLaunchPolicy.evaluatedKey)
        models = []
        selectedModel = ""
        localCatalogMessage = nil
        connection = .unavailable
        do {
            try miniChips.reset()
            try await store.removeAllSessions()
        } catch {
            current = nil
            await refreshSessions()
            throw error
        }
        sessions = []
        current = nil
        projects = ChatProjects()
        for key in [libraries?.projectsKey ?? ChatProjects.key, "appearance", "accentTheme", "accentThemeCustom", WorkspaceCustomAccent.storageNameKey, WorkspaceReadingSize.key, WorkspaceReadingWidth.key, ChipCompanion.menuKey, SidebarPins.key,
                    WorkspaceLogo.manualKey, WorkspaceLogo.automaticKey, ComposerSendShortcut.key, ChatStartup.key,
                    ChatBehaviorDefaults.replyStyleKey, ChatBehaviorDefaults.followKey,
                    CodingSyntaxColor.storageKey, CodingEditorPreferences.indentKey, CodingEditorPreferences.fontSizeKey, CodingEditorPreferences.lineNumbersKey] {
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
            sessions = list.filter { $0.id != pendingBranchID && !hiddenUnverifiedBranches.contains($0.id) }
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
        if let error = error as? ModelUsagePolicyError { return ("Usage policy", error.localizedDescription, nil) }
        if let error = error as? AppleOnDevice.Issue { return ("On-device model", error.localizedDescription, nil) }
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
                        : "Check the API key in Settings → Local models, then reconnect.",
                    technicalDetail
                )
            case 404:
                return (
                    "Model not found",
                    "The selected model isn't available from the local API. Choose another model, then retry.",
                    technicalDetail
                )
            case 413:
                return ("Local request too large", "Shorten the draft or review a smaller context before retrying.", technicalDetail)
            case 429:
                return ("Local model busy", "The local server reported a rate or queue limit. Wait and check its status before trying again.", technicalDetail)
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

    @Published private(set) var branchingChat = false
    // An in-flight branch is never exposed to the linked catalog or sidebar
    // until its exact source scope and durable creation have been verified.
    private var pendingBranchID: String?
    private var hiddenUnverifiedBranches = Set<String>()

    var canBranchChat: Bool {
        guard let current else { return false }
        return !current.messages.isEmpty && !branchingChat && !resetting && !changingProvider
            && !isGenerating && activeGeneration == nil && !isDeletingSession
            && pendingUnsavedReplies[current.id] == nil && !projectActions.busy && !projectActions.waiting
            && projects.valid && !history.loadFailed && !showRenameAlert && !showDeleteConfirm
            && !current.messages.contains(where: { $0.state == .streaming })
    }

    func branchReview(messageID: UUID, mode: ChatBranchMode) -> ChatBranchReview? {
        guard canBranchChat, let source = current,
              let offset = source.messages.firstIndex(where: { $0.id == messageID }),
              mode != .editPrompt || (source.messages[offset].role == .user && source.messages[offset].state == .complete
                                      && !source.messages[offset].content.isEmpty)
        else { return nil }
        let project = projects.project(for: source.id)
        let section = history.index.effectiveSection(for: source.id, project: project?.id)
        return ChatBranchReview(source: source, message: source.messages[offset], mode: mode,
                                project: project, standaloneFolder: project == nil ? projects.folder(for: source.id) : nil,
                                sectionID: section?.id, sectionName: section?.name,
                                copiedCount: mode == .editPrompt ? offset : offset + 1)
    }

    private func branchScopeMatches(_ review: ChatBranchReview) -> Bool {
        let project = projects.project(for: review.source.id)
        return projects.valid && project == review.project
            && (project != nil || projects.folder(for: review.source.id) == review.standaloneFolder)
            && history.index.effectiveSection(for: review.source.id, project: project?.id)?.id == review.sectionID
    }

    /// UserDefaults is the existing authoritative project index. Verify both
    /// serialization and its stored value; never write a scoped branch when
    /// that index cannot be persisted or is already corrupt.
    private func branchProjectIndexPersisted() -> Bool {
        guard let preferences else { return false }
        let key = libraries?.projectsKey ?? ChatProjects.key
        guard preferences.synchronize(), let data = preferences.data(forKey: key),
              let stored = try? PropertyListDecoder().decode(ChatProjects.self, from: data)
        else { return false }
        return stored.valid && stored == projects
    }

    private func branchProjectIndexReadable() -> Bool {
        guard let preferences else { return true }
        let key = libraries?.projectsKey ?? ChatProjects.key
        guard preferences.object(forKey: key) != nil else { return projects == ChatProjects() }
        return branchProjectIndexPersisted()
    }

    private func cleanupBranchMetadata(_ id: String) {
        // Mutate only the generated ID; preserve unrelated changes made by
        // another window while the storage actor was saving.
        projects.move(id, to: nil)
        history.remove(id)
    }

    private func branchDestinationMatches(_ id: String, review: ChatBranchReview) -> Bool {
        let project = projects.project(for: id)
        return project == review.project
            && (project != nil || projects.folder(for: id) == review.standaloneFolder)
            && history.index.effectiveSection(for: id, project: project?.id)?.id == review.sectionID
            && (review.draft == nil || history.index.drafts[id] == review.draft)
            && ((project == nil && review.standaloneFolder == nil) || branchProjectIndexPersisted())
    }

    /// A branch writes exactly one new complete session to the local store.
    /// No user/assistant events are appended to the source; no model is called.
    @discardableResult func branchChat(_ review: ChatBranchReview, title: String) async throws -> String {
        guard canBranchChat else { throw ChatBranchIssue.busy }
        guard let source = current, ChatBranch.matches(source, snapshot: review.source),
              branchScopeMatches(review), ChatBranchReview.validTitle(title)
        else { throw ChatBranchIssue.changed }
        try Task.checkCancellation()
        history.flush()
        guard history.issue == nil, !history.loadFailed else { throw ChatBranchIssue.history }
        guard branchProjectIndexReadable() else { throw ChatBranchIssue.scope }
        let scoped = review.project != nil || review.standaloneFolder != nil
        if scoped, preferences == nil { throw ChatBranchIssue.scope }

        let id = UUID().uuidString.lowercased()
        // UUID collisions are vanishingly rare, but never touch metadata
        // already associated with another existing conversation.
        guard !sessions.contains(where: { $0.id == id }),
              projects.project(for: id) == nil, projects.folder(for: id) == nil,
              history.index.section(for: id) == nil, history.index.drafts[id] == nil
        else { throw ChatBranchIssue.write }

        branchingChat = true
        pendingBranchID = id
        sessionEpoch += 1
        let epoch = sessionEpoch
        defer {
            pendingBranchID = nil
            branchingChat = false
        }

        // Persist scope before the session becomes a file. A crash at this
        // point leaves only an inert membership/draft, never an unscoped copy.
        if let project = review.project { projects.move(id, to: project.id) }
        else if let folder = review.standaloneFolder { projects.assign(folder, toChat: id) }
        if scoped && !branchProjectIndexPersisted() {
            cleanupBranchMetadata(id)
            throw ChatBranchIssue.scope
        }
        if review.project == nil, let section = review.sectionID,
           !history.moveToSection(id, sectionID: section) {
            cleanupBranchMetadata(id)
            throw ChatBranchIssue.history
        }
        if let draft = review.draft {
            history.setDraft(draft, for: id)
            history.flush()
            if history.issue != nil {
                cleanupBranchMetadata(id)
                throw ChatBranchIssue.history
            }
        }

        let branch: Session
        do {
            branch = try await store.createBranch(id: id, source: source, through: review.message.id,
                                                  mode: review.mode, title: title.trimmingCharacters(in: .whitespacesAndNewlines))
        } catch {
            if let storeError = error as? SessionStoreError, case .writeOutcomeUncertain = storeError {
                // Preserve the scoped registration: a branch file may exist.
                // If its scope changed concurrently, hide it until recovery.
                if !branchDestinationMatches(id, review: review) { hiddenUnverifiedBranches.insert(id) }
                pendingBranchID = nil
                await refreshSessions()
                throw ChatBranchIssue.uncertain
            }
            cleanupBranchMetadata(id)
            if error is CancellationError { throw CancellationError() }
            throw ChatBranchIssue.write
        }

        guard !Task.isCancelled, epoch == sessionEpoch, !resetting, !changingProvider, !isGenerating,
              activeGeneration == nil, !isDeletingSession, current?.id == source.id,
              branchScopeMatches(review), branchDestinationMatches(id, review: review)
        else {
            // Never remove a chat another window selected after creation.
            guard current?.id != id else { throw ChatBranchIssue.uncertain }
            do { try await store.delete(id: id) }
            catch {
                if !branchDestinationMatches(id, review: review) { hiddenUnverifiedBranches.insert(id) }
                pendingBranchID = nil
                await refreshSessions()
                throw ChatBranchIssue.uncertain
            }
            cleanupBranchMetadata(id)
            pendingBranchID = nil
            await refreshSessions()
            throw ChatBranchIssue.changed
        }

        clearErrorNotice(preserving: .retryConnection)
        dismissedReplyID = nil
        current = branch
        draftPrompt = history.select(id)
        requestComposerFocus()
        pendingBranchID = nil
        await refreshSessions()
        return id
    }

    func newSession(in projectID: UUID? = nil, folder: ProjectFolder? = nil) async {
        _ = try? await createSessionReturningID(in: projectID, folder: folder)
    }

    /// Return the actual committed chat ID, not whichever chat is selected
    /// when the subsequent asynchronous sidebar refresh finishes. Linked
    /// callers also recheck device and project access before publication.
    func createSessionReturningID(in projectID: UUID? = nil, folder: ProjectFolder? = nil,
                                  authorized: @MainActor () -> Bool = { true }) async throws -> String {
        guard authorized() else { throw SyncProblem.denied }
        try Task.checkCancellation()
        guard !resetting, !branchingChat else { throw SyncProblem.busy }
        // Creating a session mid-stream would move `current` away from
        // the session the stream is writing to.
        guard !isStreaming, activeGeneration == nil else {
            setStatus("Wait for the reply to finish, or stop it first.", preserving: .retryConnection)
            throw SyncProblem.busy
        }
        let project = projects.folders.first { $0.id == projectID }
        if projectID != nil, project == nil || !projects.valid { throw SyncProblem.stale }
        sessionEpoch += 1
        let epoch = sessionEpoch
        let session: Session
        do {
            session = try await store.create(
                title: "New session",
                model: selectedModel.isEmpty ? nil : selectedModel
            )
        } catch {
            if epoch == sessionEpoch, !isStreaming, activeGeneration == nil {
                reportError(
                    title: "Couldn't create session",
                    message: "The session wasn't created. Check that the sessions folder is writable, then try again.",
                    detail: error.localizedDescription,
                    status: "Could not create session: \(error.localizedDescription)"
                )
            }
            throw SyncProblem.unsaved
        }
        let rejection: SyncProblem?
        if !authorized() { rejection = .denied }
        else if Task.isCancelled || epoch != sessionEpoch || resetting || isStreaming || activeGeneration != nil
                    || (projectID != nil && (!projects.valid || projects.folders.first { $0.id == projectID } != project)) {
            rejection = .stale
        } else { rejection = nil }
        if let rejection {
            // The create has not been published as the selected chat. Do
            // not delete it if local navigation found the new chat itself.
            // A failed cleanup is ambiguous, never a definitive refusal.
            guard current?.id != session.id else { throw SyncProblem.uncertain }
            do { try await store.delete(id: session.id) }
            catch { throw SyncProblem.uncertain }
            await refreshSessions()
            throw rejection
        }
        clearErrorNotice(preserving: .retryConnection)
        if let projectID { projects.move(session.id, to: projectID) }
        else if let folder { projects.assign(folder, toChat: session.id) }
        let moveScratch = current == nil
        current = session
        draftPrompt = history.select(session.id, moveScratch: moveScratch)
        requestComposerFocus()
        await refreshSessions()
        return session.id
    }

    func openSession(id: String, messageID: UUID? = nil,
                     authorized: @MainActor () -> Bool = { true }) async {
        guard authorized(), !resetting, !branchingChat, !isDeletingSession, !isStreaming, activeGeneration == nil,
              id != pendingBranchID, !hiddenUnverifiedBranches.contains(id) else { return }
        sessionEpoch += 1
        let epoch = sessionEpoch
        do {
            let loaded = try await store.load(id: id)
            guard authorized(), epoch == sessionEpoch, !isStreaming, activeGeneration == nil else { return }
            // Restore a reply whose save failed: it only exists in memory
            // until the next send to this session retries persisting it.
            clearErrorNotice(preserving: .retryConnection)
            dismissedReplyID = nil
            current = restoringPendingReply(into: loaded)
            draftPrompt = history.select(id)
            history.target = messageID
            if client != nil, let model = current?.model, LocalModelCatalog.validIdentifier(model) {
                selectedModel = model
                if endpoint != nil, selectedModelInfo == nil, !models.isEmpty {
                    localCatalogMessage = "This conversation's previously used model isn't in the current catalog. Choose another model explicitly."
                } else if selectedModelInfo != nil { localCatalogMessage = nil }
            }
            await refreshSessions()
        } catch {
            guard authorized(), epoch == sessionEpoch, !isStreaming, activeGeneration == nil else { return }
            reportError(
                title: "Couldn't open session",
                message: "The conversation couldn't be loaded. It may have moved or become unreadable.",
                detail: error.localizedDescription,
                status: "Could not open session: \(error.localizedDescription)"
            )
        }
    }

    func requestRename(id: String) {
        guard !branchingChat else { return }
        pendingRenameID = id
        renameText = sessions.first(where: { $0.id == id })?.title ?? ""
        showRenameAlert = true
    }

    func confirmRename() {
        showRenameAlert = false
        guard !resetting, !branchingChat, let id = pendingRenameID else { return }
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
                guard !branchingChat, !isStreaming, activeGeneration == nil else {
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
        guard !branchingChat else { return }
        pendingDeleteID = id
        showDeleteConfirm = true
    }

    func confirmDelete() {
        guard !resetting, !branchingChat, let id = pendingDeleteID else { return }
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
            history.remove(id)
            if current?.id == id {
                current = nil
                draftPrompt = history.select(nil)
            }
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
               epoch == sessionEpoch, current == nil, draftPrompt.isEmpty,
               let first = sessions.first(where: { !history.index.archived.contains($0.id) }) {
                await openSession(id: first.id)
            }
        }
    }

    // MARK: - Chip

    var canSendToChip: Bool {
        canPickModel && client != nil && models.contains { $0.name == chip.modelID }
    }

    func sendToChip(retry: Bool = false, linkedDevice: UUID? = nil) {
        guard canSendToChip, let client, let context = chip.begin(retry: retry) else { return }
        let model = chip.modelID
        let instructions = chip.instructionsForReply(allowPersonalNotes: linkedDevice == nil)
        linkedChipDevice = linkedDevice
        // Claim the local model before suspending. Stop keeps the claim until
        // the stream unwinds, so a late delta cannot land in a newer bubble.
        chipTask = Task { [weak self, chip] in
            defer { self?.chipTask = nil; self?.linkedChipDevice = nil }
            do {
                try Task.checkCancellation()
                if let self { await client.setUsageHooks(self.usageHooks) }
                let result = try await client.streamChat(
                    model: model, messages: context, systemPrompt: instructions
                ) { delta in
                    await chip.receive(delta)
                }
                try Task.checkCancellation()
                switch result.disposition {
                case .complete: chip.finish(.complete)
                case .incomplete, .outputLimit: chip.finish(.interrupted, problem: result.localStop?.localizedDescription ?? "The reply stopped before completing. Partial text was retained.")
                case .filtered: chip.finish(.failed, problem: "The local model reported a content filter.")
                case .empty: chip.finish(.failed, problem: "The model returned an empty reply.")
                case .malformed, .unsupportedFinish: chip.finish(.failed, problem: "The model returned an unsupported or malformed reply.")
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

    // MiniChips and Code Review share the same local model slot as chat.
    // A handoff keeps the slot until the entire chain has stopped.
    @discardableResult
    func runWorkspaceTask(
        for page: WorkspacePage,
        operation: @escaping @MainActor (OMLXClient) async -> Void
    ) -> Bool {
        guard canPickModel, !models.isEmpty, let client else { return false }
        workspaceGeneration = page
        workspaceTask = Task { [weak self] in
            defer {
                self?.workspaceTask = nil
                self?.workspaceGeneration = nil
                self?.linkedTeamDevice = nil
            }
            if let self { await client.setUsageHooks(self.usageHooks) }
            await operation(client)
        }
        return true
    }

    func stopWorkspaceTask(for page: WorkspacePage) {
        if workspaceGeneration == page { workspaceTask?.cancel() }
    }

    // MARK: - Chat

    /// Claim a generation synchronously and return its token and write
    /// lease. Only one send or retry can hold the claim at a time.
    private func beginGeneration(
        prompt: String? = nil
    ) -> (token: Int, lease: SessionWriteLease)? {
        guard !isDeletingSession, !branchingChat, generationClaim.claim() else { return nil }
        sessionEpoch += 1
        generationCounter += 1
        let token = generationCounter
        let lease = SessionWriteLease()
        activeGeneration = token
        activeReceipt = nil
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
        linkedGeneration = nil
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

    /// A linked Mac may append only to the exact shared snapshot. Persist
    /// its request ID as the message ID before acknowledging the send. A
    /// reconnect can then resolve a lost response without running twice.
    func acceptLinkedPrompt(_ text: String, change: UUID, session: Session, device: UUID, model: String) async throws {
        guard current?.id == session.id, current?.nextEvent == session.nextEvent,
              pendingUnsavedReplies[session.id] == nil, canUseEndpoint, model == selectedModel,
              !isGenerating, let generation = beginGeneration() else { throw MacWire.Issue.busy }
        let token = generation.token
        linkedGeneration = (device, token)
        let item = ChatMessage(id: change, position: session.nextEvent, role: .user, content: text, state: .complete)
        do {
            let saved = try await store.appendMessage(item, to: session, selectingModel: model, lease: generation.lease)
            try ensureCurrent(token)
            guard current?.id == saved.id, saved.messages.last?.id == change,
                  saved.nextEvent == session.nextEvent + 1 else { throw MacWire.Issue.stale }
            current = saved
            try beginStreaming(token: token)
            generationTask = Task { [weak self] in
                guard let self else { return }
                await self.refreshSessions()
                await self.streamReply(session: saved, model: model, context: ChatContext.messages(for: saved.messages),
                                       token: token, lease: generation.lease)
            }
        } catch {
            finishGeneration(token: token)
            await reconcileStoredSessionIfIdle(sessionID: session.id)
            if case SessionStoreError.conflict = error { throw MacWire.Issue.stale }
            throw (error as? MacWire.Issue) ?? .unsaved
        }
    }

    /// Remote mutations run against the stored revision rather than dispatching UI alerts.
    func renameLinkedSession(_ session: Session, title: String, authorized: @MainActor () -> Bool) async throws {
        guard !isGenerating, !resetting, activeGeneration == nil, authorized() else { throw SyncProblem.busy }
        let saved = try await store.rename(session, title: title)
        if current?.id == session.id, !isGenerating { current = restoringPendingReply(into: saved) }
        await refreshSessions()
    }

    func linkedGenerationOwned(by device: UUID) -> Bool {
        linkedGeneration?.device == device && linkedGeneration?.token == activeGeneration && activeGeneration != nil
    }

    func recordLinkedTeamStart(_ device: UUID) {
        if workspaceGeneration == .miniChips { linkedTeamDevice = device }
    }

    func stopLinkedGeneration(from device: UUID) {
        if linkedChipDevice == device { stopChip() }
        if linkedTeamDevice == device { stopWorkspaceTask(for: .miniChips) }
        if let generation = linkedGeneration, generation.device == device, generation.token == activeGeneration {
            stop()
        }
    }

    /// A reviewed local turn has exactly one dispatch attempt. Route, model,
    /// transcript revision and draft are checked synchronously before claiming
    /// generation; persisted history is checked again before any model call.
    func confirmLocalContext(_ plan: LocalContextPlan) throws {
        let clock = ContinuousClock.now
        usedLocalContextPlans = usedLocalContextPlans.filter { $0.value > clock }
        guard usedLocalContextPlans[plan.id] == nil else { throw LocalContextPlan.Issue.expired }
        if plan.monotonicDeadline > clock { usedLocalContextPlans[plan.id] = plan.monotonicDeadline }
        guard plan.isUnexpired(monotonic: clock) else { throw LocalContextPlan.Issue.expired }
        guard canChooseProviderModel, canUseEndpoint, projects.valid,
              plan.matchesProject(projects.project(for: current?.id)),
              plan.matchesBeforeAppend(current), plan.matchesDraft(draftPrompt),
              plan.matchesRoute(endpoint: endpoint, model: selectedModel, instructions: replyStyle.instructions, effort: selectedEffort, clientID: reviewedLocalClientID),
              let generation = beginGeneration(prompt: plan.prompt) else { throw LocalContextPlan.Issue.stale }
        generationTask = Task { [weak self] in
            await self?.sendAsync(plan.prompt, token: generation.token, lease: generation.lease, reviewedLocal: plan)
        }
        draftPrompt = ""
    }

    /// A reviewed local retry uses the persisted original selection only,
    /// with a fresh approval of the current route and no duplicate prompt.
    var canReviewLocalRetry: Bool {
        !isGenerating && canChooseProviderModel && canUseEndpoint
            && LocalContextRetryPlan.originalReviewedUser(in: current) != nil
    }

    func confirmLocalRetry(_ plan: LocalContextRetryPlan) throws {
        let clock = ContinuousClock.now
        usedLocalContextPlans = usedLocalContextPlans.filter { $0.value > clock }
        guard usedLocalContextPlans[plan.id] == nil else { throw LocalContextPlan.Issue.expired }
        if plan.monotonicDeadline > clock { usedLocalContextPlans[plan.id] = plan.monotonicDeadline }
        guard plan.isUnexpired(monotonic: clock) else { throw LocalContextPlan.Issue.expired }
        guard canReviewLocalRetry, projects.valid, plan.matchesProject(projects.project(for: current?.id)),
              plan.matchesBeforeRetry(current),
              plan.matchesRoute(endpoint: endpoint, model: selectedModel, instructions: replyStyle.instructions, effort: selectedEffort, clientID: reviewedLocalClientID),
              let generation = beginGeneration() else { throw LocalContextPlan.Issue.stale }
        generationTask = Task { [weak self] in
            await self?.retryAsync(sessionID: plan.sessionID, token: generation.token, lease: generation.lease,
                                   reviewedRetry: plan)
        }
    }

    /// The cloud sheet is the only path for authorizing a remote turn.
    /// Compare the exact preview again before taking the regular chat slot.
    func confirmCloud(_ turn: CloudTurn) throws {
        do {
            guard !resetting, !changingProvider, !isGenerating, !branchingChat, accounts.permits(turn), cloudAllowed,
                  turn.matchesProject(projects.project(for: current?.id)), turn.matchesBeforeAppend(current),
                  turn.prompt.utf8.elementsEqual(draftPrompt.trimmingCharacters(in: .whitespacesAndNewlines).utf8),
                  turn.baseInstructions.utf8.elementsEqual((replyStyle.instructions ?? "Answer the user's request.").utf8)
            else { throw CloudIssue.expired }
            _ = try turn.body()
            guard accounts.claimReviewedTurn(turn) else { throw CloudIssue.expired }
            guard let generation=beginGeneration(prompt:turn.prompt) else {
                accounts.abandonNewClaim(turn)
                throw CloudIssue.expired
            }
            generationTask = Task { [weak self] in
                await self?.sendAsync(turn.prompt, token: generation.token, lease: generation.lease, cloud: turn)
            }
            draftPrompt = ""
        } catch {
            accounts.invalidateReviewedTurn(turn)
            throw error
        }
    }

    /// Send the composer's current text and clear it, matching the UI flow.
    func sendDraft() {
        let text = draftPrompt
        guard send(text) else { return }
        draftPrompt = ""
    }

    private struct PendingReplySaveError: Error {
        let underlying: Error
        let staleAnchor: Bool
        init(underlying: Error, staleAnchor: Bool = false) {
            self.underlying=underlying;self.staleAnchor=staleAnchor
        }
    }

    private static func exactPendingMessage(_ lhs:ChatMessage,_ rhs:ChatMessage)->Bool {
        var a=lhs,b=rhs
        // The event position is part of the reviewed transcript. Only
        // storage's date precision is ignored; role/state/receipt/text stay
        // byte-exact (including Unicode).
        a.at = .distantPast;b.at = .distantPast
        let encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys]
        guard let first=try? encoder.encode(a),let second=try? encoder.encode(b) else{return false}
        return first==second
    }

    private static func exactSavedPending(_ pending: ChatMessage, in session: Session,
                                          anchor: StreamingDraftAnchor?) -> Bool {
        guard let anchor, session.id == anchor.sessionID,
              pending.position == anchor.expectedNextEvent,
              session.nextEvent > anchor.expectedNextEvent,
              session.messages.contains(where:{ Self.exactPendingMessage($0,pending) }) else{return false}
        var before=session
        before.messages=session.messages.filter{$0.position<anchor.expectedNextEvent}
        before.nextEvent=anchor.expectedNextEvent
        return anchor.matches(before)
    }

    var hasRetainedReply: Bool {
        current.map{pendingUnsavedReplies[$0.id] != nil} == true
    }

    func retainedReplyIsCurrent(_ preview:RetainedReplyPreview)->Bool {
        guard !isGenerating,!resetting,current?.id==preview.sessionID,
              let pending=pendingUnsavedReplies[preview.sessionID] else{return false}
        return pending.anchor==preview.anchor && Self.exactPendingMessage(pending.message,preview.reviewedMessage) &&
            pending.message.id==preview.id && pending.message.state==preview.state &&
            pending.message.content.utf8.elementsEqual(preview.text.utf8)
    }

    /// Read the saved transcript only for this explicit local recovery view.
    func prepareRetainedReply() async throws -> RetainedReplyPreview? {
        guard !isGenerating,!resetting,let id=current?.id,let captured=pendingUnsavedReplies[id] else{return nil}
        let stored=try await store.load(id:id)
        guard !isGenerating,!resetting,current?.id==id,let fresh=pendingUnsavedReplies[id],
              Self.exactPendingMessage(fresh.message,captured.message) else{throw SessionStoreError.conflict(id)}
        if Self.exactSavedPending(captured.message,in:stored,anchor:captured.anchor) {
            clearPendingReply(for:id,ifMatching:captured.message.id)
            current=stored
            return nil
        }
        return RetainedReplyPreview(id:captured.message.id,sessionID:id,text:captured.message.content,
            state:captured.message.state,parentMatches:captured.anchor?.matches(stored)==true,detail:captured.detail,
            reviewedMessage:captured.message,anchor:captured.anchor)
    }

    /// A separate artifact never becomes part of the chat or confers a grant.
    func saveRetainedReplyAsArtifact(_ preview:RetainedReplyPreview) throws {
        guard retainedReplyIsCurrent(preview),preview.byteCount<=ArtifactLibrary.sizeLimit else {
            throw ProjectProblem("The retained reply changed or is too large. The reply remains retained.")
        }
        // Specialized atomic archive-CAS operation, not the generic draft
        // creation path. Read back the exact durable selected item.
        let id=try artifacts.createRetainedReplyArtifact(title:"Retained reply",body:preview.text)
        let durable=try artifacts.currentItemsForEvidence([id])
        guard durable.count==1,durable.first?.id==id,
              durable.first?.body.utf8.elementsEqual(preview.text.utf8)==true else {
            throw ProjectProblem("Could not confirm the separate artifact was saved. The reply remains retained.")
        }
    }

    /// Explicitly stop automatic memory retries after the owner has chosen
    /// to retain/copy the reply separately. Never delete its streaming
    /// checkpoint here; the separate recovery inspector owns that decision.
    func detachRetainedReply(_ preview:RetainedReplyPreview) async throws {
        guard retainedReplyIsCurrent(preview) else{throw SessionStoreError.conflict(preview.sessionID)}
        let stored=try await store.load(id:preview.sessionID)
        guard retainedReplyIsCurrent(preview) else{throw SessionStoreError.conflict(preview.sessionID)}
        pendingUnsavedReplies[preview.sessionID]=nil
        dismissedReplyID=nil
        current=stored
        setStatus("Retained reply separated")
        await refreshSessions()
    }

    private func reportPendingReplyFailure(_ error:PendingReplySaveError) {
        if error.staleAnchor {
            reportError(title:"Retained reply needs review",
                message:"The saved conversation changed since the previous reply. No new model request was sent. Review the retained reply separately before continuing.",
                detail:error.underlying.localizedDescription,action:.reviewPendingReply,
                status:"Retained reply needs review")
        } else {
            reportError(title:"Couldn't save previous reply",
                message:"Your message wasn't sent because the previous reply couldn't be saved. Check that the sessions folder is writable, then try again.",
                detail:error.underlying.localizedDescription,action:.reviewPendingReply,
                status:"Previous reply could not be saved: \(error.underlying.localizedDescription)")
        }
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
        guard let retained = pendingUnsavedReplies[session.id] else { return session }
        let pending=retained.message
        if session.messages.contains(where:{$0.id==pending.id}) {
            // Only an exact saved message proves a lost return. A same-ID
            // replacement must not discard the retained bytes.
            if Self.exactSavedPending(pending,in:session,anchor:retained.anchor) { clearPendingReply(for:session.id,ifMatching:pending.id) }
            return session
        }
        guard retained.anchor?.matches(session)==true else{return session}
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
            if let retained = pendingUnsavedReplies[sessionID] {
                let pending = retained.message
                if session.messages.contains(where:{$0.id==pending.id}) {
                    guard Self.exactSavedPending(pending,in:session,anchor:retained.anchor) else {
                        throw PendingReplySaveError(underlying:SessionStoreError.conflict(sessionID),staleAnchor:true)
                    }
                    clearPendingReply(for: sessionID, ifMatching: pending.id)
                } else {
                    guard retained.anchor?.matches(session)==true else {
                        throw PendingReplySaveError(underlying:SessionStoreError.conflict(sessionID),staleAnchor:true)
                    }
                    do {
                        // If a different persisted model choice appeared
                        // after the failed reply, preserve it on recovery.
                        let selection = LocalContextPlan.exactOptional(retained.expectedModel, session.model)
                            ? retained.selectingModel : nil
                        session = try await store.appendMessage(
                            pending, to: session, selectingModel: selection, lease: lease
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
        text: String, token: Int, lease: SessionWriteLease, reviewedLocal: LocalContextPlan? = nil,
        cloud: CloudTurn? = nil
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
                let updated: Session
                if let plan = reviewedLocal {
                    guard snapshot.messages.isEmpty else { throw LocalContextPlan.Issue.stale }
                    updated = try await store.appendMessage(
                        ChatMessage(id: plan.id, position: snapshot.nextEvent, role: .user,
                                    content: text, state: .complete, reviewedContext: true, reviewedLocalContext: plan.metadata),
                        to: snapshot, lease: lease
                    )
                } else if let cloud {
                    guard snapshot.messages.isEmpty else { throw CloudIssue.expired }
                    updated = try await store.appendMessage(
                        ChatMessage(id: cloud.id, position: snapshot.nextEvent, role: .user, content: text, state: .complete,
                                    reviewedContext: true, reviewedImageCount: cloud.images.isEmpty ? nil : cloud.images.count),
                        to: snapshot, lease: lease
                    )
                } else {
                    updated = try await store.appendUserMessage(to: snapshot, content: text, lease: lease)
                }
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
                if reviewedLocal != nil || cloud != nil {
                    // A competing writer owns the new revision; retain it
                    // rather than deleting a conversation we no longer own.
                    await refreshSessions()
                    if cloud != nil { throw CloudIssue.expired }
                    throw LocalContextPlan.Issue.stale
                }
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
        _ text: String, token: Int, lease: SessionWriteLease, cloud: CloudTurn? = nil,
        reviewedLocal: LocalContextPlan? = nil
    ) async {
        do {
            try ensureCurrent(token)
            guard !branchingChat else { throw CancellationError() }
            if let plan = reviewedLocal {
                guard plan.isUnexpired(), projects.valid, plan.matchesProject(projects.project(for: current?.id)),
                      plan.matchesBeforeAppend(current), plan.matchesRoute(endpoint: endpoint, model: selectedModel, instructions: replyStyle.instructions, effort: selectedEffort, clientID: reviewedLocalClientID)
                else { throw LocalContextPlan.Issue.stale }
            }
            if let cloud {
                guard cloud.matchesProject(projects.project(for: current?.id)), cloud.matchesBeforeAppend(current), accounts.permits(cloud), cloudAllowed else { throw CloudIssue.expired }
            }
            var session: Session
            if let current {
                session = try await loadSessionPersistingPending(
                    sessionID: current.id, token: token, lease: lease
                )
                if let plan = reviewedLocal {
                    guard projects.valid, plan.matchesProject(projects.project(for: session.id)),
                          plan.matchesBeforeAppend(session) else { throw LocalContextPlan.Issue.stale }
                    do {
                        session = try await store.appendMessage(
                            ChatMessage(id: plan.id, position: session.nextEvent, role: .user,
                                        content: text, state: .complete, reviewedContext: true, reviewedLocalContext: plan.metadata),
                            to: session, lease: lease
                        )
                        noteUserMessagePersisted(token: token)
                    } catch SessionStoreError.conflict { throw LocalContextPlan.Issue.stale }
                } else if let cloud {
                    guard cloud.matchesProject(projects.project(for: session.id)), cloud.matchesBeforeAppend(session), accounts.permits(cloud), cloudAllowed else { throw CloudIssue.expired }
                    do {
                        session = try await store.appendMessage(
                            ChatMessage(id: cloud.id, position: session.nextEvent, role: .user, content: text, state: .complete,
                                        reviewedContext: true, reviewedImageCount: cloud.images.isEmpty ? nil : cloud.images.count),
                            to: session, lease: lease
                        )
                        noteUserMessagePersisted(token: token)
                    } catch SessionStoreError.conflict { throw CloudIssue.expired }
                } else {
                    session = try await appendUserMessageWithRetry(
                        to: session, content: text, token: token, lease: lease
                    )
                }
            } else {
                session = try await createSessionAndAppendUserMessage(
                    text: text, token: token, lease: lease, reviewedLocal: reviewedLocal, cloud: cloud
                )
            }
            try ensureCurrent(token)
            let created = current == nil
            current = session
            if created { draftPrompt = history.select(session.id, moveScratch: true) }
            await refreshSessions()
            try ensureCurrent(token)

            if let cloud {
                guard cloud.matchesProject(projects.project(for: session.id)), cloud.matchesAfterAppend(session), accounts.permits(cloud), cloudAllowed,
                      cloud.baseInstructions.utf8.elementsEqual((replyStyle.instructions ?? "Answer the user's request.").utf8)
                else { throw CloudIssue.expired }
                setStatus("streaming…", preserving: .retryConnection)
                try beginStreaming(token: token)
                await streamReply(session: session, model: cloud.model, context: cloud.context, token: token,
                                  lease: lease, cloud: cloud)
                return
            }
            let model = selectedModel.isEmpty ? (session.model ?? "") : selectedModel
            guard !model.isEmpty else {
                if activeGeneration == token {
                    reportMissingModel()
                    finishGeneration(token: token)
                }
                return
            }
            // Ordinary send still uses complete eligible history. A reviewed
            // turn never falls back to it, including after a persisted race.
            let context: [ChatMessage]
            if let plan = reviewedLocal {
                guard plan.isUnexpired(), projects.valid, plan.matchesProject(projects.project(for: session.id)),
                      plan.matchesRoute(endpoint: endpoint, model: model, instructions: replyStyle.instructions, effort: selectedEffort, clientID: reviewedLocalClientID),
                      let exact = plan.context(afterAppend: session, expectedUserID: plan.id) else { throw LocalContextPlan.Issue.stale }
                context = exact
            } else {
                context = ChatContext.messages(for: session.messages)
            }
            draftReply = ""
            setStatus("streaming…", preserving: .retryConnection)
            try beginStreaming(token: token)
            await streamReply(
                session: session, model: model, context: context,
                token: token, lease: lease, reviewedLocal: reviewedLocal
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
        } catch let contextError as LocalContextPlan.Issue {
            guard activeGeneration == token else { return }
            let persisted = activeSendPromptPersisted
            if !persisted { restoreDraftPrompt(text, token: token) }
            finishGeneration(token: token)
            reportError(title: "Reviewed context changed",
                        message: persisted
                            ? "Your message was saved, but the reviewed context changed before dispatch. No model request was sent. Edit the prompt as a new message and review again."
                            : "No model request was sent. The draft was retained; reopen context review.",
                        detail: contextError.localizedDescription, status: "Reviewed context stopped")
            await reconcileStoredSessionIfIdle()
        } catch let cloudError as CloudIssue {
            guard activeGeneration == token else { return }
            let persisted = activeSendPromptPersisted
            if !persisted { restoreDraftPrompt(text, token: token) }
            finishGeneration(token: token)
            reportError(title: "Cloud review stopped",
                        message: persisted
                            ? "Your message was saved, but the cloud review changed before dispatch. No image or model request was sent. Edit the prompt as a new message and review again."
                            : "No image or model request was sent. The draft was retained; open a new cloud review.",
                        detail: cloudError.localizedDescription, status: "Cloud review stopped")
            await reconcileStoredSessionIfIdle()
        } catch let pendingError as PendingReplySaveError {
            let wasCurrent = activeGeneration == token
            if wasCurrent, (reviewedLocal != nil || cloud != nil || pendingError.staleAnchor), !activeSendPromptPersisted {
                restoreDraftPrompt(text, token: token)
            }
            finishGeneration(token: token)
            if wasCurrent {
                reportPendingReplyFailure(pendingError)
            }
        } catch {
            let wasCurrent = activeGeneration == token
            if wasCurrent, (reviewedLocal != nil || cloud != nil), !activeSendPromptPersisted { restoreDraftPrompt(text, token: token) }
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
        guard !isGenerating, let current, current.messages.last?.receipt?.remote != true,
              !LocalContextPlan.blocksUnreviewedRetry(current.messages) else { return false }
        return ChatContext.retryMessages(for: current.messages) != nil
    }

    /// Retry the latest failed or interrupted attempt: start a new
    /// generation from the original prompt, without duplicating the
    /// user message and without the failed or partial reply in the
    /// model context. The earlier attempt stays in the transcript.
    func retryLastReply() {
        guard canUseEndpoint, canRetryLastReply else { return }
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
        sessionID: String, token: Int, lease: SessionWriteLease, reviewedRetry: LocalContextRetryPlan? = nil
    ) async {
        do {
            let session = try await loadSessionPersistingPending(
                sessionID: sessionID, token: token, lease: lease
            )
            // Reflect a reconciled transcript (a pending save or a stopped
            // setup write that reached disk) before streaming starts.
            if current?.id == sessionID {
                current = session
            }
            let context: [ChatMessage]
            let model: String
            if let plan = reviewedRetry {
                guard plan.isUnexpired(), projects.valid, plan.matchesProject(projects.project(for: session.id)),
                      plan.matchesBeforeRetry(session), plan.matchesRoute(endpoint: endpoint, model: selectedModel, instructions: replyStyle.instructions, effort: selectedEffort, clientID: reviewedLocalClientID)
                else { throw LocalContextPlan.Issue.stale }
                context = plan.context
                model = plan.model
            } else {
                guard !LocalContextPlan.blocksUnreviewedRetry(session.messages),
                      let retry = ChatContext.retryMessages(for: session.messages) else {
                    finishGeneration(token: token)
                    await refreshSessions()
                    return
                }
                context = retry
                model = selectedModel.isEmpty ? (session.model ?? "") : selectedModel
            }
            guard !model.isEmpty else {
                if activeGeneration == token {
                    reportMissingModel()
                    finishGeneration(token: token)
                }
                await refreshSessions()
                return
            }
            draftReply = ""
            setStatus("streaming…", preserving: .retryConnection)
            try beginStreaming(token: token)
            await streamReply(
                session: session, model: model, context: context,
                token: token, lease: lease, reviewedLocal: reviewedRetry
            )
        } catch is CancellationError {
            if activeGeneration == token {
                draftReply = ""
                setStatus("stopped", preserving: .retryConnection)
                finishGeneration(token: token)
            }
            await reconcileStoredSessionIfIdle(sessionID: sessionID)
        } catch let contextError as LocalContextPlan.Issue {
            guard activeGeneration == token else { return }
            finishGeneration(token: token)
            reportError(title: "Reviewed retry changed",
                        message: "No model request was sent. Open a new review of the original context.",
                        detail: contextError.localizedDescription, status: "Reviewed retry stopped")
            await reconcileStoredSessionIfIdle()
        } catch let pendingError as PendingReplySaveError {
            let wasCurrent = activeGeneration == token
            finishGeneration(token: token)
            if wasCurrent { reportPendingReplyFailure(pendingError) }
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
        endpoint != nil && !resetting && !changingProvider && !branchingChat && !discoveringModels && !isGenerating
    }

    var canRecheckForSchedule: Bool { client != nil && endpoint != nil && credentialIssue == nil }

    /// A previously saved chat may refer to a different server's model.
    var canUseEndpoint: Bool {
        guard !isChipStreaming, workspaceGeneration == nil, !resetting, !changingProvider, !branchingChat, client != nil,
              !discoveringModels || !models.isEmpty else { return false }
        return endpoint == nil || selectedModelInfo != nil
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
        messageID: UUID = UUID(), lease: SessionWriteLease, selectingModel: String?
    ) async -> Bool {
        let message = ChatMessage(
            id: messageID,
            position: session.nextEvent,
            role: .assistant,
            content: content,
            state: state, receipt: activeReceipt
        )
        do {
            _ = try await store.appendMessage(message, to: session, selectingModel: selectingModel, lease: lease)
            pendingUnsavedReplies[session.id] = nil
            return true
        } catch {
            let parent=session.messages.last(where:{$0.role == .user})?.id
            let anchor=parent.flatMap{StreamingDraftAnchor(session:session,parentUserID:$0)}
            pendingUnsavedReplies[session.id] = (message, error.localizedDescription, selectingModel, session.model, anchor)
            statusMessage = "Reply could not be saved: \(error.localizedDescription)"
            if current?.id == session.id,let shown=current,anchor?.matches(shown)==true {
                var updated = shown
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
        session: Session, parentUserID: UUID?, token: Int, draftID: UUID
    ) async throws {
        guard let parentUserID, let anchor = StreamingDraftAnchor(session: session, parentUserID: parentUserID) else {
            throw SessionStoreError.conflict(session.id)
        }
        let receipt = activeReceipt
        activeStreamingDraft = ActiveStreamingDraft(token: token, anchor: anchor, messageID: draftID,
                                                     cursor: nil, visibleUTF8Count: 0, lastSavedReceipt: nil)
        do {
            let cursor = try await store.beginStreamingDraft(anchor: anchor, messageID: draftID, receipt: receipt)
            if activeStreamingDraft?.messageID == draftID {
                activeStreamingDraft?.cursor = cursor
                activeStreamingDraft?.lastSavedReceipt = receipt
            }
        } catch SessionStoreError.conflict(let id) {
            throw SessionStoreError.conflict(id)
        } catch {
            guard activeStreamingDraft?.messageID == draftID else { return }
            reportError(title: "Couldn't save reply checkpoint", message: "The reply may be lost if the app closes before it finishes. Copy it if needed.", detail: error.localizedDescription, status: "Reply checkpoint could not be saved.")
        }
    }

    private func receiveStreamingUsage(input: Int?, output: Int?, token: Int, draftID: UUID) async {
        guard activeGeneration == token, var draft = activeStreamingDraft,
              draft.token == token, draft.messageID == draftID, var receipt = activeReceipt else { return }
        let counts = ReportedModelUsage(input: input, output: output)
        let previous = receipt
        if let value = counts.input { receipt.inputTokens = value }
        if let value = counts.output { receipt.outputTokens = value }
        guard receipt != previous else { return }
        activeReceipt = receipt
        // Persist a receipt-only frame immediately, even if the provider
        // stalls after reporting usage and sends no further text. The same
        // exact cursor and anchor rules apply as for a visible delta.
        guard let cursor = draft.cursor, cursor.utf8Count == draft.visibleUTF8Count,
              draft.lastSavedReceipt != receipt else { return }
        do {
            draft.cursor = try await store.appendStreamingDraft(anchor: draft.anchor, messageID: draftID,
                cursor: cursor, delta: "", receipt: receipt)
            draft.lastSavedReceipt = receipt
        } catch {
            draft.cursor = nil
            guard activeStreamingDraft?.messageID == draftID else { return }
            reportError(title: "Couldn't save reply checkpoint", message: "The provider reported usage, but the checkpoint could not be saved. The live reply may be lost if the app closes.", detail: error.localizedDescription, status: "Reply checkpoint could not be saved.")
        }
        guard activeStreamingDraft?.messageID == draftID else { return }
        activeStreamingDraft = draft
    }

    private func receiveStreamingToken(
        _ delta: String, generationToken: Int, draftID: UUID
    ) async {
        guard !delta.isEmpty, var draft = activeStreamingDraft,
              draft.token == generationToken, draft.messageID == draftID else { return }
        let count = delta.utf8.count
        if let cursor = draft.cursor, cursor.utf8Count == draft.visibleUTF8Count {
            // Only the new UTF-8 delta reaches the journal. The exact cursor
            // is advanced after the bounded physical frame is synchronized,
            // then we expose the delta to the transcript UI.
            do {
                let receipt = activeReceipt
                let next = try await store.appendStreamingDraft(anchor: draft.anchor, messageID: draftID,
                    cursor: cursor, delta: delta, receipt: receipt)
                draft.cursor = next
                draft.lastSavedReceipt = receipt
            } catch {
                draft.cursor = nil // uncertain I/O: no more append past a torn frame
                guard activeStreamingDraft?.messageID == draftID else { return }
                reportError(title: "Couldn't save reply checkpoint", message: "The reply may be lost if the app closes before it finishes. Copy it if needed.", detail: error.localizedDescription, status: "Reply checkpoint could not be saved.")
            }
        }
        guard activeStreamingDraft?.messageID == draftID else { return }
        draft.visibleUTF8Count += count
        activeStreamingDraft = draft
        draftReply.append(delta)
    }

    private func flushStreamingDraft(
        content: String, token: Int, draftID: UUID
    ) async {
        guard var draft = activeStreamingDraft, draft.token == token, draft.messageID == draftID else { return }
        do {
            let receipt = activeReceipt
            if let cursor = draft.cursor, cursor.utf8Count == draft.visibleUTF8Count,
               cursor.utf8Count == content.utf8.count {
                if receipt != draft.lastSavedReceipt {
                    draft.cursor = try await store.appendStreamingDraft(anchor: draft.anchor, messageID: draftID,
                        cursor: cursor, delta: "", receipt: receipt)
                    draft.lastSavedReceipt = receipt
                }
            } else {
                // An earlier I/O failure may have left a torn frame. Attempt
                // a single exact-prefix-verified snapshot immediately before
                // the normal assistant session save; never auto-replay.
                try await store.saveStreamingDraft(anchor: draft.anchor, messageID: draftID, content: content, receipt: receipt)
            }
            if activeStreamingDraft?.messageID == draftID { activeStreamingDraft = draft }
        } catch {
            // The final session save is attempted next.
        }
    }

    private func persistAssistantReply(
        to session: Session, content: String, state: MessageState,
        token: Int, draftID: UUID, lease: SessionWriteLease, selectingModel: String?
    ) async -> Bool {
        await flushStreamingDraft(content: content, token: token, draftID: draftID)
        let saved = await saveAssistantMessage(
            to: session, content: content, state: state,
            messageID: draftID, lease: lease, selectingModel: selectingModel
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
        lease: SessionWriteLease, cloud: CloudTurn? = nil, reviewedLocal: (any ReviewedLocalRequest)? = nil
    ) async {
        var saveFailed = false
        // A model choice is an explicit atomic append field, never a
        // mutation of the exact persisted session snapshot used for CAS.
        // Remote reviewed replies keep the existing local model selection.
        let selectedLocalModel: String? = cloud == nil ? model : nil
        let draftID = UUID()
        let initialDiscoveryEpoch = discoveryEpoch
        let localProvider = endpoint?.isOnDevice == true ? "Apple on device" : "Local API"
        let reviewed = reviewedLocal != nil
        let retryHelp = reviewed ? "Review a retry of the same context, or edit the prompt and review a new message." : "Retry to generate a new response."
        activeReceipt = cloud?.receipt ?? InferenceReceipt(provider: localProvider, model: model, remote: false,
                                                            reviewedContext: reviewed ? true : nil,
                                                            projectBriefReviewed: reviewedLocal?.projectBrief == nil ? nil : true)
        do {
            try await startStreamingDraft(session: session, parentUserID: cloud?.id ?? context.last(where: { $0.role == .user })?.id,
                                          token: token, draftID: draftID)
            try ensureCurrent(token)
            // `context` excludes discarded failed/interrupted attempts and,
            // for a retry, ends at the original prompt without duplicating
            // the user message. The session transcript itself keeps every
            // attempt visible and is what gets saved.
            let receive: @Sendable (String) async -> Void = { [weak self] delta in
                await self?.receiveStreamingToken(
                    delta, generationToken: token, draftID: draftID
                )
            }
            let result: OMLXStreamResult
            if let cloud {
                guard cloudAllowed else { throw CloudIssue.denied }
                activeReceipt = try await accounts.stream(cloud, authorized: { [weak self] in
                    guard let self, let current = self.current else { return false }
                    return self.activeGeneration == token && self.cloudAllowed && !self.resetting && !self.branchingChat
                        && cloud.matchesProject(self.projects.project(for: current.id)) && cloud.matchesAfterAppend(current)
                        && cloud.baseInstructions.utf8.elementsEqual((self.replyStyle.instructions ?? "Answer the user's request.").utf8)
                }, reportUsage: { [weak self] receipt in
                    await self?.receiveStreamingUsage(input: receipt.inputTokens, output: receipt.outputTokens,
                                                      token: token, draftID: draftID)
                }, receive: receive)
                try Task.checkCancellation()
                result = OMLXStreamResult(fullText: draftReply, completed: true)
            } else {
                guard let client else { throw ModelServerError.transport("Set a local API in Settings.") }
                await client.setUsageHooks(usageHooks)
                try Task.checkCancellation()
                if let plan = reviewedLocal {
                    guard plan.isUnexpired(), projects.valid,
                          client.reviewedClientID == plan.clientID, client.matchesReviewedEndpoint(plan.endpoint),
                          plan.matchesProject(projects.project(for: session.id)),
                          plan.matchesRoute(endpoint: endpoint, model: selectedModel, instructions: replyStyle.instructions, effort: selectedEffort, clientID: reviewedLocalClientID)
                    else { throw LocalContextPlan.Issue.stale }
                }
                // A reviewed nil instruction/effort is intentionally nil; do
                // not substitute a changed setting via optional coalescing.
                let instructions = reviewedLocal == nil ? replyStyle.instructions : reviewedLocal!.instructions
                let effort = reviewedLocal == nil ? (model == selectedModel ? selectedEffort : nil) : reviewedLocal!.effort
                result = try await client.streamChat(
                    model: model, messages: context, systemPrompt: instructions,
                    reasoningEffort: effort, reportUsage: { [weak self] input, output in
                        await self?.receiveStreamingUsage(input: input, output: output, token: token, draftID: draftID)
                    }, onDelta: receive
                )
                activeReceipt = InferenceReceipt(provider: localProvider, model: model, remote: false,
                                                 inputTokens: result.inputTokens, outputTokens: result.outputTokens,
                                                 reviewedContext: reviewed ? true : nil,
                                                 projectBriefReviewed: reviewedLocal?.projectBrief == nil ? nil : true)
            }
            // streamChat only returns after a `done` record.
            let finalText = draftReply
            if result.disposition == .malformed {
                saveFailed = !(await persistAssistantReply(
                    to: session, content: finalText, state: .failed,
                    token: token, draftID: draftID, lease: lease, selectingModel: selectedLocalModel
                ))
                if !saveFailed {
                    let count = result.malformed
                    reportError(
                        title: "Reply failed",
                        message: "The model server sent incomplete streaming data. This reply is kept for reference and left out of later context. " + retryHelp,
                        detail: "\(count) malformed stream \(count == 1 ? "line" : "lines").",
                        action: reviewed ? nil : .retryLastReply,
                        status: "stream contained \(result.malformed) malformed line(s)"
                    )
                }
            } else if result.disposition != .complete {
                let partial = result.disposition == .outputLimit || result.disposition == .incomplete
                saveFailed = !(await persistAssistantReply(
                    to: session, content: finalText, state: partial ? .interrupted : .failed,
                    token: token, draftID: draftID, lease: lease, selectingModel: selectedLocalModel
                ))
                if !saveFailed {
                    let title: String
                    let explanation: String
                    switch result.disposition {
                    case .outputLimit:
                        title = "Reply reached the output limit"
                        explanation = result.localStop?.localizedDescription ?? "The model stopped at its output limit. Partial text was retained. Shorten the request or review a smaller context."
                    case .filtered:
                        title = "Reply filtered"
                        explanation = "The provider reported a content filter. No complete answer was returned."
                    case .empty:
                        title = "Empty reply"
                        explanation = "The model completed the stream without returning visible text."
                    case .unsupportedFinish:
                        title = "Unsupported model response"
                        explanation = "The model did not finish with a supported text-response reason. No tool action was taken."
                    default:
                        title = result.localStop == .deadline ? "Local time limit reached" : "Reply interrupted"
                        explanation = result.localStop?.localizedDescription ?? "The model did not finish the reply."
                    }
                    reportError(title: title, message: explanation + " " + retryHelp,
                                action: reviewed || cloud != nil ? nil : .retryLastReply, status: title)
                }
            } else {
                if cloud == nil, connection == .unavailable && discoveryEpoch == initialDiscoveryEpoch {
                    connection = .connected(model: model)
                }
                saveFailed = !(await persistAssistantReply(
                    to: session, content: finalText, state: .complete,
                    token: token, draftID: draftID, lease: lease, selectingModel: selectedLocalModel
                ))
                if !saveFailed { setStatus("done", preserving: .retryConnection) }
            }
        } catch is CancellationError {
            saveFailed = !(await persistAssistantReply(
                to: session, content: draftReply, state: .interrupted,
                token: token, draftID: draftID, lease: lease, selectingModel: selectedLocalModel
            ))
            if !saveFailed { setStatus("stopped", preserving: .retryConnection) }
        } catch SessionStoreError.conflict {
            // A start-checkpoint association failure means the transcript
            // changed before dispatch. Do not add even a failed assistant
            // attempt to the newer transcript or trigger a model request.
            reportError(title: "Conversation changed", message: "The reply was not requested because its saved prompt changed. Open the latest conversation and try again.",
                        status: "No model request was sent.")
        } catch let policy as ModelUsagePolicyError {
            saveFailed = !(await persistAssistantReply(
                to: session, content: draftReply, state: .failed,
                token: token, draftID: draftID, lease: lease, selectingModel: selectedLocalModel
            ))
            if !saveFailed {
                reportError(title: "Usage policy", message: policy.localizedDescription,
                            detail: "No model request was dispatched by this attempt.", action: reviewed ? nil : .retryLastReply,
                            status: "Usage policy stopped request")
            }
        } catch let reviewIssue as LocalContextPlan.Issue {
            saveFailed = !(await persistAssistantReply(
                to: session, content: draftReply, state: .failed,
                token: token, draftID: draftID, lease: lease, selectingModel: selectedLocalModel
            ))
            if !saveFailed {
                reportError(title: "Reviewed context stopped",
                            message: "The reviewed settings changed before dispatch. No model request was sent. " + retryHelp,
                            detail: reviewIssue.localizedDescription, status: "Reviewed context stopped")
            }
        } catch let issue as CloudIssue {
            saveFailed = !(await persistAssistantReply(
                to: session, content: draftReply, state: issue.interruptedReply ? .interrupted : .failed,
                token: token, draftID: draftID, lease: lease, selectingModel: selectedLocalModel
            ))
            if !saveFailed {
                reportError(title: "Cloud reply stopped", message: issue.localizedDescription,
                            detail: "No fallback. To try again, edit your last message and review a new request.",
                            status: "Cloud reply stopped")
            }
        } catch let serverError as ModelServerError {
            if case .incomplete = serverError {
                saveFailed = !(await persistAssistantReply(
                    to: session, content: draftReply, state: .interrupted,
                    token: token, draftID: draftID, lease: lease, selectingModel: selectedLocalModel
                ))
                if !saveFailed {
                    reportError(
                        title: "Reply interrupted",
                        message: "The local server ended the stream before sending a completion marker. Partial text was kept. " + retryHelp,
                        action: reviewed ? nil : .retryLastReply,
                        status: "stream ended without completion record"
                    )
                }
            } else {
                saveFailed = !(await persistAssistantReply(
                    to: session, content: draftReply, state: .failed,
                    token: token, draftID: draftID, lease: lease, selectingModel: selectedLocalModel
                ))
                if !saveFailed {
                    let failure = modelFailureNotice(for: serverError)
                    reportError(
                        title: failure.title,
                        message: reviewed ? failure.message + " " + retryHelp : failure.message,
                        detail: failure.detail,
                        action: reviewed ? nil : .retryLastReply,
                        status: serverError.localizedDescription
                    )
                }
            }
        } catch {
            saveFailed = !(await persistAssistantReply(
                to: session, content: draftReply, state: .failed,
                token: token, draftID: draftID, lease: lease, selectingModel: selectedLocalModel
            ))
            if !saveFailed {
                reportError(
                    title: "Reply failed",
                    message: "An unexpected error stopped this reply. " + retryHelp,
                    detail: error.localizedDescription,
                    action: reviewed ? nil : .retryLastReply,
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
