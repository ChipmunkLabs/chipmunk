import ChipmunkCore
import CryptoKit
import SwiftUI

/// Text bytes are exact for the reviewed text, but not for the encoded HTTP
/// body. The rough proxy is not a tokenizer, billed usage or fit guarantee.
struct ContextBudgetEstimate: Equatable {
    let textBytes: Int
    let priorMessages: Int
    let omittedMessages: Int
    let advertisedContext: Int?

    var roughTokens: Int { textBytes / 4 + (textBytes % 4 == 0 ? 0 : 1) }
    var nearAdvertisedWindow: Bool {
        guard let advertisedContext, advertisedContext > 0 else { return false }
        return Double(roughTokens) >= Double(advertisedContext) * 0.75
    }

    init(instructions: String?, prompt: String, selected: [ChatMessage], total: Int, advertisedContext: Int? = nil) {
        textBytes = selected.reduce((instructions?.utf8.count ?? 0) + prompt.utf8.count) { $0 + $1.content.utf8.count }
        priorMessages = selected.count
        omittedMessages = max(0, total - selected.count)
        self.advertisedContext = advertisedContext.flatMap { $0 > 0 ? $0 : nil }
    }
}

/// One whole prior user turn, including only its complete assistant replies.
/// Failed attempts never enter the model context; no assistant fragment can be
/// selected independently of the user turn that produced it.
struct LocalContextGroup: Identifiable {
    let id: UUID
    let messages: [ChatMessage]
    var bytes: Int { messages.reduce(0) { $0 + $1.content.utf8.count } }

    static func groups(in messages: [ChatMessage]) -> [LocalContextGroup] {
        var result: [LocalContextGroup] = []
        var group: [ChatMessage] = []
        func finish() {
            if let first = group.first { result.append(LocalContextGroup(id: first.id, messages: group)) }
            group = []
        }
        for message in ChatContext.messages(for: messages) {
            if message.role == .user { finish() }
            // A corrupt or imported leading assistant message is kept in a
            // separately selectable group to faithfully preserve full context.
            group.append(message)
        }
        finish()
        return result
    }
}

/// Explicit UI-only recommendation. A conservative byte proxy selects a
/// contiguous suffix of whole eligible turns. It is not a tokenizer and
/// never changes ordinary Send behavior or silently drops messages.
struct LocalContextSelectionAdvice: Equatable {
    let ids: Set<UUID>
    let textTarget: Int
    let exactSelectedBytes: Int
    let usesAdvertisedContext: Bool
    let newestTurnTooLarge: Bool
    let fixedTooLarge: Bool

    init(groups: [LocalContextGroup], prompt: String, instructions: String?, advertised: Int?) {
        let fixed = prompt.utf8.count + (instructions?.utf8.count ?? 0)
        let capacity = advertised.flatMap { $0 > 0 ? min($0, 1_000_000) : nil }
        // 75% of the approximate 4 bytes/token text proxy; reserve the
        // remaining nominal room for output/framing. No fit guarantee.
        textTarget = min(48 * 1024, capacity.map { $0 * 3 } ?? 24 * 1024)
        usesAdvertisedContext = capacity != nil
        fixedTooLarge = fixed > textTarget
        var selected = Set<UUID>(), count = fixed
        for group in groups.reversed() {
            guard selected.count < ReviewedLocalContext.maximumTurns, count <= textTarget,
                  group.bytes <= textTarget - count else { break }
            selected.insert(group.id); count += group.bytes
        }
        ids = selected
        exactSelectedBytes = count
        newestTurnTooLarge = !groups.isEmpty && selected.isEmpty && !fixedTooLarge
    }
}

/// Immutable owner-reviewed payload. All prior messages and their order are
/// revalidated against persisted state, including excluded ones. The local
/// route and model instructions cannot change between preview and dispatch.
protocol ReviewedLocalRequest {
    var endpoint: LocalAPIEndpoint { get }
    var model: String { get }
    var instructions: String? { get }
    var effort: String? { get }
    var issuedAt: Date { get }
    var expires: Date { get }
    var monotonicDeadline: ContinuousClock.Instant { get }
    var clientID: UUID { get }
    var projectID: UUID? { get }
    var projectBrief: ProjectBriefReview? { get }
    func matchesRoute(endpoint: LocalAPIEndpoint?, model: String, instructions: String?, effort: String?, clientID: UUID?) -> Bool
}

