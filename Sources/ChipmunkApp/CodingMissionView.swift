import SwiftUI

/// Owner-authored project checklist, distinct from the historical Task Board.
/// It prepares only fresh review handoffs and attaches exact historical IDs.
/// Selecting a mission, step, or report never starts model/tool work.
struct CodingMissionView: View {
    @ObservedObject var model: ChatViewModel
    @ObservedObject var work: CodingWorkspace
    @ObservedObject var store: CodingMissionStore
    @ObservedObject var history: CodingWorkflowRecovery
    @ObservedObject var subagents: ProjectSubagentHistory
    let index: ProjectIndex
    @State private var sessionID: String?
    let openGuided: (ProjectCodePlanHandoff) throws -> Void
    let openCandidate: (ProjectCodePlanHandoff) throws -> Void
    let openRecovery: (UUID) throws -> Void
    let openCandidateHistory: (UUID, UUID) throws -> Void

    init(model: ChatViewModel, work: CodingWorkspace, store: CodingMissionStore, history: CodingWorkflowRecovery,
         subagents: ProjectSubagentHistory, index: ProjectIndex,
         openGuided: @escaping (ProjectCodePlanHandoff) throws -> Void,
         openCandidate: @escaping (ProjectCodePlanHandoff) throws -> Void,
         openRecovery: @escaping (UUID) throws -> Void,
         openCandidateHistory: @escaping (UUID, UUID) throws -> Void) {
        self.model = model; self.work = work; self.store = store; self.history = history; self.subagents = subagents
        self.index = index; _sessionID = State(initialValue: model.current?.id)
        self.openGuided = openGuided; self.openCandidate = openCandidate
        self.openRecovery = openRecovery; self.openCandidateHistory = openCandidateHistory
    }

    @Environment(\.dismiss) private var dismiss
    @State private var missionID: UUID?
    @State private var stepID: UUID?
    @State private var creating = false
    @State private var title = ""
    @State private var objective = ""
    @State private var checklist = ""
    @State private var draftGoal = ""
    @State private var draftPaths: Set<String> = []
    @State private var sourceQuery = ""
    @State private var sourcePicker = false
    @State private var addingStep = false
    @State private var newStepGoal = ""
    @State private var guidedID: UUID?
    @State private var candidateID: String?
    @State private var reviewedLink = false
    @State private var issue: String?
    @State private var handoffTask: Task<Void, Never>?
    @State private var pendingDelete: DeleteAction?
    enum DeleteAction { case mission(UUID), step(mission: UUID, step: UUID), link(mission: UUID, step: UUID, evidence: String) }

