import Foundation
import ChipmunkCore

import SwiftUI

/// Local read/search investigation surface; the workspace owns its exact
/// project/chat entry. No onAppear hook can read or send model input.
struct CodingInvestigationView: View {
    @ObservedObject var model: ChatViewModel
    @ObservedObject var work: CodingWorkspace
    @ObservedObject var actions: ProjectActions
    let index: ProjectIndex
    let sessionID: String?
    let openGuided: (ProjectCodePlanHandoff) throws -> Void
    @State var selectedPaths: Set<String>
    @Environment(\.dismiss) private var dismiss
    @State private var goal = ""
    @State private var query = ""
    @State private var session: CodingInvestigationSession?
    @State private var issue: String?
    @State private var offeredChecks: [CodingVerificationSpec] = []
    @State private var showingCatalog = false

    init(model: ChatViewModel, work: CodingWorkspace, actions: ProjectActions, index: ProjectIndex,
         sessionID: String?, selectedPaths: Set<String>, openGuided: @escaping (ProjectCodePlanHandoff) throws -> Void) {
        self.model = model; self.work = work; self.actions = actions; self.index = index; self.sessionID = sessionID
        _selectedPaths = State(initialValue: Set(selectedPaths.sorted().prefix(CodingInvestigationRequest.maxCandidates)))
        self.openGuided = openGuided
    }

    private var current: Bool { !work.reading && work.root == index.root && work.index?.snapshot == index.snapshot && work.index?.sourceScopeBlocked == false && model.current?.id == sessionID && !model.resetting }
    private var entries: [ProjectEntry] {
        let known = index.entries.filter { CodingExactPath.contains(selectedPaths, $0.id) && !$0.missing }
        let remaining = index.entries.lazy.filter { !$0.missing && !selectedPaths.contains($0.id) && ProjectFolderScope.permitted($0.id) && (query.isEmpty || $0.id.localizedStandardContains(query)) }
        return known + Array(remaining.prefix(max(0, 160 - known.count)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SheetHeading(icon: "doc.text.magnifyingglass", title: "Investigate project", detail: index.root.url.lastPathComponent)
            if session == nil && !current { Text("The project, index or active chat changed. Start a fresh investigation.").foregroundStyle(.orange) }
            if let session {
                CodingInvestigationReview(model: model, work: work, actions: actions, session: session, openGuided: openGuided)
            } else {
                Text("Investigate first. The model can request exact source lines or literal searches from your selected numbered paths. Optionally offer up to two exact named tests for independent approval. Nothing is read, executed or disclosed automatically.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                TextField("What should be investigated?", text: $goal, axis: .vertical).lineLimit(2...4).workspaceField()
                TextField("Find candidate paths", text: $query).workspaceField()
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(entries, id: \.codingPathKey) { entry in
                            Toggle(isOn: Binding(get: { CodingExactPath.contains(selectedPaths, entry.id) }, set: { selected in
                                if selected { selectedPaths.insert(entry.id) } else if !offeredChecks.contains(where: { $0.declaration?.path.utf8.elementsEqual(entry.id.utf8) == true }) { selectedPaths.remove(entry.id) }
                            })) { Text(verbatim: entry.id).lineLimit(1).truncationMode(.middle).help(entry.id) }
                                .disabled((!CodingExactPath.contains(selectedPaths, entry.id) && selectedPaths.count >= CodingInvestigationRequest.maxCandidates) || offeredChecks.contains(where: { $0.declaration?.path.utf8.elementsEqual(entry.id.utf8) == true }))
                        }
                    }.padding(8)
                }
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text("Optional named tests · \(offeredChecks.count)/2").font(.headline)
                        Spacer()
                        Button("Choose exact test declaration…") { showingCatalog = true }
                            .buttonStyle(ActionStyle(.secondary, compact: true))
                            .disabled(!current || selectedPaths.isEmpty || offeredChecks.count >= 2 || actions.busy || actions.waiting)
                    }
                    Text("Choose tests only from the selected candidate paths. Offering a test does not approve running it. Remove an offer before deselecting its source path.").font(.caption).foregroundStyle(.secondary)
                    ForEach(Array(offeredChecks.enumerated()), id: \.offset) { row in
                        HStack {
                            Text(verbatim: "\(row.offset + 1). " + row.element.label).font(.caption.monospaced()).textSelection(.enabled)
                            Spacer()
                            Button { offeredChecks.remove(at: row.offset) } label: { Image(systemName: "xmark.circle") }.buttonStyle(.plain).help("Remove check offer")
                        }
                    }
                }.padding(8).background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                Text("\(selectedPaths.count) of 12 paths · up to 5 approved model calls · 4 KB per local observation · 24 KB reviewed evidence total")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let issue { Text(verbatim: issue).foregroundStyle(.orange).font(.callout) }
                HStack {
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet))
                    Spacer()
                    Button("Prepare manifest review") { begin() }.buttonStyle(ActionStyle(.primary))
                        .disabled(!current || selectedPaths.isEmpty || goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !model.canUseEndpoint || !model.canPickModel)
                }
            }
        }.padding(22).frame(width: 900, height: 760)
        .sheet(isPresented: $showingCatalog) {
            ProjectTestCatalogView(model: model, work: work, index: index) { selected, catalog in
                guard current, offeredChecks.count < 2, selectedPaths.contains(where: { $0.utf8.elementsEqual(selected.candidate.path.utf8) }) else {
                    throw ProjectProblem("Choose an exact test declaration inside the selected investigation manifest.")
                }
                let declaration = try CodingGuidedDeclaration(selection: selected, catalog: catalog)
                let spec = CodingVerificationSpec(runner: selected.candidate.runner, filter: selected.candidate.name, declaration: declaration)
                guard !offeredChecks.contains(spec) else { throw ProjectProblem("That exact declaration is already offered.") }
                offeredChecks.append(spec)
            }
        }
    }

    private func begin() {
        do {
            guard current, let endpoint = model.endpoint, let clientID = model.reviewedLocalClientID, !model.selectedModel.isEmpty else { throw ProjectProblem("Select an available model first.") }
            let request = try CodingInvestigationRequest(goal: goal, candidates: selectedPaths, index: index, checks: offeredChecks)
            session = CodingInvestigationSession(request: request, endpoint: endpoint, modelName: model.selectedModel, sessionID: sessionID, effort: model.selectedEffort, clientID: clientID)
            issue = nil
        } catch { issue = error.localizedDescription }
    }
}