extension ReviewedLocalRequest {
    func isUnexpired(now: Date = Date(), monotonic: ContinuousClock.Instant = .now) -> Bool {
        now >= issuedAt && now < expires && monotonic < monotonicDeadline
    }
    func matchesProject(_ project: ChatProjects.Project?) -> Bool {
        projectID == project?.id && (projectBrief?.matches(project) ?? true)
    }
}

struct LocalContextPlan: ReviewedLocalRequest {
    enum Issue: String, LocalizedError, Equatable {
        case stale = "The chat, draft, model connection or reply instructions changed after review. Nothing was sent using the reviewed context."
        case empty = "Write a message first."
        case route = "Choose a configured local model before reviewing context."
        case selection = "The context selection no longer matches this conversation."
        case expired = "This one-reply review has expired or was already used."
        var errorDescription: String? { rawValue }
    }

    let id: UUID
    let clientID: UUID
    let issuedAt: Date
    let monotonicDeadline: ContinuousClock.Instant
    let endpoint: LocalAPIEndpoint
    let model: String
    let instructions: String?
    let baseInstructions: String?
    let effort: String?
    let projectID: UUID?
    let projectBrief: ProjectBriefReview?
    let sessionID: String?
    let nextEvent: Int?
    let prior: [ChatMessage]
    let selected: [ChatMessage]
    let selectedGroupIDs: [UUID]
    let prompt: String
    let expires: Date
    let advertisedContext: Int?

    init(session: Session?, endpoint: LocalAPIEndpoint?, clientID: UUID, model: String, instructions: String?,
         effort: String?, draft: String, selectedGroups: Set<UUID>, advertisedContext: Int? = nil,
         project: ChatProjects.Project? = nil, includeProjectBrief: Bool = false,
         at date: Date = Date(), reviewID: UUID = UUID(),
         monotonicStart: ContinuousClock.Instant = .now) throws {
        guard let endpoint, !model.isEmpty else { throw Issue.route }
        id = reviewID; self.clientID = clientID; issuedAt = date
        monotonicDeadline = monotonicStart.advanced(by: .seconds(300))
        let prompt = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { throw Issue.empty }
        let messages = session?.messages ?? []
        let groups = LocalContextGroup.groups(in: messages)
        let ids = Set(groups.map(\.id))
        guard selectedGroups.count <= ReviewedLocalContext.maximumTurns,
              selectedGroups.isSubset(of: ids), ids.count == groups.count,
              session.map({ $0.nextEvent > 0 && $0.nextEvent < Int.max - 1 }) ?? true,
              Set(messages.map(\.id)).count == messages.count else { throw Issue.selection }
        let brief = includeProjectBrief ? ProjectBriefReview(project: project) : nil
        guard !includeProjectBrief || brief != nil else { throw Issue.stale }
        self.endpoint = endpoint
        self.model = model
        baseInstructions = instructions
        self.instructions = ProjectBriefReview.instructions(base: instructions, review: brief)
        self.effort = effort
        projectID = project?.id
        projectBrief = brief
        sessionID = session?.id
        nextEvent = session?.nextEvent
        prior = messages
        let included = groups.filter { selectedGroups.contains($0.id) }
        selected = included.flatMap(\.messages)
        selectedGroupIDs = included.map(\.id)
        self.prompt = prompt
        expires = date.addingTimeInterval(300)
        self.advertisedContext = advertisedContext
    }

    var metadata: ReviewedLocalContext {
        let user = ChatMessage(id: id, position: 0, role: .user, content: prompt, state: .complete)
        return ReviewedLocalContext(turnIDs: selectedGroupIDs, digest: Self.digest(selected + [user]))
    }

