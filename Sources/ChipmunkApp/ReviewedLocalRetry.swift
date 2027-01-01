import ChipmunkCore
import SwiftUI

/// Retry only the original reviewed local user prompt and exactly the same
/// selected prior turns. A failed attempt remains visible, and no user message
/// is appended. A new approval is always required for the current local route.
struct LocalContextRetryPlan: ReviewedLocalRequest {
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
    let expires: Date
    let sessionID: String
    let nextEvent: Int
    let original: [ChatMessage]
    let user: ChatMessage
    let selected: [ChatMessage]
    let totalPriorEligible: Int
    let advertisedContext: Int?

    static func originalReviewedUser(in session: Session?) -> ChatMessage? {
        guard let session, let last = session.messages.last, last.role == .assistant,
              last.state == .failed || last.state == .interrupted,
              last.receipt?.remote != true,
              let user = session.messages.last(where: { $0.role == .user }),
              user.state == .complete, user.reviewedContext == true,
              user.reviewedImageCount == nil, user.reviewedLocalContext?.valid == true else { return nil }
        return user
    }

    init(session: Session?, endpoint: LocalAPIEndpoint?, clientID: UUID, model: String, instructions: String?,
         effort: String?, advertisedContext: Int? = nil, project: ChatProjects.Project? = nil,
         includeProjectBrief: Bool = false, at date: Date = Date(),
         reviewID: UUID = UUID(), monotonicStart: ContinuousClock.Instant = .now) throws {
        guard let endpoint, !model.isEmpty else { throw LocalContextPlan.Issue.route }
        id = reviewID; self.clientID = clientID; issuedAt = date
        monotonicDeadline = monotonicStart.advanced(by: .seconds(300))
        guard let session, let user = Self.originalReviewedUser(in: session),
              let metadata = user.reviewedLocalContext,
              let userIndex = session.messages.lastIndex(where: { $0.id == user.id }),
              Set(session.messages.map(\.id)).count == session.messages.count else { throw LocalContextPlan.Issue.stale }
        let before = Array(session.messages[..<userIndex])
        let groups = LocalContextGroup.groups(in: before)
        let chosenIDs = Set(metadata.turnIDs)
        let chosen = groups.filter { chosenIDs.contains($0.id) }
        let context = chosen.flatMap(\.messages)
        guard chosen.map(\.id) == metadata.turnIDs,
              LocalContextPlan.digest(context + [user]) == metadata.digest else { throw LocalContextPlan.Issue.selection }
        let brief = includeProjectBrief ? ProjectBriefReview(project: project) : nil
        guard !includeProjectBrief || brief != nil else { throw LocalContextPlan.Issue.stale }
        self.endpoint = endpoint; self.model = model; self.baseInstructions = instructions; self.effort = effort
        self.instructions = ProjectBriefReview.instructions(base: instructions, review: brief)
        projectID = project?.id; projectBrief = brief
        expires = date.addingTimeInterval(300)
        sessionID = session.id; nextEvent = session.nextEvent; original = session.messages
        self.user = user; selected = context; totalPriorEligible = ChatContext.messages(for: before).count
        self.advertisedContext = advertisedContext
    }

    var context: [ChatMessage] { selected + [user] }
    var budget: ContextBudgetEstimate {
        ContextBudgetEstimate(instructions: instructions, prompt: user.content, selected: selected,
                              total: totalPriorEligible, advertisedContext: advertisedContext)
    }

    func matchesBeforeRetry(_ session: Session?) -> Bool {
        session?.id == sessionID && session?.nextEvent == nextEvent
            && LocalContextPlan.sameMessages(original, session?.messages ?? [])
    }

    func matchesRoute(endpoint: LocalAPIEndpoint?, model: String, instructions: String?, effort: String?, clientID: UUID?) -> Bool {
        self.clientID == clientID && self.endpoint == endpoint && self.model.utf8.elementsEqual(model.utf8)
            && LocalContextPlan.exactOptional(baseInstructions, instructions)
            && LocalContextPlan.exactOptional(self.effort, effort)
    }
}

struct ReviewedLocalRetrySheet: View {
    @ObservedObject var model: ChatViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var session: Session?
    @State private var endpoint: LocalAPIEndpoint?
    @State private var selectedModel: String
    @State private var instructions: String?
    @State private var effort: String?
    @State private var advertised: Int?
    @State private var project: ChatProjects.Project?
    @State private var reviewedClientID: UUID?
    @State private var reviewID = UUID()
    @State private var reviewDate = Date()
    @State private var reviewClock = ContinuousClock.now
    @State private var includeProjectBrief = false
    @State private var issue: String?

