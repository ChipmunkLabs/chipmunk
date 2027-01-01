import ChipmunkCore
import SwiftUI

/// Production uses the shared signed local actor; injected operations are
/// for disposable UI fixtures only. There is no alternative runner branch.
struct IsolatedPythonRoute: Sendable {
    let status: @Sendable () async throws -> IsolatedPythonStatus
    let run: @Sendable (IsolatedPythonRequest, String) async throws -> IsolatedPythonObservation
    let cancel: @Sendable (UUID) async -> Bool
    let isBusy: @Sendable () -> Bool
    let cleanupAbandoned: @Sendable () async throws -> Bool

    init(client: IsolatedPythonClient) {
        status = { try await client.status() }
        run = { request, digest in try await client.run(request, expectedRuntimeDigest: digest) }
        cancel = { id in await client.cancel(id) }
        isBusy = { client.isBusy }
        cleanupAbandoned = { try await client.cleanupAbandoned() }
    }

    init(status: @escaping @Sendable () async throws -> IsolatedPythonStatus,
         run: @escaping @Sendable (IsolatedPythonRequest, String) async throws -> IsolatedPythonObservation,
         cancel: @escaping @Sendable (UUID) async -> Bool,
         isBusy: @escaping @Sendable () -> Bool = { false },
         cleanupAbandoned: @escaping @Sendable () async throws -> Bool = { false }) {
        self.status = status; self.run = run; self.cancel = cancel
        self.isBusy = isBusy; self.cleanupAbandoned = cleanupAbandoned
    }
}

