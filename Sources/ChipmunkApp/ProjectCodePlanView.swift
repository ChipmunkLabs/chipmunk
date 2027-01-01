import ChipmunkCore
import SwiftUI

struct ProjectCodePlanView: View {
    @ObservedObject var model: ChatViewModel
    @ObservedObject var work: CodingWorkspace
    @ObservedObject var actions: ProjectActions
    let index: ProjectIndex
    let openGuided: (ProjectCodePlanHandoff) throws -> Void
    @State private var sessionID: String?
    @State var selectedPaths: Set<String>
    @State var initialPaths: Set<String>
    @Environment(\.dismiss) private var dismiss
    @State private var goal = ""
    @State private var filter = ""
    @State private var session: ProjectCodePlanningSession?
    @State private var route: ProjectSubagentScope?
    @State private var routeClientID: UUID?
    @State private var issue: String?
    @State private var preparing: Task<Void, Never>?

    init(model: ChatViewModel, work: CodingWorkspace, actions: ProjectActions, index: ProjectIndex,
         openGuided: @escaping (ProjectCodePlanHandoff) throws -> Void, selectedPaths: Set<String>, initialPaths: Set<String>) {
        self.model = model; self.work = work; self.actions = actions; self.index = index; self.openGuided = openGuided
        _sessionID = State(initialValue: model.current?.id)
        _selectedPaths = State(initialValue: selectedPaths); _initialPaths = State(initialValue: initialPaths)
    }

    private var current: Bool { work.index?.snapshot == index.snapshot && work.root == index.root && work.index?.sourceScopeBlocked == false && model.current?.id == sessionID && !model.resetting }
    private var paths: [ProjectEntry] {
        let selected = index.entries.filter { selectedPaths.contains($0.id) && !$0.missing }
        let rest = index.entries.lazy.filter {
            !selectedPaths.contains($0.id) && !$0.missing && ProjectFolderScope.permitted($0.id)
                && (filter.isEmpty || $0.id.localizedStandardContains(filter))
        }
        return selected + Array(rest.prefix(max(0, 150 - selected.count)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SheetHeading(icon: "list.clipboard", title: "Read-only implementation plan", detail: index.root.url.lastPathComponent)
            if !current {
                Text("The project index changed. Close this planner and start a fresh plan.").foregroundStyle(.orange)
            } else if let session, let route, let routeClientID {
                ProjectCodePlanningReviewView(model: model, actions: actions, work: work, session: session, route: route, sessionID: sessionID, clientID: routeClientID, openGuided: openGuided)
            } else {
                configuration
            }
            if let issue { Text(issue).foregroundStyle(.orange).font(.callout) }
            if session == nil {
                HStack {
                    Button("Cancel") { preparing?.cancel(); dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet))
                    Spacer()
                    Button("Review initial source and manifest") { prepare() }.buttonStyle(ActionStyle(.primary))
                        .disabled(!current || preparing != nil || goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                                  initialPaths.isEmpty || !model.canUseEndpoint || !model.canPickModel)
                }
            }
        }.padding(22).frame(width: 860, height: 660)
            .onDisappear { preparing?.cancel() }
    }

