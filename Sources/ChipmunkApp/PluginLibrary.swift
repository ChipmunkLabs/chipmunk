import Combine
import Foundation

@MainActor
final class PluginLibrary: ObservableObject {
    struct Call {
        enum State {
            case working
            case failed(String)
            case finished(PluginResult)
        }
        let id = UUID()
        let plugin: WorkspacePlugin
        var state = State.working
    }

    struct Activity: Identifiable {
        let id = UUID()
        let time = Date()
        let plugin: WorkspacePlugin
        let event: String
    }

    private struct Connection {
        var id = UUID()
        var account: PluginAccount
        var hasSearched = false
        var grants = [UUID: Grant]()
        var issueGrants = [UUID: UUID]()
        var gmailDraftGrants = [UUID: UUID]()
        var expandedGrants = [UUID: [PluginWriteKind: UUID]]()
    }

    /// Grants are scoped to one project and one live connection. Returning
    /// to a project may reuse its grant, never an earlier pending request.
    private struct Grant {
        let id = UUID()
        let revision: Int
    }
    struct Ticket: Equatable, Sendable {
        let scope: UUID
        let grant: UUID
        let plugin: WorkspacePlugin
    }
    @Published private(set) var projectID: UUID?
    private var scope = UUID()

    func activateProject(_ id: UUID?) {
        guard id != projectID else { return }
        scope = UUID()
        issueResults = []; gmailDraftResults = []; expandedResults = []
        for plugin in WorkspacePlugin.allCases { cancelRequests(plugin, cancelRefresh: false) }
        projectID = id
    }

    func ticket(for plugin: WorkspacePlugin) -> Ticket? {
        guard !paused.contains(plugin), let connection = connections[plugin] else { return nil }
        if let projectID {
            guard let grant = connection.grants[projectID], grant.revision == plugin.manifestRevision else { return nil }
            return Ticket(scope: scope, grant: grant.id, plugin: plugin)
        }
        return Ticket(scope: scope, grant: connection.id, plugin: plugin)
    }

    func canUse(_ plugin: WorkspacePlugin) -> Bool { ticket(for: plugin) != nil }

    func manifest(for plugin: WorkspacePlugin) -> PluginManifest {
        PluginManifest(plugin, method: connections[plugin]?.account.method, privateSlack: allowsPrivateSlack)
    }

    func allowedProjects(for plugin: WorkspacePlugin) -> Set<UUID> {
        guard enabled.contains(plugin), let connection = connections[plugin] else { return [] }
        return Set(connection.grants.compactMap { $0.value.revision == plugin.manifestRevision ? $0.key : nil })
    }

    /// Revoking an inactive project must not interrupt an unrelated search.
    func revoke(_ plugin: WorkspacePlugin, project: UUID) {
        guard connections[plugin]?.grants.removeValue(forKey: project) != nil else { return }
        connections[plugin]?.issueGrants[project] = nil
        connections[plugin]?.gmailDraftGrants[project] = nil
        connections[plugin]?.expandedGrants[project] = nil
        if project == projectID { cancelRequests(plugin, cancelRefresh: false) }
        log(plugin, "Removed project access")
    }

    func setAllowed(_ allowed: Bool, plugin: WorkspacePlugin, project: UUID) {
        guard project == projectID, enabled.contains(plugin), canUse(plugin) != allowed else { return }
        guard allowed else { revoke(plugin, project: project); return }
        connections[plugin]?.grants[project] = Grant(revision: plugin.manifestRevision)
        log(plugin, "Allowed in project")
    }

    typealias Runner = @Sendable (PluginAccount, PluginInput) async throws -> PluginResult
    typealias Connector = @Sendable (PluginAccount) async throws -> PluginAccount
    typealias PullReader = @Sendable (PluginAccount, GitHubPullRequest) async throws -> String
    typealias IssueWriter = @Sendable (PluginAccount, PluginIssueDraft) async throws -> PluginIssueReceipt
    typealias GatedIssueWriter = @Sendable (PluginAccount, PluginIssueDraft, @escaping PluginMutationGate) async throws -> PluginIssueReceipt
    private let issueWriter: GatedIssueWriter
    private var issueTask: Task<Void, Never>?
    @Published private(set) var issuePreview: PluginIssuePreview?
    @Published private(set) var issueSending = false

    /// In-memory receipt details are scoped to the exact operation and
    /// original read connection/project ticket. No raw message body is
    /// retained by the display receipts.
    private struct WriteReceiptScope: Equatable {
        let id: UUID
        let project: UUID
        let ticket: Ticket
    }
    private struct ScopedWriteResult<Outcome> {
        let scope: WriteReceiptScope
        let outcome: Outcome
    }
    @Published private var issueActiveScope: WriteReceiptScope?
    @Published private var issueResults: [ScopedWriteResult<PluginIssueOutcome>] = []

    typealias GmailDraftWriter = @Sendable (PluginAccount, PluginGmailDraft) async throws -> PluginGmailDraftReceipt
    typealias GatedGmailDraftWriter = @Sendable (PluginAccount, PluginGmailDraft, @escaping PluginMutationGate) async throws -> PluginGmailDraftReceipt
    private let gmailDraftWriter: GatedGmailDraftWriter
    private var gmailDraftTask: Task<Void, Never>?
    @Published private(set) var gmailDraftPreview: PluginGmailDraftPreview?
    @Published private(set) var gmailDraftSending = false
    @Published private var gmailDraftActiveScope: WriteReceiptScope?
    @Published private var gmailDraftResults: [ScopedWriteResult<PluginGmailDraftOutcome>] = []