struct IsolatedPythonCheckView: View {
    @ObservedObject var model: ChatViewModel
    @ObservedObject var work: CodingWorkspace
    @ObservedObject var actions: ProjectActions
    let preparation: IsolatedPythonPreparation
    let route: IsolatedPythonRoute
    private let requiredPaths: Set<String>
    private let validateReviewedFixture: (@MainActor (IsolatedPythonPreparation.Reviewed, ProjectIndex, String?) async throws -> Void)?
    private let useResult: (@MainActor (IsolatedPythonResultPresentation) async throws -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var paths: Set<String>
    @State private var suite: String
    @State private var pathQuery = ""
    @State private var status: IsolatedPythonStatus?
    @State private var statusLoading = false
    @State private var cleanupInProgress = false
    @State private var confirmingCleanup = false
    @State private var preparing = false
    @State private var prepareTask: Task<Void, Never>?
    @State private var reviewedFixture: IsolatedPythonPreparation.Reviewed?
    @State private var reviewedPaths: Set<String> = []
    @State private var selectedReviewPath: String?
    @State private var reviewedRuntime: IsolatedPythonStatus?
    @State private var running = false
    @State private var runID: UUID?
    @State private var runTask: Task<Void, Never>?
    @State private var dispatched = false
    @State private var cancelRequested = false
    @State private var cancelMessage: String?
    @State private var result: IsolatedPythonResultPresentation?
    @State private var usingResult: Task<Void, Never>?
    @State private var issue: String?

    init(model: ChatViewModel, preparation: IsolatedPythonPreparation, client: IsolatedPythonClient,
         initialPaths: Set<String> = [], requiredPaths: Set<String> = [],
         validateReviewedFixture: (@MainActor (IsolatedPythonPreparation.Reviewed, ProjectIndex, String?) async throws -> Void)? = nil,
         useResult: (@MainActor (IsolatedPythonResultPresentation) async throws -> Void)? = nil) {
        self.init(model: model, preparation: preparation, route: IsolatedPythonRoute(client: client),
                  initialPaths: initialPaths, requiredPaths: requiredPaths,
                  validateReviewedFixture: validateReviewedFixture, useResult: useResult)
    }
    init(model: ChatViewModel, preparation: IsolatedPythonPreparation, route: IsolatedPythonRoute,
         initialPaths: Set<String> = [], requiredPaths: Set<String> = [],
         validateReviewedFixture: (@MainActor (IsolatedPythonPreparation.Reviewed, ProjectIndex, String?) async throws -> Void)? = nil,
         useResult: (@MainActor (IsolatedPythonResultPresentation) async throws -> Void)? = nil) {
        self.model = model; work = model.coding; actions = model.projectActions
        self.preparation = preparation; self.route = route
        self.requiredPaths = requiredPaths.union([preparation.candidate.path])
        self.validateReviewedFixture = validateReviewedFixture; self.useResult = useResult
        _paths = State(initialValue: initialPaths.union(self.requiredPaths))
        _suite = State(initialValue: preparation.suggestedSuite ?? "")
    }

    private func locked(_ path: String) -> Bool { requiredPaths.contains { $0.utf8.elementsEqual(path.utf8) } }
    private var requiredSelected: Bool { Set(requiredPaths.map { Data($0.utf8) }).isSubset(of: Set(paths.map { Data($0.utf8) })) }

    private var current: Bool { preparation.current(model: model) }
    private var suiteValid: Bool { IsolatedPythonLimits.validIdentifier(suite) }
    private var available: Bool { status?.ready == true && !statusLoading && !cleanupInProgress && !route.isBusy() }
    private var canPrepare: Bool {
        current && available && !preparing && !running && suiteValid &&
            (1...IsolatedPythonLimits.maximumFiles).contains(paths.count) && requiredSelected
    }
    private var canRun: Bool {
        current && available && !preparing && !running && result == nil &&
            reviewedFixture.map { CodingSourceEligibility.samePaths($0.paths, reviewedPaths) } == true &&
            reviewedRuntime == status && reviewedRuntime?.ready == true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SheetHeading(icon: "checkmark.shield", title: "Isolated Python named check",
                         detail: "Restricted worker · disposable reviewed copy · no trusted-runner fallback")
            statusCard
            if let result { IsolatedPythonResultCard(value: result) }
            else if let reviewedFixture { IsolatedPythonFixtureReviewPane(prepared: reviewedFixture, reviewedPaths: $reviewedPaths, selectedReviewPath: $selectedReviewPath, running: running) }
            else { configurePanel }
            if !current && result == nil {
                Label("The active project, conversation or source scope changed. No new isolated run can start here.", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(Color.warmAccent).fixedSize(horizontal: false, vertical: true)
            }
            if let issue { Text(issue).font(.callout).foregroundStyle(Color.warmAccent).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            footer
        }.padding(22).frame(width: 825, height: 650).background(WorkspaceBackground())
            .interactiveDismissDisabled(running || preparing || cleanupInProgress || usingResult != nil)
            .task { await refreshStatus() }
            .confirmationDialog("Clean abandoned isolated fixtures?", isPresented: $confirmingCleanup) {
                Button("Clean worker-owned copies", role: .destructive) { Task { await retryCleanup() } }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Only disposable copies owned by the isolated worker are eligible. No original project files, saved chats or source edits are removed. This does not run a check.")
            }
            .onDisappear {
                prepareTask?.cancel(); usingResult?.cancel()
                let id = runID
                runTask?.cancel()
                if let id { Task { _ = await route.cancel(id) } }
            }
    }

    private var statusCard: some View {
        HStack(alignment: .center, spacing: 9) {
            Image(systemName: status?.ready == true ? "checkmark.shield.fill" : "shield.lefthalf.filled")
                .foregroundStyle(status?.ready == true ? Color.warmAccent : Color.readableSecondary)
                .font(.title3)
            VStack(alignment: .leading, spacing: 3) {
                if cleanupInProgress { Text("Checking worker-owned disposable copy cleanup…").font(.callout.weight(.medium)) }
                else if statusLoading { Text("Verifying packaged worker…").font(.callout.weight(.medium)) }
                else if let status, status.ready {
                    Text("Packaged Python \(status.runtime) · " + (route.isBusy() ? "worker busy" : "ready")).font(.callout.weight(.medium))
                    Text("Runtime digest: " + status.runtimeDigest).font(.caption2.monospaced()).lineLimit(1)
                        .truncationMode(.middle).textSelection(.enabled).help(status.runtimeDigest)
                } else {
                    Text("Isolated runtime unavailable").font(.callout.weight(.medium))
                    Text(status?.issue ?? "This route needs the verified packaged restricted worker. Ordinary trusted checks are separate.")
                        .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            if statusLoading || cleanupInProgress { ProgressView().controlSize(.small) }
            else {
                VStack(alignment: .trailing, spacing: 3) {
                    Button("Refresh status") { Task { await refreshStatus() } }.buttonStyle(ActionStyle(.quiet, compact: true))
                        .disabled(preparing || running || (reviewedFixture != nil && result == nil))
                    if let status, !status.ready {
                        Button("Retry worker cleanup…") { confirmingCleanup = true }
                            .buttonStyle(ActionStyle(.secondary, compact: true)).disabled(preparing || running || route.isBusy())
                    }
                }
            }
        }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
    }

    private var configurePanel: some View {
        let choices = preparation.choices(selected: paths, query: pathQuery)
        return VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Exact named test").font(.headline)
                Text(verbatim: preparation.candidate.path + ":" + String(preparation.candidate.line) + " · " + preparation.candidate.name)
                    .font(.caption.monospaced()).textSelection(.enabled).lineLimit(2).truncationMode(.middle)
                HStack(spacing: 8) {
                    TextField("Exact top-level unittest class", text: $suite).workspaceField()
                        .accessibilityIdentifier("isolated-python-suite").disabled(preparing)
                    if let suggestion = preparation.suggestedSuite {
                        Text("Suggested: " + suggestion).font(.caption).foregroundStyle(Color.readableSecondary).lineLimit(1)
                    }
                }
                Text("Only a synchronous direct named method of a top-level unittest.TestCase is supported. Confirm the class yourself; the fixed worker validates the actual Python AST and class. pytest-specific tests are not this route.")
                    .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack {
                Text("Choose fixture files").font(.headline)
                Spacer()
                Text("\(paths.count) of \(IsolatedPythonLimits.maximumFiles) selected").font(.caption.monospacedDigit()).foregroundStyle(Color.readableSecondary)
            }
            Text("The test file is required. Explicitly choose only the source and data files the test needs; no imports, folders or dependencies are added automatically.")
                .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            TextField("Filter eligible indexed paths", text: $pathQuery).workspaceField().disabled(preparing)
                .accessibilityIdentifier("isolated-python-path-filter")
            ScrollView {
                LazyVStack(spacing: 3) {
                    ForEach(choices.entries.filter { CodingExactPath.contains(paths, $0.id) || !paths.contains($0.id) }, id: \.codingPathKey) { entry in
                        if locked(entry.id) {
                            fixturePathRow(entry)
                                .accessibilityElement(children: .combine)
                                .accessibilityLabel(entry.id + ", required reviewed file, locked selection")
                                .accessibilityAddTraits(.isSelected)
                        } else {
                            Button { toggle(entry.id) } label: { fixturePathRow(entry) }
                                .buttonStyle(.plain)
                                .disabled(preparing || (!CodingExactPath.contains(paths, entry.id) && paths.count >= IsolatedPythonLimits.maximumFiles))
                                .accessibilityAddTraits(CodingExactPath.contains(paths, entry.id) ? .isSelected : [])
                        }
                    }
                }
            }.background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 8))
            Text("\(choices.entries.count) of \(choices.matchingCount) selectable matching names shown · \(choices.totalEligible) eligible indexed names")
                .font(.caption2).foregroundStyle(Color.readableSecondary)
            if choices.entries.count < choices.matchingCount {
                Text("Narrow the path filter to reach another indexed filename. Selected paths stay visible.").font(.caption2).foregroundStyle(Color.readableSecondary)
            }
            Label("No additional source bytes are read until you choose Review fixture. The copied text is limited to 512 KiB total.", systemImage: "info.circle")
                .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
        }.frame(maxHeight: .infinity, alignment: .topLeading)
    }

    private func fixturePathRow(_ entry: ProjectEntry) -> some View {
        HStack(spacing: 7) {
            Image(systemName: CodingExactPath.contains(paths, entry.id) ? "checkmark.square.fill" : "square")
                .foregroundStyle(CodingExactPath.contains(paths, entry.id) ? Color.warmAccent : Color.readableSecondary)
            Text(verbatim: entry.id).font(.callout).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
            if locked(entry.id) {
                Label(entry.id.utf8.elementsEqual(preparation.candidate.path.utf8) ? "Required test" : "Required Guided source", systemImage: "lock")
                    .font(.caption).foregroundStyle(Color.readableSecondary)
            }
        }.padding(7).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            .background(Color.primary.opacity(CodingExactPath.contains(paths, entry.id) ? 0.06 : 0), in: RoundedRectangle(cornerRadius: 6))
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Button(result == nil ? "Close" : "Done") { dismiss() }.keyboardShortcut(.cancelAction)
                .buttonStyle(ActionStyle(.quiet)).disabled(preparing || running || cleanupInProgress || usingResult != nil)
            Spacer()
            if usingResult != nil {
                ProgressView().controlSize(.small); Text("Saving separate isolated receipt…").font(.caption)
            } else if preparing {
                ProgressView().controlSize(.small)
                Text("Reviewing selected local text…").font(.caption).foregroundStyle(Color.readableSecondary)
                Button("Stop") { prepareTask?.cancel() }.buttonStyle(ActionStyle(.danger, compact: true))
            } else if running {
                ProgressView().controlSize(.small)
                Text(cancelMessage ?? (dispatched ? "Waiting for isolated worker receipt…" : "Rechecking exact source and runtime…"))
                    .font(.caption).foregroundStyle(Color.readableSecondary)
                Button("Cancel run", action: cancelRun).buttonStyle(ActionStyle(.danger, compact: true)).disabled(cancelRequested)
            } else if let result {
                Button("Review a new run…") { resetReview() }.buttonStyle(ActionStyle(.secondary)).disabled(!current)
                if let useResult {
                    Button("Save isolated receipt and close Guided") {
                        guard usingResult == nil else { return }
                        usingResult = Task { @MainActor in
                            defer { usingResult = nil }
                            do { try await useResult(result); dismiss() }
                            catch { issue = error.localizedDescription }
                        }
                    }.buttonStyle(ActionStyle(.primary))
                }
            } else if reviewedFixture != nil {
                Button("Change selection…") { resetReview() }.buttonStyle(ActionStyle(.quiet))
                Button("Run isolated check once", action: startRun).buttonStyle(ActionStyle(.primary)).disabled(!canRun)
                    .accessibilityIdentifier("isolated-python-run")
            } else {
                Button("Review fixture", action: startReview).buttonStyle(ActionStyle(.primary)).disabled(!canPrepare)
                    .accessibilityIdentifier("isolated-python-review")
            }
        }
    }

