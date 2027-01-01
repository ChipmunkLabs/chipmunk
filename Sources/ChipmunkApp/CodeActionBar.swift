import SwiftUI
import AppKit

struct CodeActionBar: View {
    @ObservedObject var model: ChatViewModel
    @ObservedObject var actions: ProjectActions
    @ObservedObject var work: CodingWorkspace
    let root: ProjectFolderScope
    let openGuided: (ProjectCodePlanHandoff) throws -> Void
    var requestedAction: CodingPaletteRequest? = nil
    var claimAction: (UUID) -> Bool = { _ in false }
    var requestedTaskBoardAction: ProjectTaskBoardRequest? = nil
    var claimTaskBoardAction: (UUID) -> Bool = { _ in false }
    var requestedMissionAction: CodingMissionNavigationRequest? = nil
    var claimMissionAction: (UUID) -> Bool = { _ in false }
    var reportIssue: (String) -> Void = { _ in }
    var revealReader: () -> Void = {}
    @State private var initialSubagentHistoryID: UUID?
    @State private var stagedSubagentNavigation: ProjectSubagentNavigationRequest?
    @State private var initialCandidateHandoff: ProjectCodePlanHandoff?
    @State private var initialCandidateResultID: UUID?
    @State private var initialBatchRecordID: UUID?
    @State private var pendingActivityRecovery: ProjectActivityRecoveryTarget?
    @State private var initialCreationRecordID: UUID?
    var reportSurfaceBusy: (Bool) -> Void = { _ in }
    @State private var choosingChecks = false
    @State private var testCatalogPresentation: TestCatalogPresentation?
    @State private var testCatalogActive = false
    @State private var readinessPresentation: RunnerReadinessPresentation?
    @State private var readinessActive = false
    private struct RunnerReadinessPresentation: Identifiable {
        let index: ProjectIndex
        var id: UUID { index.snapshot }
    }
    private struct TestCatalogPresentation: Identifiable {
        let index: ProjectIndex
        var id: UUID { index.snapshot }
    }
    @State private var checkSelection: ProjectCheck = .swift
    @State private var alert: String?
    @State private var suggestionPreview: ManualSuggestionReview?
    @State private var preparingSuggestion = false
    @State private var suggestionPreparationTask: Task<Void, Never>?
    @State private var suggestionPreparationID: UUID?
    @State private var clear = false
    @State private var filtering = false
    @State private var asking = false
    @State private var reviewingSubagents = false
    @State private var batchEditing = false
    @State private var preparedSources: PreparedSources?
    private struct PreparedSources {
        let index: ProjectIndex
        let names: Set<String>
    }
    @State private var batchRecovery = false
    @State private var creationRecovery = false
    @State private var problems: CodingDiagnosticsPresentation?
    @State private var runner = ProjectCheck.swift
    @State private var testName = ""
    @Environment(\.runWorkspaceCommand) private var navigate