    typealias ExpandedPreflight = @Sendable (PluginAccount, PluginExpandedWriteDraft) async throws -> PluginWriteTarget
    typealias ExpandedWriter = @Sendable (PluginAccount, PluginExpandedWriteDraft, PluginWriteTarget) async throws -> PluginExpandedWriteReceipt
    typealias GatedExpandedWriter = @Sendable (PluginAccount, PluginExpandedWriteDraft, PluginWriteTarget, @escaping PluginMutationGate) async throws -> PluginExpandedWriteReceipt
    private let expandedPreflight: ExpandedPreflight
    private let expandedWriter: GatedExpandedWriter
    private var expandedTask: Task<Void, Never>?
    private var expandedActiveKind: PluginWriteKind?
    @Published private var expandedActiveScope: WriteReceiptScope?
    @Published private(set) var expandedPreview: PluginExpandedWritePreview?
    // Only the exact owning project/connection can display a recent
    // in-memory receipt. These values never leave the app-private process.
    @Published private var expandedResults: [ScopedWriteResult<PluginExpandedWriteOutcome>] = []
    private static let providerDisplayResultLimit = 32
    @Published private(set) var expandedPreparing = false
    @Published private(set) var expandedSending = false

    let customPlugins: CustomMCPRegistry
    let providerWriteJournal: PluginProviderWriteJournal
    let localAgendaJournal: LocalAgendaWriteJournal
    let allowProviderWrites: Bool
    var providerWriteBlockedMessage: String? {
        allowProviderWrites ? providerWriteJournal.blockedMessage : "Open a persistent local library before making external provider writes."
    }
    private static let key = "workspacePluginReferences.v1"
    private let preferences: UserDefaults?
    private let runner: Runner
    private let connector: Connector
    private let pullReader: PullReader
    private var pullTasks: [UUID: Task<String, Error>] = [:]
    private let vault = PluginVault()
    private var tasks: [UUID: Task<Void, Never>] = [:]
    private var deadlines: [UUID: Task<Void, Never>] = [:]
    private let deadline: Duration
    private var refreshes: [WorkspacePlugin: Task<PluginAccount, Error>] = [:]
    @Published private(set) var activity: [Activity] = []
    @Published private(set) var paused: Set<WorkspacePlugin> = []
    @Published private var connections: [WorkspacePlugin: Connection] = [:]
    @Published private var saved: [WorkspacePlugin: UUID] = [:]
    @Published private(set) var changing: Set<WorkspacePlugin> = []
    @Published private(set) var calls: [UUID: Call] = [:]

    init(preferences: UserDefaults? = nil,
         customDirectory: URL? = nil,
         providerJournal: PluginProviderWriteJournal? = nil,
         allowProviderWrites: Bool = true,
         searchDeadline: Duration = .seconds(PluginManifest.searchSeconds),
         connector: @escaping Connector = { try await $0.connecting() },
         pullReader: @escaping PullReader = { try await PluginTools.githubDiff($0, $1) },
         runner: @escaping Runner = { try await PluginTools.run($0, input: $1) },
         issueWriter: IssueWriter? = nil,
         gmailDraftWriter: GmailDraftWriter? = nil,
         expandedPreflight: @escaping ExpandedPreflight = { try await PluginExpandedTransport.preflight($0, draft: $1) },
         expandedWriter: ExpandedWriter? = nil,
         gatedIssueWriter: GatedIssueWriter? = nil,
         gatedGmailDraftWriter: GatedGmailDraftWriter? = nil,
         gatedExpandedWriter: GatedExpandedWriter? = nil) {
        self.preferences = preferences
        customPlugins = CustomMCPRegistry(directory: customDirectory, allowInvocations: allowProviderWrites)
        providerWriteJournal = providerJournal ?? PluginProviderWriteJournal(directory: customDirectory)
        localAgendaJournal = LocalAgendaWriteJournal(directory: customDirectory)
        self.allowProviderWrites = allowProviderWrites
        deadline = searchDeadline
        self.runner = runner
        // The production adapters receive the authoritative mutation gate,
        // not an already-dispatched journal row. Legacy injected test writers
        // retain their old signature and get a gate immediately before entry.
        if let gatedIssueWriter { self.issueWriter = gatedIssueWriter }
        else if let issueWriter {
            self.issueWriter = { account, draft, gate in try await gate(); return try await issueWriter(account, draft) }
        } else { self.issueWriter = { try await PluginTools.createIssue($0, draft: $1, beforeMutation: $2) } }
        if let gatedGmailDraftWriter { self.gmailDraftWriter = gatedGmailDraftWriter }
        else if let gmailDraftWriter {
            self.gmailDraftWriter = { account, draft, gate in try await gate(); return try await gmailDraftWriter(account, draft) }
        } else { self.gmailDraftWriter = { try await PluginTools.createGmailDraft($0, draft: $1, beforeMutation: $2) } }
        self.expandedPreflight = expandedPreflight
        if let gatedExpandedWriter { self.expandedWriter = gatedExpandedWriter }
        else if let expandedWriter {
            self.expandedWriter = { account, draft, target, gate in try await gate(); return try await expandedWriter(account, draft, target) }
        } else { self.expandedWriter = { try await PluginExpandedTransport.write($0, draft: $1, target: $2, beforeMutation: $3) } }
        self.connector = connector
        self.pullReader = pullReader
        // An opaque reference is enough to show "Unlock". Never touch
        // Keychain or contact a provider just because the app launched.
        let references = preferences?.dictionary(forKey: Self.key) as? [String: String] ?? [:]
        for (name, reference) in references {
            if let plugin = WorkspacePlugin(rawValue: name), let id = UUID(uuidString: reference) {
                saved[plugin] = id
            }
        }
    }

    var canRemember: Bool { preferences != nil }
    var enabled: Set<WorkspacePlugin> { Set(connections.keys).subtracting(paused) }

