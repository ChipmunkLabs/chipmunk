import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

/// Explicit opt-in actual local Apple provider, synthetic pure function only.
/// A failed format/incorrect proposal is not a test success; no arbitrary
/// model code is written or executed. Two exact pre-reviewed mathematically
/// equivalent return expressions are the entire accepted execution boundary.
@MainActor
struct LiveConcreteFocusedGuidedTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_CONCRETE_GUIDED_LIVE"] == "1"))
    func actualAppleConcreteConsentDurableFocusedRepairIfExactPureProposalIsAccepted() async throws {
        try #require(AppleOnDevice.available)
        let disk = ScratchProject(), workspace = await WorkspaceModelFixture(persistWorkspace: true)
        defer { disk.cleanup(); workspace.cleanup() }
        let prefix = "# unseen duplicate: min(low, max(high, value))\ndef clamp(value, low, high):\n    return "
        let suffix = "\n# unseen private synthetic footer\n"
        let original = prefix + "min(low, max(high, value))" + suffix
        let allowed = [prefix + "max(low, min(high, value))" + suffix, prefix + "min(high, max(low, value))" + suffix]
        let fixture = "import unittest\nfrom main import clamp\nclass Bounds(unittest.TestCase):\n    def test_clamp(self):\n        self.assertEqual(clamp(-5, 0, 10), 0)\n        self.assertEqual(clamp(5, 0, 10), 5)\n        self.assertEqual(clamp(15, 0, 10), 10)\n"
        try disk.write("main.py", original); try disk.write("test_bounds.py", fixture)
        let model = workspace.model, actions = model.projectActions
        try model.usage.setLocalBudget(.init(time: .thirtySeconds, output: .eightKiB))
        await model.applyEndpoint(.onDevice)
        try #require(model.endpoint == .onDevice && model.selectedModel == AppleOnDevice.modelID && model.canUseEndpoint)
        model.coding.open(disk.url)
        for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        let index = try #require(model.coding.index), root = index.root
        let draft = try CodingWorkflowDraft(goal: "Correct the pure ordered clamp return expression. Assume low <= high. Keep below bounds at low, above bounds at high, and in-range values unchanged.",
            names: ["main.py"], index: index, runner: .python, filter: "test_clamp", protectedNames: ["test_bounds.py"])
        let focused = try CodingFocusedSourceContext(files: draft.selection.files, selections: [.init(number: 1, firstLine: 2, lastLine: 3)])
        let history = model.workflowRecovery
        let record = CodingWorkflowRecoveryRecord(draft: draft, runner: .python, filter: "test_clamp", bindPrimaryChecks: true, bindEdits: true)
        try history.begin(record)
        func run(_ start: CodingWorkflowRecoveryRecord.Step, _ end: CodingWorkflowRecoveryRecord.Step) async throws -> CodingWorkflowEvidence {
            for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
            try #require(!model.coding.reading)
            try actions.request(.check(draft.command), root: root, session: nil)
            let id = try #require(actions.pending?.id)
            try history.checkpoint(record.id, root: root, step: start, requestID: id)
            try #require(await actions.approve(id, model: model))
            for _ in 0..<800 where actions.busy || model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
            try #require(!actions.busy && !model.coding.reading)
            let result = try #require(CodingWorkflowEvidence.capture(request: id, command: draft.command, events: actions.events,
                status: actions.status, output: actions.output, observation: actions.lastTestObservation, runner: .python))
            try history.checkpoint(record.id, root: root, step: end, status: result.status, execution: result.execution, requestID: id)
            return result
        }
        let baseline = try await run(.baselineStarted, .baselineObserved)
        try #require(baseline.status == 1 && baseline.execution == .positive(1) && baseline.output.contains("0 != 5"))
        let examples = try CodingConcreteExamples(rows: [.init(condition: "clamp(-5, 0, 10)", expected: "0"),
            .init(condition: "clamp(5, 0, 10)", observed: "0", expected: "5"),
            .init(condition: "clamp(15, 0, 10)", expected: "10")])
        let prompt = try examples.prompt(draft: draft, baseline: baseline, focused: focused, includeProtected: false, includeRawOutput: false)
        #expect(!prompt.contains("unseen duplicate") && !prompt.contains("unseen private synthetic footer") && !prompt.contains("from main import clamp"))
        let clientID = try #require(model.reviewedLocalClientID)
        let prepared = CodingPreparedModelRequest(prompt: prompt, instructions: CodingConcreteExamples.instructions(format: .targeted), endpoint: .onDevice,
            model: AppleOnDevice.modelID, rootIdentity: root.identity, session: nil, snapshot: draft.selection.source, effort: model.selectedEffort, clientID: clientID)
        let started = ContinuousClock.now, beforeRequests = model.usage.snapshot().day.requests
        var accepted: [String: String]?
        var attempts = 0
        for attempt in 1...2 {
            attempts = attempt
            try draft.validateSources()
            let authorized = try #require(CodingModelConsent(reviewed: prepared).consume(prepared))
            try actions.recordRead(UUID(), count: focused.segments.count)
            try history.checkpoint(record.id, root: root, step: .suggestionStarted)
            var reply: String?, error: String?
            let launched = model.runWorkspaceTask(for: .code) { client in
                do {
                    reply = try await authorized.stream(client: client) {
                        guard prepared.matchesRoute(endpoint: model.endpoint, model: model.selectedModel, root: model.coding.root,
                            session: model.current?.id, snapshot: draft.selection.source, effort: model.selectedEffort, clientID: model.reviewedLocalClientID) else { throw ProjectProblem("Actual reviewed Apple route changed.") }
                        try draft.validateSources()
                    }
                } catch let failure { error = failure.localizedDescription }
            }
            try #require(launched)
            for _ in 0..<3600 where model.isGenerating { try await Task.sleep(nanoseconds: 10_000_000) }
            if model.isGenerating { model.stopWorkspaceTask(for: .code) }
            try #require(!model.isGenerating)
            guard let reply else {
                print("CONCRETE_GUIDED_LIVE attempt \(attempt) rejected before proposal: \(error ?? "no complete response")")
                try history.checkpoint(record.id, root: root, step: .suggestionUnconfirmed); continue
            }
            print("CONCRETE_GUIDED_LIVE proposal \(attempt): \(String(reflecting: reply))")
            do {
                let decoded = try draft.decode(reply, format: .targeted, focused: focused)
                guard let corrected = decoded["main.py"], allowed.contains(where: { $0.utf8.elementsEqual(corrected.utf8) }) else {
                    throw ProjectProblem("Model proposal was not either exact pre-reviewed pure correction; no write or execution allowed.")
                }
                try history.checkpoint(record.id, root: root, step: .suggestionReturned)
                accepted = decoded; break
            } catch {
                print("CONCRETE_GUIDED_LIVE declined: \(error.localizedDescription)")
                try history.checkpoint(record.id, root: root, step: .suggestionUnconfirmed)
            }
        }
        let requests = model.usage.snapshot().day.requests - beforeRequests
        guard let accepted else {
            #expect(try root.read("main.py").text.utf8.elementsEqual(original.utf8))
            #expect(try root.read("test_bounds.py").text == fixture)
            try history.close(record.id, root: root, completed: false)
            print("CONCRETE_GUIDED_LIVE outcome attempts=\(attempts) actualMeteredRequests=\(requests) applied=false verified=false elapsed=\(started.duration(to: .now))")
            return
        }
        for _ in 0..<300 where model.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        let fresh = try #require(model.coding.index)
        let plan = try draft.reviewedTransaction(accepted, index: fresh, session: nil, focused: focused)
        try history.checkpoint(record.id, root: root, step: .editStarted, batchRecordID: plan.id)
        try #require(try await actions.applyBatch(plan, reviewed: ["main.py"], model: model) == .applied(["main.py"]))
        let written = try draft.observedTransactionWrites(plan, records: actions.batchRecords, journalIssue: actions.batchJournalIssue)
        let receipt = try #require(actions.batchRecords.first(where: { $0.id == plan.id }))
        try history.checkpoint(record.id, root: root, step: .editObserved,
            sources: draft.selection.files.map { written[$0.id] ?? $0 }, batchRecordID: plan.id, batchReceipt: receipt)
        let verified = try await run(.verificationStarted, .verificationObserved)
        try #require(verified.confirmedSuccess && verified.execution == .positive(1))
        try draft.validateVerificationSources(applied: written)
        try history.close(record.id, root: root, completed: true)
        #expect(try root.read("test_bounds.py").text == fixture)
        print("CONCRETE_GUIDED_LIVE outcome attempts=\(attempts) actualMeteredRequests=\(requests) applied=true verified=true elapsed=\(started.duration(to: .now))")
    }
}
