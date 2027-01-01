import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

private struct AppleRepairReceipt: Encodable {
    let schema = 2
    let kind = "actual-local-model"
    let product = "Chipmunk"
    let model = "Apple on-device"
    let evaluationID = UUID()
    let task: String
    let infrastructurePassed: Bool
    let solved: Bool
    let attemptedRounds: Int
    let meteredAttempts: Int
    let returnedResults: Int
    let terminalReceipts: Int
    let reviewedEdits: Int
    let timeoutDeclines: Int
    let outputDeclines: Int
    let visiblePassed: Bool
    let independentPassed: Bool
    let protectedUnchanged: Bool
    let protectedSHA256: String
    let finalImplementationSHA256: String
    let elapsedSeconds: Double
    let reportedInputTokens: Int
    let reportedOutputTokens: Int
    let unknownInputRequests: Int
    let unknownOutputRequests: Int
}

/// Shared opt-in harness. The independent grader lives
/// outside the indexed project and runs exactly once, after proposals stop.
@MainActor
struct AppleGuidedRepairBenchmark {
    let id: String
    let goal: String
    let original: String
    let visible: String
    let independent: String
    let review: String
    let reviewArguments: [String]
    var independentTestCount = 5

    private func settled(_ model: ChatViewModel) async throws -> ProjectIndex {
        for _ in 0..<12_500 {
            if !model.coding.reading, !model.projectActions.busy, let index = model.coding.index { return index }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw ProjectProblem("Synthetic source index or project action did not settle.")
    }

    private func check(_ draft: CodingWorkflowDraft, _ model: ChatViewModel) async throws -> CodingWorkflowEvidence {
        let actions = model.projectActions
        try actions.request(.check(draft.command), root: draft.selection.root, session: model.current?.id)
        let requestID = try #require(actions.pending?.id)
        try #require(await actions.approve(requestID, model: model))
        _ = try await settled(model)
        return try #require(CodingWorkflowEvidence.capture(request: requestID, command: draft.command,
            events: actions.events, status: actions.status, output: actions.output,
            observation: actions.lastTestObservation, runner: .python))
    }

    private func proposal(_ approved: CodingAuthorizedModelRequest, draft: CodingWorkflowDraft,
                          model: ChatViewModel) async throws -> String {
        try Task.checkCancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let launched = model.runWorkspaceTask(for: .code) { client in
                    do {
                        let reply = try await approved.stream(client: client) {
                            try await draft.validateEligibility()
                            guard approved.request.matchesRoute(endpoint: model.endpoint, model: model.selectedModel,
                                root: model.coding.root, session: model.current?.id, snapshot: draft.selection.source,
                                effort: model.selectedEffort, clientID: model.reviewedLocalClientID) else {
                                throw ProjectProblem("The approved model route changed during the repair.")
                            }
                            try draft.validateSources()
                        }
                        continuation.resume(returning: reply)
                    } catch { continuation.resume(throwing: error) }
                }
                if !launched { continuation.resume(throwing: ProjectProblem("The Guided request could not start.")) }
            }
        } onCancel: {
            Task { @MainActor in model.stopWorkspaceTask(for: .code) }
        }
    }

    func run() async throws {
        try #require(AppleOnDevice.available)
        let project = ScratchProject(), grader = ScratchProject()
        let fixture = await WorkspaceModelFixture(persistWorkspace: true)
        defer { project.cleanup(); grader.cleanup(); fixture.cleanup() }
        let editable = "implementation.py", tests = "test_visible.py"
        try project.write(editable, original)
        try project.write(tests, visible)
        try grader.write("independent.py", independent)
        let model = fixture.model, actions = model.projectActions
        await model.applyEndpoint(.onDevice)
        try #require(model.endpoint == .onDevice && model.selectedModel == AppleOnDevice.modelID && model.canUseEndpoint)
        let clientID = try #require(model.reviewedLocalClientID)
        try model.usage.setDailyRequestCap(3)
        try model.usage.setLocalBudget(.init(time: .thirtySeconds, output: .eightKiB))
        try #require(model.usage.snapshot().day.requests == 0)
        model.coding.open(project.url)
        let index = try await settled(model), root = index.root
        var draft = try await CodingWorkflowDraft.prepare(goal: goal, names: [editable], index: index,
            runner: .python, filter: "test_visible", additionalChecks: [], protectedNames: [tests],
            primaryDeclaration: nil, mode: .repair)
        var latest = try await check(draft, model)
        try #require(latest.status == 1 && latest.execution == .positive(3) && latest.output.contains("FAILED"))
        try draft.validateSources()

        let start = ContinuousClock.now
        var rounds = 0, returned = 0, edits = 0, timeouts = 0, limits = 0
        var reviewState = CodingApplePythonRepair.Review()
        for attempt in 1...3 {
            try Task.checkCancellation()
            rounds = attempt
            let prepared = try CodingApplePythonRepair.request(draft: draft, evidence: latest, includeProtected: false,
                session: model.current?.id, clientID: clientID, round: edits, alternative: reviewState.alternative)
            let authorized = try #require(CodingModelConsent(reviewed: prepared).consume(prepared))
            try actions.recordRead(UUID(), count: 1)
            let response: String
            do {
                response = try await proposal(authorized, draft: draft, model: model)
                returned += 1
            } catch LocalInferenceStop.deadline {
                timeouts += 1
                break
            } catch LocalInferenceStop.visibleOutput {
                limits += 1
                break
            } catch let issue as AppleOnDevice.Issue {
                print(id, "Apple request declined", issue.localizedDescription)
                break
            }
            // Synthetic, disposable project only. Do not log user files.
            print(id, "proposal", attempt, String(reflecting: response))
            let replacements: [String: String]
            do {
                replacements = try CodingApplePythonRepair.decode(response, draft: draft)
            } catch let problem as ProjectProblem {
                try draft.validateSources()
                print(id, "invalid or unchanged proposal", problem.localizedDescription)
                guard attempt == 1, edits == 0, let originalFile = draft.selection.files.first else { break }
                try reviewState.prepareAfterInvalidReply([editable: originalFile.text], draft: draft)
                continue
            }
            let replacement = try #require(replacements[editable])
            let gate = try await ProjectProcess(executable: "/usr/bin/python3",
                arguments: ["-I", "-B", "-c", review, replacement] + reviewArguments,
                directory: grader.url, timeout: 10, byteLimit: 4096).run()
            guard gate.status == 0, gate.text.contains("Reviewed pure-function syntax") else {
                print(id, "declined by syntax review", String(reflecting: gate.text))
                // A declined first draft can be discarded exactly as in Guided.
                // Never run rejected code or feed grader output to the model.
                guard gate.status == 2, gate.text.hasPrefix("Review gate decline:"),
                      attempt == 1, edits == 0 else { break }
                reviewState.record(replacements, draft: draft)
                let restored = try reviewState.discard(replacements, draft: draft)
                try #require(draft.originalReplacementsMatch(restored))
                continue
            }
            let current = try await settled(model)
            let plan = try draft.reviewedTransaction(replacements, index: current, session: model.current?.id)
            try #require(plan.edits.count == 1 && plan.edits[0].replacement.utf8.elementsEqual(replacement.utf8))
            try #require(try await actions.applyBatch(plan, reviewed: [editable], model: model) == .applied([editable]))
            let written = try draft.observedTransactionWrites(plan, records: actions.batchRecords, journalIssue: actions.batchJournalIssue)
            _ = try await settled(model)
            try draft.validateVerificationSources(applied: written)
            try #require(try root.read(editable).text.utf8.elementsEqual(replacement.utf8))
            edits += 1
            latest = try await check(draft, model)
            try draft.validateVerificationSources(applied: written)
            print(id, "visible check", attempt, latest.status, latest.execution.summary)
            if latest.status == 0 || latest.blocksRepair || attempt == 3 { break }
            let fresh = try await settled(model)
            draft = try await draft.prepareRepair(after: latest, index: fresh, runner: .python,
                filter: "test_visible", completedRounds: edits - 1, applied: written)
            reviewState = .init()
            if !CodingApplePythonRepair.supports(draft) { break }
        }

        let keptVisible = try root.read(tests).text
        let independentURL = grader.url.appendingPathComponent("independent.py")
        let keptIndependent = try String(contentsOf: independentURL, encoding: .utf8)
        let protected = keptVisible.utf8.elementsEqual(visible.utf8) && keptIndependent.utf8.elementsEqual(independent.utf8)
        try #require(protected)
        let grade = try await ProjectProcess(executable: "/usr/bin/python3",
            arguments: ["-I", "-B", independentURL.path, project.url.appendingPathComponent(editable).path],
            directory: grader.url, timeout: 15, byteLimit: 32 * 1024).run()
        let visiblePassed = latest.confirmedSuccess && latest.execution == .positive(3)
        // Read the unittest footer, never a substring of a larger test count.
        let ranGrader = independentTestCount > 0 && grade.text.split(whereSeparator: \.isNewline).contains {
            $0.hasPrefix("Ran \(independentTestCount) tests in ")
        }
        let independentPassed = grade.status == 0 && ranGrader
        let usage = model.usage.snapshot()
        let counts = try #require(usage.routes.first(where: { $0.route == .apple })?.day)
        let terminals = counts.requests - counts.inFlight
        let elapsed = start.duration(to: .now).components
        let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
        let infrastructure = protected && latest.execution == .positive(3) && ranGrader
            && counts.requests == usage.day.requests && counts.requests == rounds
            && terminals == rounds && counts.completed == returned && model.usage.issue == nil
        let solved = infrastructure && visiblePassed && independentPassed && edits > 0 && returned > 0
        let result = AppleRepairReceipt(task: id, infrastructurePassed: infrastructure, solved: solved,
            attemptedRounds: rounds, meteredAttempts: counts.requests, returnedResults: returned,
            terminalReceipts: terminals, reviewedEdits: edits, timeoutDeclines: timeouts,
            outputDeclines: limits, visiblePassed: visiblePassed, independentPassed: independentPassed,
            protectedUnchanged: protected,
            protectedSHA256: IsolatedPythonLimits.digest(Data(keptVisible.utf8) + Data(keptIndependent.utf8)),
            finalImplementationSHA256: IsolatedPythonLimits.digest(Data(try root.read(editable).text.utf8)),
            elapsedSeconds: seconds, reportedInputTokens: counts.knownInputTokens ?? 0, reportedOutputTokens: counts.knownOutputTokens ?? 0,
            unknownInputRequests: counts.unknownInputRequests, unknownOutputRequests: counts.unknownOutputRequests)
        print("CHIPMUNK_BENCHMARK_RESULT:" + String(decoding: try JSONEncoder().encode(result), as: UTF8.self))
        #expect(infrastructure)
    }
}