    private var paletteSurfaceBusy: Bool {
        actions.waiting || actions.showingActivity || filtering || choosingChecks || testCatalogActive || testCatalogPresentation != nil || readinessActive || readinessPresentation != nil ||
        asking || reviewingSubagents || batchEditing || batchRecovery || creationRecovery || pendingActivityRecovery != nil || problems != nil || alert != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { bounds in
                // Preserve full names when they fit; use a real overflow menu
                // instead of ellipsized controls at a compact workspace width.
                let minimumWide: CGFloat = 665 + (hasRecovery ? 95 : 0) + (hasUndo ? 100 : 0)
                let wide = bounds.size.width >= minimumWide
                let veryNarrow = bounds.size.width < 350
                HStack(spacing: 5) {
                    runControl(iconOnly: veryNarrow)
                    Button { prepareSources { asking = true } } label: {
                        if veryNarrow { Image(systemName: "text.bubble") }
                        else { Label("Ask", systemImage: "text.bubble") }
                    }.help("Ask about reviewed local files").buttonStyle(ActionStyle(.quiet, compact: true))
                        .accessibilityLabel("Ask about files").disabled(!canStartModelAction)
                    if wide {
                        Button { prepareSources { reviewingSubagents = true } } label: { Label("Subagents", systemImage: "person.3") }
                            .help("Review selected project files with independent specialist roles")
                            .buttonStyle(ActionStyle(.quiet, compact: true)).disabled(!canStartModelAction)
                        Button("Edit multiple…") { prepareSources { batchEditing = true } }
                            .buttonStyle(ActionStyle(.quiet, compact: true)).disabled(!canStartModelAction)
                        if hasRecovery {
                            Menu { recoveryChoices } label: { Label("Recovery", systemImage: "clock.arrow.circlepath") }
                                .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("Project recovery receipts")
                                .disabled(!canInspectRecovery)
                        }
                        if hasUndo {
                            Button("Undo edit…", action: undoEdit).buttonStyle(ActionStyle(.quiet, compact: true))
                                .disabled(!usableIndexedScope || actions.waiting || actions.busy)
                        }
                    } else {
                        Menu {
                            Button("Subagents") { prepareSources { reviewingSubagents = true } }.disabled(!canStartModelAction)
                            Button("Edit multiple…") { prepareSources { batchEditing = true } }.disabled(!canStartModelAction)
                            recoveryChoices
                            if hasUndo { Button("Undo edit…", action: undoEdit).disabled(!usableIndexedScope || actions.waiting || actions.busy) }
                        } label: {
                            if veryNarrow { Image(systemName: "ellipsis.circle") }
                            else { Label("Tools", systemImage: "ellipsis.circle") }
                        }.menuStyle(.borderlessButton).fixedSize().accessibilityLabel("More code tools")
                    }
                    Spacer(minLength: 0)
                    Button { showProblems() } label: {
                        if wide { Label("Problems", systemImage: "exclamationmark.triangle") }
                        else { Image(systemName: "exclamationmark.triangle") }
                    }.buttonStyle(ActionStyle(.quiet, compact: true))
                        .keyboardShortcut("p", modifiers: [.command, .shift])
                        .accessibilityLabel("Problems").help("Inspect file diagnostics from the last approved check (⇧⌘P)")
                        .disabled(!canShowProblems)
                    Button { actions.showingActivity = true } label: {
                        if wide { Label("Activity", systemImage: "clock.arrow.circlepath") }
                        else { Image(systemName: "clock.arrow.circlepath") }
                    }.buttonStyle(ActionStyle(.quiet, compact: true)).accessibilityLabel("Coding activity")
                        .help("Inspect current and recent coding actions")
                }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }.frame(height: 31)
            if !actions.status.isEmpty {
                Text(verbatim: actions.status).font(.caption).foregroundStyle(Color.readableSecondary)
                    .lineLimit(2).truncationMode(.middle).help(actions.status)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityLabel("Coding status: " + actions.status)
            } else if !work.workingSet.items.isEmpty {
                Text("\(work.workingSet.items.count) prepared paths · " + (work.workingSet.staleEstimates ? "last size estimates; exact review required" : "exact review still required"))
                    .font(.caption).foregroundStyle(Color.readableSecondary).lineLimit(1)
            }
            if let issue = actions.issue { Text(issue).foregroundStyle(.orange).font(.callout) }
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .overlay(alignment: .bottom) { Divider() }
        .sheet(isPresented: Binding(get: { !testCatalogActive && testCatalogPresentation == nil && !readinessActive && readinessPresentation == nil && (actions.waiting || actions.showingActivity || filtering || choosingChecks) }, set: { value in
            if !value { filtering = false; choosingChecks = false; actions.showingActivity = false; if actions.waiting { actions.discard() } }
        }), onDismiss: {
            if let target = pendingActivityRecovery {
                pendingActivityRecovery = nil
                do {
                    try target.validate(model: model)
                    switch target.kind {
                    case .batch: initialBatchRecordID = target.recordID; batchRecovery = true
                    case .creation: initialCreationRecordID = target.recordID; creationRecovery = true
                    }
                } catch { alert = error.localizedDescription }
            }
        }) {
            VStack(alignment: .leading, spacing: 14) {
                if let pending = actions.pending {
                    approval(pending)
                } else if choosingChecks {
                    checkPickerForm
                } else if filtering {
                    filterForm
                } else if actions.showingEditor {
                    if let file = work.file, !work.reading, work.root == root, !model.resetting,
                       actions.editorMatches(file, root: root, session: model.current?.id) {
                        editor(file)
                    } else { staleWorkingCopy }
                } else {
                    activity
                }
                if let alert { Text(alert).font(.callout).foregroundStyle(.orange) }
            }
            .padding(22)
            .frame(minWidth: 520, idealWidth: wideEditReview ? 820 : wideCheckReview ? 760 : 696,
                   maxWidth: wideEditReview ? 820 : wideCheckReview ? 760 : 696,
                   minHeight: wideEditReview || wideCheckReview ? 500 : 440,
                   idealHeight: wideEditReview ? 610 : wideCheckReview ? 570 : 510,
                   maxHeight: wideEditReview ? 700 : wideCheckReview ? 650 : 510)
            .interactiveDismissDisabled(actions.waiting)
        }
        .sheet(item: $readinessPresentation, onDismiss: { readinessActive = false }) { presentation in
            ProjectRunnerReadinessSheet(model: model, work: work, index: presentation.index)
        }
        .sheet(item: $testCatalogPresentation, onDismiss: { testCatalogActive = false }) { presentation in
            ProjectTestCatalogView(model: model, work: work, index: presentation.index)
        }
        .sheet(item: $problems) { presentation in
            CodingDiagnosticsView(model: model, presentation: presentation) { target in
                guard presentation.isCurrent(model: model), let receipt = presentation.receipt,
                      let index = work.index, index.root == root, !index.sourceScopeBlocked else {
                    throw ProjectProblem("The project, source scope or check receipt changed. Open Problems again.")
                }
                let entry = try await receipt.validateReviewed(target, index: index, session: model.current?.id)
                try Task.checkCancellation()
                guard presentation.isCurrent(model: model), problems?.id == presentation.id,
                      work.index?.snapshot == index.snapshot, !work.reading else {
                    throw ProjectProblem("The exact project or diagnostic receipt changed during source validation.")
                }
                // Even after the explicit fresh check, the asynchronous
                // reader pins the same expected source version.
                problems = nil
                revealReader()
                work.select(entry, line: target.line, expectedVersion: target.version)
            }
        }
        .sheet(isPresented: $batchRecovery) {
            ProjectBatchRecoveryView(model: model, actions: actions, root: root, initialRecordID: initialBatchRecordID)
        }
        .sheet(isPresented: $creationRecovery) {
            ProjectCreationRecoveryView(model: model, actions: actions, work: work, root: root, initialRecordID: initialCreationRecordID)
        }
        .sheet(isPresented: $batchEditing) {
            if let preparedSources {
                ProjectBatchView(model: model, work: work, actions: actions, index: preparedSources.index,
                                 names: preparedSources.names)
            }
        }
        .sheet(isPresented: $reviewingSubagents, onDismiss: finishSubagentPresentation) {
            if let preparedSources {
                ProjectSubagentsView(model: model, history: model.subagentHistory, index: preparedSources.index,
                                     names: preparedSources.names, openGuided: openGuided, initialHistoryID: initialSubagentHistoryID,
                                     openTestNavigator: stageSubagentTests, openSourceLocation: stageSubagentSource,
                                     openCandidateActivity: stageSubagentActivity,
                                     initialCandidateHandoff: initialCandidateHandoff, initialCandidateResultID: initialCandidateResultID)
            }
        }
        .sheet(isPresented: $asking) {
            if let preparedSources {
                ProjectQuestionView(model: model, index: preparedSources.index, names: preparedSources.names)
            }
        }
        .onChange(of: work.index?.root) { _ in
            batchEditing = false; reviewingSubagents = false; asking = false; preparedSources = nil
            testCatalogPresentation = nil; readinessPresentation = nil; choosingChecks = false; filtering = false
            initialSubagentHistoryID = nil; initialBatchRecordID = nil; initialCandidateHandoff = nil; initialCandidateResultID = nil
            stagedSubagentNavigation = nil
        }
        .onAppear { reportSurfaceBusy(paletteSurfaceBusy) }
        .onDisappear { suggestionPreparationTask?.cancel(); reportSurfaceBusy(false) }
        .onChange(of: actions.showingEditor) { if !$0 { clearSuggestionPreview() } }
        .onChange(of: paletteSurfaceBusy) { reportSurfaceBusy($0) }
        .task(id: requestedMissionAction?.id) {
            guard let request = requestedMissionAction, claimMissionAction(request.id) else { return }
            do {
                try request.validate(model: model)
                guard !paletteSurfaceBusy, let index = work.index, index.root == root else {
                    throw ProjectProblem("Close current coding tools before opening a Mission task.")
                }
                switch request.destination {
                case .candidate(let handoff):
                    initialSubagentHistoryID = nil; initialCandidateResultID = nil
                    initialCandidateHandoff = handoff
                    preparedSources = PreparedSources(index: index, names: handoff.names)
                    reviewingSubagents = true
                case .candidateHistory(let saved, let resultID):
                    initialSubagentHistoryID = saved.entry.id.record; initialCandidateResultID = resultID
                    initialCandidateHandoff = nil
                    preparedSources = PreparedSources(index: index, names: [])
                    reviewingSubagents = true
                case .guided, .recovery: throw ProjectProblem("Open this Mission task in Guided coding history.")
                }
            } catch { reportIssue(error.localizedDescription) }
        }
        .task(id: requestedTaskBoardAction?.id) {
            guard let request = requestedTaskBoardAction, claimTaskBoardAction(request.id) else { return }
            do {
                try request.validate(model: model)
                guard !paletteSurfaceBusy, let index = work.index, index.root == root else {
                    throw ProjectProblem("Close current coding tools before inspecting this saved task.")
                }
                switch request.entry.id.kind {
                case .guided: throw ProjectProblem("Inspect the Guided record in its saved workflow recovery view.")
                case .subagents:
                    initialSubagentHistoryID = request.entry.id.record; initialCandidateHandoff = nil; initialCandidateResultID = nil
                    preparedSources = PreparedSources(index: index, names: [])
                    reviewingSubagents = true
                case .batch:
                    initialBatchRecordID = request.entry.id.record
                    batchRecovery = true
                case .creation:
                    initialCreationRecordID = request.entry.id.record
                    creationRecovery = true
                }
            } catch { reportIssue(error.localizedDescription) }
        }
        .task(id: requestedAction?.id) {
            guard let request = requestedAction, claimAction(request.id) else { return }
            do {
                try request.validate(model: model, surfaceBusy: paletteSurfaceBusy)
                switch request.action {
                case .chooseChecks:
                    checkSelection = ProjectCheck.recommended(in: root) ?? .swift
                    choosingChecks = true
                case .namedCheck: filtering = true
                case .discoverTests: openTestCatalog()
                case .runnerReadiness: openRunnerReadiness()
                case .problems: showProblems()
                case .codingActivity: actions.showingActivity = true
                case .askFiles: prepareSources { asking = true }
                case .subagents: prepareSources { reviewingSubagents = true }
                case .batchEdit: prepareSources { batchEditing = true }
                default: throw ProjectProblem("That command does not belong to Coding tools.")
                }
            } catch { reportIssue(error.localizedDescription) }
        }
        .alert("Couldn’t prepare this action", isPresented: Binding(get: { alert != nil && !actions.waiting },
                set: { if !$0 { alert = nil } })) {
            Button("OK") { alert = nil }
        } message: { Text(alert ?? "") }
    }

