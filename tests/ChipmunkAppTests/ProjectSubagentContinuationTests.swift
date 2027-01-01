import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

@MainActor
struct ProjectSubagentContinuationTests {
    private func source(_ f: ScratchProject) throws -> (ProjectIndex, ProjectQuestion) {
        try f.write("Source.swift", "let PRIVATE_SOURCE_NOT_ARCHIVED = 1\n")
        let root = try ProjectFolderScope(f.url)
        let index = ProjectIndex(root: root, entries: [ProjectEntry(id: "Source.swift")])
        let request = try ProjectQuestion(question: "Check this constant.", names: ["Source.swift"], index: index)
        return (index, request)
    }

    private func receipt(_ plan: ProjectSubagentPlan, scope: ProjectSubagentScope, model: String = "Fixture") -> ProjectSubagentRecord {
        let created = Date()
        return ProjectSubagentRecord(id: UUID(), scope: scope, created: created, updated: created,
            title: "Review", modelName: model, brief: plan.request.question, paths: plan.request.files.map(\.id),
            results: plan.startingResults(), phase: .working, execution: plan.execution == .serial ? nil : plan.execution,
            sourceReceipts: plan.sourceReceipts, continuation: plan.continuation?.link)
    }

    @Test func continuationReusesCompletedReceiptButNeverSendsPartialOrOldSynthesis() async throws {
        let project = ScratchProject()
        defer { project.cleanup() }
        let (index, request) = try source(project)
        let plan = try ProjectSubagentPlan(request: request, workers: [.investigator, .tester], synthesizes: true)
        let scope = ProjectSubagentScope(root: request.root, endpoint: .onDevice)
        let history = ProjectSubagentHistory(directory: nil)
        let first = ProjectSubagentReview(plan: plan, modelName: "Fixture", history: history, scope: scope)
        await first.run(stillCurrent: { true }, send: { instructions, _, receive in
            if instructions.contains("independent Investigator") { return "ORIGINAL_COMPLETE_RECEIPT" }
            if instructions.contains("independent Test strategist") {
                receive("ORIGINAL_PARTIAL_DO_NOT_SEND")
                throw ProjectProblem("Fixture failure")
            }
            return "OLD_INCOMPLETE_SYNTHESIS_DO_NOT_SEND"
        })
        let origin = try #require(history.report(first.id, in: scope))
        #expect(origin.results.map(\.state) == [.complete, .failed, .complete])
        #expect(origin.canContinue && origin.continuationCallCount == 2)
        let continuation = try ProjectSubagentPlan(continuing: origin, currentScope: scope, modelName: "Fixture", index: index)
        #expect(continuation.callCount == 2)
        #expect(continuation.retainedRoles == [.investigator])
        let resumed = ProjectSubagentReview(plan: continuation, modelName: "Fixture", history: history, scope: scope)
        #expect(resumed.results[0].sameReceipt(as: origin.results[0]))
        #expect(resumed.results[1].id != origin.results[1].id && resumed.results[1].text.isEmpty)
        #expect(resumed.results[2].id != origin.results[2].id && resumed.results[2].text.isEmpty)
        var prompts = [String](), systems = [String]()
        await resumed.run(stillCurrent: { true }, send: { system, prompt, _ in
            systems.append(system); prompts.append(prompt)
            if systems.count == 1 { return "NEW_COMPLETED_TEST_REVIEW" }
            return "NEW_SYNTHESIS"
        })
        #expect(systems.count == 2 && systems[0].contains("Test strategist"))
        #expect(!prompts[0].contains("ORIGINAL_COMPLETE_RECEIPT"))
        #expect(prompts[1].contains("ORIGINAL_COMPLETE_RECEIPT") && prompts[1].contains("NEW_COMPLETED_TEST_REVIEW"))
        #expect(!prompts[1].contains("PRIVATE_SOURCE_NOT_ARCHIVED"))
        #expect(prompts.allSatisfy { !$0.contains("ORIGINAL_PARTIAL_DO_NOT_SEND") && !$0.contains("OLD_INCOMPLETE_SYNTHESIS_DO_NOT_SEND") })
        #expect(resumed.completedCount == 3 && resumed.historySaved)
        let child = try #require(history.report(resumed.id, in: scope))
        #expect(child.continuation?.originID == origin.id)
        #expect(child.continuation?.retainedResultIDs == [origin.results[0].id])
        #expect(child.report.contains("Retained prior completed receipt; no new request was sent"))
        #expect(child.report == resumed.report)
        #expect(!child.canContinue)
        #expect(history.report(first.id, in: scope) == origin)
        // Explicitly deleting the origin does not erase the child's receipts.
        try history.delete(origin.id, in: scope)
        #expect(history.report(child.id, in: scope) == child)
    }

