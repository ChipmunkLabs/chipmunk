import ChipmunkCore
import Combine
import Foundation

@MainActor
final class CloudAccounts: ObservableObject {
    struct Connection {
        let id = UUID()
        let label: String
        let models: [String]
        let limits: [String:CloudModelLimits]
        fileprivate let token: String?
        fileprivate var plan: ChatGPTPlan?
    }
    @Published private(set) var connections: [CloudProvider: Connection] = [:]
    @Published private(set) var loading: CloudProvider?
    @Published private(set) var issue: String?
    @Published var selected: CloudProvider = .openAI
    private var work: Task<Void, Never>?
    private var attempt = UUID()
    private struct ReviewAuthorization {
        let monotonicDeadline: ContinuousClock.Instant
        var consumed = false
    }
    private var reviewedTurns: [UUID: ReviewAuthorization] = [:]
    let transport: CloudTransport
    private let preferences: UserDefaults?
    private let usage: UsageLedger?
    private let keyVault: CloudKeyVault
    private static let savedReferencesKey = "cloudApiKeyReferences.v1"
    @Published private(set) var savedKeys: [CloudProvider: UUID] = [:]
    var canRemember: Bool { preferences != nil }

    func isSaved(_ provider: CloudProvider) -> Bool { savedKeys[provider] != nil }
    private func persistReferences() {
        if savedKeys.isEmpty { preferences?.removeObject(forKey: Self.savedReferencesKey) }
        else {
            preferences?.set(Dictionary(uniqueKeysWithValues: savedKeys.map { ($0.key.rawValue, $0.value.uuidString) }),
                             forKey: Self.savedReferencesKey)
        }
    }

    init(preferences: UserDefaults?, session: URLSession? = nil, usage: UsageLedger? = nil, keyVault: CloudKeyVault? = nil) {
        self.preferences = preferences
        self.usage = usage
        transport = CloudTransport(session: session)
        self.keyVault = keyVault ?? (preferences == nil || session != nil ? .memory() : .keychain())
        // Read only opaque references, not Keychain or any provider, on launch.
        for (name, value) in preferences?.dictionary(forKey: Self.savedReferencesKey) as? [String: String] ?? [:] {
            if let provider = CloudProvider(rawValue: name), provider != .plan, let id = UUID(uuidString: value) {
                savedKeys[provider] = id
            }
        }
    }

    var registered: Bool { preferences?.string(forKey: ChatGPTPlan.clientKey) != nil }

    func forgetRegistration() {
        guard connections[.plan] == nil, loading == nil else { return }
        preferences?.removeObject(forKey: ChatGPTPlan.clientKey)
        objectWillChange.send()
    }

    @discardableResult
    func connect(_ provider: CloudProvider, key: String, remember: Bool = false, useSaved: Bool = false) -> Task<Void, Never>? {
        guard loading == nil, connections[provider] == nil,
              useSaved == (savedKeys[provider] != nil), !remember || (canRemember && provider != .plan && !useSaved)
        else { return nil }
        issue = nil
        let capture = UUID()
        attempt = capture
        loading = provider
        work = Task {
            defer { if attempt == capture { loading = nil; work = nil } }
            do {
                let plan: ChatGPTPlan?
                if provider == .plan {
                    guard let preferences else { throw CloudIssue.denied }
                    plan = try await ChatGPTPlan.signIn(preferences: preferences)
                } else { plan = nil }
                let secret: String
                if let id = savedKeys[provider], useSaved { secret = try keyVault.load(provider, id: id) }
                else { secret = plan?.access ?? key.trimmingCharacters(in: .whitespacesAndNewlines) }
                let catalog = try await transport.listDetailed(provider, token: secret)
                try Task.checkCancellation()
                guard attempt == capture else { return }
                if remember {
                    let id = UUID()
                    try keyVault.save(secret, for: provider, id: id)
                    savedKeys[provider] = id
                    persistReferences()
                }
                connections[provider] = Connection(label: plan?.display ?? provider.rawValue,
                                                   models: catalog.names, limits:catalog.limits, token: plan == nil ? secret : nil, plan: plan)
            } catch {
                guard attempt == capture, !Task.isCancelled else { return }
                issue = (error as? CloudIssue)?.localizedDescription ?? (error as? CredentialError)?.localizedDescription ?? (error as? PluginIssue)?.localizedDescription
                    ?? "Couldn’t connect. Verify your account and permission."
            }
        }
        return work
    }