    private var canStartLocalAction: Bool {
        !actions.waiting && !actions.busy && !work.reading && !work.workingSetChecking && !model.resetting && !model.changingProvider
    }
    private var usableIndexedScope: Bool { work.index?.sourceScopeBlocked == false && work.index?.root == root }
    private var canStartIndexedAction: Bool { canStartLocalAction && usableIndexedScope }
    private var canStartModelAction: Bool { canStartIndexedAction && !model.isGenerating && work.canPrepareSources }

    private func prepareSources(_ show: () -> Void) {
        guard canStartModelAction, let index = work.index, index.root == root else { return }
        do {
            initialSubagentHistoryID = nil; initialCandidateHandoff = nil; initialCandidateResultID = nil
            preparedSources = PreparedSources(index: index, names: try work.actionSourceNames(in: index))
            alert = nil; show()
        } catch { alert = error.localizedDescription }
    }
    private var hasBatchRecovery: Bool {
        (actions.batchRecords + actions.batchInspectionRecords).contains(where: { $0.rootIdentity == root.identity }) || actions.batchJournalIssue != nil
    }
    private var hasCreationRecovery: Bool {
        (actions.creationRecords + actions.creationInspectionRecords).contains(where: { $0.rootIdentity == root.identity }) || actions.creationJournalIssue != nil
    }
    private var hasRecovery: Bool { hasBatchRecovery || hasCreationRecovery }
    private var canInspectRecovery: Bool { canStartLocalAction && work.index?.root == root && !model.isGenerating && !model.branchingChat }
    @ViewBuilder private var recoveryChoices: some View {
        if hasBatchRecovery {
            Button("Edit recovery…") { initialBatchRecordID = nil; batchRecovery = true }.disabled(!canInspectRecovery)
        }
        if hasCreationRecovery {
            Button("File creation receipts…") { initialCreationRecordID = nil; creationRecovery = true }.disabled(!canInspectRecovery)
        }
    }
    private var hasUndo: Bool {
        actions.lastUndo.map { $0.root == root && model.current?.id == $0.session } ?? false
    }