private struct CodingInvestigationReview: View {
    @ObservedObject var model: ChatViewModel
    @ObservedObject var work: CodingWorkspace
    @ObservedObject var actions: ProjectActions
    @ObservedObject var session: CodingInvestigationSession
    let openGuided: (ProjectCodePlanHandoff) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.runWorkspaceCommand) private var navigate
    @State private var firstFile = 1
    @State private var firstLine = "1"
    @State private var lastLine = "10"
    @State private var sending = false
    @State private var localPreview: Task<Void, Never>?
    @State private var issue: String?
    @State private var showingHandoff = false
    @State private var showingInstructions = true
    @State private var checkTask: Task<Void, Never>?
    @State private var firstOutputLine = "1"
    @State private var lastOutputLine = "10"
    @State private var showLocalOutput = false

    private var current: Bool {
        model.current?.id == session.sessionID && model.endpoint == session.endpoint &&
        model.selectedModel.utf8.elementsEqual(session.modelName.utf8) && model.selectedEffort == session.effort && model.reviewedLocalClientID == session.clientID && !model.resetting &&
        !work.reading && work.root == session.request.root && work.index?.snapshot == session.request.indexID && work.index?.sourceScopeBlocked == false
    }
    private var prepared: CodingPreparedModelRequest? {
        guard current, let index = work.index else { return nil }
        return try? session.preparedRequest(index: index)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("\(session.modelName) · \(session.endpoint.label)").font(.headline).lineLimit(1)
                Spacer()
                Text("\(session.calls)/\(CodingInvestigationRequest.maxCalls) calls · \(session.reviewedContext.count) observations · \(session.reviewedByteCount) bytes")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !current && session.phase != .complete && session.phase != .checking { Text("The model, chat or exact project index changed. No additional request is authorized.").foregroundStyle(.orange) }
            switch session.phase {
            case .ready, .reviewObservation:
                reviewRequest
            case .preparingLocalReview:
                ProgressView("Checking exact source eligibility and preparing a local preview…").frame(maxWidth: .infinity, maxHeight: .infinity)
                Text("No model request has started.").font(.caption).foregroundStyle(.secondary)
            case .working:
                ProgressView("Waiting for the approved model request…").frame(maxWidth: .infinity, maxHeight: .infinity)
                Text("No read, search, check or model request starts automatically from the reply.").font(.caption).foregroundStyle(.secondary)
            case .needsLocalReview:
                if let action = session.requested {
                    Text("Proposed local observation").font(.headline)
                    Text(verbatim: action.label).font(.callout.monospaced()).textSelection(.enabled)
                    Text(verbatim: action.reason).font(.callout).textSelection(.enabled)
                    ForEach(action.fileNumbers, id: \.self) { number in
                        Text(verbatim: "File \(number) · " + session.request.paths[number - 1]).font(.caption.monospaced()).textSelection(.enabled)
                    }
                    Text(action.fileNumbers.isEmpty
                         ? "This is only a proposed named check. Review its exact fixed command independently; no process or model request has started."
                         : "These contents have not been read for this request. Review them locally or decline; local preview does not send anything to the model.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
            case .reviewCheckApproval:
                if let (_, offer) = session.reviewedCheckOffer {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Independently approve this exact named check").font(.headline)
                            Text(offer.label).font(.callout.monospaced()).textSelection(.enabled)
                            textBox(offer.check.command.commandLine, height: 96)
                            CodingExecutionWarning()
                            Text("This fixed check invokes your local project code with normal account file/network access. It may read or modify files outside the selected manifest and can have side effects. Timeout: \(Int(offer.check.command.timeout)) seconds. No model receives its result automatically.").font(.callout).foregroundStyle(.secondary)
                            Text("Do not run an unknown or untrusted repository. Decline instead.").font(.caption).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            case .checking:
                ProgressView("Waiting for the separately approved named check and refreshed index…").frame(maxWidth: .infinity, maxHeight: .infinity)
                Text("No model request starts automatically after the process.").font(.caption).foregroundStyle(.secondary)
            case .reviewCheckDisclosure:
                if let receipt = session.pendingCheckResult {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Local check receipt · not shared").font(.headline)
                            if let summary = try? receipt.disclosure() { textBox(summary, height: 100) }
                            Text("Share only the observed execution summary by default. Output may contain paths and private information beyond the selected manifest.").font(.callout).foregroundStyle(.secondary)
                            DisclosureGroup("Review raw local output (not sent)", isExpanded: $showLocalOutput) {
                                textBox(receipt.evidence.output, height: 180)
                                HStack {
                                    TextField("First line", text: $firstOutputLine).workspaceField()
                                    TextField("Last line", text: $lastOutputLine).workspaceField()
                                    Button("Preview exact output lines") {
                                        guard let first = Int(firstOutputLine), let last = Int(lastOutputLine), first > 0, last >= first, last - first < 100 else { return }
                                        session.previewCheckDisclosure(lines: first...last)
                                    }.buttonStyle(ActionStyle(.secondary, compact: true)).disabled(!current)
                                }
                            }
                        }
                    }
                }
            case .complete:
                if let report = session.report() { textBox(report) }
            case .stopped:
                Text("Investigation stopped. No further actions were taken.").font(.headline).foregroundStyle(.orange)
                if let report = session.report(includeIncomplete: true) { textBox(report) } else { Spacer() }
            }
            if let message = issue ?? session.issue { Text(verbatim: message).font(.callout).foregroundStyle(.orange).textSelection(.enabled) }
            controls
        }
        .sheet(isPresented: $showingHandoff) {
            CodingInvestigationHandoff(session: session, work: work) { handoff in
                guard current else { throw ProjectProblem("The exact investigation chat, project or model route changed. Start a fresh review.") }
                try openGuided(handoff)
                // The workspace presents the staged fresh setup only after
                // this Investigation sheet has fully dismissed.
                dismiss()
            }
        }
        .interactiveDismissDisabled(sending || session.phase == .working || localPreview != nil || checkTask != nil)
        .onDisappear { localPreview?.cancel(); checkTask?.cancel(); if sending || session.phase == .working { model.stopWorkspaceTask(for: .code) } }
    }

    private var reviewRequest: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                if session.phase == .ready && session.calls == 0 && session.observations.isEmpty {
                    DisclosureGroup("Optional: preview a specific initial source excerpt") {
                        Picker("File", selection: $firstFile) {
                            ForEach(Array(session.request.paths.enumerated()), id: \.offset) { pair in Text(verbatim: pair.element).tag(pair.offset + 1) }
                        }
                        HStack {
                            TextField("First line", text: $firstLine).workspaceField()
                            TextField("Last line", text: $lastLine).workspaceField()
                            Button("Preview locally") {
                                guard let index = work.index, let first = Int(firstLine), let last = Int(lastLine) else { return }
                                guard localPreview == nil else { return }
                                let file = firstFile
                                localPreview = Task { @MainActor in defer { localPreview = nil }; await session.prepareInitialRead(file: file, first: first, last: last, index: index) }
                            }.buttonStyle(ActionStyle(.secondary, compact: true)).disabled(!current || Int(firstLine) == nil || Int(lastLine) == nil)
                        }
                    }
                }
                if let pending = session.pending {
                    Text("New observation \(pending.id) · local only until approved").font(.headline)
                    textBox(pending.text, height: 105)
                }
                if let prepared {
                    Text("Approve exactly one request; all included prior observations are sent again. Requested reasoning effort: \(prepared.effort ?? "Provider default").")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    DisclosureGroup("Exact system instructions", isExpanded: $showingInstructions) { textBox(prepared.instructions, height: 100) }
                    Text("Exact model message · \(prepared.prompt.utf8.count) bytes").font(.headline)
                    textBox(prepared.prompt, height: 210)
                    CodingModelBudgetCard(request: prepared, advertised: model.selectedModelInfo?.maxModelLen)
                } else { Text("No current exact model request is available.").foregroundStyle(.orange) }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var controls: some View {
        HStack {
            if checkTask != nil || session.phase == .checking {
                Button("Stop check") {
                    if let id = session.activeCheckRequestID, actions.checking?.id == id { actions.stop() }
                    else { checkTask?.cancel() }
                }.buttonStyle(ActionStyle(.danger))
            } else if localPreview != nil || session.phase == .preparingLocalReview {
                Button("Cancel local preview") { localPreview?.cancel() }.buttonStyle(ActionStyle(.danger))
            } else if sending || session.phase == .working {
                Button("Stop request") { model.stopWorkspaceTask(for: .code) }.buttonStyle(ActionStyle(.danger))
            } else {
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet))
                if session.phase == .ready || session.phase == .needsLocalReview || session.phase == .reviewObservation || session.phase == .reviewCheckApproval || session.phase == .reviewCheckDisclosure {
                    Button("Pause") { session.pause(); issue = nil }.buttonStyle(ActionStyle(.quiet))
                }
                Spacer()
                if session.phase == .needsLocalReview {
                    Button("Decline") { session.declineRequested(); issue = nil }.buttonStyle(ActionStyle(.quiet))
                    Button("Preview locally") {
                        guard localPreview == nil, let index = work.index else { return }
                        localPreview = Task { @MainActor in defer { localPreview = nil }; await session.prepareRequested(index: index) }
                    }.buttonStyle(ActionStyle(.primary)).disabled(!current)
                } else if session.phase == .reviewCheckApproval {
                    Button("Decline check") { session.declineRequested(); issue = nil }.buttonStyle(ActionStyle(.quiet))
                    Button("Approve exact named check once") { startCheck() }.buttonStyle(ActionStyle(.primary))
                        .disabled(!current || model.isGenerating || actions.busy || actions.waiting)
                } else if session.phase == .reviewCheckDisclosure {
                    Button("Do not disclose result") { session.declineRequested(); issue = nil }.buttonStyle(ActionStyle(.quiet))
                    Button("Review receipt only") { session.previewCheckDisclosure() }.buttonStyle(ActionStyle(.primary)).disabled(!current)
                } else if session.readyToSend, let prepared {
                    if session.phase == .reviewObservation {
                        Button("Do not disclose observation") { session.declineRequested(); issue = nil }.buttonStyle(ActionStyle(.quiet))
                    }
                    Button("Approve exact model request once") { submit(reviewed: prepared) }.buttonStyle(ActionStyle(.primary))
                        .disabled(!current || model.isGenerating || !model.canUseEndpoint || !model.canPickModel || actions.busy || actions.waiting)
                } else if session.phase == .complete {
                    Button("Use in fresh Guided task…") { showingHandoff = true }.buttonStyle(ActionStyle(.secondary)).disabled(work.reading || work.root != session.request.root)
                    Button("Save investigation report") { saveReport() }.buttonStyle(ActionStyle(.primary))
                } else if session.phase == .stopped, session.report(includeIncomplete: true) != nil {
                    Button("Save partial evidence report") { saveReport(includeIncomplete: true) }.buttonStyle(ActionStyle(.secondary))
                }
            }
        }
    }

    private func textBox(_ content: String, height: CGFloat? = nil) -> some View {
        ScrollView([.vertical, .horizontal]) {
            Text(verbatim: content).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }.padding(8).background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8)).frame(height: height)
    }

    private func currentIndex() throws -> ProjectIndex {
        guard current, let index = work.index else { throw ProjectProblem("The exact reviewed investigation scope changed.") }
        return index
    }

    private func startCheck() {
        guard checkTask == nil, current, let (_, offer) = session.reviewedCheckOffer else { return }
        checkTask = Task { @MainActor in
            defer { checkTask = nil }
            var requestID: UUID?
            do {
                let reviewed = try currentIndex()
                try await offer.validate(in: reviewed, manifest: session.request.paths)
                try Task.checkCancellation()
                let index = try currentIndex()
                try session.validate(index: index)
                guard !actions.busy, !actions.waiting, !model.isGenerating else { throw ProjectProblem("Another action is waiting. Review the named check again.") }
                try actions.request(.check(offer.check.command), root: index.root, session: session.sessionID, requiredEndpoint: session.endpoint)
                guard let pending = actions.pending else { throw ProjectProblem("The exact pending named check was unavailable.") }
                requestID = pending.id
                try session.beginCheck(pending, index: index)
                guard await actions.approve(pending.id, model: model, stillAuthorized: {
                    guard current, session.phase == .checking, session.activeCheckRequestID == pending.id else { return false }
                    do { try session.validate(index: index); try offer.check.validate(in: index.root); return true }
                    catch { return false }
                }) else {
                    if actions.pending?.id == pending.id { actions.discard() }
                    session.checkDidNotFinish(actions.issue ?? "The exact named check was not dispatched.")
                    return
                }
                // Wait for this owner's actual process and its own index
                // refresh. No new process or model request is permitted here.
                let deadline = ContinuousClock.now.advanced(by: .seconds(offer.check.command.timeout + 60))
                while actions.checking?.id == pending.id || work.reading {
                    guard ContinuousClock.now < deadline else { throw ProjectProblem("The exact check/refresh did not finish in its bounded wait.") }
                    try await Task.sleep(for: .milliseconds(75))
                }
                guard model.current?.id == session.sessionID, model.endpoint == session.endpoint,
                      model.selectedModel.utf8.elementsEqual(session.modelName.utf8), model.selectedEffort == session.effort, model.reviewedLocalClientID == session.clientID,
                      !model.resetting, let refreshed = work.index, refreshed.root == session.request.root else {
                    throw ProjectProblem("The chat, model or project changed after the approved check. No evidence is disclosed.")
                }
                await session.finishCheck(actions: actions, index: refreshed)
            } catch {
                if let requestID, actions.pending?.id == requestID { actions.discard() }
                if let requestID, actions.checking?.id == requestID { actions.stop() }
                session.checkDidNotFinish(error.localizedDescription); issue = error.localizedDescription
            }
        }
    }

    private func submit(reviewed: CodingPreparedModelRequest) {
        guard !sending, current else { return }
        do {
            let index = try currentIndex()
            try session.validate(index: index)
            let fresh = try session.preparedRequest(index: index)
            let consent = CodingModelConsent(reviewed: reviewed)
            guard let authorized = consent.consume(fresh) else { throw ProjectProblem("The exact displayed request changed. Review it again.") }
            if !session.observedFiles.isEmpty { try actions.recordRead(UUID(), count: session.observedFiles.count) }
            issue = nil
            sending = model.runWorkspaceTask(for: .code) { client in
                defer { sending = false }
                await session.submit(authorized: authorized, client: client, currentIndex: currentIndex)
            }
            if !sending { issue = "The selected model could not start. A new explicit request review is required." }
        } catch { issue = error.localizedDescription }
    }

    private func saveReport(includeIncomplete: Bool = false) {
        guard let report = session.report(includeIncomplete: includeIncomplete) else { return }
        model.artifacts.flush()
        guard !model.artifacts.unsaved, model.artifacts.create(title: "Reviewed coding investigation", body: report, label: "Reviewed evidence proposal") != nil,
              !model.artifacts.unsaved else { issue = model.artifacts.issue ?? "Could not save the investigation report."; return }
        dismiss(); navigate(.artifact)
    }
}