    init(model: ChatViewModel) {
        self.model = model
        _session = State(initialValue: model.current)
        _endpoint = State(initialValue: model.endpoint)
        _selectedModel = State(initialValue: model.selectedModel)
        _instructions = State(initialValue: model.replyStyle.instructions)
        _effort = State(initialValue: model.selectedEffort)
        _advertised = State(initialValue: model.selectedModelInfo?.maxModelLen)
        _project = State(initialValue: model.projects.project(for: model.current?.id))
        _reviewedClientID = State(initialValue: model.reviewedLocalClientID)
    }

    private var plan: LocalContextRetryPlan? {
        guard let reviewedClientID else { return nil }
        return try? LocalContextRetryPlan(session: session, endpoint: endpoint, clientID: reviewedClientID, model: selectedModel,
                                   instructions: instructions, effort: effort, advertisedContext: advertised,
                                   project: project, includeProjectBrief: includeProjectBrief, at: reviewDate,
                                   reviewID: reviewID, monotonicStart: reviewClock)
    }

    private var stale: Bool {
        guard let plan else { return true }
        return !plan.isUnexpired() || !model.projects.valid || !plan.matchesProject(model.projects.project(for: model.current?.id))
            || !plan.matchesBeforeRetry(model.current)
            || !plan.matchesRoute(endpoint: model.endpoint, model: model.selectedModel,
                                  instructions: model.replyStyle.instructions, effort: model.selectedEffort, clientID: model.reviewedLocalClientID)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SheetHeading(icon: "arrow.clockwise.circle", title: "Review local retry",
                         detail: "Retry the exact selected prior turns without duplicating your message.")
            if let plan {
                Text("Current local route: " + (plan.endpoint.isOnDevice ? "Apple on-device" : "Loopback API") + " · " + plan.model)
                    .font(.callout.weight(.medium)).lineLimit(2)
                ContextBudgetCard(estimate: plan.budget)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ProjectBriefChoice(project: project, include: $includeProjectBrief)
                        if let instructions = plan.instructions {
                            Text("Exact current reply instructions · included").font(.caption.weight(.semibold)).foregroundStyle(Color.readableSecondary)
                            Text(verbatim: instructions).font(.callout).textSelection(.enabled)
                        }
                        if !plan.selected.isEmpty {
                            Divider()
                            Text("Previously selected context · included").font(.caption.weight(.semibold)).foregroundStyle(Color.readableSecondary)
                            ForEach(plan.selected) { message in
                                Text(message.role == .user ? "You" : "Assistant")
                                    .font(.caption.weight(.semibold)).foregroundStyle(Color.readableSecondary)
                                Text(verbatim: message.content).font(.callout).textSelection(.enabled)
                            }
                        }
                        Divider()
                        Text("Original prompt · included").font(.caption.weight(.semibold)).foregroundStyle(Color.readableSecondary)
                        Text(verbatim: plan.user.content).font(.callout).textSelection(.enabled)
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(10)
                }.background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8))
                Text("The previous failed attempt and excluded history remain visible but are not sent. This approval applies to the exact current route and instructions shown above. A project brief needs fresh consent even if it was used before. Your new draft stays untouched.")
                    .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("The original reviewed selection can't be verified in this conversation. No retry will be sent. Edit the original prompt into a new chat or make a new reviewed request.")
                    .font(.callout).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
                Spacer()
            }
            if stale && plan != nil {
                Text("The conversation, model connection or five-minute review window changed. Close and review again.").font(.callout).foregroundStyle(Color.orange)
            }
            if let issue { Text(issue).font(.callout).foregroundStyle(Color.orange) }
            HStack {
                Button("Cancel") { dismiss() }.buttonStyle(ActionStyle(.secondary)).keyboardShortcut(.cancelAction)
                Spacer()
                Button("Retry reviewed context") {
                    guard let plan else { return }
                    do { try model.confirmLocalRetry(plan); dismiss() }
                    catch { issue = error.localizedDescription }
                }.buttonStyle(ActionStyle(.primary)).disabled(stale || !model.canReviewLocalRetry || model.isGenerating)
            }
        }
        .padding(20).frame(width: 565, height: 550)
    }
}
