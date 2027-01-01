import SwiftUI
import ChipmunkCore

/// A separate owner-reviewed local process workflow. It cannot apply a
/// candidate to the real project or infer permissions from prior diff review.
struct ProjectSubagentQualificationView: View {
    let context: ProjectSubagentCandidateContext
    let candidateID: UUID
    @ObservedObject var model: ChatViewModel
    @ObservedObject var history: ProjectSubagentHistory
    let session: String?
    @StateObject private var coordinator = ProjectSubagentQualificationCoordinator()
    @Environment(\.dismiss) private var dismiss
    @State private var names: Set<String> = []
    @State private var query = ""
    @State private var fixture: ProjectSubagentQualificationFixture?
    @State private var selectedFile = ""
    @State private var selectedTestID: ProjectTestCatalog.Candidate.Identity? = nil
    @State private var commandPreview: String?
    @State private var commandIssue: String?
    @State private var expandedOriginals: Set<String> = []
    @State private var shownOriginals: Set<String> = []
    @State private var reviewedFiles: Set<String> = []
    @State private var reviewedDiffs: Set<String> = []
    @State private var approved = false
    @State private var execution: ProjectSubagentQualificationExecution?
    @State private var availableRestricted: ProjectSubagentQualificationExecution?
    @State private var statusIssue: String?
    @State private var checkingStatus = false
    @State private var suite = ""
    @State private var previewToken: UUID?
    @State private var preparation: Task<Void, Never>?
    @State private var preparing = false
    private var client: IsolatedPythonClient { model.isolatedPython }
    @State private var issue: String?
    @State private var started = false

    /// A previously assembled exact fixture can be displayed for review
    /// without transferring any source/diff/execution approval. Production
    /// candidate entry normally starts with path selection; static native
    /// layout fixtures can exercise the same unapproved source-review pane.
    init(context: ProjectSubagentCandidateContext, candidateID: UUID, model: ChatViewModel,
         history: ProjectSubagentHistory, session: String?, initialFixture: ProjectSubagentQualificationFixture? = nil) {
        self.context = context; self.candidateID = candidateID; self.model = model; self.history = history; self.session = session
        let initial = initialFixture.flatMap { value -> ProjectSubagentQualificationFixture? in
            guard value.root == context.root, value.indexID == context.indexID, value.scope == context.scope,
                  value.session == session, value.origin.resultID == candidateID else { return nil }
            return value
        }
        _fixture = State(initialValue: initial)
        _names = State(initialValue: initial?.names ?? Set(context.files.map(\.id)))
        _selectedFile = State(initialValue: initial?.sources.first?.id ?? "")
    }

    private var mandatory: Set<String> { Set(context.files.map(\.id)) }
    private var scope: ProjectSubagentScope? { model.endpoint.map { ProjectSubagentScope(root: context.root, endpoint: $0) } }
    private var current: Bool {
        model.current?.id == session && model.coding.index?.snapshot == context.indexID && model.coding.root == context.root &&
            scope == context.scope && !model.resetting && !model.isGenerating && !model.projectActions.busy && !model.projectActions.waiting
    }
    private var selectedTest: ProjectTestCatalog.Candidate? { fixture?.tests.first(where: { $0.identityKey == selectedTestID }) }
    private var selectedSource: ProjectFile? { fixture?.sources.first(where: { CodingExactPath.same($0.id, selectedFile) }) }
    private var ready: Bool {
        guard let fixture else { return false }
        return current && history.issue == nil && history.qualifications.count < ProjectSubagentHistory.qualificationCapacity &&
            selectedTest != nil && execution != nil && (execution?.isIsolated != true || !client.isBusy) &&
            commandPreview != nil && previewToken != nil && Set(reviewedFiles.map(CodingExactPath.key)) == Set(fixture.names.map(CodingExactPath.key)) &&
            Set(reviewedDiffs.map(CodingExactPath.key)) == Set(fixture.changedPaths.map(CodingExactPath.key)) && approved && !preparing
    }