    @ViewBuilder private func runControl(iconOnly: Bool) -> some View {
        if actions.checking != nil {
            HStack(spacing: 4) {
                ProgressView().controlSize(.small)
                Button("Stop", action: actions.stop).buttonStyle(ActionStyle(.danger, compact: true))
                    .accessibilityLabel("Stop approved check")
            }
        } else if !usableIndexedScope {
            Label(iconOnly ? "" : "Run checks", systemImage: "play.circle")
                .foregroundStyle(Color.readableSecondary)
                .accessibilityLabel("Run checks unavailable while project indexing is paused")
                .help("Choose a supported project folder before reviewing checks.")
        } else {
            Menu {
                ForEach(ProjectCheck.allCases) { preset in
                    let process = preset.process(in: root)
                    Button(preset.display) { if let process { request(.check(process)) } }
                        .disabled(process == nil)
                }
                Divider()
                Button("Discover tests…") { openTestCatalog() }
                Button("Local check readiness…") { openRunnerReadiness() }
                Button("Choose a test by name…") { filtering = true }
            } label: {
                if iconOnly { Image(systemName: "play.circle") }
                else { Label("Run checks", systemImage: "play.circle") }
            }.menuStyle(.borderlessButton).fixedSize().accessibilityLabel("Run checks")
                .disabled(!canStartIndexedAction)
        }
    }