    private var configuration: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Plan before editing. The model can request additional read-only evidence from paths you choose, but every additional local read and model disclosure requires your explicit review. No commands, writes, or external tools.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField("What should be changed or investigated?", text: $goal, axis: .vertical).lineLimit(2...4).workspaceField()
            TextField("Find candidate files", text: $filter).workspaceField()
            HStack {
                Text("Candidate path").font(.caption.weight(.medium))
                Spacer()
                Text("Initial source").font(.caption.weight(.medium))
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 7) {
                    ForEach(paths) { entry in
                        HStack {
                            Toggle(isOn: Binding(get: { selectedPaths.contains(entry.id) }, set: { flag in
                                if flag { selectedPaths.insert(entry.id) }
                                else { selectedPaths.remove(entry.id); initialPaths.remove(entry.id) }
                            })) {
                                Text(verbatim: entry.id).lineLimit(1).truncationMode(.middle).help(entry.id)
                            }.disabled(!selectedPaths.contains(entry.id) && selectedPaths.count >= ProjectCodePlanRequest.maxCandidates)
                            Spacer(minLength: 8)
                            Toggle("Initial", isOn: Binding(get: { initialPaths.contains(entry.id) }, set: { flag in
                                if flag { initialPaths.insert(entry.id); selectedPaths.insert(entry.id) } else { initialPaths.remove(entry.id) }
                            })).labelsHidden()
                                .accessibilityLabel("Initially disclose " + entry.id)
                                .disabled(!initialPaths.contains(entry.id) &&
                                          (initialPaths.count >= ProjectCodePlanRequest.maxInitial ||
                                           (!selectedPaths.contains(entry.id) && selectedPaths.count >= ProjectCodePlanRequest.maxCandidates)))
                        }
                    }
                }.padding(6)
            }
            Text("\(selectedPaths.count) of 24 candidate paths · \(initialPaths.count) of 3 initial sources · 6 total sources / 48 KB across at most 3 calls")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func prepare() {
        guard preparing == nil, let endpoint = model.endpoint, let clientID = model.reviewedLocalClientID, current else { return }
        let exactGoal = goal, exactCandidates = selectedPaths, exactInitial = initialPaths, chosen = model.selectedModel
        preparing = Task { @MainActor in
            defer { preparing = nil }
            do {
                let request = try await ProjectCodePlanRequest.prepare(goal: exactGoal, candidates: exactCandidates, initial: exactInitial, index: index)
                try Task.checkCancellation()
                guard current, model.endpoint == endpoint, model.reviewedLocalClientID == clientID, model.selectedModel.utf8.elementsEqual(chosen.utf8),
                      goal.utf8.elementsEqual(exactGoal.utf8), CodingSourceEligibility.samePaths(selectedPaths, exactCandidates), CodingSourceEligibility.samePaths(initialPaths, exactInitial) else {
                    throw ProjectProblem("The reviewed planner setup changed during source eligibility review.")
                }
                route = ProjectSubagentScope(root: index.root, endpoint: endpoint); routeClientID = clientID
                session = ProjectCodePlanningSession(request: request, modelName: chosen)
                issue = nil
            } catch is CancellationError { } catch { issue = error.localizedDescription }
        }
    }
}

