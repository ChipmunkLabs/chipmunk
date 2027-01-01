import SwiftUI
import ChipmunkCore

/// One explicit original fixture and independent reviewed alternatives.
/// Selection uses index metadata only; no source is read before Review.
struct ProjectSubagentQualificationMatrixView: View {
    let context: ProjectSubagentCandidateContext
    @ObservedObject var model: ChatViewModel
    @ObservedObject var history: ProjectSubagentHistory
    let session: String?
    @Environment(\.dismiss) private var dismiss
    @StateObject private var coordinator = ProjectSubagentQualificationMatrixCoordinator()
    @State private var candidateIDs: Set<UUID> = []
    @State private var names: Set<String> = []
    @State private var query = ""
    @State private var fixtures: [ProjectSubagentQualificationFixture] = []
    @State private var selected: Item?
    @State private var reviewed: Set<Item> = []
    @State private var selectedTestID: ProjectTestCatalog.Candidate.Identity? = nil
    @State private var suite = ""
    @State private var execution: ProjectSubagentQualificationExecution?
    @State private var preview: String?
    @State private var approved = false
    @State private var started = false
    @State private var preparation: Task<Void, Never>?
    @State private var issue: String?
    @State private var checkingStatus = false

    /// Optional synthetic native-layout prefill contains source previews
    /// only. No review toggles, execution approval, claim or process is
    /// initialized, and the real worker must still be revalidated.
    init(context: ProjectSubagentCandidateContext, model: ChatViewModel, history: ProjectSubagentHistory,
         session: String?, initialFixtures: [ProjectSubagentQualificationFixture] = []) {
        self.context = context; self.model = model; self.history = history; self.session = session
        if let first = initialFixtures.first, (2...ProjectSubagentQualificationMatrixPlan.maximumAlternatives).contains(initialFixtures.count),
           initialFixtures.allSatisfy({ fixture in
               fixture.root == context.root && fixture.indexID == context.indexID && fixture.scope == context.scope && fixture.session == session &&
                   context.candidates.contains(where: { $0.id == fixture.origin.resultID && $0.packet.rawDigest == fixture.origin.rawDigest }) &&
                   fixture.sources.map(ProjectSubagentQualificationReceipt.Source.init) == first.sources.map(ProjectSubagentQualificationReceipt.Source.init)
           }) {
            _fixtures = State(initialValue: initialFixtures)
            _names = State(initialValue: first.names)
            _candidateIDs = State(initialValue: Set(initialFixtures.map { $0.origin.resultID }))
            _selected = State(initialValue: first.sources.first.map { .original($0.id) })
        }
    }