    private var root: ProjectFolderScope { index.root }
    private var current: Bool { work.root == root && model.current?.id == sessionID && !model.resetting }
    private var ready: Bool { current && store.issue == nil && handoffTask == nil && work.index?.sourceScopeBlocked == false && !work.reading && !model.isGenerating && !model.projectActions.busy && !model.projectActions.waiting && !model.changingProvider }
    private var reports: [CodingMission] { store.reports(in: root) }
    private var mission: CodingMission? { reports.first { $0.id == missionID } }
    private var step: CodingMission.Step? { mission?.steps.first { $0.id == stepID } }
    private var guidedRecords: [CodingWorkflowRecoveryRecord] { history.issue == nil ? history.reports(in: root) : [] }
    private var candidateScope: ProjectSubagentScope? {
        guard current, let endpoint = model.endpoint, subagents.issue == nil else { return nil }
        return ProjectSubagentScope(root: root, endpoint: endpoint)
    }
    private var candidateRecords: [ProjectSubagentRecord] {
        candidateScope.map { subagents.reports(in: $0) } ?? []
    }
    private var goals: [String] {
        checklist.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }
    private var changedRecipe: Bool {
        guard let step else { return false }
        return !step.goal.utf8.elementsEqual(draftGoal.trimmingCharacters(in: .whitespacesAndNewlines).utf8) || !CodingSourceEligibility.samePaths(Set(step.paths), draftPaths)
    }
    private var guidedChoices: [CodingWorkflowRecoveryRecord] {
        guard let mission, let step else { return [] }
        let attached = Set(mission.steps.flatMap(\.evidence).filter { $0.kind == .guided }.map(\.recordID))
        return guidedRecords.filter { step.matches($0, projectIdentity: mission.projectIdentity) && !attached.contains($0.id) }
    }
    private var candidateChoices: [CodingMission.CandidateChoice] {
        guard let mission, let step else { return [] }
        let attached = Set(mission.steps.flatMap(\.evidence).filter { $0.kind == .candidate }.map {
            $0.recordID.uuidString + ":" + ($0.resultID?.uuidString ?? "")
        })
        return mission.candidateChoices(for: step, records: candidateRecords, scope: candidateScope).filter { !attached.contains($0.id) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SheetHeading(icon: "checklist", title: "Coding missions",
                         detail: "Plan an ordered project task, review each step, and attach exact historical evidence.")
            Text("No tool, model, test or write runs from this checklist. Every action opens its ordinary fresh review. Progress is historical evidence, not a claim about the current working tree.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .top, spacing: 14) {
                missionList.frame(width: 220)
                Divider()
                if creating { createForm }
                else if let mission { missionDetail(mission) }
                else {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Keep a real multi-step coding task organized").font(.headline)
                        Text("Save one to eight owner-defined steps, choose each step's current source paths, then open fresh Guided or independent candidate review. Attach a closed matching checkpoint to confirm only the work actually observed; source paths may be explicitly protected in Guided.")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        Button("Create mission") { enterCreate() }.buttonStyle(ActionStyle(.primary)).disabled(!current || store.issue != nil)
                    }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                }
            }.frame(maxHeight: .infinity)
            Text("Missions stay in this Mac's local project history. Portable chat-library backups do not restore project links or approvals. Full reset removes missions.")
                .font(.caption2).foregroundStyle(.secondary)
            if !current { Text("The active project or chat changed. Close this mission view before continuing.").foregroundStyle(.orange) }
            if let message = issue ?? store.issue ?? history.issue ?? subagents.issue { Text(verbatim: message).font(.callout).foregroundStyle(.orange).textSelection(.enabled) }
            HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet)).disabled((changedRecipe && !creating) || handoffTask != nil) }
        }.padding(22).frame(width: 900, height: 680)
            .interactiveDismissDisabled((changedRecipe && !creating) || handoffTask != nil)
            .onDisappear { handoffTask?.cancel() }
            .onAppear {
                do { try store.validateCurrentArchive(); try history.validateCurrentArchiveForEvidence() }
                catch { issue = error.localizedDescription }
                if let first = reports.first { selectMission(first.id) }
                else { enterCreate() }
            }
            .onChange(of: missionID) { _ in resetSelection() }
            .onChange(of: stepID) { _ in resetStep() }
            .onChange(of: guidedID) { value in reviewedLink = false; if value != nil { candidateID = nil } }
            .onChange(of: candidateID) { value in reviewedLink = false; if value != nil { guidedID = nil } }
            .confirmationDialog("Remove this saved item?", isPresented: Binding(
                get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }), presenting: pendingDelete) { action in
                Button("Remove", role: .destructive) { performDelete(action) }
                Button("Cancel", role: .cancel) { pendingDelete = nil }
            } message: { _ in Text("Only local mission metadata or its link is removed. Project files, coding checkpoints and candidate reports are not changed.") }
    }

    private var missionList: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { enterCreate() } label: { Label("New mission", systemImage: "plus.circle") }
                .buttonStyle(ActionStyle(.secondary)).disabled(!current || store.issue != nil || reports.count >= CodingMissionStore.capacity || (changedRecipe && !creating))
            ScrollView {
                LazyVStack(spacing: 5) {
                    ForEach(reports) { record in
                        Button { selectMission(record.id) } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(verbatim: record.title).font(.callout.weight(.medium)).lineLimit(2)
                                Text("\(record.verifiedCount(guided: guidedRecords)) of \(record.steps.count) historically verified")
                                    .font(.caption2).foregroundStyle(.secondary)
                            }.padding(8).frame(maxWidth: .infinity, alignment: .leading)
                                .background(!creating && missionID == record.id ? Color.primary.opacity(0.10) : Color.clear,
                                            in: RoundedRectangle(cornerRadius: 7))
                        }.buttonStyle(.plain).accessibilityAddTraits(!creating && missionID == record.id ? .isSelected : []).disabled(changedRecipe && !creating)
                    }
                }
            }
        }
    }

    private var createForm: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("New owner-reviewed mission").font(.headline)
            TextField("Mission title", text: $title).workspaceField()
            TextField("Overall objective", text: $objective, axis: .vertical).lineLimit(2...4).workspaceField()
            Text("Ordered checklist · one goal per line").font(.callout.weight(.medium))
            TextEditor(text: $checklist).font(.system(.callout, design: .monospaced)).scrollContentBackground(.hidden)
                .padding(8).background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
            Text("\(goals.count) of 8 steps · choose exact source paths separately for each step after saving.")
                .font(.caption).foregroundStyle(goals.count > 8 ? Color.orange : Color.secondary)
            HStack {
                Button("Cancel") { creating = false }.buttonStyle(ActionStyle(.quiet))
                Spacer()
                Button("Save mission") {
                    do {
                        let id = try store.create(root: root, title: title, objective: objective, goals: goals)
                        selectMission(id); issue = nil
                    } catch { issue = error.localizedDescription }
                }.buttonStyle(ActionStyle(.primary)).disabled(!current || store.issue != nil || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                    objective.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !(1...CodingMission.maxSteps).contains(goals.count))
            }
        }
    }

    private func missionDetail(_ mission: CodingMission) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: mission.title).font(.title3.bold())
                    Text(verbatim: mission.objective).font(.callout).foregroundStyle(.secondary).lineLimit(3).help(mission.objective)
                }
                Spacer(minLength: 6)
                Button("Delete mission…") { pendingDelete = .mission(mission.id) }.buttonStyle(ActionStyle(.danger, compact: true))
                    .disabled(!current || store.issue != nil || changedRecipe)
            }
            HStack {
                ProgressView(value: Double(mission.verifiedCount(guided: guidedRecords)), total: Double(mission.steps.count))
                Text("\(mission.verifiedCount(guided: guidedRecords))/\(mission.steps.count) historically verified").font(.caption)
                Button("Select next") {
                    stepID = mission.nextStep(guided: guidedRecords)
                }.buttonStyle(ActionStyle(.secondary, compact: true)).disabled(mission.nextStep(guided: guidedRecords) == nil || changedRecipe)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 5) {
                    ForEach(Array(mission.steps.enumerated()), id: \.element.id) { i, item in
                        let status = mission.status(of: item, guided: guidedRecords, candidates: candidateRecords, scope: candidateScope)
                        Button { stepID = item.id } label: {
                            HStack(alignment: .top, spacing: 7) {
                                Image(systemName: icon(status)).foregroundStyle(color(status))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(i + 1). " + item.goal).font(.callout.weight(.medium)).lineLimit(2)
                                    Text(status.rawValue + " · \(item.paths.count) source path(s)").font(.caption2).foregroundStyle(color(status))
                                }
                                Spacer(minLength: 0)
                            }.padding(6).frame(maxWidth: .infinity, alignment: .leading)
                                .background(stepID == item.id ? Color.primary.opacity(0.08) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                        }.buttonStyle(.plain).accessibilityAddTraits(stepID == item.id ? .isSelected : []).disabled(changedRecipe && stepID != item.id)
                    }
                }
            }.frame(maxHeight: 135)
            HStack {
                if addingStep {
                    TextField("Additional step goal", text: $newStepGoal).workspaceField()
                    Button("Add") {
                        do { let id = try store.appendStep(mission.id, root: root, goal: newStepGoal); stepID = id; addingStep = false; newStepGoal = ""; issue = nil }
                        catch { issue = error.localizedDescription }
                    }.buttonStyle(ActionStyle(.secondary, compact: true)).disabled(newStepGoal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !current)
                    Button("Cancel") { addingStep = false; newStepGoal = "" }.buttonStyle(ActionStyle(.quiet, compact: true))
                } else {
                    Button { addingStep = true } label: { Label("Add step", systemImage: "plus") }
                        .buttonStyle(ActionStyle(.quiet, compact: true)).disabled(!current || mission.steps.count >= CodingMission.maxSteps || changedRecipe)
                }
                Spacer()
                if let step, let position = mission.steps.firstIndex(where: { $0.id == step.id }) {
                    Button { move(mission, step, offset: -1) } label: { Image(systemName: "arrow.up") }
                        .buttonStyle(ActionStyle(.quiet, compact: true)).accessibilityLabel("Move step earlier").disabled(!current || position == 0 || changedRecipe)
                    Button { move(mission, step, offset: 1) } label: { Image(systemName: "arrow.down") }
                        .buttonStyle(ActionStyle(.quiet, compact: true)).accessibilityLabel("Move step later").disabled(!current || position + 1 == mission.steps.count || changedRecipe)
                    Button("Remove step…") { pendingDelete = .step(mission: mission.id, step: step.id) }.buttonStyle(ActionStyle(.danger, compact: true))
                        .disabled(!current || mission.steps.count == 1 || !step.evidence.isEmpty || changedRecipe)
                }
            }
            Divider()
            if let step {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        stepRecipe(mission, step)
                        evidencePanel(mission, step)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            } else { Text("Select a step to review its sources and evidence.").foregroundStyle(.secondary) }
        }
    }

    private func stepRecipe(_ mission: CodingMission, _ step: CodingMission.Step) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Selected step · fresh review recipe").font(.headline)
            if step.evidence.isEmpty {
                TextField("Step goal", text: $draftGoal, axis: .vertical).lineLimit(2...4).workspaceField()
                DisclosureGroup("Choose source paths (\(draftPaths.count) of 5)", isExpanded: $sourcePicker) {
                    TextField("Search indexed paths", text: $sourceQuery).workspaceField()
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 5) {
                            if let currentIndex = work.index, currentIndex.root == root {
                                ForEach(CodingWorkingSet.visibleChoices(index: currentIndex, selected: draftPaths, query: sourceQuery)) { entry in
                                    Toggle(isOn: Binding(get: { draftPaths.contains(entry.id) }, set: { selected in
                                        if selected { draftPaths.insert(entry.id) } else { draftPaths.remove(entry.id) }
                                    })) { Text(verbatim: entry.id).lineLimit(1).truncationMode(.middle).help(entry.id) }
                                        .disabled(!draftPaths.contains(entry.id) && draftPaths.count >= ProjectBatchSelection.maxFiles)
                                }
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(height: 105)
                    ForEach(draftPaths.sorted(), id: \.self) { path in Text(verbatim: path).font(.caption.monospaced()).textSelection(.enabled) }
                }
                if changedRecipe {
                    HStack {
                        Text("Unsaved step recipe").font(.caption).foregroundStyle(.orange)
                        Spacer()
                        Button("Discard changes") { resetStep() }.buttonStyle(ActionStyle(.quiet, compact: true))
                        Button("Save step recipe") { saveRecipe(mission, step) }.buttonStyle(ActionStyle(.secondary, compact: true))
                            .disabled(!current || store.issue != nil)
                    }
                }
            } else {
                Text(verbatim: step.goal).font(.callout).textSelection(.enabled)
                ForEach(step.paths, id: \.self) { path in Text(verbatim: path).font(.caption.monospaced()).textSelection(.enabled) }
                Text("This recipe has exact historical links. Detach evidence before changing its goal or source names.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text("Only current file snapshots are prepared for the next review; no model input or approval is restored.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button { start(mission, step, candidates: false) } label: { Label("Guided repair", systemImage: "arrow.turn.down.right") }
                    .buttonStyle(ActionStyle(.primary, compact: true)).disabled(!ready || changedRecipe || step.paths.isEmpty)
                Button { start(mission, step, candidates: false, verificationOnly: true) } label: { Label("Verify only", systemImage: "checkmark.shield") }
                    .buttonStyle(ActionStyle(.secondary, compact: true)).disabled(!ready || changedRecipe || step.paths.isEmpty)
                Button { start(mission, step, candidates: true) } label: { Label("Independent candidates", systemImage: "person.3") }
                    .buttonStyle(ActionStyle(.secondary, compact: true)).disabled(!ready || changedRecipe || step.paths.isEmpty)
            }
        }
    }

    private func evidencePanel(_ mission: CodingMission, _ step: CodingMission.Step) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            Text("Exact historical evidence").font(.headline)
            if step.evidence.isEmpty { Text("No evidence attached. Opening a review does not complete the step.").font(.caption).foregroundStyle(.secondary) }
            ForEach(step.evidence) { link in
                let status = mission.status(of: link, in: step, guided: guidedRecords, candidates: candidateRecords, scope: candidateScope)
                HStack {
                    Image(systemName: icon(status)).foregroundStyle(color(status))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(link.kind == .guided ? "Guided checkpoint" : "Independent candidate").font(.callout.weight(.medium))
                        Text(status.rawValue + " · " + link.attachedAt.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(color(status))
                    }
                    Spacer()
                    Button("Inspect…") { inspect(link) }.buttonStyle(ActionStyle(.quiet, compact: true)).disabled(!ready || status == .unavailable)
                    Button { pendingDelete = .link(mission: mission.id, step: step.id, evidence: link.id) } label: { Image(systemName: "link.badge.minus") }
                        .buttonStyle(ActionStyle(.quiet, compact: true)).accessibilityLabel("Detach evidence link").disabled(!current)
                }
            }
            if !guidedChoices.isEmpty {
                Picker("Closed matching Guided checkpoint", selection: $guidedID) {
                    Text("Choose exact checkpoint").tag(Optional<UUID>.none)
                    ForEach(guidedChoices) { item in
                        Text(item.updated.formatted(date: .abbreviated, time: .shortened) + " · " + CodingMission.guidedStatus(item).rawValue)
                            .tag(Optional(item.id))
                    }
                }
                if let selected = guidedChoices.first(where: { $0.id == guidedID }) {
                    HStack {
                        Text(selected.runnerName + " · " + selected.filter).font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Inspect checkpoint…") { inspectGuided(selected.id) }.buttonStyle(ActionStyle(.quiet, compact: true)).disabled(!ready)
                    }
                }
            }
            if !candidateChoices.isEmpty {
                Picker("Matching independent candidate", selection: $candidateID) {
                    Text("Choose exact candidate").tag(Optional<String>.none)
                    ForEach(candidateChoices) { item in Text(item.label).tag(Optional(item.id)) }
                }
                if let selected = candidateChoices.first(where: { $0.id == candidateID }) {
                    HStack {
                        Text("Proposal only; not applied or tested.").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Inspect candidate…") { inspectCandidate(selected.record.id, result: selected.result.id) }
                            .buttonStyle(ActionStyle(.quiet, compact: true)).disabled(!ready)
                    }
                }
            }
            if guidedID != nil || candidateID != nil {
                Toggle("I reviewed the chosen historical result. It is not a current-tree or automatic-execution guarantee.", isOn: $reviewedLink)
                    .font(.caption).fixedSize(horizontal: false, vertical: true)
                HStack {
                    if let guidedID {
                        Button("Attach checkpoint once") {
                            do { try store.attachGuided(mission.id, step: step.id, checkpointID: guidedID, root: root, history: history)
                                self.guidedID = nil; reviewedLink = false; issue = nil }
                            catch { issue = error.localizedDescription }
                        }.buttonStyle(ActionStyle(.secondary, compact: true)).disabled(!current || changedRecipe || !reviewedLink)
                    }
                    if let selected = candidateChoices.first(where: { $0.id == candidateID }), let scope = candidateScope {
                        Button("Attach candidate once") {
                            do { try store.attachCandidate(mission.id, step: step.id, reportID: selected.record.id, resultID: selected.result.id,
                                                          root: root, history: subagents, scope: scope)
                                candidateID = nil; reviewedLink = false; issue = nil }
                            catch { issue = error.localizedDescription }
                        }.buttonStyle(ActionStyle(.secondary, compact: true)).disabled(!current || changedRecipe || !reviewedLink)
                    }
                }
            } else if guidedChoices.isEmpty && candidateChoices.isEmpty {
                Text("No unattached closed result matches this exact goal and reviewed source coverage. Open a fresh review, then attach its historical evidence here.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func icon(_ status: CodingMission.Status) -> String {
        switch status {
        case .verified: return "checkmark.circle.fill"
        case .failed: return "xmark.circle"
        case .unconfirmed, .unavailable: return "exclamationmark.circle"
        case .candidate: return "doc.text.magnifyingglass"
        case .pending: return "circle"
        }
    }
    private func color(_ status: CodingMission.Status) -> Color {
        switch status { case .verified: return .green; case .failed, .unconfirmed, .unavailable: return .orange; default: return .secondary }
    }

    private func enterCreate() { creating = true; title = ""; objective = ""; checklist = ""; issue = nil }
    private func selectMission(_ id: UUID) {
        creating = false; missionID = id
        resetSelection()
    }
    private func resetSelection() {
        stepID = mission?.nextStep(guided: guidedRecords) ?? mission?.steps.first?.id
        resetStep()
    }
    private func resetStep() {
        draftGoal = step?.goal ?? ""; draftPaths = Set(step?.paths ?? []); sourceQuery = ""; sourcePicker = step?.paths.isEmpty == true
        guidedID = nil; candidateID = nil; reviewedLink = false; addingStep = false; newStepGoal = ""; issue = nil
    }
    private func saveRecipe(_ mission: CodingMission, _ step: CodingMission.Step) {
        do {
            guard current, let index = work.index, index.root == root else { throw ProjectProblem("Refresh the project first.") }
            try store.configure(mission.id, step: step.id, index: index, goal: draftGoal, paths: draftPaths)
            resetStep(); issue = nil
        } catch { issue = error.localizedDescription }
    }
    private func move(_ mission: CodingMission, _ step: CodingMission.Step, offset: Int) {
        do { try store.moveStep(mission.id, step: step.id, root: root, offset: offset); issue = nil }
        catch { issue = error.localizedDescription }
    }
    private func start(_ mission: CodingMission, _ step: CodingMission.Step, candidates: Bool, verificationOnly: Bool = false) {
        guard ready, !changedRecipe, let index = work.index, index.root == root else { issue = "Save the recipe and finish current work first."; return }
        handoffTask = Task { @MainActor in
            defer { handoffTask = nil }
            do {
                var handoff = try await store.handoffFresh(mission.id, step: step.id, index: index, allowLargeGuided: !candidates)
                try Task.checkCancellation()
                guard current, work.index?.snapshot == index.snapshot, work.index?.sourceScopeBlocked == false,
                      !model.isGenerating, !model.projectActions.busy, !model.projectActions.waiting, !model.changingProvider, !changedRecipe,
                      self.mission?.id == mission.id, self.step?.id == step.id else {
                    throw ProjectProblem("The exact mission or current source scope changed. Review the step again.")
                }
                handoff.verificationOnly = verificationOnly && !candidates
                if candidates { try openCandidate(handoff) } else { try openGuided(handoff) }
                dismiss()
            } catch is CancellationError { } catch { issue = error.localizedDescription }
        }
    }

    private func inspect(_ link: CodingMission.Evidence) {
        guard let mission, let step, mission.status(of: link, in: step, guided: guidedRecords, candidates: candidateRecords, scope: candidateScope) != .unavailable else {
            issue = "The linked historical evidence changed or is unavailable."; return
        }
        switch link.kind {
        case .guided: inspectGuided(link.recordID)
        case .candidate: if let resultID = link.resultID { inspectCandidate(link.recordID, result: resultID) }
        }
    }
    private func inspectGuided(_ id: UUID) {
        do { guard ready else { throw ProjectProblem("The checkpoint is unavailable.") }
            _ = try history.currentReportForEvidence(id, in: root)
            try openRecovery(id); dismiss()
        } catch { issue = error.localizedDescription }
    }
    private func inspectCandidate(_ id: UUID, result: UUID) {
        do { guard ready, candidateRecords.contains(where: { $0.id == id && $0.results.contains(where: { $0.id == result }) }) else { throw ProjectProblem("The candidate is unavailable in the current provider scope.") }
            try openCandidateHistory(id, result); dismiss()
        } catch { issue = error.localizedDescription }
    }
    private func performDelete(_ action: DeleteAction) {
        guard current else { return }
        pendingDelete = nil
        do {
            switch action {
            case .mission(let id):
                try store.delete(id, root: root)
                if missionID == id { missionID = reports.first?.id; resetSelection() }
            case .step(let id, let step):
                try store.removeStep(id, step: step, root: root)
                if missionID == id && stepID == step { resetSelection() }
            case .link(let id, let step, let evidence):
                try store.detach(id, step: step, evidenceID: evidence, root: root)
                if missionID == id && stepID == step { resetStep() }
            }
            issue = nil
        } catch { issue = error.localizedDescription }
    }
}