    private func toggle(_ path: String) {
        guard !preparing && !locked(path) else { return }
        if CodingExactPath.contains(paths, path) { paths.remove(path) }
        else if !paths.contains(path) && paths.count < IsolatedPythonLimits.maximumFiles { paths.insert(path) }
    }

    private func refreshStatus() async {
        guard !statusLoading, !running, !cleanupInProgress else { return }
        statusLoading = true; issue = nil
        defer { statusLoading = false }
        do { status = try await route.status() }
        catch {
            status = nil; issue = error.localizedDescription
        }
    }

    private func retryCleanup() async {
        guard !running, !preparing, !cleanupInProgress, status?.ready == false, !route.isBusy() else { return }
        cleanupInProgress = true; issue = nil
        defer { cleanupInProgress = false }
        do {
            let confirmed = try await route.cleanupAbandoned()
            status = try await route.status()
            if !confirmed { issue = "Cleanup of worker-owned disposable copies was not confirmed. No check was started." }
        } catch { issue = error.localizedDescription }
    }

    private func resetReview() {
        reviewedFixture = nil; reviewedPaths = []; selectedReviewPath = nil; reviewedRuntime = nil
        result = nil; issue = nil; cancelMessage = nil
    }

    private func startReview() {
        guard canPrepare, let runtime = status else { return }
        let selected = paths, className = suite, presentation = preparation
        preparing = true; issue = nil
        prepareTask = Task { @MainActor in
            defer { preparing = false; prepareTask = nil }
            do {
                let prepared = try await presentation.prepare(paths: selected, suite: className)
                if let validateReviewedFixture { try await validateReviewedFixture(prepared, presentation.index, model.current?.id) }
                try Task.checkCancellation()
                guard current, CodingSourceEligibility.samePaths(paths, selected), requiredSelected, suite == className, status == runtime else {
                    throw ProjectProblem("The project, selection or runtime changed. Review again.")
                }
                reviewedFixture = prepared; reviewedRuntime = runtime
                reviewedPaths = []; selectedReviewPath = prepared.request.selection.path
            } catch {
                if error is CancellationError { issue = "Review canceled. No fixture was sent to the worker." }
                else { issue = error.localizedDescription }
            }
        }
    }