    func destination(_ plugin: WorkspacePlugin) -> String {
        manifest(for: plugin).destination
    }

    func clearActivity() { activity.removeAll() }

    private func log(_ plugin: WorkspacePlugin, _ event: String) {
        activity = [Activity(plugin: plugin, event: event)] + activity.prefix(99)
    }

    func setPaused(_ value: Bool, for plugin: WorkspacePlugin) {
        guard var connection = connections[plugin], value != paused.contains(plugin) else { return }
        if value {
            paused.insert(plugin)
            cancelRequests(plugin)
            connection.id = UUID()
            connection.grants.removeAll()
            connection.issueGrants.removeAll()
            connection.gmailDraftGrants.removeAll()
            connection.expandedGrants.removeAll()
            connections[plugin] = connection
        } else { paused.remove(plugin) }
        log(plugin, value ? "Paused" : "Resumed")
    }
    func isSaved(_ plugin: WorkspacePlugin) -> Bool { saved[plugin] != nil }
    func label(_ plugin: WorkspacePlugin) -> String? { connections[plugin]?.account.label }
    func isVerified(_ plugin: WorkspacePlugin) -> Bool {
        guard let connection = connections[plugin] else { return false }
        return connection.hasSearched || (plugin != .sentry && plugin != .context7 && plugin != .brave)
    }
    var allowsPrivateSlack: Bool { connections[.slack]?.account.allowsPrivateSlack == true }

    private func persistReferences() {
        if saved.isEmpty {
            preferences?.removeObject(forKey: Self.key)
        } else {
            let pairs = saved.map { ($0.key.rawValue, $0.value.uuidString) }
            preferences?.set(Dictionary(uniqueKeysWithValues: pairs), forKey: Self.key)
        }
    }

    func connect(_ input: PluginAccount, remember: Bool) async throws {
        let plugin = input.plugin
        guard connections[plugin] == nil, saved[plugin] == nil, changing.insert(plugin).inserted
        else { throw PluginIssue.busy }
        defer { changing.remove(plugin) }
        let account: PluginAccount
        do {
            account = try await connector(input)
            guard account.plugin == plugin else { throw PluginIssue.invalidResponse }
        } catch { log(plugin, "Connection failed"); throw error }
        try Task.checkCancellation()
        if remember, canRemember, account.method != .cli {
            let id = UUID()
            try await vault.save(account, id: id)
            saved[plugin] = id
            persistReferences()
            if Task.isCancelled {
                try await forget(plugin)
                throw CancellationError()
            }
        }
        connections[plugin] = Connection(account: account)
        log(plugin, "Connected")
    }

    func unlock(_ plugin: WorkspacePlugin) async throws {
        guard let id = saved[plugin], connections[plugin] == nil, changing.insert(plugin).inserted
        else { throw PluginIssue.busy }
        defer { changing.remove(plugin) }
        let account = try await vault.load(plugin, id: id)
        try Task.checkCancellation()
        connections[plugin] = Connection(account: account)
        log(plugin, "Unlocked")
    }

    func disconnect(_ plugin: WorkspacePlugin) async throws {
        guard changing.insert(plugin).inserted else { throw PluginIssue.busy }
        defer { changing.remove(plugin) }
        invalidate(plugin)
        log(plugin, "Disconnected")
        try await forget(plugin)
    }

    func reset() async throws {
        guard changing.isEmpty, !providerWriteJournal.busy, !localAgendaJournal.busy, !customPlugins.busy, !issueSending, !gmailDraftSending, !expandedSending
        else { throw PluginIssue.busy }
        changing = Set(WorkspacePlugin.allCases)
        defer { changing = [] }
        for plugin in WorkspacePlugin.allCases { invalidate(plugin) }
        for plugin in WorkspacePlugin.allCases { try await forget(plugin) }
        clearActivity()
        issueResults = []
        gmailDraftResults = []
        expandedResults = []
        preferences?.removeObject(forKey: "enabledWorkspacePlugins.v1")
        try customPlugins.reset()
        try providerWriteJournal.reset()
        try localAgendaJournal.reset()
    }

    private func invalidate(_ plugin: WorkspacePlugin) {
        connections[plugin] = nil
        paused.remove(plugin)
        cancelRequests(plugin)
    }

    private func cancelRequests(_ plugin: WorkspacePlugin, cancelRefresh: Bool = true) {
        if plugin == .github { issueResults = issueResults.filter { visibleReceiptScope($0.scope) } }
        if plugin == .gmail { gmailDraftResults = gmailDraftResults.filter { visibleReceiptScope($0.scope) } }
        expandedResults = expandedResults.filter { $0.scope.ticket.plugin != plugin || visibleReceiptScope($0.scope) }
        if expandedPreview?.draft.kind.plugin == plugin { expandedPreview = nil }
        if expandedActiveKind?.plugin == plugin {
            expandedTask?.cancel()
            if expandedSending, let active = expandedActiveScope { recordExpandedOutcome(mutationBegan(active.id) ? .uncertain : .notSent, scope:active) }
        }
        if plugin == .gmail { invalidateGmailDraftPreview() }
        if plugin == .github {
            invalidateIssuePreview()
            pullTasks.values.forEach { $0.cancel() }
            pullTasks.removeAll()
        }
        if cancelRefresh { refreshes.removeValue(forKey: plugin)?.cancel() }
        for (panel, call) in calls where call.plugin == plugin { clear(panel) }
    }

    /// Review and search share one explicit GitHub connection. A disconnected
    /// token connection must never silently switch to another CLI account.
    func githubDiff(_ pr: GitHubPullRequest) async throws -> String {
        try await githubDiff(pr, approved: ticket(for: .github))
    }