    private var canPrepareFixture: Bool {
        !preparing && current && Set(mandatory.map(CodingExactPath.key)).isSubset(of: Set(names.map(CodingExactPath.key))) &&
            names.count <= ProjectSubagentQualificationFixture.maxFiles &&
            !mandatory.contains(where: { !ProjectSubagentQualificationFixture.supportsFixturePath($0) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SheetHeading(icon: "testtube.2", title: "Qualify candidate in private fixtures",
                         detail: "One untouched Python unittest · separate baseline and candidate · never applies to the project")
            if started {
                outcome
            } else if let fixture {
                review(fixture)
                footerReview
            } else {
                selection
                HStack {
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet))
                    Spacer()
                    Button("Review selected source snapshots") { prepareFixture() }.buttonStyle(ActionStyle(.primary))
                        .disabled(!canPrepareFixture)
                }
            }
            if preparing { HStack { ProgressView().controlSize(.small); Text("Checking exact current eligibility and reviewed scope…").font(.caption) } }
            if let issue = coordinator.issue ?? issue { Text(issue).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
        }.padding(22).frame(width: 920, height: 710)
            .onAppear { if fixture == nil { names = mandatory } }
            .task { await refreshRestrictedStatus() }
            .onDisappear {
                preparation?.cancel()
                if coordinator.running { coordinator.stop() }
            }
            .interactiveDismissDisabled(coordinator.running)
    }

