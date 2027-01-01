import ChipmunkCore
import Foundation

/// The isolated-copy path is intentionally independent from installed
/// system Python or the ordinary trusted project-check runner. Selection
/// is exact indexed metadata; source is read only by explicit review.
struct IsolatedPythonPreparation: Sendable, Identifiable {
    let id = UUID()
    let index: ProjectIndex
    let session: String?
    let catalog: ProjectTestCatalog
    let candidate: ProjectTestCatalog.Candidate
    let suggestedSuite: String?

    static func offers(_ candidate: ProjectTestCatalog.Candidate, catalog: ProjectTestCatalog) -> Bool {
        candidate.runner == .python && IsolatedPythonLimits.safePath(candidate.path) &&
            (candidate.path as NSString).pathExtension == "py" &&
            IsolatedPythonLimits.validIdentifier(candidate.name) && candidate.name.hasPrefix("test") &&
            catalog.entries.contains(candidate) &&
            catalog.snapshots[candidate.path].map { IsolatedPythonSuiteSuggestion.isSynchronousDeclaration(source: $0, candidate: candidate) } == true
    }

    init(catalog: ProjectTestCatalog, candidate: ProjectTestCatalog.Candidate,
         index: ProjectIndex, session: String?) throws {
        guard catalog.matches(index), !index.sourceScopeBlocked,
              Self.offers(candidate, catalog: catalog), let file = catalog.snapshots[candidate.path] else {
            throw ProjectProblem("Choose a supported Python unittest declaration from the exact current project discovery.")
        }
        self.index = index; self.session = session; self.catalog = catalog; self.candidate = candidate
        suggestedSuite = IsolatedPythonSuiteSuggestion.suggest(source: file, candidate: candidate)
    }

    @MainActor func current(model: ChatViewModel) -> Bool {
        model.coding.root == index.root && model.coding.index?.snapshot == index.snapshot &&
            model.current?.id == session && !model.coding.reading && !model.resetting && !model.changingProvider &&
            !model.branchingChat && !model.projectActions.waiting && !model.projectActions.busy &&
            !model.isGenerating && model.coding.index?.sourceScopeBlocked == false
    }

    struct Choices {
        let entries: [ProjectEntry]
        let matchingCount: Int
        let totalEligible: Int
    }

    /// Metadata only. Selected paths remain visible even when the typed
    /// query would exclude them; an exact path filter reaches index tail.
    func choices(selected: Set<String>, query: String, limit: Int = 150) -> Choices {
        let available = index.entries.filter {
            !$0.missing && ProjectFolderScope.permitted($0.id) && IsolatedPythonLimits.safePath($0.id)
        }
        let term = String(query.prefix(512)).trimmingCharacters(in: .whitespacesAndNewlines)
        let chosen = available.filter { selected.contains($0.id) }
        let matches = available.filter {
            !selected.contains($0.id) && (term.isEmpty || $0.id.localizedStandardContains(term))
        }
        return .init(entries: chosen + matches.prefix(max(0, limit - chosen.count)),
                     matchingCount: chosen.count + matches.count, totalEligible: available.count)
    }

    struct Reviewed: Sendable, Identifiable {
        var id: UUID { request.id }
        let request: IsolatedPythonRequest
        let snapshots: [ProjectFile]
        let root: ProjectFolderScope
        let indexID: UUID
        let session: String?
        let requestDigest: String
        var sourceBytes: Int { snapshots.reduce(0) { $0 + $1.byteCount } }
        var paths: Set<String> { Set(snapshots.map(\.id)) }

        func validateCurrent(index: ProjectIndex, session: String?) async throws {
            guard index.root == root, index.snapshot == indexID, !index.sourceScopeBlocked, self.session == session,
                  request.valid, snapshots.count == request.files.count,
                  try IsolatedPythonLimits.digest(IsolatedPythonLimits.encode(request)) == requestDigest else {
                throw ProjectProblem("The isolated source review or project scope changed. Review the files again.")
            }
            let entries = try Self.exactEntries(paths: paths, index: index)
            try await index.validateCurrentEligibility(entries)
            for (file, payload) in zip(snapshots, request.files) {
                try Task.checkCancellation()
                guard payload.path.utf8.elementsEqual(file.id.utf8), payload.content == Data(file.text.utf8),
                      try root.read(file.id, byteLimit: IsolatedPythonLimits.maximumFileBytes).sameVersion(as: file) else {
                    throw ProjectProblem("A reviewed fixture source changed. Review the files again: " + file.id)
                }
            }
            try await index.validateCurrentEligibility(entries)
            try Task.checkCancellation()
        }

        fileprivate static func exactEntries(paths: Set<String>, index: ProjectIndex) throws -> [ProjectEntry] {
            let expected = Set(paths.map { Data($0.utf8) })
            let entries = index.entries.filter {
                !$0.missing && ProjectFolderScope.permitted($0.id) && IsolatedPythonLimits.safePath($0.id) &&
                    expected.contains(Data($0.id.utf8))
            }
            guard entries.count == paths.count, Set(entries.map { Data($0.id.utf8) }) == expected else {
                throw ProjectProblem("A selected fixture path is outside the current eligible index.")
            }
            return entries
        }
    }