    private func startRun() {
        guard canRun, let prepared = reviewedFixture, let runtime = reviewedRuntime else { return }
        let id = prepared.request.id
        runID = id; running = true; dispatched = false; cancelRequested = false; cancelMessage = nil; issue = nil
        runTask = Task { @MainActor in
            defer { if runID == id { running = false; runID = nil; runTask = nil; cancelMessage = nil } }
            do {
                guard current, let index = work.index, CodingSourceEligibility.samePaths(reviewedPaths, prepared.paths) else {
                    throw ProjectProblem("The reviewed fixture or project changed.")
                }
                try await prepared.validateCurrent(index: index, session: model.current?.id)
                try Task.checkCancellation()
                let rechecked = try await route.status()
                guard rechecked.ready, rechecked.version == runtime.version,
                      rechecked.runtime == runtime.runtime, rechecked.runtimeDigest == runtime.runtimeDigest,
                      current, work.index?.snapshot == index.snapshot, reviewedFixture?.id == id,
                      CodingSourceEligibility.samePaths(reviewedPaths, prepared.paths), !cancelRequested else {
                    throw ProjectProblem("The project, reviewed fixture or packaged runtime changed. Review a fresh run.")
                }
                if let validateReviewedFixture { try await validateReviewedFixture(prepared, index, model.current?.id) }
                try Task.checkCancellation()
                guard current, work.index?.snapshot == index.snapshot, reviewedFixture?.id == id,
                      CodingSourceEligibility.samePaths(reviewedPaths, prepared.paths), !cancelRequested else {
                    throw ProjectProblem("The exact Guided fixture or project changed before dispatch.")
                }
                dispatched = true
                let observation = try await route.run(prepared.request, runtime.runtimeDigest)
                var sourceCurrent = false, sourceIssue: String?
                if current, work.index?.snapshot == index.snapshot {
                    do {
                        try await prepared.validateCurrent(index: index, session: model.current?.id)
                        sourceCurrent = current && work.index?.snapshot == index.snapshot
                        if !sourceCurrent { sourceIssue = "The original project context changed after execution." }
                    } catch { sourceIssue = "Original source revalidation failed: " + error.localizedDescription }
                } else { sourceIssue = "The original project or conversation changed after the isolated request." }
                result = .init(reviewed: prepared, expectedStatus: runtime, observation: observation,
                               currentSource: sourceCurrent, currentIssue: sourceIssue)
                if !observation.cleanupConfirmed { status = try? await route.status() }
            } catch {
                if dispatched {
                    issue = (error is CancellationError ? "The run ended without a confirmed worker receipt after cancellation." : error.localizedDescription)
                        + " No verified named conclusion or cleanup claim is available. No automatic retry or trusted fallback was performed."
                } else {
                    issue = error is CancellationError ? "Canceled before sending the isolated fixture." : error.localizedDescription
                }
                // A new run always needs a freshly generated immutable
                // request, preview and per-file review, even if it failed.
                reviewedFixture = nil; reviewedRuntime = nil; reviewedPaths = []; selectedReviewPath = nil
            }
        }
    }