    private var selection: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Choose the exact small fixture, including an independent unchanged Python unittest and only the source/data files needed for it. These source snapshots are reviewed first; private execution copies are created only after explicit approval. No whole repository, dependencies, hidden files or previous model responses are copied automatically.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text("Restricted local execution is preferred when available. A separate trusted system runner is available only after your explicit selection and review. Neither mode applies changes to your project.").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField("Filter eligible current files", text: $query).workspaceField()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(eligibleFixtureEntries, id: \.codingPathKey) { entry in
                        fixturePathRow(entry)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: .infinity)
            Text("\(names.count) / \(ProjectSubagentQualificationFixture.maxFiles) selected files · 64 KB per file · 512 KB total")
                .font(.caption).foregroundStyle(.secondary)
            if mandatory.contains(where: { !ProjectSubagentQualificationFixture.supportsFixturePath($0) }) {
                Text("An original candidate reference is outside this initial Python/text-only adapter.").font(.caption).foregroundStyle(.orange)
            }
        }
    }

    private var eligibleFixtureEntries: [ProjectEntry] {
        guard let index = model.coding.index else { return [] }
        return CodingWorkingSet.visibleChoices(index: index, selected: names, query: query)
            .filter { ProjectSubagentQualificationFixture.supportsFixturePath($0.id) }
    }

    private func fixturePathRow(_ entry: ProjectEntry) -> some View {
        let path = entry.id
        let required = CodingExactPath.contains(mandatory, path)
        let selected = CodingExactPath.contains(names, path)
        let collidingAlias = names.contains(path) && !selected
        let locked = required || collidingAlias || (!selected && names.count >= ProjectSubagentQualificationFixture.maxFiles)
        let selection = Binding<Bool>(get: { CodingExactPath.contains(names, path) }, set: { flag in
            if flag {
                if !collidingAlias && names.count < ProjectSubagentQualificationFixture.maxFiles { names.insert(path) }
            } else if !required && CodingExactPath.contains(names, path) { names.remove(path) }
        })
        return Toggle(isOn: selection) {
            HStack {
                Text(verbatim: path).lineLimit(1).truncationMode(.middle).help(path)
                if required {
                    Text("Original candidate reference").font(.caption2).foregroundStyle(.secondary)
                } else if collidingAlias {
                    Text("Different raw spelling selected").font(.caption2).foregroundStyle(.orange)
                }
            }
        }.disabled(locked)
    }

    private func review(_ fixture: ProjectSubagentQualificationFixture) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Review the exact source contents and each proposed replacement. Select an unchanged, named unittest declaration from this fixture. These private copies are not the whole project.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            sourceReviewPanel(fixture)
            namedTestPicker(fixture.tests)
            if fixture.tests.isEmpty {
                Text("No independent unchanged unittest declaration was discovered in the selected files. Add a test file or choose a different supported coding workflow.")
                    .font(.caption).foregroundStyle(.orange)
            }
            executionControls
            reviewedExecutionApproval(fixture)
        }.onChange(of: selectedTestID) { _ in
            invalidatePreview()
            if let selectedTest, let file = fixture.sources.first(where: { $0.id == selectedTest.path }) {
                suite = IsolatedPythonSuiteSuggestion.suggest(source: file, candidate: selectedTest) ?? ""
            } else { suite = "" }
        }
        .onChange(of: execution) { _ in invalidatePreview() }
        .onChange(of: suite) { _ in invalidatePreview() }
        .onChange(of: reviewedFiles) { _ in approved = false }
        .onChange(of: reviewedDiffs) { _ in approved = false }
    }

    private func sourceReviewPanel(_ fixture: ProjectSubagentQualificationFixture) -> some View {
        HStack(alignment: .top, spacing: 12) {
            reviewedSourceList(fixture)
            Divider()
            reviewedSourceDetail(fixture)
        }.frame(maxHeight: .infinity)
    }

    private func reviewedSourceList(_ fixture: ProjectSubagentQualificationFixture) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 5) {
                ForEach(fixture.sources, id: \.id) { file in
                    reviewedSourceRow(file, changed: fixture.changedPaths.contains(file.id))
                }
            }
        }.frame(width: 240)
    }

    private func reviewedSourceRow(_ file: ProjectFile, changed: Bool) -> some View {
        let path = file.id
        let selected = selectedFile == path
        let sourceReviewed = reviewedFiles.contains(path)
        let diffReviewed = reviewedDiffs.contains(path)
        let background = selected ? Color.accentColor.opacity(0.15) : Color.primary.opacity(0.04)
        return Button { selectedFile = path } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: path).lineLimit(2).font(.callout.weight(.medium)).help(path)
                reviewStatusLabel(sourceReviewed, yes: "Source reviewed", no: "Source not reviewed")
                if changed { reviewStatusLabel(diffReviewed, yes: "Diff reviewed", no: "Diff not reviewed") }
            }.padding(8).frame(maxWidth: .infinity, alignment: .leading)
                .background(background, in: RoundedRectangle(cornerRadius: 8))
        }.buttonStyle(.plain)
    }

    private func reviewStatusLabel(_ reviewed: Bool, yes: String, no: String) -> some View {
        let title = reviewed ? yes : no
        let icon = reviewed ? "checkmark.circle" : "circle"
        return Label(title, systemImage: icon).font(.caption2).foregroundStyle(.secondary)
    }

    @ViewBuilder
    private func reviewedSourceDetail(_ fixture: ProjectSubagentQualificationFixture) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            if let file = selectedSource { reviewedFileDetail(file, fixture: fixture) }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func reviewedFileDetail(_ file: ProjectFile, fixture: ProjectSubagentQualificationFixture) -> some View {
        let path = file.id
        let reviewLocked = fixture.changedPaths.contains(path) && !shownOriginals.contains(path)
        return VStack(alignment: .leading, spacing: 7) {
            Text(verbatim: path).font(.headline)
            if let edit = fixture.diffs[path] {
                reviewedChangedSource(file, edit: edit, candidateID: fixture.origin.resultID)
            } else {
                reviewedUnchangedSource(file)
            }
            Toggle("I reviewed this exact original fixture source", isOn: checked(path, set: $reviewedFiles))
                .disabled(reviewLocked)
        }
    }

    private func reviewedChangedSource(_ file: ProjectFile, edit: ProjectEdit, candidateID: UUID) -> some View {
        let path = file.id
        let identity = candidateID.uuidString + path
        return VStack(alignment: .leading, spacing: 5) {
            originalSourceDisclosure(file)
            DiffViewer(files: edit.patch.files).id(identity)
            Toggle("I reviewed this exact candidate diff", isOn: checked(path, set: $reviewedDiffs))
        }
    }

    private func originalSourceDisclosure(_ file: ProjectFile) -> some View {
        let path = file.id
        let heading = "Original exact source (" + String(file.byteCount) + " bytes)"
        let expanded = Binding<Bool>(get: { expandedOriginals.contains(path) }, set: { shown in
            if shown { expandedOriginals.insert(path); shownOriginals.insert(path) }
            else { expandedOriginals.remove(path) }
        })
        return DisclosureGroup(heading, isExpanded: expanded) {
            ScrollView {
                Text(verbatim: file.text).font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: 135)
        }
    }

    private func reviewedUnchangedSource(_ file: ProjectFile) -> some View {
        ScrollView {
            Text(verbatim: file.text).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading).padding(8)
        }.frame(maxHeight: .infinity)
    }

    @ViewBuilder
    private func reviewedExecutionApproval(_ fixture: ProjectSubagentQualificationFixture) -> some View {
        if let commandPreview {
            Text(verbatim: commandPreview).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
        }
        if let commandIssue { Text(commandIssue).font(.caption).foregroundStyle(.orange) }
        if let execution {
            executionApprovalToggle(execution, fixture: fixture)
        }
    }

    private func executionApprovalToggle(_ execution: ProjectSubagentQualificationExecution,
                                         fixture: ProjectSubagentQualificationFixture) -> some View {
        let tint = execution.isIsolated ? Color.secondary : Color.orange
        let locked = commandPreview == nil || preparing || reviewedFiles != fixture.names || reviewedDiffs != fixture.changedPaths
        return VStack(alignment: .leading, spacing: 5) {
            Text(execution.warning).font(.caption).foregroundStyle(tint).fixedSize(horizontal: false, vertical: true)
            Toggle(execution.approvalLabel, isOn: $approved).font(.callout).disabled(locked)
        }
    }

    private func namedTestPicker(_ tests: [ProjectTestCatalog.Candidate]) -> some View {
        Picker("Untouched named unittest", selection: $selectedTestID) {
            Text("Choose a test declaration").tag(nil as ProjectTestCatalog.Candidate.Identity?)
            ForEach(tests, id: \.identityKey) { test in
                namedTestRow(test)
            }
        }
    }

    private func namedTestRow(_ test: ProjectTestCatalog.Candidate) -> some View {
        let lineNumber = String(test.line)
        let location = test.path + ":" + lineNumber
        let label = location + " · " + test.name
        return Text(verbatim: label).tag(Optional(test.identityKey))
    }

    private var footerReview: some View {
        HStack {
            Button("Back to paths") { preparation?.cancel(); fixture = nil; reviewedFiles = []; reviewedDiffs = []; invalidatePreview(); issue = nil; expandedOriginals = []; shownOriginals = []; suite = "" }
                .buttonStyle(ActionStyle(.quiet))
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet))
            Spacer()
            Text("\(reviewedFiles.count)/\(fixture?.sources.count ?? 0) sources · \(reviewedDiffs.count)/\(fixture?.changedPaths.count ?? 0) diffs reviewed")
                .font(.caption).foregroundStyle(.secondary)
            Button("Run baseline + candidate (up to 2 checks)") { launch() }.buttonStyle(ActionStyle(.primary)).disabled(!ready)
        }
    }

    private var outcome: some View {
        VStack(alignment: .leading, spacing: 9) {
            if coordinator.running {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(coordinator.currentKind.map { "Running " + $0.rawValue + " fixture…" } ?? "Preparing exact private fixture…")
                }.font(.callout)
                if !coordinator.progress.isEmpty {
                    ScrollView { Text(verbatim: coordinator.progress).font(.system(.caption, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                        .frame(minHeight: 80, maxHeight: 170)
                }
            }
            ScrollView {
                if let receipt = coordinator.receipt {
                    ProjectSubagentQualificationSummary(receipt: receipt)
                } else { Text("No durable qualification receipt was recorded.").font(.callout).foregroundStyle(.secondary) }
            }.frame(maxHeight: .infinity)
            HStack {
                if coordinator.running {
                    Button("Stop qualification") { coordinator.stop() }.buttonStyle(ActionStyle(.danger))
                } else {
                    if let receipt = coordinator.receipt, !receipt.phase.active {
                        Button("Save result in Artifacts") {
                            if model.artifacts.create(title: "Private fixture qualification", body: receipt.report, label: "Qualification") == nil { issue = "Could not save the result in Artifacts." }
                        }.buttonStyle(ActionStyle(.quiet))
                    }
                    Spacer()
                    Button("Done") { dismiss() }.buttonStyle(ActionStyle(.primary))
                }
            }
        }
    }

    private func checked(_ path: String, set: Binding<Set<String>>) -> Binding<Bool> {
        Binding(get: { CodingExactPath.contains(set.wrappedValue, path) }, set: { enabled in
            if enabled { set.wrappedValue.insert(path) } else if CodingExactPath.contains(set.wrappedValue, path) { set.wrappedValue.remove(path) }
        })
    }
    private var executionControls: some View {
        VStack(alignment: .leading, spacing: 5) {
            Picker("Execution mode", selection: $execution) {
                Text("Choose a reviewed execution mode").tag(nil as ProjectSubagentQualificationExecution?)
                if let availableRestricted {
                    Text(availableRestricted.label + " (recommended)").tag(Optional(availableRestricted))
                }
                Text("Trusted local system Python (normal Mac permissions)").tag(Optional(.trustedLocal as ProjectSubagentQualificationExecution))
            }
            if availableRestricted == nil {
                HStack {
                    Text(statusIssue ?? "Checking availability of the bundled restricted worker…").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Check availability") { Task { await refreshRestrictedStatus() } }.buttonStyle(ActionStyle(.quiet)).disabled(checkingStatus)
                }
            }
            if execution?.isIsolated == true {
                TextField("Exact unittest class", text: $suite).workspaceField()
                Text("Confirm the direct class name for the selected method. A suggestion is not validation; unusual declarations may be refused by the worker.").font(.caption).foregroundStyle(.secondary)
            }
            Button("Review named execution") { prepareCommand() }.buttonStyle(ActionStyle(.quiet))
                .disabled(preparing || execution == nil || selectedTest == nil || (execution?.isIsolated == true && !IsolatedPythonLimits.validIdentifier(suite)))
        }
    }

    private func refreshRestrictedStatus() async {
        guard !checkingStatus else { return }
        checkingStatus = true
        defer { checkingStatus = false }
        do {
            let next = ProjectSubagentQualificationExecution(status: try await client.status())
            guard !Task.isCancelled else { return }
            availableRestricted = next
            statusIssue = next == nil ? "The bundled restricted worker is unavailable. No trusted fallback was selected." : nil
            if execution?.isIsolated == true && execution != next { execution = nil }
        } catch {
            guard !Task.isCancelled else { return }
            availableRestricted = nil
            if execution?.isIsolated == true { execution = nil }
            statusIssue = "Restricted worker unavailable. No trusted fallback was selected. " + error.localizedDescription
        }
    }

    private func invalidatePreview() {
        approved = false; commandPreview = nil; commandIssue = nil; previewToken = nil
        preparation?.cancel()
    }

    private func prepareFixture() {
        guard !preparing else { return }
        guard current, let index = model.coding.index, let scope else {
            issue = "Reopen the original reviewed candidate context."; return
        }
        let reviewedNames = names
        preparing = true; issue = nil
        preparation = Task {
            defer { preparing = false; preparation = nil }
            do {
                let made = try await ProjectSubagentQualificationFixture(context: context, candidateID: candidateID, selected: reviewedNames,
                    index: index, scope: scope, session: session, stillCurrent: { current && names == reviewedNames })
                try Task.checkCancellation()
                guard current, names == reviewedNames else { throw ProjectProblem("The exact selected paths changed.") }
                fixture = made; selectedFile = made.sources.first?.id ?? ""; selectedTestID = nil
                reviewedFiles = []; reviewedDiffs = []; approved = false; commandPreview = nil; commandIssue = nil; previewToken = nil
                expandedOriginals = []; shownOriginals = []; suite = ""
            } catch is CancellationError {} catch { issue = error.localizedDescription }
        }
    }
    private func prepareCommand() {
        guard !preparing else { return }
        invalidatePreview()
        guard let fixture, let test = selectedTest, let execution, let index = model.coding.index else { return }
        let exactSuite = suite
        preparing = true
        preparation = Task {
            defer { preparing = false; preparation = nil }
            do {
                if execution.isIsolated {
                    guard !client.isBusy else { throw ProjectProblem("Another restricted Python check is active. Wait for it to finish; no fallback ran.") }
                    guard execution.matches(try await client.status()) else { throw ProjectProblem("The reviewed restricted runtime is no longer available. No fallback ran.") }
                }
                let checked = try await fixture.previewCommand(test: test, suite: execution.isIsolated ? exactSuite : nil,
                    execution: execution, index: index, stillCurrent: { current && self.selectedTest == test && self.execution == execution && suite == exactSuite && self.fixture?.origin == fixture.origin })
                try Task.checkCancellation()
                guard current, self.selectedTest == test, self.execution == execution, suite == exactSuite, self.fixture?.origin == fixture.origin else {
                    throw ProjectProblem("The selected execution changed.")
                }
                commandPreview = checked.display; previewToken = UUID()
            } catch is CancellationError {} catch { commandIssue = error.localizedDescription }
        }
    }
    private func launch() {
        guard ready, let fixture, let test = selectedTest, let execution, let index = model.coding.index, let scope, let reviewedToken = previewToken,
              let reviewedCommand = commandPreview else {
            issue = "Review every exact source, candidate diff, untouched test and execution mode before running."; return
        }
        let exactSuite = suite, files = reviewedFiles, diffs = reviewedDiffs
        preparing = true; issue = nil
        preparation = Task {
            defer { preparing = false; preparation = nil }
            do {
                let stillReviewed = {
                    current && approved && previewToken == reviewedToken && commandPreview == reviewedCommand &&
                        self.selectedTest == test && self.execution == execution && suite == exactSuite &&
                        reviewedFiles == files && reviewedDiffs == diffs && self.fixture?.origin == fixture.origin
                }
                if execution.isIsolated {
                    guard !client.isBusy else { throw ProjectProblem("Another restricted Python check is active. Wait for it to finish; no fallback ran.") }
                    guard execution.matches(try await client.status()) else { throw ProjectProblem("The exact restricted runtime changed. Review its execution mode; no fallback ran.") }
                }
                let plan = try await fixture.plan(test: test, suite: execution.isIsolated ? exactSuite : nil, execution: execution,
                    ownerReviewedFiles: files, ownerReviewedDiffs: diffs, executionAccepted: approved, index: index, stillCurrent: stillReviewed)
                try Task.checkCancellation()
                guard stillReviewed(), plan.commandLine == reviewedCommand else { throw ProjectProblem("The reviewed qualification approval changed.") }
                let route: ProjectSubagentIsolatedQualificationRoute?
                if case .isolatedPython(_, _, let runtimeDigest) = execution {
                    let client = self.client
                    route = .init(status: { try await client.status() }, run: { try await client.run($0, expectedRuntimeDigest: runtimeDigest) },
                                  cancel: { await client.cancel($0) })
                } else { route = nil }
                started = true
                coordinator.start(plan, history: history, index: index, scope: scope, session: session, isolatedRoute: route, stillCurrent: { current })
            } catch is CancellationError {} catch { issue = error.localizedDescription }
        }
    }
}