    @Test func recoveredReviewCanBeContinuedOnlyAfterFreshApprovalAndKeepsOriginalFilesPrivate() async throws {
        let project = ScratchProject()
        defer { project.cleanup() }
        let (index, request) = try source(project)
        let endpoint = try #require(LocalAPIEndpoint("http://127.0.0.1:1234/v1"))
        let scope = ProjectSubagentScope(root: request.root, endpoint: endpoint)
        let plan = try ProjectSubagentPlan(request: request, workers: [.reviewer, .tester, .security], synthesizes: true, execution: .two)
        let directory = project.parent.appendingPathComponent("workspace")
        var record = receipt(plan, scope: scope)
        try autoreleasepool {
            let store = ProjectSubagentHistory(directory: directory)
            try store.begin(record)
            record.results[0].state = .complete; record.results[0].text = "Completed reviewer"
            record.results[1].state = .running; record.results[1].text = "uncertain interrupted output"
            record.updated = max(Date(), record.created)
            try store.checkpoint(record)
            // Simulate quiesced process exit before the terminal receipt.
            store.finishReviewLease(record.id)
            withExtendedLifetime(store) {}
        }
        let reopened = ProjectSubagentHistory(directory: directory)
        let origin = try #require(reopened.report(record.id, in: scope))
        #expect(origin.phase == .interrupted && origin.canContinue)
        #expect(origin.results.map(\.state) == [.complete, .interrupted, .interrupted, .interrupted])
        #expect(origin.sourceReceipts == plan.sourceReceipts)
        let stored = try String(contentsOf: directory.appendingPathComponent("code-subagents.json"), encoding: .utf8)
        #expect(!stored.contains("PRIVATE_SOURCE_NOT_ARCHIVED") && !stored.contains(project.url.path) && !stored.contains(endpoint.url.absoluteString))
        let continuation = try ProjectSubagentPlan(continuing: origin, currentScope: scope, modelName: "Fixture", index: index)
        #expect(continuation.callCount == 3 && continuation.parallelLimit == 2)
        let next = ProjectSubagentReview(plan: continuation, modelName: "Fixture", history: reopened, scope: scope)
        var calls = 0, pending: [String] = []
        #expect(reopened.reports(in: scope).count == 1) // constructing a preview never dispatches or reserves
        await next.run(stillCurrent: { true }, send: { system, prompt, _ in
            calls += 1; pending.append(system)
            #expect(!prompt.contains("uncertain interrupted output"))
            return system.contains("Synthesize") ? "fresh synthesis" : "new independent report"
        })
        #expect(calls == 3 && next.historySaved && next.completedCount == 4)
        #expect(!pending.contains(where: { $0.contains("independent Code reviewer") }))
        #expect(reopened.report(record.id, in: scope) == origin)
        #expect(reopened.report(next.id, in: scope)?.phase == .finished)
    }