    /// Explicit Review reads only the exact chosen metadata paths. The
    /// selected test must still match the previously discovered source and
    /// direct declaration; additional dependencies are never auto-discovered.
    func prepare(paths: Set<String>, suite: String) async throws -> Reviewed {
        guard (1...IsolatedPythonLimits.maximumFiles).contains(paths.count), paths.contains(candidate.path) else {
            throw ProjectProblem("Keep the selected test and choose at most 24 exact indexed text files.")
        }
        let selection = IsolatedPythonSelection(path: candidate.path, suite: suite, method: candidate.name)
        guard selection.valid, !index.sourceScopeBlocked else {
            throw ProjectProblem("Enter the exact direct top-level unittest class name using supported identifier characters.")
        }
        let entries = try Reviewed.exactEntries(paths: paths, index: index)
        try await index.validateCurrentEligibility(entries)
        try Task.checkCancellation()
        let selected = try catalog.reviewedDeclaration(candidate, index: index)
        guard IsolatedPythonSuiteSuggestion.isSynchronousDeclaration(source: selected, candidate: candidate) else {
            throw ProjectProblem("Only a synchronous direct unittest method is supported by this isolated route.")
        }
        var snapshots = [selected], consumed = selected.byteCount
        guard consumed <= IsolatedPythonLimits.maximumFileBytes else {
            throw ProjectProblem("The selected test source exceeds the isolated file limit.")
        }
        for path in paths.filter({ $0 != candidate.path }).sorted(by: { $0.utf8.lexicographicallyPrecedes($1.utf8) }) {
            try Task.checkCancellation()
            let remaining = IsolatedPythonLimits.maximumSourceBytes - consumed
            guard remaining > 0 else { throw ProjectProblem("Choose fixture text totaling at most 512 KiB.") }
            let file = try index.root.read(path, byteLimit: min(IsolatedPythonLimits.maximumFileBytes, remaining))
            consumed += file.byteCount
            guard consumed <= IsolatedPythonLimits.maximumSourceBytes else {
                throw ProjectProblem("Choose fixture text totaling at most 512 KiB.")
            }
            snapshots.append(file)
        }
        try await index.validateCurrentEligibility(entries)
        try Task.checkCancellation()
        let request = IsolatedPythonRequest(files: snapshots.map {
            IsolatedPythonFile(path: $0.id, content: Data($0.text.utf8))
        }, selection: selection)
        guard request.valid else { throw ProjectProblem("The isolated fixture paths or text do not satisfy the exact worker limits.") }
        let encoded = try IsolatedPythonLimits.encode(request)
        guard encoded.count <= IsolatedPythonLimits.maximumWireBytes else {
            throw ProjectProblem("The reviewed fixture exceeds the worker transfer limit.")
        }
        return .init(request: request, snapshots: snapshots, root: index.root, indexID: index.snapshot,
                     session: session, requestDigest: IsolatedPythonLimits.digest(encoded))
    }
}

/// Result classification is an observation of the copied reviewed fixture.
/// Neither an exit code alone nor a stale current source proves a test.
struct IsolatedPythonResultPresentation: Sendable {
    let reviewed: IsolatedPythonPreparation.Reviewed
    let expectedStatus: IsolatedPythonStatus
    let observation: IsolatedPythonObservation
    let currentSource: Bool
    let currentIssue: String?

    var exactWorkerIdentity: Bool {
        observation.id == reviewed.request.id && observation.version == IsolatedPythonLimits.version &&
            observation.runtime == expectedStatus.runtime && observation.runtimeDigest == expectedStatus.runtimeDigest &&
            expectedStatus.ready
    }
    var exactNamedObservation: Bool {
        exactWorkerIdentity && observation.verifiedNamedExecution(reviewed.request)
    }
    var title: String {
        if !exactWorkerIdentity { return "Unconfirmed worker identity" }
        if !observation.cleanupConfirmed { return "Isolated fixture cleanup not confirmed" }
        if exactNamedObservation {
            if !currentSource { return "Historical isolated-copy test observation" }
            return observation.receipt?.passed == true ? "One named unittest passed in isolated copy" : "One named unittest failed in isolated copy"
        }
        switch observation.outcome {
        case .cancelled: return "Isolated run canceled"
        case .timeout: return "Isolated run timed out"
        case .outputLimit: return "Isolated output limit reached"
        case .resourceLimit: return "Isolated resource limit reached"
        case .rejected: return "Isolated request rejected"
        case .launchFailed: return "Isolated runtime could not run"
        case .cleanupUncertain: return "Isolated fixture cleanup not confirmed"
        case .exited: return "Named execution unconfirmed"
        }
    }
    var summary: String {
        if exactNamedObservation && !currentSource {
            return "The exact copied test produced an observation, but the original project changed or could not be revalidated. This is not current-project verification."
        }
        if exactNamedObservation {
            return "Observed exactly one named unittest in the reviewed copy. This does not prove the whole original repository works or attest to deliberately deceptive test code."
        }
        return "No verified named-test conclusion. An exit code alone, changed fixture, missing/mismatched receipt, or uncertain cleanup is insufficient."
    }
}