    func cancel() {
        attempt = UUID()
        work?.cancel()
        work = nil
        loading = nil
    }

    func disconnect(_ provider: CloudProvider) {
        cancel()
        let previous = connections.removeValue(forKey: provider)
        issue = nil
        if let plan = previous?.plan {
            let capture = UUID()
            attempt = capture
            loading = .plan
            work = Task {
                defer { if attempt == capture { loading = nil; work = nil } }
                do { try await plan.revoke() }
                catch {
                    if attempt == capture {
                        issue = "Disconnected locally. Remote revocation wasn’t confirmed. Review access in ChatGPT settings."
                    }
                }
            }
        }
    }

    func forget(_ provider: CloudProvider) {
        guard loading == nil, let id = savedKeys[provider] else { return }
        issue = nil
        connections.removeValue(forKey: provider)
        do {
            try keyVault.forget(provider, id: id)
            savedKeys.removeValue(forKey: provider)
            persistReferences()
        } catch { issue = CredentialError.keychain.localizedDescription }
    }

    func reset() throws {
        cancel()
        connections = [:]
        reviewedTurns = [:]
        issue = nil
        // Each deletion is independently recorded; a failing Keychain
        // operation leaves its reference intact for an explicit retry.
        for (provider, id) in Array(savedKeys) {
            try keyVault.forget(provider, id: id)
            savedKeys.removeValue(forKey: provider)
            persistReferences()
        }
        preferences?.removeObject(forKey: ChatGPTPlan.clientKey)
        preferences?.removeObject(forKey: ChatGPTPlan.hostKey)
    }

    func permits(_ turn: CloudTurn) -> Bool {
        guard turn.isUnexpired(), let connection = connections[turn.provider],
              connection.id == turn.connection,connection.models.contains(where:{$0.utf8.elementsEqual(turn.model.utf8)}),
              connection.limits[turn.model]==turn.catalogLimits else { return false }
        return true
    }

    /// Record a one-use approval only after the owner-facing confirmation.
    /// Retain used identifiers until expiry, never attachment data.
    func claimReviewedTurn(_ turn: CloudTurn) -> Bool {
        let clock = ContinuousClock.now
        reviewedTurns = reviewedTurns.filter { $0.value.monotonicDeadline > clock }
        guard reviewedTurns[turn.id] == nil else { return false }
        let allowed=permits(turn)
        guard turn.monotonicDeadline > clock else { return false }
        reviewedTurns[turn.id] = ReviewAuthorization(monotonicDeadline:turn.monotonicDeadline,consumed:!allowed)
        return allowed
    }

    /// A clicked approval that fails any preflight is also spent. Never
    /// resurrect it after a wall-clock jump, edited draft, or revoked grant.
    func invalidateReviewedTurn(_ turn:CloudTurn) {
        let clock=ContinuousClock.now
        reviewedTurns=reviewedTurns.filter { $0.value.monotonicDeadline>clock }
        // A duplicate click must never cancel the already claimed first turn.
        guard turn.monotonicDeadline>clock, reviewedTurns[turn.id]==nil else{return}
        reviewedTurns[turn.id]=ReviewAuthorization(monotonicDeadline:turn.monotonicDeadline,consumed:true)
    }

    func abandonNewClaim(_ turn:CloudTurn) {
        // Only the synchronous owner of the just-succeeded claim calls this
        // when the generation slot cannot be taken; no duplicate click path.
        reviewedTurns[turn.id]?.consumed=true
    }

