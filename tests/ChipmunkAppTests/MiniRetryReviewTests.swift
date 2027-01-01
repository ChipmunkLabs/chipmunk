import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

@MainActor
struct MiniRetryReviewTests {
    @Test func explicitRetryPreservesPartialReceiptAndDoesNotInjectIt() async throws {
        let f = await WorkspaceModelFixture()
        defer { f.cleanup() }
        let m = f.model, team = m.miniChips
        var scout = team.members[0]; scout.modelID = "second"
        try team.save(scout)
        team.draft = "break-stream"
        try team.send(using: m)
        try await f.finish()
        let first = try #require(team.assignments.last)
        #expect(first.turns.map(\.state) == [.complete, .failed])
        #expect(first.turns[0].dispatch?.attempt == 1)
        #expect(first.turns[1].dispatch?.attempt == 1)
        let previousText = first.turns[1].text
        #expect(!previousText.isEmpty)
        let saved = MiniChips(directory: f.directory.appendingPathComponent("team"))
        #expect(saved.assignments.last?.turns[1].text == previousText)
        var sage = team.members[1]; sage.modelID = "second"
        try team.save(sage)
        let count = m.usage.snapshot().day.requests
        #expect(throws: MiniChipIssue.self) { try team.send(using: m, retry: true) }
        #expect(m.usage.snapshot().day.requests == count)
        let stale = try team.prepareRetry(using: m)
        sage.instructions += " An updated instruction."
        try team.save(sage)
        #expect(throws: MiniChipIssue.self) {
            try team.send(using: m, retry: true, reviewedRetry: stale)
        }
        #expect(!m.isGenerating)
        let review = try team.prepareRetry(using: m)
        #expect(review.pending.count == 1 && review.retained.count == 1)
        #expect(review.previousReceipt.turns.first?.text == previousText)
        try team.send(using: m, retry: true, reviewedRetry: review)
        try await f.finish()
        let result = try #require(team.assignments.last)
        #expect(result.turns.allSatisfy { $0.state == .complete })
        #expect(result.turns[0].dispatch == first.turns[0].dispatch)
        #expect(result.turns[1].dispatch?.attempt == 2)
        #expect(result.savedPriorAttempts.count == 1)
        #expect(result.savedPriorAttempts[0].turns[0].text == previousText)
        #expect(result.resultPacket.contains("Previous unsuccessful attempt 1 · not reused"))
        let context = result.context(previous: [], memberID: result.turns[1].memberID)
        #expect(!context.map(\.content).joined().contains(previousText))
        let reopened = MiniChips(directory: f.directory.appendingPathComponent("team"))
        #expect(reopened.assignments.last?.savedPriorAttempts == result.savedPriorAttempts)
        #expect(reopened.assignments.last?.turns[1].dispatch == result.turns[1].dispatch)
    }

    @Test func serialStructuredRetryRequiresExactOriginalRouteAndFreshReview() async throws {
        let f = await WorkspaceModelFixture()
        defer { f.cleanup() }
        let m = f.model, team = m.miniChips
        let plan = MiniTaskPlan(contributors: team.members.map(\.id), synthesizer: nil)
        try team.configurePlan(plan)
        team.draft = "Review a change"
        try team.send(using: m, useStructuredPlan: true, reviewedInitial: team.prepareInitialReview(using: m))
        team.pauseAfterTurn = true
        try await f.finish()
        let original = try #require(team.assignments.last)
        let expected = try #require(m.endpoint)
        #expect(original.executionRouteDigest == MiniTaskPlan.routeDigest(expected.url.absoluteString))
        #expect(original.turns.map(\.state) == [.complete, .stopped])
        #expect(original.turns[0].dispatch != nil && original.turns[1].dispatch == nil)
        let review = try team.prepareRetry(using: m)
        await m.applyEndpoint(LocalAPIEndpoint("http://localhost:1235/v1"), session: f.session)
        #expect(throws: MiniChipIssue.self) { _ = try team.prepareRetry(using: m) }
        #expect(throws: MiniChipIssue.self) {
            try team.send(using: m, retry: true, reviewedRetry: review)
        }
        #expect(!m.isGenerating)
        #expect(team.assignments.last?.resultPacket == original.resultPacket)
        await m.applyEndpoint(expected, session: f.session)
        try team.send(using: m, retry: true, reviewedRetry: team.prepareRetry(using: m))
        try await f.finish()
        let completed = try #require(team.assignments.last)
        #expect(completed.turns.allSatisfy { $0.state == .complete })
        #expect(completed.turns[0].dispatch == original.turns[0].dispatch)
        #expect(completed.turns[1].dispatch?.attempt == 2)
    }

    @Test func recoveryDistinguishesUncertainDispatchedAndNeverDispatchedTurns() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        var archive = MiniChipArchive()
        let route = MiniTaskPlan.routeDigest("http://localhost:1234/v1")
        var task = MiniAssignment(prompt: "Persisted work", turns: archive.members.map { .init($0, fallback: "first") },
                                  attempt: 1, executionRouteDigest: route)
        task.turns[0].state = .responding
        task.turns[0].text = "Exact interrupted output"
        task.turns[0].dispatch = MiniTurnDispatch(attempt: 1, startedAt: Date(), routeDigest: route)
        archive.rooms[MiniChipArchive.teamID] = [task]
        try archive.save(to: directory)
        let savedData = try Data(contentsOf: directory.appendingPathComponent("team.json"))
        let recovered = try MiniChipArchive.load(from: directory)
        let stopped = try #require(recovered.rooms[MiniChipArchive.teamID]?.last)
        #expect(stopped.turns.map(\.state) == [.stopped, .stopped])
        #expect(stopped.turns[0].problem?.contains("may have run") == true)
        #expect(stopped.turns[1].problem?.contains("No request was dispatched") == true)
        #expect(stopped.turns[0].text == task.turns[0].text)
        #expect(try Data(contentsOf: directory.appendingPathComponent("team.json")) == savedData)
        task.turns[0].dispatch = MiniTurnDispatch(attempt: 2, startedAt: Date(), routeDigest: route)
        archive.rooms[MiniChipArchive.teamID] = [task]
        #expect(throws: MiniChipIssue.self) { try archive.save(to: directory) }
        #expect(try Data(contentsOf: directory.appendingPathComponent("team.json")) == savedData)
    }

    @Test func failedDurableSerialClaimSendsNoProviderRequest() async throws {
        let f = await WorkspaceModelFixture()
        defer { f.cleanup() }
        let m = f.model, team = m.miniChips
        let directory = f.directory.appendingPathComponent("team")
        let receipt = directory.appendingPathComponent("team.json")
        let moved = directory.appendingPathComponent("original")
        let sentinel = f.directory.appendingPathComponent("untouched")
        try FileManager.default.createDirectory(at: f.directory, withIntermediateDirectories: true)
        try Data("not an archive".utf8).write(to: sentinel)
        let before = m.usage.snapshot().day.requests
        team.draft = "Do not run until the claim is saved"
        try team.send(using: m)
        // The initial task is accepted synchronously before the main actor
        // yields to the generation. Block only subsequent receipt writes.
        try FileManager.default.moveItem(at: receipt, to: moved)
        try FileManager.default.createSymbolicLink(at: receipt, withDestinationURL: sentinel)
        try await f.finish()
        #expect(m.usage.snapshot().day.requests == before)
        let final = try #require(team.assignments.last)
        #expect(final.turns.allSatisfy { $0.state == .stopped && $0.dispatch == nil })
        #expect(final.turns[0].problem?.contains("No dispatch") == true)
        #expect(team.storageIssue != nil)
        #expect(try Data(contentsOf: sentinel) == Data("not an archive".utf8))
    }

    @Test func boundedRetryHistoryNeverSilentlyEvictsAnEarlierPartial() async throws {
        let f = await WorkspaceModelFixture()
        defer { f.cleanup() }
        let m = f.model, team = m.miniChips
        team.draft = "@Scout break-stream"
        try team.send(using: m)
        try await f.finish()
        #expect(team.assignments.last?.turns.first?.state == .failed)
        for index in 1...MiniAttemptReceipt.capacity {
            let approval = try team.prepareRetry(using: m)
            try team.send(using: m, retry: true, reviewedRetry: approval)
            try await f.finish()
            let result = try #require(team.assignments.last)
            #expect(result.savedPriorAttempts.count == index)
            #expect(result.savedPriorAttempts.allSatisfy { !$0.turns[0].text.isEmpty })
        }
        let before = m.usage.snapshot().day.requests
        let retained = try #require(team.assignments.last)
        #expect(!retained.canPreserveAnotherAttempt)
        #expect(throws: MiniChipIssue.self) { _ = try team.prepareRetry(using: m) }
        #expect(m.usage.snapshot().day.requests == before)
        let reopened = MiniChips(directory: f.directory.appendingPathComponent("team"))
        #expect(reopened.assignments.last?.savedPriorAttempts == retained.savedPriorAttempts)
        #expect(reopened.assignments.last?.attempt == retained.attempt)
        #expect(reopened.assignments.last?.resultPacket == retained.resultPacket)
    }
}