    func githubDiff(_ pr: GitHubPullRequest, approved: Ticket?) async throws -> String {
        guard let approved, approved == ticket(for: .github), let connection = connections[.github] else {
            throw ReviewIssue("Connect GitHub and allow access in the current project before loading a PR.")
        }
        try Task.checkCancellation()
        let key = UUID()
        let task = Task { [pullReader] in
            try Task.checkCancellation()
            guard approved == self.ticket(for: .github) else { throw PluginIssue.expired }
            return try await pullReader(connection.account, pr)
        }
        pullTasks[key] = task
        defer { pullTasks[key] = nil }
        log(.github, "Requested PR diff")
        return try await withTaskCancellationHandler {
            do {
                let diff = try await task.value
                try Task.checkCancellation()
                guard approved == ticket(for: .github) else { throw PluginIssue.expired }
                log(.github, "Loaded PR diff")
                return diff
            } catch {
                log(.github, "PR diff unavailable")
                guard connections[.github]?.id == connection.id else {
                    throw ReviewIssue("GitHub was disconnected before the PR finished loading.")
                }
                guard approved == ticket(for: .github) else { throw ReviewIssue("GitHub access changed. Reopen the PR to load it again.") }
                throw error
            }
        } onCancel: { task.cancel() }
    }

    private func forget(_ plugin: WorkspacePlugin) async throws {
        guard let id = saved[plugin] else { return }
        try await vault.remove(plugin, id: id)
        saved[plugin] = nil
        persistReferences()
    }

    /// Refresh once across windows. Rotating refresh tokens must be saved
    /// even if the initiating search sheet closed during renewal.
    private func account(for plugin: WorkspacePlugin) async throws -> PluginAccount {
        guard !paused.contains(plugin), let connection = connections[plugin] else { throw PluginIssue.expired }
        if let task = refreshes[plugin] { return try await task.value }
        guard let expiry = connection.account.expiresAt, expiry.timeIntervalSinceNow < 90
        else { return connection.account }
        let task = Task { [weak self] in
            let updated = try await PluginOAuth.refresh(connection.account)
            guard let self, self.connections[plugin]?.id == connection.id else { throw CancellationError() }
            if let id = self.saved[plugin] { try await self.vault.save(updated, id: id, updating: true) }
            guard self.connections[plugin]?.id == connection.id else { throw CancellationError() }
            self.connections[plugin]?.account = updated
            return updated
        }
        refreshes[plugin] = task
        defer {
            if connections[plugin]?.id == connection.id { refreshes[plugin] = nil }
        }
        return try await task.value
    }

    var supportsGmailDraftCreation: Bool {
        allowProviderWrites && enabled.contains(.gmail) && connections[.gmail]?.account.method == .token
    }

    func gmailDraftAccessProjects() -> Set<UUID> {
        guard supportsGmailDraftCreation, let connection = connections[.gmail] else { return [] }
        return Set(connection.gmailDraftGrants.keys.filter { connection.grants[$0] != nil })
    }

    var canCreateGmailDraft: Bool {
        guard supportsGmailDraftCreation, let projectID, canUse(.gmail) else { return false }
        return connections[.gmail]?.gmailDraftGrants[projectID] != nil
    }

    func setGmailDraftAllowed(_ allowed: Bool, project: UUID) {
        if allowed {
            guard project == projectID, supportsGmailDraftCreation, canUse(.gmail),
                  connections[.gmail]?.gmailDraftGrants[project] == nil else { return }
            connections[.gmail]?.gmailDraftGrants[project] = UUID()
            log(.gmail, "Allowed draft previews in project")
        } else {
            guard connections[.gmail]?.gmailDraftGrants.removeValue(forKey: project) != nil else { return }
            if project == projectID { invalidateGmailDraftPreview() }
            log(.gmail, "Revoked draft creation access")
        }
    }

    func prepareGmailDraft(_ draft: PluginGmailDraft) throws -> PluginGmailDraftPreview {
        guard !gmailDraftSending, canCreateGmailDraft, let projectID, let ticket = ticket(for: .gmail),
              let grant = connections[.gmail]?.gmailDraftGrants[projectID] else {
            throw PluginIssue("Allow Gmail draft creation in this project first.")
        }
        try draft.validate()
        let preview = PluginGmailDraftPreview(project: projectID, ticket: ticket, grant: grant, draft: draft)
        gmailDraftPreview = preview
        log(.gmail, "Reviewed Gmail draft")
        return preview
    }

    private func isCurrent(_ preview: PluginGmailDraftPreview) -> Bool {
        preview.project == projectID && preview.ticket == ticket(for: .gmail)
            && preview.grant == connections[.gmail]?.gmailDraftGrants[preview.project]
            && preview.expires > Date() && canCreateGmailDraft
    }

    func discardGmailDraftPreview(_ id: UUID) {
        if gmailDraftPreview?.id == id { gmailDraftPreview = nil }
    }

    func isGmailDraftSending(_ id:UUID) -> Bool {
        gmailDraftSending && gmailDraftActiveScope.map { $0.id == id && visibleReceiptScope($0) } == true
    }

    func gmailDraftOutcome(for id:UUID) -> PluginGmailDraftOutcome? {
        gmailDraftResults.first { $0.scope.id == id && visibleReceiptScope($0.scope) }?.outcome
    }

    private func recordGmailDraftOutcome(_ outcome:PluginGmailDraftOutcome,scope:WriteReceiptScope) {
        guard visibleReceiptScope(scope) else { return }
        gmailDraftResults = appendReceipt(gmailDraftResults,outcome:outcome,scope:scope)
    }

    private func invalidateGmailDraftPreview() {
        gmailDraftPreview = nil
        if gmailDraftSending, let active=gmailDraftActiveScope {
            gmailDraftTask?.cancel()
            recordGmailDraftOutcome(mutationBegan(active.id) ? .uncertain : .notSent,scope:active)
        }
    }