private struct ProjectCodePlanningReviewView: View {
    @ObservedObject var model: ChatViewModel
    @ObservedObject var actions: ProjectActions
    @ObservedObject var work: CodingWorkspace
    @ObservedObject var session: ProjectCodePlanningSession
    let route: ProjectSubagentScope
    let sessionID: String?
    let clientID: UUID
    let openGuided: (ProjectCodePlanHandoff) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.runWorkspaceCommand) private var navigate
    @State private var sending = false
    @State private var preparingRead: Task<Void, Never>?
    @State private var showingHandoff = false
    @State private var issue: String?
    @State private var showingInstructions = true

    private var current: Bool {
        guard let index = work.index, let endpoint = model.endpoint else { return false }
        return !index.sourceScopeBlocked && session.request.matches(index) && ProjectSubagentScope(root: index.root, endpoint: endpoint) == route
            && model.selectedModel.utf8.elementsEqual(session.modelName.utf8) && model.reviewedLocalClientID == clientID && model.current?.id == sessionID && !model.resetting
    }

    private var prepared: CodingPreparedModelRequest? {
        guard current, session.readyToSend, let endpoint = model.endpoint else { return nil }
        return CodingPreparedModelRequest(prompt: session.prompt, instructions: session.instructions,
            endpoint: endpoint, model: session.modelName, rootIdentity: session.request.root.identity,
            session: sessionID, snapshot: session.request.indexID, purpose: .planner, effort: model.selectedEffort, clientID: clientID)
    }

    var body: some View {
        let exactPreview = prepared
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Planning with " + session.modelName).font(.headline)
                Spacer()
                Text("\(session.calls) of \(ProjectCodePlanRequest.maxCalls) requests").font(.caption).foregroundStyle(.secondary)
            }
            if !current && session.phase != .complete && session.phase != .stopped {
                Text("The selected model, route or project changed. Start a new planning session instead of reusing context.").foregroundStyle(.orange)
            }
            switch session.phase {
            case .ready, .reviewRead:
                Text("Review the exact next payload. It includes the goal, selected candidate path names and the displayed source contents. Previously supplied snapshots are included again.")
                    .font(.callout).foregroundStyle(.secondary)
                if let exactPreview {
                    DisclosureGroup("Exact planning instructions", isExpanded: $showingInstructions) { textBox(exactPreview.instructions, height: 90) }
                    textBox(exactPreview.prompt)
                    Text("Requested reasoning effort: \(exactPreview.effort ?? "Provider default")").font(.caption).foregroundStyle(.secondary)
                    CodingModelBudgetCard(request: exactPreview, advertised: model.selectedModelInfo?.maxModelLen)
                } else { Text("No current exact request is available.").foregroundStyle(.orange) }
                Text("\(session.context.count) supplied snapshots · \(ProjectCodePlanRequest.sourceBytes(session.context)) source bytes")
                    .font(.caption).foregroundStyle(.secondary)
            case .preparingRead:
                ProgressView("Checking current source eligibility for the local preview…").frame(maxWidth: .infinity, maxHeight: .infinity)
            case .working:
                ProgressView("Waiting for the approved planning request…").frame(maxWidth: .infinity, maxHeight: .infinity)
                Text("No other call or file read will start without your action.").font(.caption).foregroundStyle(.secondary)
            case .needsRead:
                if let read = session.read {
                    Text("The model requested additional evidence").font(.headline)
                    Text(verbatim: read.reason).textSelection(.enabled)
                    ForEach(read.files, id: \.self) { number in
                        Text(verbatim: "File \(number) · " + session.request.paths[number - 1]).font(.callout.monospaced())
                    }
                    Text("These files have not been opened for this request. Choose to read them locally for an exact content preview, or decline. Reading does not send them yet.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
            case .complete:
                if let report = session.report() { textBox(report) }
            case .stopped:
                Text("Planning stopped. No further actions were taken.").font(.headline).foregroundStyle(.orange)
                Spacer()
            }
            if let issue = issue ?? session.issue { Text(verbatim: issue).font(.callout).foregroundStyle(.orange) }
            HStack {
                if preparingRead != nil || session.phase == .preparingRead {
                    Button("Cancel local preview") { preparingRead?.cancel() }.buttonStyle(ActionStyle(.danger))
                } else if session.phase == .working || sending {
                    Button("Stop request") { model.stopWorkspaceTask(for: .code) }.buttonStyle(ActionStyle(.danger))
                } else {
                    Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet))
                    Spacer()
                    if session.phase == .needsRead {
                        Button("Decline read") { session.declineRequested() }.buttonStyle(ActionStyle(.quiet))
                        Button("Read locally for preview") {
                            guard preparingRead == nil, let index = work.index else { return }
                            preparingRead = Task { @MainActor in defer { preparingRead = nil }; await session.prepareRequestedFresh(index: index) }
                        }.buttonStyle(ActionStyle(.primary)).disabled(!current)
                    } else if session.readyToSend {
                        if session.phase == .reviewRead {
                            Button("Do not share new files") { session.declineRequested() }.buttonStyle(ActionStyle(.quiet))
                        }
                        Button("Approve one exact planning call") { if let exactPreview { submit(reviewed: exactPreview) } }.buttonStyle(ActionStyle(.primary))
                            .disabled(exactPreview == nil || !current || model.isGenerating || !model.canPickModel || !model.canUseEndpoint)
                    } else if session.phase == .complete {
                        Button("Use in Guided task…") { showingHandoff = true }
                            .buttonStyle(ActionStyle(.secondary))
                            .disabled(work.index.map { !session.request.matches($0) } ?? true)
                        Button("Save plan in Artifacts") {
                            guard let report = session.report() else { return }
                            model.artifacts.flush()
                            guard !model.artifacts.unsaved,
                                  model.artifacts.create(title: "Implementation plan", body: report, label: "Reviewed planning result") != nil,
                                  !model.artifacts.unsaved else {
                                issue = model.artifacts.issue ?? "Could not save the plan."; return
                            }
                            dismiss(); navigate(.artifact)
                        }.buttonStyle(ActionStyle(.primary))
                    }
                }
            }
        }
        .sheet(isPresented: $showingHandoff) {
            ProjectCodePlanHandoffView(session: session, work: work) { handoff in
                guard current, model.current?.id == sessionID else {
                    throw ProjectProblem("The exact planning chat, project or provider changed. Start a fresh review.")
                }
                try openGuided(handoff)
            }
        }
        .interactiveDismissDisabled(sending || session.phase == .working || preparingRead != nil)
        .onDisappear { preparingRead?.cancel(); if sending || session.phase == .working { model.stopWorkspaceTask(for: .code) } }
    }

    private func textBox(_ content: String, height: CGFloat? = nil) -> some View {
        ScrollView([.vertical, .horizontal]) {
            Text(verbatim: content).font(.system(.callout, design: .monospaced))
                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
        }.padding(8).background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
            .frame(height: height)
    }

    private func submit(reviewed: CodingPreparedModelRequest) {
        guard current, session.readyToSend, !sending, let fresh = prepared else { return }
        let consent = CodingModelConsent(reviewed: reviewed)
        guard let authorized = consent.consume(fresh) else { issue = "The exact displayed input changed. Review a new request."; return }
        issue = nil
        sending = model.runWorkspaceTask(for: .code) { client in
            defer { sending = false }
            await session.submit(stillCurrent: {
                current && authorized.request.matchesRoute(endpoint: model.endpoint, model: model.selectedModel,
                    root: work.root, session: model.current?.id, snapshot: work.index?.snapshot, effort: model.selectedEffort, clientID: model.reviewedLocalClientID)
            }, send: { instructions, prompt in
                let request = authorized.request
                guard request.instructions.utf8.elementsEqual(instructions.utf8), request.prompt.utf8.elementsEqual(prompt.utf8) else {
                    throw ProjectProblem("The planning context changed before dispatch. Review a new request.")
                }
                try actions.recordRead(UUID(), count: session.context.count)
                return try await authorized.stream(client: client) {
                    guard current, let index = work.index, request.matchesRoute(endpoint: model.endpoint, model: model.selectedModel,
                        root: work.root, session: model.current?.id, snapshot: index.snapshot, effort: model.selectedEffort, clientID: model.reviewedLocalClientID) else { throw ProjectProblem("The reviewed planning project, chat, route or reasoning effort changed.") }
                    try await session.request.validateEligibility(in: index)
                    guard current, request.matchesRoute(endpoint: model.endpoint, model: model.selectedModel,
                        root: work.root, session: model.current?.id, snapshot: work.index?.snapshot, effort: model.selectedEffort, clientID: model.reviewedLocalClientID) else { throw ProjectProblem("The reviewed planning project, chat, route or reasoning effort changed.") }
                    try session.request.validate(session.context)
                }
            })
        }
        if !sending { issue = "The selected model could not start. Review and approve a fresh exact request." }
    }
}


