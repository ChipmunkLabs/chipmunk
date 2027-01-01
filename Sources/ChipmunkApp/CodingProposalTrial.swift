import ChipmunkCore
import Foundation

/// A test of an unapplied proposal has no authority over the project. It
/// cannot satisfy the ordinary workflow suite, create a recovery entry or
/// supply a file edit. Only the separately signed worker receives the bytes.
struct CodingProposalTrial: Identifiable {
    var id: UUID { plan.id }
    let draft: CodingWorkflowDraft
    let plan: ProjectBatchPlan
    let source: ProjectEdit
    let tests: ProjectFile
    let methods: [IsolatedPythonSelection]

    init?(draft: CodingWorkflowDraft, plan: ProjectBatchPlan) {
        guard draft.mode == .repair, draft.suite.primary.spec.runner == .python,
              plan.root == draft.selection.root, plan.reversing == nil, plan.edits.count == 1,
              draft.selection.files.count == 1, let source = plan.edits.first,
              source.file.sameVersion(as: draft.selection.files[0]),
              source.file.id.hasSuffix(".py"), IsolatedPythonLimits.safePath(source.file.id),
              draft.protectedSources.files.count == 1, let tests = draft.protectedSources.files.first,
              IsolatedPythonLimits.safePath(tests.id), plan.sources.contains(where: { $0.sameVersion(as: tests) }),
              !source.file.text.utf8.elementsEqual(source.replacement.utf8) else { return nil }

        // The class helper checks ambiguity against the whole file. Bound
        // the number of scans even on a dense file full of declarations.
        let candidates = ProjectTestCatalog.unitTestMethods(in: tests)
        guard (1...32).contains(candidates.count) else { return nil }
        let methods = candidates.compactMap { candidate -> IsolatedPythonSelection? in
            guard let suite = IsolatedPythonSuiteSuggestion.suggest(source: tests, candidate: candidate) else { return nil }
            let option = IsolatedPythonSelection(path: tests.id, suite: suite, method: candidate.name)
            return option.valid ? option : nil
        }
        guard let first = methods.first else { return nil }
        self.draft = draft; self.plan = plan; self.source = source; self.tests = tests; self.methods = methods
        guard request(for: first) != nil else { return nil }
    }

    func request(for method: IsolatedPythonSelection) -> IsolatedPythonRequest? {
        guard methods.contains(method), tests.id.utf8.elementsEqual(method.path.utf8) else { return nil }
        let request = IsolatedPythonRequest(files: [
            .init(path: source.file.id, content: Data(source.replacement.utf8)),
            .init(path: tests.id, content: Data(tests.text.utf8))
        ], selection: method)
        return request.valid ? request : nil
    }

    /// Revalidate the original project, not the proposed replacement. Bind
    /// the copy to the exact plan, terminal and chat that are still visible.
    @MainActor func validate(index: ProjectIndex, session: String?, activePlan: UUID?) async throws {
        guard plan.id == activePlan, index.root == plan.root, index.snapshot == plan.source,
              !index.sourceScopeBlocked, plan.isUnexpired(), session == plan.session else {
            throw ProjectProblem("This diff expired or the project changed. Review a new diff before testing a copy.")
        }
        try await CodingSourceEligibility.validate(paths: [source.file.id, tests.id], in: index)
        try Task.checkCancellation()
        try draft.validateSources()
    }

    struct Result: Equatable {
        enum State { case passed, failed, unconfirmed }
        let planID: UUID
        let method: String
        let state: State
        let output: String
        let detail: String
        var headline: String {
            switch state {
            case .passed: return "One test passed on the copy"
            case .failed: return "One test failed on the copy"
            case .unconfirmed: return "Copy result unconfirmed"
            }
        }
    }

    /// Keep a bounded summary, never a growing collection of runner output.
    /// A later success on another method must not obscure an earlier failure
    /// for the same diff. The summary expires whenever that plan is replaced.
    struct History {
        private(set) var last: Result?
        private(set) var firstConcern: Result?
        private(set) var runs = 0

        mutating func observe(_ observation: Result, activePlan: UUID) {
            guard observation.planID == activePlan else { return }
            if let last, last.planID != activePlan { self = Self() }
            let summary = Result(planID: activePlan, method: observation.method, state: observation.state,
                                 output: "", detail: observation.detail)
            runs += 1
            last = summary
            if summary.state != .passed && (firstConcern == nil || firstConcern?.state == .unconfirmed) {
                firstConcern = summary
            }
        }

        func concern(for planID: UUID?) -> Result? {
            guard let firstConcern, firstConcern.planID == planID else { return nil }
            return firstConcern
        }
    }

    /// One sheet issues one approval. The fixture is immutable and the
    /// method and runtime are frozen before the first suspension point.
    @MainActor final class Approval {
        let trial: CodingProposalTrial
        let request: IsolatedPythonRequest
        let runtime: IsolatedPythonStatus
        private var consumed = false

        init(trial: CodingProposalTrial, method: IsolatedPythonSelection, runtime: IsolatedPythonStatus) throws {
            guard let request = trial.request(for: method),
                  ProjectSubagentQualificationExecution(status: runtime) != nil else {
                throw ProjectProblem("Select a valid method and a ready restricted Python runtime.")
            }
            self.trial = trial; self.request = request; self.runtime = runtime
        }

        func run(route: IsolatedPythonRoute, index: ProjectIndex, session: String?,
                 currentPlan: @escaping @MainActor () -> UUID?) async throws -> Result {
            guard !consumed else { throw ProjectProblem("This test approval was already used.") }
            consumed = true
            guard !route.isBusy(), let mode = ProjectSubagentQualificationExecution(status: runtime),
                  mode.matches(try await route.status()) else {
                throw ProjectProblem("The restricted worker is busy or changed. No other runner was used.")
            }
            try await trial.validate(index: index, session: session, activePlan: currentPlan())
            try Task.checkCancellation()
            guard currentPlan() == trial.id, trial.plan.isUnexpired(), !route.isBusy() else {
                throw ProjectProblem("Review the current diff and runtime again before running a copy.")
            }
            let result = try await route.run(request, runtime.runtimeDigest)
            try Task.checkCancellation()
            let stillCurrent: Bool
            do {
                try await trial.validate(index: index, session: session, activePlan: currentPlan())
                stillCurrent = currentPlan() == trial.id
            } catch { stillCurrent = false }
            try Task.checkCancellation()
            let state: Result.State
            let detail: String
            if !result.cleanupConfirmed {
                state = .unconfirmed; detail = "The worker could not confirm cleanup. Check the restricted runner before retrying."
            } else if !stillCurrent {
                state = .unconfirmed; detail = "The project or review changed during the run."
            } else if result.issue != nil || !mode.matches(result) || !result.verifiedNamedExecution(request) {
                state = .unconfirmed
                detail = "No matching clean single-test receipt was returned. Worker outcome · " + result.outcome.rawValue
            } else {
                state = result.exitCode == 0 ? .passed : .failed
                detail = "Exit \(result.exitCode ?? -1) · One copied test · Worker cleanup confirmed"
            }
            return .init(planID: trial.id, method: request.selection.suite + "." + request.selection.method,
                         state: state, output: result.output, detail: detail)
        }
    }
}