    private func claimProviderWrite(_ id: UUID, project: UUID, action: PluginProviderWriteAction) -> Bool {
        guard allowProviderWrites else { return false }
        do {
            try providerWriteJournal.claim(id: id, project: project, action: action)
            return true
        } catch {
            log(action.plugin, "Write blocked before dispatch by receipt storage or another active write")
            return false
        }
    }

    private func mutationBegan(_ id: UUID) -> Bool {
        providerWriteJournal.activeID == id && providerWriteJournal.records.contains(where: { $0.id == id && $0.state == .dispatching })
    }

    /// The exact approval scope must still be current at the last possible
    /// point before the adapter's fixed mutation. A second invocation cannot
    /// reuse the one-shot durable transition, even from the same adapter.
    private func authorizeMutation(_ id: UUID, current: Bool) throws {
        guard !Task.isCancelled, current, providerWriteJournal.activeID == id else { throw PluginIssue.expired }
        guard providerWriteJournal.beginDispatch(id) else {
            throw PluginIssue("The durable receipt gate did not authorize dispatch.")
        }
    }

    @discardableResult
    private func finishFailedMutation(_ id: UUID) -> Bool {
        let dispatched = mutationBegan(id)
        _ = providerWriteJournal.finish(id, state: dispatched ? .uncertain : .notSent)
        return dispatched
    }

    /// A defensive task-finalization path. If a future branch exits after
    /// claiming, release the lock with the conservative state; never resend.
    private func finishAbandonedProviderClaim(_ id: UUID) {
        guard providerWriteJournal.activeID == id else { return }
        _ = finishFailedMutation(id)
    }

    @discardableResult
    func confirmGmailDraft(_ id: UUID) -> Bool {
        guard !gmailDraftSending, let preview = gmailDraftPreview, preview.id == id, isCurrent(preview),
              let account = connections[.gmail]?.account else { return false }
        guard claimProviderWrite(preview.id, project: preview.project, action: .gmailDraft) else { return false }
        gmailDraftPreview = nil
        let receiptScope=WriteReceiptScope(id:preview.id,project:preview.project,ticket:preview.ticket)
        gmailDraftSending = true; gmailDraftActiveScope = receiptScope
        log(.gmail, "Confirmed draft creation")
        gmailDraftTask = Task { [weak self, gmailDraftWriter] in
            guard let self else { return }
            defer {
                self.finishAbandonedProviderClaim(preview.id)
                self.gmailDraftSending = false; self.gmailDraftTask = nil; self.gmailDraftActiveScope = nil
            }
            guard !Task.isCancelled, self.isCurrent(preview) else {
                _ = self.providerWriteJournal.finish(preview.id, state: .notSent)
                self.recordGmailDraftOutcome(.notSent,scope:receiptScope)
                self.log(.gmail, "Draft creation stopped before dispatch")
                return
            }
            do {
                let gate: PluginMutationGate = { [weak self] in
                    guard let self else { throw PluginIssue.expired }
                    try self.authorizeMutation(preview.id, current: self.isCurrent(preview))
                }
                let receipt = try await gmailDraftWriter(account, preview.draft, gate)
                guard self.mutationBegan(preview.id), !Task.isCancelled, self.isCurrent(preview), receipt.matches(preview.draft) else {
                    throw PluginIssue.invalidResponse
                }
                guard self.providerWriteJournal.finish(preview.id, state: .verified) else {
                    self.recordGmailDraftOutcome(.uncertain,scope:receiptScope)
                    self.log(.gmail, "Draft response returned but receipt storage failed; check Gmail")
                    return
                }
                self.recordGmailDraftOutcome(.created(.init(id:receipt.id)),scope:receiptScope)
                self.log(.gmail,"Draft created")
            } catch {
                let dispatched = self.finishFailedMutation(preview.id)
                self.recordGmailDraftOutcome(dispatched ? .uncertain : .notSent,scope:receiptScope)
                self.log(.gmail,dispatched ? "Draft outcome unconfirmed; check Gmail" : "Draft stopped before mutation")
            }
        }
        return true
    }

    /// All writes are separately enabled for a live project. No personal-chat,
    /// model, scheduled or remote operation can synthesize a write permission.
    var supportsIssueCreation: Bool {
        allowProviderWrites && enabled.contains(.github) && connections[.github]?.account.boundGitHubWriteActor != nil
    }

    func issueAccessProjects() -> Set<UUID> {
        guard supportsIssueCreation, let connection = connections[.github] else { return [] }
        return Set(connection.issueGrants.keys.filter { connection.grants[$0] != nil })
    }

    var canCreateIssue: Bool {
        guard supportsIssueCreation, let projectID, canUse(.github) else { return false }
        return connections[.github]?.issueGrants[projectID] != nil
    }

    func setIssueAllowed(_ allowed: Bool, project: UUID) {
        if allowed {
            guard project == projectID, supportsIssueCreation, canUse(.github),
                  connections[.github]?.issueGrants[project] == nil else { return }
            connections[.github]?.issueGrants[project] = UUID()
            log(.github, "Allowed issue previews in project")
        } else {
            guard connections[.github]?.issueGrants.removeValue(forKey: project) != nil else { return }
            if project == projectID { invalidateIssuePreview() }
            log(.github, "Revoked issue creation access")
        }
    }

    func prepareIssue(_ draft: PluginIssueDraft) throws -> PluginIssuePreview {
        guard !issueSending, canCreateIssue, let projectID, let ticket = ticket(for: .github),
              let connection = connections[.github], let grant = connection.issueGrants[projectID] else {
            throw PluginIssue("Allow issue creation in this project first.")
        }
        try draft.validate()
        let preview = PluginIssuePreview(project: projectID, ticket: ticket, grant: grant,
                                         account: connection.account.label + (connection.account.cliUserID.map { " · user ID \($0)" } ?? ""), draft: draft)
        issuePreview = preview
        log(.github, "Reviewed issue draft")
        return preview
    }