    @Test func changedSourcesRouteModelOrLegacyReceiptsCannotContinue() async throws {
        let project = ScratchProject(), other = ScratchProject()
        defer { project.cleanup(); other.cleanup() }
        let (index, request) = try source(project)
        let (otherIndex, otherRequest) = try source(other)
        let scope = ProjectSubagentScope(root: request.root, endpoint: .onDevice)
        let plan = try ProjectSubagentPlan(request: request, workers: [.reviewer, .tester], synthesizes: true)
        var origin = receipt(plan, scope: scope)
        for i in origin.results.indices { origin.results[i].state = .interrupted }
        origin.phase = .interrupted
        #expect(origin.canContinue)
        let wrongProject = ProjectSubagentScope(root: otherRequest.root, endpoint: .onDevice)
        let wrongRoute = ProjectSubagentScope(root: request.root, endpoint: try #require(LocalAPIEndpoint("http://127.0.0.1:1234/v1")))
        #expect(throws: ProjectProblem.self) { try ProjectSubagentPlan(continuing: origin, currentScope: wrongProject, modelName: "Fixture", index: otherIndex) }
        #expect(throws: ProjectProblem.self) { try ProjectSubagentPlan(continuing: origin, currentScope: wrongRoute, modelName: "Fixture", index: index) }
        #expect(throws: ProjectProblem.self) { try ProjectSubagentPlan(continuing: origin, currentScope: scope, modelName: "Different model", index: index) }
        var legacy = origin; legacy.sourceReceipts = nil
        #expect(legacy.valid && !legacy.canContinue)
        #expect(throws: ProjectProblem.self) { try ProjectSubagentPlan(continuing: legacy, currentScope: scope, modelName: "Fixture", index: index) }
        let reviewed = try ProjectSubagentPlan(continuing: origin, currentScope: scope, modelName: "Fixture", index: index)
        try project.write("Source.swift", "let PRIVATE_SOURCE_NOT_ARCHIVED = 2\n")
        #expect(throws: ProjectProblem.self) { try ProjectSubagentPlan(continuing: origin, currentScope: scope, modelName: "Fixture", index: index) }
        #expect(throws: ProjectProblem.self) { try reviewed.validateSources() }
    }

    @Test func archiveRejectsForgedOrRemovedOriginalReceiptsAndDoesNotDispatch() async throws {
        let project = ScratchProject()
        defer { project.cleanup() }
        let (index, request) = try source(project)
        let scope = ProjectSubagentScope(root: request.root, endpoint: .onDevice)
        let plan = try ProjectSubagentPlan(request: request, workers: [.reviewer, .tester], synthesizes: false)
        let store = ProjectSubagentHistory(directory: nil)
        var original = receipt(plan, scope: scope)
        try store.begin(original)
        original.results[0].state = .complete; original.results[0].text = "Café" // deliberately composed spelling
        original.results[1].state = .failed
        original.phase = .finished; original.updated = max(Date(), original.created)
        try store.checkpoint(original)
        let continued = try ProjectSubagentPlan(continuing: original, currentScope: scope, modelName: "Fixture", index: index)
        var forged = receipt(continued, scope: scope)
        forged.results[0].text = "Cafe\u{0301}" // canonical equality is not exact byte identity
        #expect(forged.results[0].text == original.results[0].text)
        #expect(throws: ProjectProblem.self) { try store.begin(forged) }
        forged = receipt(continued, scope: scope)
        forged.results[1].state = .complete; forged.results[1].text = "Fake new completion"
        #expect(throws: ProjectProblem.self) { try store.begin(forged) }
        try store.delete(original.id, in: scope)
        let review = ProjectSubagentReview(plan: continued, modelName: "Fixture", history: store, scope: scope)
        var calls = 0
        await review.run(stillCurrent: { true }, send: { _, _, _ in calls += 1; return "not allowed" })
        #expect(calls == 0 && review.historyIssue != nil && !review.historySaved && store.records.isEmpty)
    }

    @Test func serialContinuationCannotSynthesizeWhenAnyRetriedWorkerFails() async throws {
        let project = ScratchProject()
        defer { project.cleanup() }
        let (index, request) = try source(project)
        let scope = ProjectSubagentScope(root: request.root, endpoint: .onDevice)
        let plan = try ProjectSubagentPlan(request: request, workers: [.reviewer, .tester], synthesizes: true)
        let store = ProjectSubagentHistory(directory: nil)
        var prior = receipt(plan, scope: scope)
        try store.begin(prior)
        prior.results[0].state = .complete; prior.results[0].text = "completed"
        prior.results[1].state = .failed; prior.results[2].state = .skipped
        prior.phase = .finished; prior.updated = max(Date(), prior.created)
        try store.checkpoint(prior)
        let continuation = try ProjectSubagentPlan(continuing: prior, currentScope: scope, modelName: "Fixture", index: index)
        let review = ProjectSubagentReview(plan: continuation, modelName: "Fixture", history: store, scope: scope)
        var calls = 0
        await review.run(stillCurrent: { true }, send: { _, _, _ in
            calls += 1; throw ProjectProblem("Still failed")
        })
        #expect(calls == 1 && review.results.map(\.state) == [.complete, .failed, .skipped])
        #expect(review.historySaved && store.report(review.id, in: scope)?.valid == true)
    }

    @Test func exactReviewApprovalInvalidatesChangedChatRouteSourceOrModel() throws {
        let project = ScratchProject()
        defer { project.cleanup() }
        let (index, request) = try source(project)
        let scope = ProjectSubagentScope(root: request.root, endpoint: .onDevice)
        let other = ProjectSubagentScope(root: request.root, endpoint: try #require(LocalAPIEndpoint("http://localhost:1234/v1")))
        let approval = ProjectSubagentApproval(scope: scope, modelName: "Café", sessionID: "session-id", source: index.snapshot)
        #expect(approval.matches(scope: scope, modelName: "Café", sessionID: "session-id", source: index.snapshot))
        #expect(!approval.matches(scope: scope, modelName: "Cafe\u{0301}", sessionID: "session-id", source: index.snapshot))
        #expect(!approval.matches(scope: scope, modelName: "Café", sessionID: "elsewhere", source: index.snapshot))
        #expect(!approval.matches(scope: scope, modelName: "Café", sessionID: "session-id", source: UUID()))
        #expect(!approval.matches(scope: other, modelName: "Café", sessionID: "session-id", source: index.snapshot))
        let original = try request.root.read("Source.swift")
        let changed = ProjectFile(id: original.id, text: original.text.replacingOccurrences(of: "1", with: "2"),
            device: original.device, inode: original.inode, mode: original.mode,
            modifiedSeconds: original.modifiedSeconds, modifiedNanos: original.modifiedNanos)
        #expect(original.byteCount == changed.byteCount)
        #expect(ProjectSubagentSourceReceipt(original) != ProjectSubagentSourceReceipt(changed))
    }

    @Test func oversizedSerialStreamStopsWithoutAcceptingSmallFinalReply() async throws {
        let project = ScratchProject()
        defer { project.cleanup() }
        let (_, request) = try source(project)
        let scope = ProjectSubagentScope(root: request.root, endpoint: .onDevice)
        let plan = try ProjectSubagentPlan(request: request, workers: [.reviewer, .tester], synthesizes: true)
        let store = ProjectSubagentHistory(directory: nil)
        let review = ProjectSubagentReview(plan: plan, modelName: "Fixture", history: store, scope: scope)
        var calls = 0, cancelled = false
        await review.run(stillCurrent: { true }, send: { _, _, receive in
            calls += 1
            receive("bounded partial")
            receive(String(repeating: "x", count: ProjectSubagentReview.resultLimit + 1))
            return "unexpected small final"
        }, cancelActive: { cancelled = true })
        #expect(calls == 1 && cancelled)
        #expect(review.results.map(\.state) == [.failed, .stopped, .stopped])
        #expect(review.results[0].text == "bounded partial" && review.historySaved)
    }

    @Test func sameURLNewClientInvalidatesEphemeralCodeApprovalWithoutChangingHistoricalRoute() async throws {
        let f = ScratchProject(), workspace = await WorkspaceModelFixture()
        defer { f.cleanup(); workspace.cleanup() }
        try f.write("A.swift", "let value = 1")
        let root = try ProjectFolderScope(f.url), index = try await ProjectIndex.load(root)
        let model = workspace.model, endpoint = try #require(model.endpoint)
        let scope = ProjectSubagentScope(root: root, endpoint: endpoint)
        let witness = try #require(model.reviewedLocalClientID)
        let selected = model.selectedModel
        let approval = ProjectSubagentApproval(scope: scope, modelName: selected, sessionID: model.current?.id,
                                                source: index.snapshot, clientID: witness)
        #expect(approval.matches(scope: scope, modelName: selected, sessionID: model.current?.id, source: index.snapshot, clientID: witness))
        let requests = model.usage.snapshot().day.requests
        await model.applyEndpoint(endpoint, apiKey: "", session: workspace.session)
        let current = try #require(model.reviewedLocalClientID)
        #expect(model.endpoint == endpoint && current != witness && model.selectedModel == selected)
        #expect(ProjectSubagentScope(root: root, endpoint: try #require(model.endpoint)) == scope)
        #expect(!approval.matches(scope: scope, modelName: selected, sessionID: model.current?.id, source: index.snapshot, clientID: current))
        #expect(!approval.matches(scope: scope, modelName: selected, sessionID: model.current?.id, source: index.snapshot, clientID: nil))
        let fresh = ProjectSubagentApproval(scope: scope, modelName: selected, sessionID: model.current?.id,
                                             source: index.snapshot, clientID: current)
        #expect(fresh.matches(scope: scope, modelName: selected, sessionID: model.current?.id, source: index.snapshot, clientID: current))
        #expect(model.usage.snapshot().day.requests == requests && !model.isGenerating)
    }

}