private struct ProjectCodePlanHandoffView: View {
    @ObservedObject var session: ProjectCodePlanningSession
    @ObservedObject var work: CodingWorkspace
    let openGuided: (ProjectCodePlanHandoff) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var goal = ""
    @State private var choices: Set<Int> = []
    @State private var issue: String?
    @State private var preparing: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SheetHeading(icon: "arrow.turn.down.right", title: "Review fresh Guided task", detail: "No prior approvals will transfer")
            Text("Choose up to five supplied evidence files and edit the proposed goal. The current versions must match the planning snapshots. The Guided task will then ask you to choose a named test and review exact sources, the baseline command, replacements and diffs separately.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text("Goal (editable)").font(.headline)
            TextEditor(text: $goal).font(.system(.callout, design: .monospaced))
                .scrollContentBackground(.hidden).frame(minHeight: 100).padding(8)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
            Text("Actually disclosed evidence files").font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(session.supplied) { source in
                        Toggle(isOn: Binding(get: { choices.contains(source.id) }, set: { flag in
                            if flag { choices.insert(source.id) } else { choices.remove(source.id) }
                        })) {
                            Text(verbatim: source.file.id).lineLimit(1).truncationMode(.middle)
                        }.disabled(!choices.contains(source.id) && choices.count >= ProjectBatchSelection.maxFiles)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: 150)
            Text("\(choices.count) of 5 files").font(.caption).foregroundStyle(.secondary)
            if let issue { Text(issue).foregroundStyle(.orange).font(.callout) }
            HStack {
                Button("Cancel") { preparing?.cancel(); dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet))
                Spacer()
                Button("Create fresh Guided setup") {
                    guard preparing == nil, let index = work.index else { return }
                    let exactGoal = goal, exactChoices = choices
                    preparing = Task { @MainActor in
                        defer { preparing = nil }
                        do {
                            let handoff = try await session.handoffFresh(goal: exactGoal, files: exactChoices, index: index)
                            try Task.checkCancellation()
                            guard work.index?.snapshot == index.snapshot, goal.utf8.elementsEqual(exactGoal.utf8), choices == exactChoices else {
                                throw ProjectProblem("The exact fresh setup changed. Review again.")
                            }
                            try openGuided(handoff); dismiss()
                        } catch is CancellationError { } catch { issue = error.localizedDescription }
                    }
                }.buttonStyle(ActionStyle(.primary))
                    .disabled(preparing != nil || choices.isEmpty || goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                              goal.utf8.count > 4096 || work.reading)
            }
        }.padding(22).frame(width: 660, height: 560)
            .onAppear {
                goal = session.suggestedImplementationGoal
                choices = Set(session.supplied.prefix(ProjectBatchSelection.maxFiles).map(\.id))
            }
            .onDisappear { preparing?.cancel() }
    }
}