    func stream(_ turn: CloudTurn, authorized: @MainActor () -> Bool,
                reportUsage: @escaping @Sendable (InferenceReceipt) async -> Void = { _ in },
                receive: @Sendable (String) async -> Void) async throws -> InferenceReceipt {
        guard let proof=reviewedTurns[turn.id], !proof.consumed else{throw CloudIssue.expired}
        reviewedTurns[turn.id]?.consumed=true
        guard authorized(), permits(turn), var connection=connections[turn.provider] else{throw CloudIssue.expired}

        if let plan = connection.plan, plan.expiry.timeIntervalSinceNow < 90 {
            do { connection.plan = try await plan.renew() }
            catch { try Task.checkCancellation(); throw CloudIssue.identity }
            guard permits(turn) else { throw CloudIssue.expired }
            connections[turn.provider] = connection
        }
        guard let token = connection.token ?? connection.plan?.access else { throw CloudIssue.identity }
        guard authorized(), permits(turn) else { throw CloudIssue.expired }
        try Task.checkCancellation()
        let route: UsageRoute
        switch turn.provider { case .openAI: route = .openAI; case .anthropic: route = .anthropic; case .gemini: route = .gemini; case .grok: route = .grok; case .plan: route = .chatGPTPlan }
        let id: UUID?
        do { id = try usage?.begin(route: route, model: turn.model) }
        catch { throw ModelUsagePolicyError(error.localizedDescription) }
        let witness = ReportedModelUsageWitness()
        do {
            try Task.checkCancellation()
            let first = FirstVisibleTextProbe()
            let metering = usage
            let receipt = try await transport.stream(turn, token: token, reportUsage: { receipt in
                if witness.record(input: receipt.inputTokens, output: receipt.outputTokens) != nil {
                    await reportUsage(receipt)
                }
            }) { delta in
                guard !Task.isCancelled else { return }
                if let id, let metering, first.claim(delta) { await metering.noteFirstVisibleDelta(id) }
                await receive(delta)
            }
            if let id { usage?.finish(id, outcome: .completed, inputTokens: receipt.inputTokens, outputTokens: receipt.outputTokens) }
            return receipt
        } catch {
            let outcome: UsageOutcome = Task.isCancelled || error is CancellationError ? .cancelled :
                ((error as? CloudIssue)?.interruptedReply == true ? .interrupted : .failed)
            let counts = witness.current
            if let id { usage?.finish(id, outcome: outcome, inputTokens: counts.input, outputTokens: counts.output) }
            throw error
        }
    }
}

extension ChatViewModel {
    var cloudAllowed: Bool {
        projects.valid && projects.project(for: current?.id)?.localOnly != true
    }

    var cloudProjectID: UUID? { projects.project(for: current?.id)?.id }

    func previewCloud(_ provider: CloudProvider, modelID: String, include: Set<UUID>, budget: Int,
                      images: [CloudImageAttachment] = [], includeProjectBrief: Bool = false,
                      at date: Date = Date()) throws -> CloudTurn {
        guard cloudAllowed, let route = accounts.connections[provider], route.models.contains(where:{$0.utf8.elementsEqual(modelID.utf8)}) else {
            throw CloudIssue.denied
        }
        let prompt = draftPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { throw CloudIssue.invalid }
        let prior = current?.messages.filter { $0.state == .complete && include.contains($0.id) } ?? []
        guard prior.count == include.count else { throw CloudIssue.expired }
        let brief = includeProjectBrief ? ProjectBriefReview(project: projects.project(for: current?.id)) : nil
        guard !includeProjectBrief || brief != nil else { throw CloudIssue.expired }
        let proposed = CloudTurn(provider: provider, model: modelID, connection: route.id,
                                 chatID: current?.id, nextEvent: current?.nextEvent, prompt: prompt,
                                 context: prior, instructions: replyStyle.instructions ?? "Answer the user's request.",
                                 budget: budget, expires: date.addingTimeInterval(300),
                                 reviewedPrior: current?.messages ?? [], images: images, projectID: cloudProjectID, projectBrief: brief, catalogLimits:route.limits[modelID], reviewedAt:date)
        _ = try proposed.body()
        return proposed
    }
}