    private func stageSubagentTests() throws {
        guard reviewingSubagents, stagedSubagentNavigation == nil,
              preparedSources?.index.snapshot == work.index?.snapshot else {
            throw ProjectProblem("The report project or current navigation request changed. Reopen the report.")
        }
        stagedSubagentNavigation = try ProjectSubagentNavigationRequest.tests(model: model)
    }

    private func stageSubagentSource(_ target: ProjectSubagentSourceTarget) throws {
        guard reviewingSubagents, stagedSubagentNavigation == nil,
              preparedSources?.index.snapshot == work.index?.snapshot else {
            throw ProjectProblem("The report project or current navigation request changed. Reopen the report.")
        }
        stagedSubagentNavigation = try ProjectSubagentNavigationRequest.source(target, model: model)
    }

    private func stageSubagentActivity(_ target: ProjectSubagentActivityTarget) throws {
        guard reviewingSubagents, stagedSubagentNavigation == nil,
              preparedSources?.index.snapshot == work.index?.snapshot else {
            throw ProjectProblem("The report project or current navigation request changed. Reopen the report.")
        }
        stagedSubagentNavigation = try ProjectSubagentNavigationRequest.activity(target, model: model)
    }

    /// No nested presentation collision: the owner-selected action happens
    /// only once the Subagents parent sheet has actually dismissed.
    private func finishSubagentPresentation() {
        let request = stagedSubagentNavigation
        stagedSubagentNavigation = nil
        initialSubagentHistoryID = nil; initialCandidateHandoff = nil; initialCandidateResultID = nil
        preparedSources = nil
        guard let request else { return }
        do {
            try request.validate(model: model)
            guard !paletteSurfaceBusy, let index = work.index, index.root == root else {
                throw ProjectProblem("Close current coding tools before following the report location.")
            }
            switch request.action {
            case .discoverTests:
                openTestCatalog()
            case .source(let target):
                let entry = try target.validate(index: index, session: model.current?.id)
                revealReader()
                work.select(entry, line: target.line, expectedVersion: target.version)
            case .activity(let target):
                let event = try target.validate(model: model, index: index)
                actions.activityTarget = event.id
                actions.showingActivity = true
            }
        } catch { reportIssue(error.localizedDescription) }
    }

    private func openRunnerReadiness() {
        guard canStartIndexedAction, let index = work.index, index.root == root else { return }
        readinessActive = true
        readinessPresentation = RunnerReadinessPresentation(index: index)
    }

    private func openTestCatalog() {
        guard canStartIndexedAction, let index = work.index, index.root == root else { return }
        testCatalogActive = true
        testCatalogPresentation = TestCatalogPresentation(index: index)
    }

    private func undoEdit() {
        guard usableIndexedScope, let undo = actions.lastUndo, undo.root == root, model.current?.id == undo.session,
              !actions.waiting, !actions.busy else { return }
        do { request(.edit(try ProjectEdit(file: undo.file, exactReplacement: undo.original)), reversingBatchID: undo.recordID) }
        catch { alert = error.localizedDescription }
    }

    private var canShowProblems: Bool {
        !actions.busy && !actions.waiting && !work.reading && work.index?.root == root
            && actions.outputRoot == root && actions.outputSession == model.current?.id && !actions.output.isEmpty
    }

    private func showProblems() {
        guard canShowProblems else { return }
        guard let presentation = CodingDiagnosticsPresentation(model: model, root: root) else {
            alert = "The check output changed. Open Problems again."
            return
        }
        problems = presentation
    }

