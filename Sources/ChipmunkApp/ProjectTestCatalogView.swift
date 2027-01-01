import SwiftUI

/// Explicit local declaration discovery and separately approved check setup.
/// Results are heuristics, not compiler discovery or proof of execution.
struct ProjectTestCatalogView: View {
    @ObservedObject var model: ChatViewModel
    @ObservedObject var work: CodingWorkspace
    let index: ProjectIndex
    let sessionID: String?
    let choose: ((ProjectTestCatalog.Selected, ProjectTestCatalog) throws -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var catalog: ProjectTestCatalog?
    @State private var isolatedPresentation: IsolatedPythonPreparation?
    @State private var selected: ProjectTestCatalog.Candidate?
    @State private var pathQuery = ""
    @State private var nameQuery = ""
    @State private var language: ProjectTestCatalog.Language?
    @State private var cursor: ProjectTestCatalog.Cursor?
    @State private var priorCursors: [ProjectTestCatalog.Cursor?] = []
    private enum Direction { case start, next, previous }
    @State private var issue: String?
    @State private var loading = false
    @State private var scanID: UUID?
    @State private var task: Task<ProjectTestCatalog, Error>?
    @State private var selectionTask: Task<Void, Never>?
    @State private var preparingSelection = false

    init(model: ChatViewModel, work: CodingWorkspace, index: ProjectIndex, choose: ((ProjectTestCatalog.Selected, ProjectTestCatalog) throws -> Void)? = nil) {
        self.model = model; self.work = work; self.index = index; sessionID = model.current?.id; self.choose = choose
    }
    private var stale: Bool {
        work.index?.snapshot != index.snapshot || work.root != index.root || model.current?.id != sessionID || model.resetting
    }
    private var scope: ProjectTestCatalog.Scope { .init(path: pathQuery, name: nameQuery, language: language) }
    private var scopeChanged: Bool { catalog.map { $0.scope != scope } ?? false }
    private var ready: Bool { !stale && !loading && !preparingSelection && !scopeChanged && !work.reading && isolatedPresentation == nil }
    private var checkReady: Bool {
        ready && !model.isGenerating && !model.projectActions.waiting && !model.projectActions.busy
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            SheetHeading(icon: "testtube.2", title: "Discover named tests", detail: "Choose an indexed path or language and an optional declaration name before searching. Each page reads bounded local text only; it runs no code and sends nothing to a model.")
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    TextField("Path or folder contains…", text: $pathQuery).workspaceField()
                        .accessibilityLabel("Limit discovery to indexed paths containing")
                        .accessibilityIdentifier("coding-test-path-scope")
                        .onSubmit { if !loading { scan(.start) } }
                    Picker("Language", selection: $language) {
                        Text("All supported languages").tag(Optional<ProjectTestCatalog.Language>.none)
                        ForEach(ProjectTestCatalog.Language.allCases) { Text($0.rawValue).tag(Optional($0)) }
                    }.frame(maxWidth: 240)
                }
                HStack(spacing: 8) {
                    TextField("Declaration name contains…", text: $nameQuery).workspaceField()
                        .accessibilityLabel("Declaration name contains")
                        .accessibilityIdentifier("coding-test-name-scope")
                        .onSubmit { if !loading { scan(.start) } }
                    if loading { ProgressView().controlSize(.small); Button("Stop") { stop() } }
                    else {
                        Button(catalog == nil || scopeChanged ? "Discover scope" : "Restart scan") { scan(.start) }
                            .buttonStyle(ActionStyle(.primary, compact: true)).disabled(stale || !scope.valid || preparingSelection || isolatedPresentation != nil)
                            .accessibilityIdentifier("coding-test-discover-scope")
                    }
                }
                Text("Path terms are compared with indexed names only; no typed path is opened. Empty filters discover all eligible test files.")
                    .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
                if !scope.valid { Text("Keep each filter within 512 UTF-8 bytes.").font(.caption).foregroundStyle(Color.warmAccent) }
            }
            if let catalog {
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(catalog.coverageLabel).font(.callout.weight(.semibold))
                        Spacer()
                        Text("Page \(priorCursors.count + 1)").font(.caption.monospacedDigit()).foregroundStyle(Color.readableSecondary)
                        Button { scan(.previous) } label: { Label("Previous", systemImage: "chevron.left") }
                            .buttonStyle(ActionStyle(.quiet, compact: true)).disabled(!ready || priorCursors.isEmpty)
                        Button { scan(.next) } label: { Label("Next page", systemImage: "chevron.right") }
                            .buttonStyle(ActionStyle(.secondary, compact: true)).disabled(!ready || catalog.continuation == nil)
                            .accessibilityIdentifier("coding-test-next-page")
                    }
                    Text("\(catalog.entries.count) declarations this page · \(catalog.inspectedFiles) files read · \(catalog.sourceBytes / 1024) / \(ProjectTestCatalog.maxSourceBytes / 1024) KiB read budget")
                        .font(.caption).foregroundStyle(Color.readableSecondary)
                    if scopeChanged { Label("Filters changed. Discover scope to replace these previous results.", systemImage: "arrow.clockwise").font(.caption).foregroundStyle(Color.warmAccent) }
                    else if catalog.continuation != nil {
                        Text("More indexed paths or declarations remain. Next page reads the next bounded slice. Results are never silently truncated at the first page.")
                            .font(.caption).foregroundStyle(Color.readableSecondary)
                    } else {
                        Text("End of the matching indexed paths. This is heuristic discovery, not a complete compiler test index.")
                            .font(.caption).foregroundStyle(Color.readableSecondary)
                    }
                    if catalog.accumulatedSkippedFiles > 0 || catalog.indexPartial {
                        Label("\(catalog.accumulatedSkippedFiles) unreadable or oversized file(s) skipped so far." + (catalog.indexPartial ? " The project index is also partial." : ""), systemImage: "exclamationmark.triangle")
                            .font(.caption).foregroundStyle(Color.warmAccent).fixedSize(horizontal: false, vertical: true)
                    }
                }
                HSplitView {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 5) {
                            ForEach(catalog.entries, id: \.identityKey) { candidate in
                                Button { selected = candidate; issue = nil } label: {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(verbatim: candidate.name).font(.callout.weight(.semibold)).lineLimit(1)
                                        Text(verbatim: "\(candidate.path):\(candidate.line) · \(candidate.runner.rawValue)")
                                            .font(.caption).foregroundStyle(Color.readableSecondary).lineLimit(2).truncationMode(.middle)
                                    }.padding(7).frame(maxWidth: .infinity, alignment: .leading)
                                        .background(selected == candidate ? Color.primary.opacity(0.1) : .clear, in: RoundedRectangle(cornerRadius: 7))
                                }.buttonStyle(.plain).disabled(!ready).accessibilityAddTraits(selected == candidate ? .isSelected : [])
                            }
                            if catalog.entries.isEmpty { Text(catalog.continuation == nil ? "No matching declarations on this page" : "No declarations on this page. Continue or narrow the path scope.").foregroundStyle(Color.readableSecondary).font(.callout).padding(8) }
                        }
                    }.frame(minWidth: 250, idealWidth: 310)
                    VStack(alignment: .leading, spacing: 8) {
                        if let selected, let file = catalog.snapshots[selected.path] {
                            Text(verbatim: selected.name).font(.headline)
                            Text(verbatim: "\(selected.path):\(selected.line)").font(.caption).textSelection(.enabled)
                            let lines = file.text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
                            if lines.indices.contains(selected.line - 1) {
                                let raw = lines[selected.line - 1]
                                ScrollView(.horizontal) { Text(verbatim: String(raw.prefix(512))).font(.system(.callout, design: .monospaced)).textSelection(.enabled).padding(10) }
                                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                                if raw.count > 512 { Text("Preview shortened. Open the exact source for the complete line.").font(.caption).foregroundStyle(Color.readableSecondary) }
                            }
                            if catalog.duplicates(of: selected) > 1 {
                                if selected.runner == .python {
                                    Label("Same method name appears more than once on this page. Exact-file unittest loading distinguishes other paths; the chosen declaration must be unique in this file.", systemImage: "info.circle")
                                        .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
                                } else {
                                    Label("Same runner/name appears more than once on this page; other pages may also contain matches.", systemImage: "exclamationmark.triangle")
                                        .font(.caption).foregroundStyle(Color.warmAccent)
                                }
                            }
                            Text("Discovery pages are not a uniqueness guarantee. Review the exact runner selector and observed count, including zero-match and unconfirmed results.")
                                .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
                            if [.gradle, .maven, .dotnet].contains(selected.runner) {
                                Text("This runner may report only aggregate counts. A selected declaration without corroborating terminal name output remains unconfirmed even if the process exits 0.")
                                    .font(.caption).foregroundStyle(Color.warmAccent).fixedSize(horizontal: false, vertical: true)
                            }
                            if let limitation = localIdentityLimitation(selected, file: file) {
                                Label(limitation, systemImage: "info.circle").font(.caption).foregroundStyle(Color.warmAccent)
                                    .fixedSize(horizontal: false, vertical: true)
                            } else {
                                Text("Runner availability and exact supported selector are checked when preparing the review.")
                                    .font(.caption).foregroundStyle(Color.readableSecondary)
                            }
                            Spacer(minLength: 0)
                            if choose == nil, IsolatedPythonPreparation.offers(selected, catalog: catalog) {
                                Button("Isolated Python copy…") { openIsolated(selected, catalog: catalog) }
                                    .buttonStyle(ActionStyle(.secondary, compact: true))
                                    .disabled(!checkReady)
                                    .help("Review selected fixture text and run one unittest in the restricted local copy; no installed system Python needed.")
                                    .accessibilityIdentifier("coding-catalog-isolated-python")
                            }
                            if preparingSelection {
                                HStack(spacing: 5) {
                                    ProgressView().controlSize(.small)
                                    Text("Checking current indexed eligibility…").font(.caption).foregroundStyle(Color.readableSecondary)
                                    Button("Stop") { selectionTask?.cancel() }.buttonStyle(ActionStyle(.quiet, compact: true))
                                }
                            }
                            HStack {
                                if choose == nil { Button("Open exact source") { open(selected, catalog: catalog) }.buttonStyle(ActionStyle(.secondary, compact: true)).disabled(!ready) }
                                Button(choose == nil ? "Review named check…" : "Choose declaration") { prepare(selected, catalog: catalog) }.buttonStyle(ActionStyle(.primary, compact: true))
                                    .disabled(!checkReady || localIdentityLimitation(selected, file: file) != nil)
                                    .accessibilityIdentifier("coding-catalog-review-check")
                            }
                        } else { Text("Choose a declaration to review its source and check").font(.callout).foregroundStyle(Color.readableSecondary) }
                    }.padding(.leading, 8).frame(minWidth: 300, maxWidth: .infinity, alignment: .topLeading)
                }.frame(height: 320)
            } else {
                VStack(alignment: .center, spacing: 8) {
                    Image(systemName: "testtube.2").font(.system(size: 32)).foregroundStyle(Color.readableSecondary)
                    Text(loading ? "Inspecting indexed local test text…" : "Discover test declarations in this project")
                        .font(.headline)
                    Text("Each page reads up to 96 matching indexed files, 768 KiB, and 400 declarations. Continue explicitly to reach later paths. Unsupported syntax or generated tests may not appear.")
                        .font(.caption).foregroundStyle(Color.readableSecondary)
                }.frame(maxWidth: .infinity, minHeight: 240)
            }
            if stale || issue != nil { Text(stale ? "The project, index or conversation changed. Close and discover again." : issue ?? "").font(.callout).foregroundStyle(Color.warmAccent) }
            HStack { Spacer(); Button("Done") { stop(); dismiss() }.keyboardShortcut(.cancelAction) }
        }.padding(22).frame(width: 800).background(WorkspaceBackground())
            .onDisappear { stop() }
            .sheet(item: $isolatedPresentation) { presentation in
                IsolatedPythonCheckView(model: model, preparation: presentation, client: model.isolatedPython)
            }
    }
    private func openIsolated(_ selected: ProjectTestCatalog.Candidate, catalog: ProjectTestCatalog) {
        guard checkReady, let current = work.index, isolatedPresentation == nil else { return }
        do {
            // Reuses the already discovered declaration metadata only. No
            // additional project source read until the isolated Review click.
            isolatedPresentation = try IsolatedPythonPreparation(catalog: catalog, candidate: selected,
                                                                  index: current, session: sessionID)
        } catch { issue = error.localizedDescription }
    }

    private func localIdentityLimitation(_ candidate: ProjectTestCatalog.Candidate, file: ProjectFile) -> String? {
        if candidate.runner == .python, IsolatedPythonSuiteSuggestion.suggest(source: file, candidate: candidate) == nil {
            return "Ordinary named check unavailable: a unique supported direct unittest suite could not be identified. Open the source or review a supported isolated Python copy and enter the exact class separately."
        }
        if candidate.runner == .swift, CatalogSwiftIdentity.suite(in: file, method: candidate.name) == nil {
            return "Inspection only: this declaration does not bind to a supported exact XCTest suite. A broader reviewed check is available, but cannot prove this declaration ran."
        }
        if candidate.runner == .cargo, CatalogRustIdentity.qualifiedTest(in: file, method: candidate.name) == nil {
            return "Inspection only: this declaration does not bind to a supported exact Rust test target. Review a broader check separately if appropriate."
        }
        return nil
    }

    private func scan(_ direction: Direction) {
        guard !stale, scope.valid, !loading, !preparingSelection, isolatedPresentation == nil else { return }
        let requestedScope = scope
        let target: ProjectTestCatalog.Cursor?
        var history = priorCursors
        switch direction {
        case .start: target = nil; history = []
        case .next:
            guard ready, let next = catalog?.continuation else { return }
            target = next; history.append(cursor)
        case .previous:
            guard ready, !history.isEmpty else { return }
            target = history.removeLast()
        }
        stop(); loading = true; issue = nil
        let token = UUID(); scanID = token
        let snapshot = index
        let worker = Task.detached(priority: .userInitiated) {
            try await ProjectTestCatalog.loadReviewed(index: snapshot, scope: requestedScope, cursor: target)
        }
        task = worker
        Task { @MainActor in
            do {
                let value = try await worker.value
                guard scanID == token else { return }
                guard !stale, requestedScope == scope else {
                    issue = "Project or filters changed during discovery. Start a new scoped scan."
                    loading = false; task = nil; return
                }
                catalog = value; selected = value.entries.first; cursor = target; priorCursors = history
                loading = false; task = nil
            } catch {
                guard scanID == token else { return }
                loading = false; task = nil
                if !(error is CancellationError) { issue = error.localizedDescription }
            }
        }
    }
    private func stop() {
        scanID = nil; task?.cancel(); task = nil; loading = false
        selectionTask?.cancel(); selectionTask = nil; preparingSelection = false
    }
    private func open(_ selected: ProjectTestCatalog.Candidate, catalog: ProjectTestCatalog) {
        prepareSelection(selected, catalog: catalog, check: false)
    }

    private func prepare(_ selected: ProjectTestCatalog.Candidate, catalog: ProjectTestCatalog) {
        prepareSelection(selected, catalog: catalog, check: true)
    }

    private func prepareSelection(_ selected: ProjectTestCatalog.Candidate, catalog: ProjectTestCatalog, check: Bool) {
        guard ready, !check || checkReady, let current = work.index,
              let entry = current.entries.first(where: { CodingExactPath.same($0.id, selected.path) && !$0.missing }) else { return }
        preparingSelection = true; issue = nil
        selectionTask = Task { @MainActor in
            defer { preparingSelection = false; selectionTask = nil }
            do {
                try await current.validateCurrentEligibility([entry])
                try Task.checkCancellation()
                guard !stale, !scopeChanged, !work.reading, self.selected == selected,
                      work.index?.snapshot == current.snapshot, !check || (!model.isGenerating && !model.projectActions.waiting && !model.projectActions.busy) else {
                    throw ProjectProblem("Project, scope or declaration changed. Review again.")
                }
                if check {
                    let reviewed = try catalog.selection(selected, index: current)
                    if let choose { try choose(reviewed, catalog) }
                    else { try model.projectActions.request(.check(reviewed.command), root: catalog.root, session: sessionID) }
                } else {
                    let file = try catalog.source(selected, index: current)
                    work.select(entry, line: selected.line, expectedVersion: CodingSourceVersion(file))
                }
                dismiss()
            } catch {
                if !Task.isCancelled { issue = error.localizedDescription }
            }
        }
    }
}