    private func cancelRun() {
        guard running, let id = runID, !cancelRequested else { return }
        cancelRequested = true
        if !dispatched {
            cancelMessage = "Canceling local preflight…"; runTask?.cancel()
        } else {
            cancelMessage = "Requesting worker cancellation…"
            Task { @MainActor in
                let accepted = await route.cancel(id)
                guard runID == id else { return }
                cancelMessage = accepted ? "Cancellation requested; awaiting worker cleanup receipt…" : "Cancellation could not be confirmed yet; waiting for the worker."
                if !accepted { runTask?.cancel() }
            }
        }
    }
}

struct IsolatedPythonFixtureReviewPane: View {
    let prepared: IsolatedPythonPreparation.Reviewed
    @Binding var reviewedPaths: Set<String>
    @Binding var selectedReviewPath: String?
    let running: Bool
    @State private var showTechnical = false
    var body: some View {
        let file = prepared.snapshots.first { file in selectedReviewPath.map { file.id.utf8.elementsEqual($0.utf8) } == true } ?? prepared.snapshots.first
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Review exact fixture text").font(.headline)
                    Text(verbatim: prepared.request.selection.suite + "." + prepared.request.selection.method)
                        .font(.caption.monospaced()).textSelection(.enabled)
                }
                Spacer()
                Text("\(reviewedPaths.count)/\(prepared.snapshots.count) reviewed · \(prepared.sourceBytes.formatted()) bytes")
                    .font(.caption.monospacedDigit()).foregroundStyle(Color.readableSecondary)
            }
            HSplitView {
                ScrollView {
                    LazyVStack(spacing: 5) {
                        ForEach(prepared.snapshots) { item in
                            Button { selectedReviewPath = item.id } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: CodingExactPath.contains(reviewedPaths, item.id) ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(CodingExactPath.contains(reviewedPaths, item.id) ? Color.warmAccent : Color.readableSecondary)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(verbatim: item.id).font(.caption.weight(.medium)).lineLimit(2).truncationMode(.middle)
                                        Text("\(item.byteCount.formatted()) bytes").font(.caption2).foregroundStyle(Color.readableSecondary)
                                    }
                                    Spacer(minLength: 0)
                                }.padding(7).frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Color.primary.opacity(selectedReviewPath.map { item.id.utf8.elementsEqual($0.utf8) } == true ? 0.11 : 0.035), in: RoundedRectangle(cornerRadius: 7))
                            }.buttonStyle(.plain).accessibilityAddTraits(selectedReviewPath.map { item.id.utf8.elementsEqual($0.utf8) } == true ? .isSelected : [])
                        }
                    }
                }.frame(minWidth: 195, idealWidth: 245, maxWidth: 270)
                VStack(alignment: .leading, spacing: 6) {
                    if let file {
                        Text(verbatim: file.id).font(.caption.weight(.semibold)).textSelection(.enabled)
                        ScrollView([.vertical, .horizontal]) {
                            Text(verbatim: file.text).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                                .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                        }.background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
                        Toggle("I reviewed this exact file", isOn: Binding(get: { CodingExactPath.contains(reviewedPaths, file.id) }, set: {
                            if $0 { reviewedPaths.insert(file.id) } else { reviewedPaths.remove(file.id) }
                        })).disabled(running)
                    }
                }.padding(.leading, 8).frame(minWidth: 390, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            DisclosureGroup("Technical details · request and source SHA-256", isExpanded: $showTechnical) {
                IsolatedPythonIdentifiersView(values: [
                    ("Request ID", prepared.id.uuidString),
                    ("Fixture request SHA-256", prepared.requestDigest),
                    ("Reviewed test SHA-256", prepared.request.sourceDigest ?? "Unavailable")
                ])
            }.font(.caption)
            Label("This sends only the reviewed relative paths and exact bytes to Chipmunk's restricted local worker. It runs one unittest in a disposable copy; no original project path, model request, dependency install or patch application is included.", systemImage: "checkmark.shield")
                .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            Text("The observed result is about this copied fixture, not proof that the full repository works or attestation against deceptive test code.")
                .font(.caption2).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
        }.frame(maxHeight: .infinity, alignment: .topLeading)
    }

}