    private func isCurrent(_ preview: PluginIssuePreview) -> Bool {
        preview.project == projectID && preview.ticket == ticket(for: .github)
            && preview.grant == connections[.github]?.issueGrants[preview.project]
            && preview.expires > Date() && canCreateIssue
    }

    func discardIssuePreview(_ id:UUID) {
        if issuePreview?.id == id { issuePreview = nil }
    }

    func isIssueSending(_ id:UUID) -> Bool {
        issueSending && issueActiveScope.map { $0.id == id && visibleReceiptScope($0) } == true
    }

    func issueOutcome(for id:UUID) -> PluginIssueOutcome? {
        issueResults.first { $0.scope.id == id && visibleReceiptScope($0.scope) }?.outcome
    }

    private func recordIssueOutcome(_ outcome:PluginIssueOutcome,scope:WriteReceiptScope) {
        guard visibleReceiptScope(scope) else { return }
        issueResults=appendReceipt(issueResults,outcome:outcome,scope:scope)
    }

    private func invalidateIssuePreview() {
        issuePreview = nil
        if issueSending, let active=issueActiveScope {
            issueTask?.cancel()
            recordIssueOutcome(mutationBegan(active.id) ? .uncertain : .notSent,scope:active)
        }
    }

    /// A confirmation consumes an immutable preview before the task begins.
    /// A timeout or cancelled request could have reached GitHub, so it is
    /// never retried automatically and an uncertain result is never success.
    @discardableResult
    func confirmIssue(_ id: UUID) -> Bool {
        guard !issueSending, let preview = issuePreview, preview.id == id, isCurrent(preview),
              let account = connections[.github]?.account else { return false }
        guard claimProviderWrite(preview.id, project: preview.project, action: .githubIssue) else { return false }
        issuePreview = nil
        let receiptScope=WriteReceiptScope(id:preview.id,project:preview.project,ticket:preview.ticket)
        issueSending = true; issueActiveScope=receiptScope
        log(.github,"Confirmed issue creation")
        issueTask = Task { [weak self, issueWriter] in
            guard let self else { return }
            defer {
                self.finishAbandonedProviderClaim(preview.id)
                self.issueSending = false; self.issueTask = nil; self.issueActiveScope=nil
            }
            guard !Task.isCancelled, self.isCurrent(preview) else {
                _ = self.providerWriteJournal.finish(preview.id, state: .notSent)
                self.recordIssueOutcome(.notSent,scope:receiptScope)
                self.log(.github,"Issue creation stopped before dispatch")
                return
            }
            do {
                let gate: PluginMutationGate = { [weak self] in
                    guard let self else { throw PluginIssue.expired }
                    try self.authorizeMutation(preview.id, current: self.isCurrent(preview))
                }
                let receipt = try await issueWriter(account, preview.draft, gate)
                guard self.mutationBegan(preview.id), !Task.isCancelled, self.isCurrent(preview), let actor = account.boundGitHubWriteActor,
                      receipt.matches(preview.draft, actor: actor) else {
                    throw PluginIssue.invalidResponse
                }
                guard self.providerWriteJournal.finish(preview.id, state: .verified) else {
                    self.recordIssueOutcome(.uncertain,scope:receiptScope)
                    self.log(.github,"Issue response returned but receipt storage failed; check GitHub")
                    return
                }
                self.recordIssueOutcome(.created(.init(number:receipt.number,html_url:receipt.html_url)),scope:receiptScope)
                self.log(.github,"Issue created")
            } catch {
                let dispatched = self.finishFailedMutation(preview.id)
                self.recordIssueOutcome(dispatched ? .uncertain : .notSent,scope:receiptScope)
                self.log(.github,dispatched ? "Issue outcome unconfirmed; check GitHub" : "Issue stopped before mutation")
            }
        }
        return true
    }

    func supportsExpandedWrite(_ kind: PluginWriteKind) -> Bool {
        allowProviderWrites && enabled.contains(kind.plugin) && (connections[kind.plugin].map { kind.supports($0.account) } ?? false)
    }

    func expandedAccessProjects(_ kind: PluginWriteKind) -> Set<UUID> {
        guard supportsExpandedWrite(kind), let connection = connections[kind.plugin] else { return [] }
        return Set(connection.expandedGrants.compactMap { id, actions in
            connection.grants[id] != nil && actions[kind] != nil ? id : nil
        })
    }

    func canExpandedWrite(_ kind: PluginWriteKind) -> Bool {
        guard let projectID, supportsExpandedWrite(kind), canUse(kind.plugin) else { return false }
        return connections[kind.plugin]?.expandedGrants[projectID]?[kind] != nil
    }

    func setExpandedWriteAllowed(_ allowed: Bool, kind: PluginWriteKind, project: UUID) {
        if allowed {
            guard project == projectID, supportsExpandedWrite(kind), canUse(kind.plugin),
                  connections[kind.plugin]?.expandedGrants[project]?[kind] == nil else { return }
            connections[kind.plugin]?.expandedGrants[project, default: [:]][kind] = UUID()
            log(kind.plugin, "Allowed reviewed " + kind.title)
        } else {
            guard connections[kind.plugin]?.expandedGrants[project]?.removeValue(forKey: kind) != nil else { return }
            if project == projectID {
                if expandedPreview?.draft.kind == kind { expandedPreview = nil }
                if expandedActiveKind == kind {
                    expandedTask?.cancel()
                    if expandedSending, let active = expandedActiveScope { recordExpandedOutcome(mutationBegan(active.id) ? .uncertain : .notSent, scope:active) }
                }
            }
            log(kind.plugin, "Revoked " + kind.title)
        }
    }