    static func digest(_ messages: [ChatMessage]) -> String {
        var hash = SHA256()
        for message in messages {
            for text in [message.id.uuidString, message.role.rawValue, message.state.rawValue, message.content] {
                let bytes = Data(text.utf8)
                var length = UInt64(bytes.count).bigEndian
                withUnsafeBytes(of: &length) { hash.update(data: Data($0)) }
                hash.update(data: bytes)
            }
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    var budget: ContextBudgetEstimate {
        ContextBudgetEstimate(instructions: instructions, prompt: prompt, selected: selected,
                              total: ChatContext.messages(for: prior).count, advertisedContext: advertisedContext)
    }

    func matchesRoute(endpoint: LocalAPIEndpoint?, model: String, instructions: String?, effort: String?, clientID: UUID?) -> Bool {
        self.clientID == clientID && self.endpoint == endpoint && self.model.utf8.elementsEqual(model.utf8)
            && Self.exactOptional(baseInstructions, instructions) && Self.exactOptional(self.effort, effort)
    }

    func matchesBeforeAppend(_ session: Session?) -> Bool {
        sessionID == session?.id && nextEvent == session?.nextEvent
            && Self.sameMessages(prior, session?.messages ?? [])
    }

    func matchesDraft(_ draft: String) -> Bool {
        prompt.utf8.elementsEqual(draft.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
    }

    /// Existing chats must have exactly one newly appended user message.
    /// For a new chat, require one and only one message. Return the exact
    /// reviewed subset, plus that persisted user message, never full history.
    func context(afterAppend session: Session, expectedUserID: UUID? = nil) -> [ChatMessage]? {
        guard sessionID == nil || sessionID == session.id,
              session.messages.count == prior.count + 1,
              nextEvent == nil || session.nextEvent == nextEvent! + 1,
              let last = session.messages.last, last.role == .user, last.state == .complete,
              expectedUserID == nil || last.id == expectedUserID,
              last.content.utf8.elementsEqual(prompt.utf8),
              last.reviewedContext == true, last.reviewedLocalContext == metadata,
              Self.sameMessages(prior, Array(session.messages.dropLast())) else { return nil }
        return selected + [last]
    }

    static func exactOptional(_ lhs: String?, _ rhs: String?) -> Bool {
        switch (lhs, rhs) {
        case (.none, .none): return true
        case (.some(let l), .some(let r)): return l.utf8.elementsEqual(r.utf8)
        default: return false
        }
    }

    static func sameMessages(_ lhs: [ChatMessage], _ rhs: [ChatMessage]) -> Bool {
        lhs.count == rhs.count && zip(lhs, rhs).allSatisfy { pair in
            let (a, b) = pair
            return a.id == b.id && a.role == b.role && a.state == b.state && a.position == b.position
                && a.content.utf8.elementsEqual(b.content.utf8)
                && a.reviewedContext == b.reviewedContext && a.reviewedImageCount == b.reviewedImageCount
                && a.reviewedLocalContext == b.reviewedLocalContext
        }
    }

    static func blocksUnreviewedRetry(_ messages: [ChatMessage]) -> Bool {
        messages.last(where: { $0.role == .user })?.reviewedContext == true
    }
}

struct ContextBudgetCard: View {
    let estimate: ContextBudgetEstimate
    var cloud = false
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Label(estimate.textBytes.formatted() + " text bytes", systemImage: "gauge.with.dots.needle.50percent")
                    .font(.callout.weight(.semibold))
                Spacer(minLength: 4)
                Text("\(estimate.priorMessages) included · \(estimate.omittedMessages) omitted")
                    .font(.caption).foregroundStyle(Color.readableSecondary)
            }
            Text("Rough input proxy: ~\(estimate.roughTokens.formatted()) tokens. Not a tokenizer count; Korean, code, message framing, and other text can differ substantially.")
                .font(.caption).foregroundStyle(Color.readableSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if let advertised = estimate.advertisedContext {
                Text("Server-advertised context: \(advertised.formatted()) tokens. Output also needs room.")
                    .font(.caption).foregroundStyle(estimate.nearAdvertisedWindow ? Color.orange : Color.readableSecondary)
                if estimate.nearAdvertisedWindow {
                    Text("This rough estimate is near the advertised window. Consider removing older turns. Fit is not guaranteed.")
                        .font(.caption).foregroundStyle(Color.orange).fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text(cloud ? "Provider context capacity isn’t available in this app; configured output cap is separate." :
                     "The local runtime hasn’t advertised a context capacity. No automatic truncation or fit guarantee.")
                    .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            }
            if cloud {
                Text("The estimate is computed here, without sending text to a provider's token-counting service. Actual usage and charges vary.")
                    .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10).background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
    }
}

/// Captures the exact viewed conversation at opening; edits/switches while
/// the sheet is visible cannot mutate the already-reviewed payload.
struct LocalContextReviewSheet: View {
    @ObservedObject var model: ChatViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var session: Session?
    @State private var endpoint: LocalAPIEndpoint?
    @State private var selectedModel: String
    @State private var instructions: String?
    @State private var effort: String?
    @State private var prompt: String
    @State private var advertised: Int?
    @State private var project: ChatProjects.Project?
    @State private var groups: [LocalContextGroup]
    @State private var reviewedClientID: UUID?
    @State private var reviewID = UUID()
    @State private var reviewDate = Date()
    @State private var reviewClock = ContinuousClock.now
    @State private var includeProjectBrief = false
    @State private var include: Set<UUID>
    @State private var issue: String?
    @State private var expanded = Set<UUID>()
    @State private var digestTarget: ContextDigestEditorTarget?

    init(model: ChatViewModel) {
        self.model = model
        _session = State(initialValue: model.current)
        _endpoint = State(initialValue: model.endpoint)
        _selectedModel = State(initialValue: model.selectedModel)
        _instructions = State(initialValue: model.replyStyle.instructions)
        _effort = State(initialValue: model.selectedEffort)
        _prompt = State(initialValue: model.draftPrompt)
        _advertised = State(initialValue: model.selectedModelInfo?.maxModelLen)
        _project = State(initialValue: model.projects.project(for: model.current?.id))
        let groups = LocalContextGroup.groups(in: model.current?.messages ?? [])
        _groups = State(initialValue: groups)
        _reviewedClientID = State(initialValue: model.reviewedLocalClientID)
        _include = State(initialValue: Set(groups.map(\.id)))
    }

    private var fitAdvice: LocalContextSelectionAdvice {
        let brief = includeProjectBrief ? ProjectBriefReview(project: project) : nil
        return LocalContextSelectionAdvice(groups: groups, prompt: prompt,
            instructions: ProjectBriefReview.instructions(base: instructions, review: brief), advertised: advertised)
    }

    private var savedDigest: LocalContextDigest? {
        session.flatMap { model.history.index.localContextDigest(for: $0.id) }
    }
    private var digestMatches: Bool { savedDigest?.matches(model.current, projectID: project?.id) == true }
    private func reviewDigest(saved: Bool) {
        do {
            let chosen = saved ? Set(savedDigest?.sourceGroups ?? []) : include
            let source = try ContextDigestSource(session: session, projectID: project?.id, selected: chosen)
            guard source.matches(model.current, projectID: model.projects.project(for: model.current?.id)?.id),
                  prompt.utf8.elementsEqual(model.draftPrompt.utf8), !model.history.loadFailed else { throw ContextDigestSource.Issue.changed }
            digestTarget = ContextDigestEditorTarget(source: source, original: savedDigest, draft: prompt)
        } catch { issue = error.localizedDescription }
    }

    private var plan: LocalContextPlan? {
        guard let reviewedClientID else { return nil }
        return try? LocalContextPlan(session: session, endpoint: endpoint, clientID: reviewedClientID, model: selectedModel, instructions: instructions,
                              effort: effort, draft: prompt, selectedGroups: include, advertisedContext: advertised,
                              project: project, includeProjectBrief: includeProjectBrief, at: reviewDate,
                              reviewID: reviewID, monotonicStart: reviewClock)
    }

    private var stale: Bool {
        guard let plan else { return true }
        return !plan.isUnexpired() || !model.projects.valid || !plan.matchesProject(model.projects.project(for: model.current?.id))
            || !plan.matchesBeforeAppend(model.current) || !plan.matchesDraft(model.draftPrompt)
            || !plan.matchesRoute(endpoint: model.endpoint, model: model.selectedModel,
                                  instructions: model.replyStyle.instructions, effort: model.selectedEffort, clientID: model.reviewedLocalClientID)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            SheetHeading(icon: "text.badge.checkmark", title: "Review local context",
                         detail: "Choose what the model sees for just this reply.")
            Text(selectedModel.isEmpty ? "Choose a local model first." : selectedModel)
                .font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
            if let plan { ContextBudgetCard(estimate: plan.budget) }
            HStack(spacing: 8) {
                Button("All turns") { include = Set(groups.map(\.id)) }
                Button("Last 3") { include = Set(groups.suffix(3).map(\.id)) }
                Button("Fit recent") { include = fitAdvice.ids }
                    .help("Suggest contiguous recent whole turns using a conservative text-byte estimate. Review before sending.")
                    .accessibilityIdentifier("context-fit-recent")
                Button("None") { include = [] }
                Spacer()
                Text("\(include.count) / \(groups.count) prior turns").font(.caption).foregroundStyle(Color.readableSecondary)
            }.buttonStyle(ActionStyle(.secondary, compact: true))
            if include == fitAdvice.ids {
                let advice = fitAdvice
                Text(advice.fixedTooLarge ? "New text already exceeds the suggested budget. Shorten it before sending." :
                     advice.newestTurnTooLarge ? "The newest whole turn exceeds the suggested budget. Consider an explicitly reviewed digest or manually select older turns." :
                     "Suggested recent context: \(advice.exactSelectedBytes.formatted()) / \(advice.textTarget.formatted()) text bytes. \(advice.usesAdvertisedContext ? "Based on an advertised context estimate." : "No context was advertised; using a conservative local target.") Not a token count or fit guarantee.")
                    .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            }
            if session != nil {
                HStack(spacing: 8) {
                    Button("Digest checked turns…") { reviewDigest(saved: false) }
                        .disabled(stale || include.isEmpty || include.count > LocalContextDigest.maxGroups || model.isGenerating)
                    if savedDigest != nil {
                        Button("Saved digest…") { reviewDigest(saved: true) }.disabled(!digestMatches || model.isGenerating || stale)
                        if !digestMatches { Text("Prior digest needs review").font(.caption).foregroundStyle(Color.warmAccent) }
                    }
                    Spacer(minLength: 0)
                }.buttonStyle(ActionStyle(.secondary, compact: true))
            }
            if include.count > ReviewedLocalContext.maximumTurns {
                Text("Select no more than \(ReviewedLocalContext.maximumTurns) prior turns for a reviewed reply.").font(.caption).foregroundStyle(Color.orange)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 9) {
                    ProjectBriefChoice(project: project, include: $includeProjectBrief)
                    if let instructions = plan?.instructions {
                        Text("Exact reply instructions · included").font(.caption.weight(.semibold)).foregroundStyle(Color.readableSecondary)
                        Text(verbatim: instructions).font(.callout).textSelection(.enabled)
                        Divider()
                    }
                    if !groups.isEmpty {
                        Text("Previous turns").font(.caption.weight(.semibold)).foregroundStyle(Color.readableSecondary)
                        ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Toggle(isOn: Binding(get: { include.contains(group.id) }, set: { value in
                                        if value { include.insert(group.id) } else { include.remove(group.id) }
                                    })) {
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text("Turn \(index + 1) · \(group.bytes.formatted()) bytes")
                                                .font(.caption.weight(.medium))
                                            Text(verbatim: String((group.messages.first?.content ?? "").prefix(110)))
                                                .lineLimit(2).font(.callout)
                                        }
                                    }.toggleStyle(.checkbox)
                                    Spacer(minLength: 4)
                                    Button(expanded.contains(group.id) ? "Hide" : "Inspect") {
                                        if expanded.contains(group.id) { expanded.remove(group.id) }
                                        else { expanded.insert(group.id) }
                                    }.buttonStyle(.link)
                                }
                                if expanded.contains(group.id) {
                                    ForEach(group.messages) { message in
                                        Text(message.role == .user ? "You" : "Assistant")
                                            .font(.caption.weight(.semibold)).foregroundStyle(Color.readableSecondary)
                                        Text(verbatim: message.content).textSelection(.enabled).font(.callout)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                }
                            }
                            .padding(8).background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 7))
                        }
                        Divider()
                    }
                    Text("New message · always included").font(.caption.weight(.semibold)).foregroundStyle(Color.readableSecondary)
                    Text(verbatim: prompt.trimmingCharacters(in: .whitespacesAndNewlines))
                        .font(.callout).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(9)
            }
            .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 8))
            Text("History stays unchanged except for this new message/reply. Ordinary Send in a later turn still uses the full eligible transcript. No hidden summary or automatic cloud fallback. Your loopback server’s own data handling depends on its configuration. If this reviewed reply fails, edit as a new message and review again.")
                .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            if stale || issue != nil {
                Text(stale ? "This chat, draft, project, model connection or five-minute review window changed. Close and reopen the review." : issue ?? "")
                    .font(.callout).foregroundStyle(Color.orange)
            }
            HStack {
                Button("Cancel") { dismiss() }.buttonStyle(ActionStyle(.secondary)).keyboardShortcut(.cancelAction)
                Spacer()
                Button("Send reviewed local reply") {
                    guard let plan else { return }
                    do { try model.confirmLocalContext(plan); dismiss() }
                    catch { issue = error.localizedDescription }
                }.buttonStyle(ActionStyle(.primary)).disabled(stale || model.isGenerating || !model.canUseEndpoint)
            }
        }
        .padding(20).frame(width: 580, height: 625)
        .sheet(item: $digestTarget) { target in
            ContextDigestEditorSheet(model: model, target: target) {
                digestTarget = nil
                dismiss()
            }
        }
    }
}