struct IsolatedPythonResultCard: View {
    let value: IsolatedPythonResultPresentation
    @State private var showTechnical = false
    var body: some View {
        let observation = value.observation
        return VStack(alignment: .leading, spacing: 9) {
            VStack(alignment: .leading, spacing: 4) {
                Text(value.title).font(.headline)
                    .foregroundStyle(value.exactNamedObservation && value.currentSource && observation.receipt?.passed == true ? Color.warmAccent : Color.primary)
                Text(value.summary).font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
                if let issue = value.currentIssue { Text(issue).font(.caption).foregroundStyle(Color.warmAccent) }
            }
            HStack(spacing: 9) {
                receiptValue("Outcome", observation.outcome.rawValue)
                receiptValue("Actual exit", observation.exitCode.map(String.init) ?? "Not observed")
                receiptValue("Cleanup", observation.cleanupConfirmed ? "Confirmed" : "Unconfirmed")
                receiptValue("Original source", value.currentSource ? "Current" : "Historical / unconfirmed")
            }
            if let receipt = observation.receipt, receipt.matches(value.reviewed.request) {
                Text("Matched named receipt · \(receipt.testsRun) run · \(receipt.failures) failures · \(receipt.errors) errors · \(receipt.skipped) skipped · \(receipt.expectedFailures) expected failures · \(receipt.unexpectedSuccesses) unexpected successes")
                    .font(.caption).fixedSize(horizontal: false, vertical: true)
            } else { Text("No matching exact named unittest receipt.").font(.caption).foregroundStyle(Color.warmAccent) }
            DisclosureGroup("Technical details · runtime and receipt identifiers", isExpanded: $showTechnical) {
                IsolatedPythonIdentifiersView(values: [
                    ("Python runtime", observation.runtime),
                    ("Worker SHA-256", observation.runtimeDigest),
                    ("Request ID", observation.id.uuidString),
                    ("Fixture request SHA-256", value.reviewed.requestDigest),
                    ("Reviewed test SHA-256", value.reviewed.request.sourceDigest ?? "Unavailable")
                ])
            }.font(.caption)
            if !observation.changedPaths.isEmpty {
                Label("Reviewed fixture files changed or disappeared", systemImage: "exclamationmark.triangle")
                    .font(.caption.weight(.medium)).foregroundStyle(Color.warmAccent)
                ScrollView { Text(verbatim: observation.changedPaths.joined(separator: "\n")).font(.caption.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(maxHeight: 62)
            } else { Text("No changed reviewed fixture files were reported.").font(.caption).foregroundStyle(Color.readableSecondary) }
            if let problem = observation.issue { Text(problem).font(.caption).foregroundStyle(Color.warmAccent).fixedSize(horizontal: false, vertical: true) }
            Text("Worker output (untrusted text)").font(.caption.weight(.medium))
            ScrollView([.vertical, .horizontal]) {
                Text(verbatim: observation.output.isEmpty ? "(No captured output)" : observation.output)
                    .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    .padding(10).frame(maxWidth: .infinity, alignment: .leading)
            }.background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
        }.frame(maxHeight: .infinity, alignment: .topLeading)
    }

    private func receiptValue(_ name: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name).font(.caption2).foregroundStyle(Color.readableSecondary)
            Text(value).font(.caption.weight(.medium)).lineLimit(2)
        }.padding(8).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
    }

}


/// Exact identifiers remain fully selectable/copyable without crowding the
/// primary review and result states. No original root locator is included.
struct IsolatedPythonIdentifiersView: View {
    let values: [(String, String)]
    @State private var copyMessage: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(values.indices, id: \.self) { i in
                Text(verbatim: values[i].0 + ": " + values[i].1)
                    .font(.caption2.monospaced()).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Copy identifiers") {
                    copyMessage = MessageClipboard.copy(values.map { $0.0 + ": " + $0.1 }.joined(separator: "\n")) ? "Copied" : "Copy failed"
                }.buttonStyle(ActionStyle(.quiet, compact: true))
                if let copyMessage { Text(copyMessage).font(.caption2).foregroundStyle(Color.readableSecondary) }
            }
        }.padding(6).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 7))
    }
}