    private var checkPickerForm: some View {
        let process = usableIndexedScope ? checkSelection.process(in: root) : nil
        return VStack(alignment: .leading, spacing: 9) {
            SheetHeading(icon: "play.circle", title: "Choose a project check", detail: root.url.lastPathComponent)
            Text("Choose a supported preset. You’ll review its exact command before any project code runs.")
                .font(.callout).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(spacing: 3) {
                    ForEach(ProjectCheck.allCases) { preset in
                        let available = usableIndexedScope ? preset.process(in: root) : nil
                        Button { checkSelection = preset } label: {
                            HStack {
                                Image(systemName: checkSelection == preset ? "largecircle.fill.circle" : "circle")
                                    .foregroundStyle(checkSelection == preset ? Color.warmAccent : Color.readableSecondary)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(preset.display).font(.callout.weight(.medium))
                                    Text(verbatim: available?.commandLine ?? preset.prerequisiteHint)
                                        .font(.caption).foregroundStyle(Color.readableSecondary).lineLimit(2)
                                }
                                Spacer()
                                if available == nil { Image(systemName: "info.circle").foregroundStyle(Color.readableSecondary) }
                            }.padding(7).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                                .background(Color.primary.opacity(checkSelection == preset ? 0.07 : 0), in: RoundedRectangle(cornerRadius: 7))
                        }.buttonStyle(.plain).accessibilityAddTraits(checkSelection == preset ? .isSelected : [])
                    }
                }
            }
            Divider()
            HStack {
                Button("Cancel") { choosingChecks = false }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet))
                Spacer()
                Button("Review check") {
                    guard canStartIndexedAction, let process else { return }
                    request(.check(process))
                    if actions.waiting { choosingChecks = false }
                }.buttonStyle(ActionStyle(.primary)).disabled(process == nil || !canStartIndexedAction)
            }
        }
    }

    @ViewBuilder private var filterForm: some View {
        let command = usableIndexedScope ? runner.process(in: root, filter: testName) : nil
        SheetHeading(icon: "testtube.2", title: "Choose a test", detail: root.url.lastPathComponent)
        VStack(alignment: .leading, spacing: 6) {
            Text("Test runner").font(.callout.weight(.medium))
            CompactWorkspaceTabs(label: "Test runner", options: ProjectCheck.allCases.filter(\.supportsFilter),
                                 selection: $runner, title: { $0.rawValue }, enabled: { usableIndexedScope && $0.process(in: root) != nil })
            if !usableIndexedScope || !ProjectCheck.allCases.contains(where: { $0.supportsFilter && $0.process(in: root) != nil }) {
                Text("No supported named-test runner was found in this project.").font(.caption).foregroundStyle(Color.readableSecondary)
            }
        }.onAppear {
            if usableIndexedScope, let preferred = ProjectCheck.recommended(in: root, named: true) { runner = preferred }
        }
        if !usableIndexedScope || runner.process(in: root) == nil {
            Label(runner.prerequisiteHint, systemImage: "info.circle").font(.caption)
                .foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
        }
        TextField("Part of a test or suite name", text: $testName).workspaceField()
        Text("Use up to 128 letters (A–Z), digits or underscores. All matching tests may run. Check the test count in the output.")
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        if let command {
            Text(verbatim: command.commandLine).font(.system(.body, design: .monospaced))
                .textSelection(.enabled).padding(14).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 12))
        }
        Spacer()
        HStack {
            Button("Cancel") { filtering = false }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet))
            Spacer()
            Button("Review check") {
                guard canStartIndexedAction, let command else { return }
                request(.check(command))
                filtering = false
            }.buttonStyle(ActionStyle(.primary)).disabled(command == nil || !canStartIndexedAction)
        }
    }

    private func request(_ action: ProjectActions.Action, reversingBatchID: UUID? = nil) {
        do {
            guard usableIndexedScope else { throw ProjectProblem("Project indexing is paused. Choose a supported folder before preparing an action.") }
            alert = nil
            try actions.request(action, root: root, session: model.current?.id, reversingBatchID: reversingBatchID)
        } catch { alert = error.localizedDescription }
    }

    @ViewBuilder private func approval(_ item: ProjectActions.Request) -> some View {
        if case .check(let process) = item.action {
            CodingPendingCheckPanel(process: process, rootPath: item.root.url.path, expires: item.expires,
                scopeBlocked: !usableIndexedScope, reading: work.reading, validating: actions.validatingApproval,
                decline: { actions.discard() }, approve: {
                    let id = item.id
                    Task { _ = await actions.approve(id, model: model) }
                })
        } else {
        let isEdit = if case .edit = item.action { true } else { false }
        SheetHeading(icon: isEdit ? "doc.badge.gearshape" : "play.circle",
                     title: isEdit ? "Review this edit" : "Run a project check?",
                     detail: "One use · Expires \(item.expires.formatted(date: .omitted, time: .standard))")
        Text(verbatim: item.root.url.path).font(.callout).foregroundStyle(.secondary).lineLimit(2)
            .truncationMode(.middle).textSelection(.enabled).help(item.root.url.path)
        switch item.action {
        case .edit(let edit):
            DiffViewer(files: edit.patch.files)
                .clipShape(RoundedRectangle(cornerRadius: 10))
            Text("Replaces \(item.name) · \(edit.file.byteCount) → \(edit.replacement.utf8.count) bytes")
                .lineLimit(1).truncationMode(.middle).font(.caption).help(item.name)
            Text(item.reversingBatchID == nil
                 ? "Exact original and replacement text stay in private local edit recovery (up to eight retained transactions)."
                 : "This exact reverse edit records a new local transaction and links the selected original recovery.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        case .check:
            EmptyView() // handled by the dedicated panel above
        }
        if !usableIndexedScope {
            Label("Project indexing is paused. Decline this review and choose a supported project folder.", systemImage: "exclamationmark.triangle")
                .font(.caption).foregroundStyle(Color.warmAccent)
        } else if work.reading {
            Label("Wait for the current project refresh before approving.", systemImage: "clock")
                .font(.caption).foregroundStyle(Color.readableSecondary)
        }
        Divider()
        HStack(spacing: 8) {
            Button(actions.validatingApproval ? "Cancel approval" : "Decline") { actions.discard() }
                .keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet))
            if isEdit { MacEditSharing(host: model.macHost, item: item).disabled(actions.validatingApproval || work.reading || work.index?.sourceScopeBlocked != false) }
            Spacer()
            if actions.validatingApproval {
                ProgressView().controlSize(.small)
                Text("Rechecking source eligibility…").font(.caption).foregroundStyle(Color.readableSecondary).lineLimit(1).truncationMode(.tail)
                    .accessibilityLabel("Approval not started: rechecking source eligibility")
            }
            Button(isEdit ? (item.reversingBatchID == nil ? "Apply this edit" : "Apply reviewed undo") : "Run once") {
                let id = item.id
                Task { _ = await actions.approve(id, model: model) }
            }
            .buttonStyle(ActionStyle(.primary)).disabled(actions.validatingApproval || work.reading || work.index?.sourceScopeBlocked != false)
        }
        }
    }

    private var staleWorkingCopy: some View {
        CodingStaleWorkingCopyView(path: actions.editorLease?.file.id, reason: actions.editorStaleReason,
                                   cancel: { alert = nil; model.stopWorkspaceTask(for: .code); actions.discard() },
                                   copy: copyWorkingCopy)
    }

    private func copyWorkingCopy() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        if !pasteboard.setString(actions.editorText, forType: .string) { alert = "Couldn’t copy the working text." }
    }

    private var wideCheckReview: Bool {
        if let pending = actions.pending, case .check = pending.action { return true }
        return false
    }

    private var wideEditReview: Bool {
        if actions.showingEditor { return true }
        if let pending = actions.pending, case .edit = pending.action { return true }
        return false
    }

    @ViewBuilder private func editor(_ file: ProjectFile) -> some View {
        if let review = suggestionPreview {
            manualSuggestion(review)
        } else {
        SheetHeading(icon: "pencil.line", title: "Edit a working copy", detail: file.id)
        CodingWorkingCopyEditor(text: $actions.editorText, original: file, enabled: !actions.editing && !preparingSuggestion)
            .id(actions.editorLease?.id)
        if let issue = actions.issue { Text(issue).font(.callout).foregroundStyle(.orange) }
        HStack {
            TextField("Ask for an edit to the original file", text: $actions.instruction, axis: .vertical)
                .lineLimit(1...4).workspaceField().disabled(actions.editing || preparingSuggestion)
            if preparingSuggestion {
                ProgressView().controlSize(.small)
                Button("Stop review") { suggestionPreparationTask?.cancel() }.buttonStyle(ActionStyle(.quiet, compact: true))
            } else if actions.editing {
                Button("Stop") { model.stopWorkspaceTask(for: .code) }.buttonStyle(ActionStyle(.secondary))
            } else {
                Button("Review suggestion…") { prepareSuggestion(file) }
                    .buttonStyle(ActionStyle()).disabled(!model.canUseEndpoint || actions.instruction.isEmpty ||
                                                        !actions.editorText.utf8.elementsEqual(file.text.utf8))
            }
        }
        Text("Review the exact file, instructions and model route before one suggestion. Applying its diff is a separate approval.")
            .font(.caption).foregroundStyle(.secondary).lineLimit(2)
        HStack {
            Button("Cancel") { alert = nil; clearSuggestionPreview(); model.stopWorkspaceTask(for: .code); actions.discard() }
                .keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet))
            Button("Copy working copy", action: copyWorkingCopy).buttonStyle(ActionStyle(.quiet)).disabled(actions.editing)
            Spacer()
            Button("Preview changes") {
                do { request(.edit(try ProjectEdit(file: file, replacement: actions.editorText))) }
                catch { alert = error.localizedDescription }
            }.buttonStyle(ActionStyle(.primary)).keyboardShortcut("s", modifiers: .command)
                .help("Preview the exact diff (⌘S). Does not write the file.")
                .disabled(actions.editing || preparingSuggestion || actions.editorText.utf8.elementsEqual(file.text.utf8))
        }
        }
    }

    private func clearSuggestionPreview() {
        suggestionPreparationID = nil
        suggestionPreparationTask?.cancel(); suggestionPreparationTask = nil
        preparingSuggestion = false; suggestionPreview = nil
    }

    private func prepareSuggestion(_ file: ProjectFile) {
        guard !preparingSuggestion, suggestionPreview == nil else { return }
        let token = UUID(); suggestionPreparationID = token
        alert = nil; preparingSuggestion = true
        suggestionPreparationTask = Task { @MainActor in
            defer {
                if suggestionPreparationID == token {
                    suggestionPreparationID = nil; preparingSuggestion = false; suggestionPreparationTask = nil
                }
            }
            do {
                let value = try await actions.prepareSuggestion(file, model: model)
                try Task.checkCancellation()
                guard suggestionPreparationID == token, value.current(actions: actions, model: model) else { throw ProjectProblem("The working copy or model route changed.") }
                suggestionPreview = value
            } catch {
                if !Task.isCancelled, suggestionPreparationID == token { alert = error.localizedDescription }
            }
        }
    }

    @ViewBuilder private func manualSuggestion(_ review: ManualSuggestionReview) -> some View {
        let current = review.current(actions: actions, model: model) && !review.attempted
        SheetHeading(icon: "doc.text.magnifyingglass", title: "Review the model suggestion request", detail: review.lease.file.id)
        ManualSuggestionPayloadPane(review: review)
        if !current {
            Label("The working copy, instructions, project or model route changed. Return and review again.", systemImage: "exclamationmark.triangle")
                .font(.caption).foregroundStyle(Color.warmAccent).fixedSize(horizontal: false, vertical: true)
        }
        HStack {
            Button("Back to working copy") { clearSuggestionPreview() }
                .keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet))
            Spacer()
            Button("Send reviewed suggestion once") {
                guard current else { return }
                clearSuggestionPreview()
                actions.suggest(review, model: model)
            }.buttonStyle(ActionStyle(.primary)).disabled(!current || !model.canUseEndpoint)
                .accessibilityIdentifier("coding-manual-suggestion-send")
        }
    }

    @ViewBuilder private var activity: some View {
        HStack {
            SheetHeading(icon: "clock.arrow.circlepath", title: "Project activity",
                         detail: "Action summaries and linked recovery IDs are saved. Command output stays in memory." )
            Spacer()
            if actions.checking != nil { Button("Stop", action: actions.stop).buttonStyle(ActionStyle(.danger)) }
        }
        if let issue = actions.issue { Text(issue).font(.callout).foregroundStyle(.orange) }
        if !actions.status.isEmpty { Text(actions.status).font(.headline).textSelection(.enabled) }
        if !actions.output.isEmpty {
            ScrollView([.horizontal, .vertical]) {
                Text(verbatim: actions.output).textSelection(.enabled).font(.system(.callout, design: .monospaced)).padding(10)
            }
            .frame(maxWidth: .infinity, maxHeight: 160, alignment: .topLeading)
            .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 11))
        }
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 9) {
                    if actions.events.isEmpty { Text("No project actions yet").foregroundStyle(.secondary) }
                    ForEach(actions.events) { event in
                        HStack {
                            Text(event.time.formatted(date: .abbreviated, time: .standard)).foregroundStyle(Color.readableSecondary)
                            Text(event.label).fontWeight(.medium)
                            Text(verbatim: event.detail).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            if let kind = ProjectActivityRecoveryTarget.linkedKind(event: event, model: model, root: root) {
                                Button(kind == .creation ? "Creation receipt…" : "Edit recovery…") {
                                    do {
                                        pendingActivityRecovery = try ProjectActivityRecoveryTarget(event: event, model: model, root: root)
                                        actions.showingActivity = false; actions.activityTarget = nil
                                    } catch { alert = error.localizedDescription }
                                }.buttonStyle(ActionStyle(.quiet, compact: true))
                                    .disabled(!canInspectRecovery)
                                    .accessibilityLabel(kind == .creation ? "Inspect exact linked creation receipt" : "Inspect exact linked edit recovery")
                            }
                        }.font(.callout).padding(5)
                            .background(Color.primary.opacity(actions.activityTarget == event.id ? 0.10 : 0),
                                        in: RoundedRectangle(cornerRadius: 6)).id(event.id)
                    }
                }
            }.onAppear {
                if let id = actions.activityTarget { proxy.scrollTo(id, anchor: .center) }
            }.onChange(of: actions.activityTarget) { id in
                if let id { proxy.scrollTo(id, anchor: .center) }
            }
        }
        HStack {
            Button("Clear history…") { clear = true }.disabled(actions.busy).buttonStyle(ActionStyle(.quiet))
                .confirmationDialog("Clear local action summaries?", isPresented: $clear) {
                    Button("Clear history", role: .destructive) { do { try actions.clearHistory() } catch { alert = error.localizedDescription } }
                }
            Spacer()
            if !actions.output.isEmpty, actions.checking == nil {
                Button("Quote in chat") {
                    model.appendToChat(ComposerReference.quoted(name: actions.status, content: actions.output))
                    actions.showingActivity = false
                    navigate(.chat)
                }.disabled(model.isStreaming || actions.output.utf8.count > 65536).buttonStyle(ActionStyle())
            }
            Button("Done") { actions.showingActivity = false; actions.activityTarget = nil }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.primary))
        }
    }
}