    enum Item: Hashable {
        case original(String)
        case diff(UUID, String)
        var path: String { switch self { case .original(let path), .diff(_, let path): return path } }
    }
    private var mandatory: Set<String> { Set(context.files.map(\.id)) }
    private var eligibleCandidates: [ProjectSubagentCandidateContext.Candidate] {
        context.candidates.filter { candidate in candidate.edits.allSatisfy { ($0.file.id as NSString).pathExtension.lowercased() == "py" } }
    }
    private var availableEntries: [ProjectEntry] {
        guard let index = model.coding.index else { return [] }
        return CodingWorkingSet.visibleChoices(index: index, selected: names, query: query)
            .filter { ProjectSubagentQualificationFixture.supportsFixturePath($0.id) && IsolatedPythonLimits.safePath($0.id) }
    }
    private var current: Bool {
        model.current?.id == session && model.coding.index?.snapshot == context.indexID && model.coding.root == context.root &&
            model.endpoint.map { ProjectSubagentScope(root: context.root, endpoint: $0) } == context.scope &&
            !model.resetting && !model.isGenerating && !model.projectActions.busy && !model.projectActions.waiting
    }
    private var items: [Item] {
        guard let first = fixtures.first else { return [] }
        return first.sources.map { .original($0.id) } + fixtures.flatMap { fixture in
            fixture.sources.filter { fixture.changedPaths.contains($0.id) }.map { .diff(fixture.origin.resultID, $0.id) }
        }
    }
    private var tests: [ProjectTestCatalog.Candidate] {
        guard let first = fixtures.first else { return [] }
        return first.tests.filter { candidate in
            fixtures.allSatisfy { $0.tests.contains(candidate) } &&
                first.sources.first(where: { $0.id == candidate.path }).map {
                    IsolatedPythonSuiteSuggestion.isSynchronousDeclaration(source: $0, candidate: candidate)
                } == true
        }
    }
    private var selectedTest: ProjectTestCatalog.Candidate? { tests.first { $0.identityKey == selectedTestID } }
    private var canPrepare: Bool {
        current && preparation == nil && history.issue == nil && execution != nil && !model.isolatedPython.isBusy &&
            (2...ProjectSubagentQualificationMatrixPlan.maximumAlternatives).contains(candidateIDs.count) &&
            Set(mandatory.map(CodingExactPath.key)).isSubset(of: Set(names.map(CodingExactPath.key))) && (1...ProjectSubagentQualificationFixture.maxFiles).contains(names.count) &&
            names.allSatisfy { ProjectSubagentQualificationFixture.supportsFixturePath($0) && IsolatedPythonLimits.safePath($0) }
    }
    private var ready: Bool {
        canPrepare && history.matrices.count < ProjectSubagentHistory.matrixCapacity && !fixtures.isEmpty &&
            reviewed == Set(items) && preview != nil && selectedTest != nil && approved
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SheetHeading(icon: "rectangle.split.3x1", title: "Compare candidates in one private test matrix",
                detail: "One exact shared baseline · separate candidate copies · no automatic apply or ranking")
            if started { outcome }
            else if fixtures.isEmpty { selectionPanel; selectionFooter }
            else { reviewPanel; reviewFooter }
            if preparation != nil || checkingStatus {
                HStack { ProgressView().controlSize(.small); Text("Rechecking exact local authority…").font(.caption) }
            }
            if let error = coordinator.issue ?? issue { Text(error).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
        }.padding(22).frame(width: 920, height: 720)
            .onAppear { if fixtures.isEmpty { names = mandatory } }
            .task { await refreshStatus() }
            .onDisappear { preparation?.cancel(); if coordinator.running { coordinator.stop() } }
            .interactiveDismissDisabled(coordinator.running)
    }

