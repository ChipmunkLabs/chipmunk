import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

@MainActor
struct ProjectSubagentSourceAuthorityTests {
    @Test func newlyIgnoredExactSourceCannotDispatchEvenThoughItsBytesAndIndexSnapshotAreUnchanged() async throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        try f.write("A.swift", "let visible = 1")
        _ = try await f.git(["init", "-q"])
        let root = try ProjectFolderScope(f.url)
        let index = try await ProjectIndex.load(root)
        try #require(index.entries.contains(where: { $0.id == "A.swift" }))
        let authority = try ProjectSubagentSourceAuthority(index: index, names: ["A.swift"])
        try await authority.validate()
        let request = try ProjectQuestion(question: "Review exact source", names: ["A.swift"], index: index)
        let plan = try ProjectSubagentPlan(request: request, workers: [.reviewer, .tester], synthesizes: true, sourceAuthority: authority)
        // The owner originally selected an untracked visible file; changing
        // only Git eligibility must revoke the previous disclosure preview.
        try f.write(".gitignore", "A.swift\n")
        #expect(try root.read("A.swift").sameVersion(as: request.files[0]))
        await #expect(throws: ProjectProblem.self) { try await authority.validate() }
        let scope = ProjectSubagentScope(root: root, endpoint: .onDevice)
        let history = ProjectSubagentHistory(directory: nil)
        let review = ProjectSubagentReview(plan: plan, modelName: "Fixture", history: history, scope: scope)
        var calls = 0
        await review.run(stillCurrent: { true }, send: { _, _, _ in calls += 1; return "NEVER_SEND_STALE_SOURCE" })
        #expect(calls == 0 && !review.historySaved && history.reports(in: scope).isEmpty)
    }

    @Test func eligibilityChangeAfterAReportedRoleStopsAllLaterCallsAndSynthesis() async throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        try f.write("A.swift", "let visible = 1")
        _ = try await f.git(["init", "-q"])
        let root = try ProjectFolderScope(f.url)
        let index = try await ProjectIndex.load(root)
        let authority = try ProjectSubagentSourceAuthority(index: index, names: ["A.swift"])
        try await authority.validate()
        let request = try ProjectQuestion(question: "Review exact source", names: ["A.swift"], index: index)
        let plan = try ProjectSubagentPlan(request: request, workers: [.reviewer, .tester], synthesizes: true, sourceAuthority: authority)
        let scope = ProjectSubagentScope(root: root, endpoint: .onDevice)
        let history = ProjectSubagentHistory(directory: nil)
        let review = ProjectSubagentReview(plan: plan, modelName: "Fixture", history: history, scope: scope)
        var calls = 0
        await review.run(stillCurrent: { true }, send: { _, _, receive in
            calls += 1
            receive("Partial worker evidence")
            try f.write(".gitignore", "A.swift\n")
            return "Previously approved worker returned"
        })
        #expect(calls == 1 && review.completedCount == 0)
        #expect(review.results.dropFirst().allSatisfy { $0.state == .stopped || $0.state == .skipped })
        #expect(review.results[0].state != .complete)
        #expect(review.historySaved && history.report(review.id, in: scope)?.completedCount == 0)
        #expect(try root.read("A.swift").sameVersion(as: request.files[0]))
    }
}