    /// An exact current structured search row may seed a blank comment form.
    /// No search result text, guessed recipient or provider link is executed.
    func searchWriteSeed(panel: UUID, itemIndex: Int) -> PluginSearchWriteSeed? {
        guard let projectID, let call = calls[panel], let ticket = ticket(for: call.plugin),
              case .finished(let result) = call.state, result.items.indices.contains(itemIndex),
              let candidate = result.items[itemIndex].writeTarget,
              candidate.kind.plugin == call.plugin, supportsExpandedWrite(candidate.kind),
              let account = connections[call.plugin]?.account,
              result.items[itemIndex].link?.absoluteString == candidate.permalink else { return nil }
        switch candidate.kind {
        case .githubComment:
            guard account.method == .cli,
                  let number = candidate.target.split(separator: "#").last.map(String.init),
                  PluginSearchWriteTarget.github(permalink: candidate.permalink, number: number) == candidate else { return nil }
        case .sentryComment:
            guard account.method == .token, candidate.organization == account.organization,
                  PluginSearchWriteTarget.sentry(permalink: candidate.permalink, id: candidate.target) == candidate else { return nil }
        default: return nil
        }
        return .init(panel: panel, call: call.id, itemIndex: itemIndex, project: projectID, ticket: ticket, value: candidate)
    }

    func isSearchWriteSeedCurrent(_ seed: PluginSearchWriteSeed) -> Bool {
        searchWriteSeed(panel: seed.panel, itemIndex: seed.itemIndex) == seed
    }

    /// Preflight reads verify target/account without dispatching a write.
    /// A new preview may never inherit an earlier action's confirmation.
    func prepareExpandedWrite(_ draft: PluginExpandedWriteDraft, source: PluginSearchWriteSeed? = nil,
                              sourceAuthorized: @MainActor @Sendable () -> Bool = { false }) async throws -> PluginExpandedWritePreview {
        let kind = draft.kind, plugin = kind.plugin
        guard !expandedSending, !expandedPreparing, canExpandedWrite(kind),
              let projectID, let ticket = ticket(for: plugin),
              let connection = connections[plugin], let grant = connection.expandedGrants[projectID]?[kind] else {
            throw PluginIssue("Allow this write action in the active project before reviewing.")
        }
        if let source {
            guard sourceAuthorized(), isSearchWriteSeedCurrent(source), source.value.kind == draft.kind,
                  source.value.target == draft.target, draft.title.isEmpty, draft.mailbox.isEmpty else { throw PluginIssue.expired }
        }
        try draft.validate()
        expandedPreview = nil; expandedPreparing = true
        defer { expandedPreparing = false }
        let target = try await expandedPreflight(connection.account, draft)
        try Task.checkCancellation()
        if let source {
            guard sourceAuthorized(), isSearchWriteSeedCurrent(source) else { throw PluginIssue.expired }
            guard target.targetID == source.value.target else { throw PluginIssue.invalidResponse }
        }
        let preview = PluginExpandedWritePreview(project: projectID, ticket: ticket, grant: grant, draft: draft, target: target, source: source)
        guard isCurrent(preview) else { throw PluginIssue.expired }
        expandedPreview = preview
        log(plugin, "Reviewed " + kind.title)
        return preview
    }

    private func isCurrent(_ preview: PluginExpandedWritePreview, requiringSource: Bool = true) -> Bool {
        let kind = preview.draft.kind
        return preview.project == projectID && preview.ticket == ticket(for: kind.plugin)
            && preview.grant == connections[kind.plugin]?.expandedGrants[preview.project]?[kind]
            && preview.expires > Date() && canExpandedWrite(kind)
            && (!requiringSource || preview.source.map(isSearchWriteSeedCurrent) != false)
    }

    /// Only discard the review that the caller actually owns. An old
    /// sheet closing must not cancel a newer sheet's preview.
    func discardExpandedWritePreview(_ id: UUID) {
        if expandedPreview?.id == id { expandedPreview = nil }
    }

    private func visibleReceiptScope(_ scope:WriteReceiptScope) -> Bool {
        projectID==scope.project && ticket(for:scope.ticket.plugin)==scope.ticket
    }

    private func appendReceipt<Outcome>(_ previous:[ScopedWriteResult<Outcome>],outcome:Outcome,scope:WriteReceiptScope) -> [ScopedWriteResult<Outcome>] {
        [.init(scope:scope,outcome:outcome)]
            + Array(previous.lazy.filter { $0.scope.id != scope.id }.prefix(Self.providerDisplayResultLimit - 1))
    }

    func expandedOutcome(for id: UUID) -> PluginExpandedWriteOutcome? {
        expandedResults.first { $0.scope.id == id && visibleReceiptScope($0.scope) }?.outcome
    }

    func isExpandedSending(_ id:UUID) -> Bool {
        expandedSending && expandedActiveScope.map { $0.id==id && visibleReceiptScope($0) } == true
    }

    private func recordExpandedOutcome(_ outcome:PluginExpandedWriteOutcome,scope:WriteReceiptScope) {
        guard visibleReceiptScope(scope) else { return }
        expandedResults=appendReceipt(expandedResults,outcome:outcome,scope:scope)
    }