    private var selectionPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Choose two to four independent alternatives and one small Python fixture. Each variant will start from the same original reviewed bytes, with its own replacement only. The selected unchanged unittest must exist in every variant.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            executionPanel
            HStack(alignment: .top, spacing: 15) {
                candidateChoices
                Divider()
                fileChoices
            }.frame(maxHeight: .infinity)
            Text("\(candidateIDs.count) alternatives · \(names.count)/24 files · 64 KB per file · maximum 512 KB in each copy")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
    private var executionPanel: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let execution {
                Label(execution.label, systemImage: "checkmark.shield").font(.callout.weight(.medium))
                Text(execution.warning).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if case .isolatedPython(_, _, let digest) = execution { Text(verbatim: "Runtime SHA-256: " + digest).font(.caption2).textSelection(.enabled) }
            } else {
                HStack {
                    Text("Bundled restricted worker required. No normal-permissions fallback is offered for a matrix.").font(.caption).foregroundStyle(.orange)
                    Spacer(); Button("Recheck worker") { Task { await refreshStatus() } }.buttonStyle(ActionStyle(.quiet)).disabled(checkingStatus)
                }
            }
        }
    }
    private var candidateChoices: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Independent Python alternatives").font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(eligibleCandidates) { candidate in
                        Toggle(isOn: flag(candidate.id, in: $candidateIDs)) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: candidate.title).font(.callout.weight(.medium))
                                Text(verbatim: candidate.modelID).font(.caption).foregroundStyle(.secondary)
                                Text("\(candidate.edits.count) changed path(s)").font(.caption2).foregroundStyle(.secondary)
                            }
                        }.disabled(!candidateIDs.contains(candidate.id) && candidateIDs.count >= ProjectSubagentQualificationMatrixPlan.maximumAlternatives)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }.frame(width: 270).disabled(preparation != nil)
    }
    private var fileChoices: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Exact selected fixture paths").font(.headline)
            TextField("Filter eligible current files", text: $query).workspaceField()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(availableEntries, id: \.codingPathKey) { entry in fixturePathRow(entry) }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }.frame(maxWidth: .infinity).disabled(preparation != nil)
    }
    private func fixturePathRow(_ entry: ProjectEntry) -> some View {
        let path = entry.id
        let required = CodingExactPath.contains(mandatory, path)
        let selected = CodingExactPath.contains(names, path)
        let collidingAlias = names.contains(path) && !selected
        let binding = Binding<Bool>(get: { CodingExactPath.contains(names, path) }, set: { included in
            if included { if !collidingAlias && names.count < ProjectSubagentQualificationFixture.maxFiles { names.insert(path) } }
            else if !required && CodingExactPath.contains(names, path) { names.remove(path) }
        })
        return Toggle(isOn: binding) {
            HStack {
                Text(verbatim: path).font(.callout).lineLimit(1).truncationMode(.middle).help(path)
                if collidingAlias { Text("Different raw spelling selected").font(.caption2).foregroundStyle(.orange) }
            }
        }.disabled(required || collidingAlias || (!selected && names.count >= ProjectSubagentQualificationFixture.maxFiles))
    }
    private var selectionFooter: some View {
        HStack {
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet))
            Spacer(); Button("Review exact source and alternatives") { prepareFixtures() }.buttonStyle(ActionStyle(.primary)).disabled(!canPrepare)
        }
    }

    private var reviewPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Review every original source once and each candidate's separate diff. No other candidate is applied to its copy.")
                .font(.callout).foregroundStyle(.secondary)
            HStack(alignment: .top, spacing: 12) {
                reviewList; Divider(); itemDetail
            }.frame(maxHeight: .infinity)
            if let execution {
                Label(execution.label + " · separate original-based copies", systemImage: "checkmark.shield").font(.caption).foregroundStyle(.secondary)
            }
            testPicker
            if tests.isEmpty { Text("No synchronous direct unittest is unchanged in every selected candidate. Choose a different fixture.").font(.caption).foregroundStyle(.orange) }
            TextField("Exact unittest class", text: $suite).workspaceField()
            HStack {
                Button("Review exact named execution") { prepareExecution() }.buttonStyle(ActionStyle(.quiet))
                    .disabled(preparation != nil || selectedTest == nil || !IsolatedPythonLimits.validIdentifier(suite) || execution == nil)
                Spacer(); Text("\(reviewed.count) of \(items.count) review items confirmed").font(.caption).foregroundStyle(.secondary)
            }
            if let preview { Text(verbatim: preview).font(.system(.caption, design: .monospaced)).textSelection(.enabled) }
            Toggle("I reviewed every selected original, alternative diff and exact restricted execution. Approve one baseline and \(fixtures.count) independent new copies.", isOn: $approved)
                .disabled(reviewed != Set(items) || preview == nil || preparation != nil)
        }.onChange(of: selectedTestID) { _ in
            invalidate()
            if let test = selectedTest, let source = fixtures.first?.sources.first(where: { $0.id == test.path }) {
                suite = IsolatedPythonSuiteSuggestion.suggest(source: source, candidate: test) ?? ""
            } else { suite = "" }
        }.onChange(of: suite) { _ in invalidate() }
            .onChange(of: reviewed) { _ in approved = false }
            .disabled(preparation != nil)
    }
    private var reviewList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 5) {
                ForEach(items, id: \.self) { item in reviewRow(item) }
            }
        }.frame(width: 260)
    }
    private func reviewRow(_ item: Item) -> some View {
        let label: String
        switch item {
        case .original: label = "Original source"
        case .diff(let id, _): label = context.candidates.first(where: { $0.id == id })?.title ?? "Candidate diff"
        }
        return Button { selected = item } label: {
            VStack(alignment: .leading, spacing: 4) {
                Label(label, systemImage: reviewed.contains(item) ? "checkmark.circle" : "circle").font(.caption)
                Text(verbatim: item.path).font(.callout.weight(.medium)).lineLimit(2).help(item.path)
            }.padding(8).frame(maxWidth: .infinity, alignment: .leading)
                .background(selected == item ? Color.accentColor.opacity(0.15) : Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
        }.buttonStyle(.plain)
    }
    @ViewBuilder private var itemDetail: some View {
        if let selected {
            VStack(alignment: .leading, spacing: 7) {
                Text(verbatim: selected.path).font(.headline)
                itemContent(selected)
                Toggle("I reviewed this exact item", isOn: flag(selected, in: $reviewed))
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else { Text("Select an original source or candidate diff to review.").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity) }
    }
    @ViewBuilder private func itemContent(_ item: Item) -> some View {
        switch item {
        case .original(let path):
            if let file = fixtures.first?.sources.first(where: { $0.id == path }) {
                ScrollView { Text(verbatim: file.text).font(.system(.caption, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(maxHeight: .infinity)
            }
        case .diff(let id, let path):
            if let edit = fixtures.first(where: { $0.origin.resultID == id })?.diffs[path] {
                DiffViewer(files: edit.patch.files).id(id.uuidString + path)
            }
        }
    }
    private var testPicker: some View {
        Picker("Unchanged exact unittest", selection: $selectedTestID) {
            Text("Choose a test").tag(nil as ProjectTestCatalog.Candidate.Identity?)
            ForEach(tests, id: \.identityKey) { test in testRow(test) }
        }
    }
    private func testRow(_ test: ProjectTestCatalog.Candidate) -> some View {
        let label = test.path + ":" + String(test.line) + " · " + test.name
        return Text(verbatim: label).tag(Optional(test.identityKey))
    }
    private var reviewFooter: some View {
        HStack {
            Button("Change selection") { fixtures = []; selected = nil; reviewed = []; invalidate() }
                .buttonStyle(ActionStyle(.quiet)).disabled(preparation != nil)
            Spacer(); Button("Run reviewed matrix · \(fixtures.count + 1) private jobs") { startMatrix() }
                .buttonStyle(ActionStyle(.primary)).disabled(!ready)
        }
    }
    private var outcome: some View {
        VStack(alignment: .leading, spacing: 8) {
            if coordinator.running {
                HStack { ProgressView().controlSize(.small); Text("Restricted matrix in progress · step \((coordinator.currentStep ?? 0) + 1)") }
            }
            ScrollView {
                if let receipt = coordinator.receipt {
                    ProjectSubagentQualificationMatrixSummary(receipt: receipt, titleFor: { id in
                        context.candidates.first(where: { $0.id == id })?.title ?? id.uuidString
                    })
                }
                else { Text("No confirmed matrix receipt yet.").font(.callout).foregroundStyle(.secondary) }
            }.frame(maxHeight: .infinity)
            HStack {
                if coordinator.running { Button("Stop matrix") { coordinator.stop() }.buttonStyle(ActionStyle(.danger)) }
                else {
                    if let receipt = coordinator.receipt, !receipt.phase.active {
                        Button("Save receipt in Artifacts") {
                            if model.artifacts.create(title: "Independent private qualification matrix", body: receipt.report, label: "Qualification") == nil { issue = "Could not save the exact matrix receipt." }
                        }.buttonStyle(ActionStyle(.quiet))
                    }
                    Spacer(); Button("Done") { dismiss() }.buttonStyle(ActionStyle(.primary))
                }
            }
        }
    }
    private func flag<T: Hashable>(_ value: T, in set: Binding<Set<T>>) -> Binding<Bool> {
        Binding(get: { set.wrappedValue.contains(value) }, set: { enabled in
            if enabled { set.wrappedValue.insert(value) } else { set.wrappedValue.remove(value) }
        })
    }
    private func invalidate() { preview = nil; approved = false; preparation?.cancel() }
    private func refreshStatus() async {
        guard !checkingStatus else { return }; checkingStatus = true; defer { checkingStatus = false }
        do {
            let next = ProjectSubagentQualificationExecution(status: try await model.isolatedPython.status())
            guard !Task.isCancelled else { return }
            if execution != next { invalidate() }; execution = next
        } catch { if !Task.isCancelled { execution = nil; invalidate(); issue = error.localizedDescription } }
    }
    private func prepareFixtures() {
        guard canPrepare, let index = model.coding.index else { return }
        let capturedNames = names, capturedIDs = candidateIDs
        let ordered = eligibleCandidates.filter { capturedIDs.contains($0.id) }.map(\.id)
        issue = nil
        preparation = Task {
            defer { preparation = nil }
            do {
                let retained = try history.currentReportForEvidence(context.reviewID, in: context.scope)
                guard ordered.allSatisfy({ id in retained.results.contains(where: { $0.id == id && $0.state == .complete && $0.candidate?.accepted == true }) }) else {
                    throw ProjectProblem("One selected candidate is no longer an exact retained alternative.")
                }
                var made: [ProjectSubagentQualificationFixture] = []
                for id in ordered {
                    try Task.checkCancellation()
                    let fixture = try await ProjectSubagentQualificationFixture(context: context, candidateID: id, selected: capturedNames,
                        index: index, scope: context.scope, session: session, stillCurrent: { current && names == capturedNames && candidateIDs == capturedIDs })
                    made.append(fixture)
                }
                try Task.checkCancellation()
                guard current, names == capturedNames, candidateIDs == capturedIDs, let first = made.first,
                      made.allSatisfy({ $0.sources.map(ProjectSubagentQualificationReceipt.Source.init) == first.sources.map(ProjectSubagentQualificationReceipt.Source.init) }) else {
                    throw ProjectProblem("The exact common fixture changed. Review a fresh selection.")
                }
                fixtures = made; selected = first.sources.first.map { .original($0.id) }; reviewed = []; selectedTestID = nil; suite = ""; approved = false; preview = nil
            } catch is CancellationError {} catch { issue = error.localizedDescription }
        }
    }
    private func prepareExecution() {
        guard preparation == nil, current, let index = model.coding.index, let test = selectedTest, let execution else { return }
        preview = nil; approved = false; issue = nil
        let capturedSuite = suite, capturedFixtures = fixtures
        preparation = Task {
            defer { preparation = nil }
            do {
                guard execution.matches(try await model.isolatedPython.status()), !model.isolatedPython.isBusy else { throw ProjectProblem("The exact restricted worker changed or is busy. No fallback ran.") }
                var expected: String?
                for fixture in capturedFixtures {
                    let checked = try await fixture.previewCommand(test: test, suite: capturedSuite, execution: execution, index: index,
                        stillCurrent: { current && selectedTest == test && suite == capturedSuite && self.execution == execution })
                    if let expected, expected != checked.display { throw ProjectProblem("The selected alternatives do not have one identical named execution.") }
                    expected = checked.display
                }
                try Task.checkCancellation()
                guard current, self.selectedTest == test, suite == capturedSuite, self.execution == execution else { throw ProjectProblem("The named execution changed.") }
                preview = expected
            } catch is CancellationError {} catch { issue = error.localizedDescription }
        }
    }
    private func startMatrix() {
        guard ready, let index = model.coding.index, let test = selectedTest, let execution,
              case .isolatedPython(_, _, let digest) = execution else { return }
        let capturedFixtures = fixtures, capturedSuite = suite, capturedReview = reviewed
        issue = nil
        preparation = Task {
            defer { preparation = nil }
            do {
                let exact: @MainActor () -> Bool = { current && selectedTest == test && suite == capturedSuite && self.execution == execution && reviewed == capturedReview && approved }
                guard execution.matches(try await model.isolatedPython.status()), exact(), !model.isolatedPython.isBusy else { throw ProjectProblem("The reviewed restricted runtime or approval changed. No process ran.") }
                var plans: [ProjectSubagentQualificationPlan] = []
                for fixture in capturedFixtures {
                    plans.append(try await fixture.plan(test: test, suite: capturedSuite, execution: execution,
                        ownerReviewedFiles: Set(fixture.names.filter { capturedReview.contains(.original($0)) }),
                        ownerReviewedDiffs: Set(fixture.changedPaths.filter { capturedReview.contains(.diff(fixture.origin.resultID, $0)) }),
                        executionAccepted: approved, index: index, stillCurrent: exact))
                }
                try Task.checkCancellation(); guard exact() else { throw ProjectProblem("The exact matrix approval changed.") }
                let matrix = try ProjectSubagentQualificationMatrixPlan(plans)
                let client = model.isolatedPython
                let route = ProjectSubagentIsolatedQualificationRoute(status: { try await client.status() },
                    run: { try await client.run($0, expectedRuntimeDigest: digest) }, cancel: { await client.cancel($0) })
                started = true
                coordinator.start(matrix, history: history, index: index, scope: context.scope, session: session, route: route, stillCurrent: exact)
            } catch is CancellationError {} catch { issue = error.localizedDescription; approved = false }
        }
    }
}
