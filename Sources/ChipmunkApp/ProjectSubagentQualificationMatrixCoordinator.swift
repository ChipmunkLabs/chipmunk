import Foundation
import Combine

/// Sequential restricted-worker matrix. There is no inferred additional
/// check, model call, normal-permissions fallback or automatic edit.
@MainActor
final class ProjectSubagentQualificationMatrixCoordinator: ObservableObject {
    @Published private(set) var receipt: ProjectSubagentQualificationMatrixReceipt?
    @Published private(set) var issue: String?
    @Published private(set) var running = false
    @Published private(set) var currentStep: Int?
    private var task: Task<Void, Never>?

    func start(_ plan: ProjectSubagentQualificationMatrixPlan, history: ProjectSubagentHistory, index: ProjectIndex,
               scope: ProjectSubagentScope, session: String?, route: ProjectSubagentIsolatedQualificationRoute,
               stillCurrent: @escaping @MainActor () -> Bool) {
        guard !running, task == nil else { return }
        running = true; receipt = nil; issue = nil
        task = Task { [weak self] in
            guard let self else { return }
            await self.perform(plan, history: history, index: index, scope: scope, session: session,
                               route: route, stillCurrent: stillCurrent)
            self.task = nil
        }
    }
    func stop() { task?.cancel() }

    func run(_ plan: ProjectSubagentQualificationMatrixPlan, history: ProjectSubagentHistory, index: ProjectIndex,
             scope: ProjectSubagentScope, session: String?, route: ProjectSubagentIsolatedQualificationRoute,
             stillCurrent: @escaping @MainActor () -> Bool) async {
        guard !running, task == nil else { return }
        running = true; receipt = nil; issue = nil
        await perform(plan, history: history, index: index, scope: scope, session: session, route: route, stillCurrent: stillCurrent)
    }

    private func perform(_ plan: ProjectSubagentQualificationMatrixPlan, history: ProjectSubagentHistory, index: ProjectIndex,
                         scope: ProjectSubagentScope, session: String?, route: ProjectSubagentIsolatedQualificationRoute,
                         stillCurrent: @escaping @MainActor () -> Bool) async {
        var acquired = false
        defer { currentStep = nil; running = false; if acquired { history.finishQualificationLease(plan.id) } }
        do {
            try Task.checkCancellation()
            guard stillCurrent() else { throw ProjectProblem("The exact matrix context changed before approval.") }
            try await route.validate(plan.baselinePlan.execution)
            try Task.checkCancellation()
            guard stillCurrent() else { throw ProjectProblem("The exact restricted runtime or matrix context changed before approval.") }
            try await plan.baselinePlan.fixture.sourceAuthority.validate()
            try Task.checkCancellation()
            guard stillCurrent() else { throw ProjectProblem("The exact matrix scope changed before any process claim.") }
            try history.beginMatrix(plan, index: index, scope: scope, session: session)
            acquired = true
            receipt = history.matrix(plan.id, in: scope)
            for step in 0..<plan.count {
                try Task.checkCancellation()
                guard stillCurrent(), let approved = plan.plan(at: step) else {
                    throw ProjectProblem("The reviewed matrix context changed; no further fixture process was dispatched.")
                }
                try await route.validate(approved.execution)
                try Task.checkCancellation()
                guard stillCurrent() else { throw ProjectProblem("The reviewed matrix context changed after the worker check.") }
                try await approved.fixture.sourceAuthority.validate()
                try Task.checkCancellation()
                guard stillCurrent() else { throw ProjectProblem("The reviewed matrix context changed before source revalidation.") }
                try approved.fixture.validateSources()
                let claim = try history.claimMatrix(plan)
                guard claim.step == step else { throw ProjectProblem("The durable matrix claim does not match the next reviewed variant.") }
                currentStep = step; receipt = history.matrix(plan.id, in: scope)
                let result = try await ProjectSubagentQualificationExecutor.runMatrix(plan, claim: claim, history: history,
                    route: route, stillCurrent: stillCurrent)
                try history.completeMatrix(plan, claim: claim, result: result)
                receipt = history.matrix(plan.id, in: scope)
                if receipt?.phase != .available { break }
            }
        } catch {
            let reason = Task.isCancelled ? "Matrix stopped; no further private fixture process was dispatched." : error.localizedDescription
            issue = reason
            if acquired {
                do { try history.stopMatrix(plan, reason: reason, interrupted: Task.isCancelled) }
                catch { issue = reason + " The exact terminal receipt could not be saved; inspect history before another run." }
                receipt = history.matrix(plan.id, in: scope)
            }
        }
    }
}