    @discardableResult
    func confirmExpandedWrite(_ id: UUID, sourceAuthorized: @escaping @MainActor @Sendable () -> Bool = { false }) -> Bool {
        guard !expandedSending, !expandedPreparing, let preview = expandedPreview, preview.id == id,
              isCurrent(preview), (preview.source == nil || sourceAuthorized()),
              let account = connections[preview.draft.kind.plugin]?.account else { return false }
        let kind = preview.draft.kind
        guard claimProviderWrite(preview.id, project: preview.project, action: .init(kind)) else { return false }
        let receiptScope=WriteReceiptScope(id:preview.id,project:preview.project,ticket:preview.ticket)
        expandedPreview=nil; expandedSending=true; expandedActiveKind=kind; expandedActiveScope=receiptScope
        log(kind.plugin, "Confirmed " + kind.title)
        expandedTask = Task { [weak self, expandedWriter] in
            guard let self else { return }
            defer {
                self.finishAbandonedProviderClaim(preview.id)
                self.expandedSending = false; self.expandedTask = nil; self.expandedActiveKind = nil; self.expandedActiveScope = nil
            }
            guard !Task.isCancelled, self.isCurrent(preview), (preview.source == nil || sourceAuthorized()) else {
                _ = self.providerWriteJournal.finish(preview.id, state: .notSent)
                self.recordExpandedOutcome(.notSent,scope:receiptScope)
                self.log(kind.plugin, "Write stopped before dispatch")
                return
            }
            do {
                let gate: PluginMutationGate = { [weak self] in
                    guard let self else { throw PluginIssue.expired }
                    // The owning chat/privacy/route may change before the
                    // SwiftUI result panel's change callback is delivered.
                    // Recheck its exact live authorization at the actual
                    // durable mutation boundary, not just in the form.
                    try self.authorizeMutation(preview.id, current: self.isCurrent(preview)
                        && (preview.source == nil || sourceAuthorized()))
                }
                let receipt = try await expandedWriter(account, preview.draft, preview.target, gate)
                guard self.mutationBegan(preview.id), !Task.isCancelled, self.isCurrent(preview, requiringSource: false), receipt.matches(preview.draft, target: preview.target) else {
                    throw PluginIssue.invalidResponse
                }
                guard self.providerWriteJournal.finish(preview.id, state: .verified) else {
                    self.recordExpandedOutcome(.uncertain,scope:receiptScope)
                    self.log(kind.plugin, "Provider response returned but receipt storage failed; check provider")
                    return
                }
                self.recordExpandedOutcome(.sent(receipt),scope:receiptScope)
                self.log(kind.plugin, "Write verified")
            } catch {
                let dispatched = self.finishFailedMutation(preview.id)
                self.recordExpandedOutcome(dispatched ? .uncertain : .notSent,scope:receiptScope)
                self.log(kind.plugin, dispatched ? "Write outcome unconfirmed; check provider" : "Write stopped before mutation")
            }
        }
        return true
    }

    func clear(_ panel: UUID) {
        if expandedPreview?.source?.panel == panel { expandedPreview = nil }
        deadlines.removeValue(forKey: panel)?.cancel()
        if let task = tasks.removeValue(forKey: panel) {
            task.cancel()
            if let call = calls[panel] { log(call.plugin, "Search stopped") }
        }
        calls[panel] = nil
    }

    /// Results are local to the initiating sheet. Cancelling, replacing a
    /// query, switching accounts or disconnecting invalidates pending output.
    func run(_ plugin: WorkspacePlugin, input: PluginInput, panel: UUID) {
        guard let approved = ticket(for: plugin), tasks[panel] == nil else { log(plugin, "Search blocked"); return }
        var request = input
        request.query = input.query.trimmingCharacters(in: .whitespacesAndNewlines)
        var call = Call(plugin: plugin)
        guard manifest(for: plugin).accepts(request) else {
            log(plugin, "Invalid query")
            call.state = .failed(request.includePrivate && !(plugin == .slack && allowsPrivateSlack)
                ? "Private Slack access is required for this search." : "Use a single line up to 512 bytes long.")
            calls[panel] = call
            return
        }
        calls[panel] = call
        log(plugin, "Search started")
        let id = call.id
        // A multi-request MCP search or a stalled helper has a single
        // deadline. Late completions cannot update this or a replacement call.
        deadlines[panel] = Task { [weak self, deadline] in
            do { try await Task.sleep(for: deadline) } catch { return }
            guard let self, self.calls[panel]?.id == id, let task = self.tasks.removeValue(forKey: panel) else { return }
            self.deadlines[panel] = nil
            task.cancel()
            self.calls[panel]?.state = .failed("The search timed out. Check the connection and try again.")
            self.log(plugin, "Search timed out")
        }
        tasks[panel] = Task { [weak self, runner] in
            guard let self, !Task.isCancelled, self.calls[panel]?.id == id, approved == self.ticket(for: plugin) else { return }
            let state: Call.State
            do {
                let account = try await self.account(for: plugin)
                try Task.checkCancellation()
                guard approved == self.ticket(for: plugin) else { throw PluginIssue.expired }
                let result = try await runner(account, request)
                guard result.items.count <= PluginManifest.resultCount else { throw PluginIssue.oversized }
                state = .finished(result)
            } catch {
                state = .failed(error.localizedDescription)
            }
            guard self.calls[panel]?.id == id, !Task.isCancelled, approved == self.ticket(for: plugin) else { return }
            if case .finished(let result) = state {
                self.connections[plugin]?.hasSearched = true
                self.log(plugin, "Returned \(result.items.count) results")
            } else { self.log(plugin, "Search failed") }
            self.deadlines.removeValue(forKey: panel)?.cancel()
            self.tasks[panel] = nil
            self.calls[panel]?.state = state
        }
    }

    func insertion(for panel: UUID, selection: Set<Int>) -> String? {
        guard let call = calls[panel], canUse(call.plugin),
              case .finished(let result) = call.state else { return nil }
        return result.quotedText(plugin: call.plugin, selection: selection)
    }
}