private struct CodingInvestigationHandoff: View {
    @ObservedObject var session: CodingInvestigationSession
    @ObservedObject var work: CodingWorkspace
    let openGuided: (ProjectCodePlanHandoff) throws -> Void
    @State private var goal = ""
    @State private var chosen: Set<Int> = []
    @State private var issue: String?
    @State private var preparing: Task<Void, Never>?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SheetHeading(icon: "arrow.turn.down.right", title: "Prepare fresh Guided task", detail: "No prior approvals transfer")
            Text("Choose actual observed source files and edit the proposed goal. Guided will ask for a new named baseline, exact source and model disclosure review, separate diffs and check approvals. Large files can use focused excerpts.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $goal).font(.system(.callout, design: .monospaced)).frame(minHeight: 110)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(session.observedFiles.keys.sorted(), id: \.self) { number in
                        if let file = session.observedFiles[number] {
                            Toggle(isOn: Binding(get: { chosen.contains(number) }, set: { enabled in
                                if enabled { chosen.insert(number) } else { chosen.remove(number) }
                            })) { Text(verbatim: file.id).lineLimit(1).truncationMode(.middle).help(file.id) }
                                .disabled(!chosen.contains(number) && chosen.count >= ProjectBatchSelection.maxFiles)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: 180)
            if let issue { Text(verbatim: issue).foregroundStyle(.orange).font(.callout) }
            HStack {
                Button("Cancel") { preparing?.cancel(); dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet))
                Spacer()
                Button("Create fresh Guided setup") {
                    guard preparing == nil, let index = work.index else { return }
                    let exactGoal = goal, exactChosen = chosen
                    preparing = Task { @MainActor in
                        defer { preparing = nil }
                        do {
                            let handoff = try await session.handoff(goal: exactGoal, files: exactChosen, index: index)
                            try Task.checkCancellation()
                            guard work.index?.snapshot == index.snapshot, goal.utf8.elementsEqual(exactGoal.utf8), chosen == exactChosen else { throw ProjectProblem("The exact fresh setup changed. Review again.") }
                            try openGuided(handoff); dismiss()
                        } catch is CancellationError { } catch { issue = error.localizedDescription }
                    }
                }.buttonStyle(ActionStyle(.primary)).disabled(preparing != nil || chosen.isEmpty || goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || goal.utf8.count > 4096 || work.reading)
            }
        }.padding(22).frame(width: 680, height: 550)
            .onAppear { goal = session.suggestedGoal; chosen = Set(session.observedFiles.keys.sorted().prefix(ProjectBatchSelection.maxFiles)) }
            .onDisappear { preparing?.cancel() }
    }
}
