import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

@MainActor
struct ProjectSubagentCandidateAgreementTests {
    @Test func independentAlternativesCompareExactSameConflictingAndDisjointChangesWithoutMerge() async throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        try f.write("A.swift", "let a = 1")
        try f.write("B.swift", "let b = 1")
        try f.write("C.swift", "let c = 1")
        let root = try ProjectFolderScope(f.url)
        let index = ProjectIndex(root: root, entries: ["A.swift", "B.swift", "C.swift"].map { .init(id: $0) })
        let scope = ProjectSubagentScope(root: root, endpoint: .onDevice)
        let request = try ProjectQuestion(question: "Compare alternatives", names: ["A.swift", "B.swift", "C.swift"], index: index)
        let plan = try ProjectSubagentPlan(request: request, workers: [.investigator, .reviewer, .tester, .maintainer],
                                           synthesizes: false, format: .patchCandidates)
        let replies = [
            #"[{"number":1,"old":"let a = 1","new":"let a = 2"},{"number":2,"old":"let b = 1","new":"let b = 2"}]"#,
            #"[{"number":1,"old":"let a = 1","new":"let a = 2"},{"number":2,"old":"let b = 1","new":"let b = 3"},{"number":3,"old":"let c = 1","new":"let c = 2"}]"#,
            #"[ {"number":2,"old":"let b = 1","new":"let b = 2"}, {"number":1,"old":"let a = 1","new":"let a = 2"} ]"#,
            #"[{"number":3,"old":"let c = 1","new":"let c = 9"}]"#
        ]
        let history = ProjectSubagentHistory(directory: f.parent.appendingPathComponent("history"))
        let review = ProjectSubagentReview(plan: plan, modelName: "Fixture", history: history, scope: scope)
        var calls = 0
        await review.run(stillCurrent: { true }, send: { _, _, receive in
            let reply = replies[calls]; calls += 1; receive(reply); return reply
        })
        let report = try history.currentReportForEvidence(review.id, in: scope)
        let context = try ProjectSubagentCandidateContext(record: report, scope: scope, index: index)
        #expect(calls == 4 && context.candidates.count == 4)
        let first = context.candidates[0], second = context.candidates[1], third = context.candidates[2], fourth = context.candidates[3]
        #expect(first.raw != third.raw)
        let exact = try #require(context.agreement.pair(first.id, third.id))
        #expect(exact.exactSameCandidate)
        #expect(exact.identicalPaths == ["A.swift", "B.swift"])
        #expect(context.agreement.identicalPeers(for: first.id) == [third.id])
        let conflicting = try #require(context.agreement.pair(first.id, second.id))
        #expect(!conflicting.exactSameCandidate && !conflicting.disjoint)
        #expect(conflicting.identicalPaths == ["A.swift"])
        #expect(conflicting.conflictingPaths == ["B.swift"])
        #expect(conflicting.onlyFirstPaths.isEmpty && conflicting.onlySecondPaths == ["C.swift"])
        let disjoint = try #require(context.agreement.pair(first.id, fourth.id))
        #expect(disjoint.disjoint && disjoint.onlyFirstPaths == ["A.swift", "B.swift"] && disjoint.onlySecondPaths == ["C.swift"])
        #expect(context.agreement.pair(first.id, first.id) == nil)
        let fresh = try context.recheck(second.id, in: index, currentScope: scope)
        #expect(fresh.map(\.file.id) == ["A.swift", "B.swift", "C.swift"])
        #expect(fresh.first(where: { $0.file.id == "B.swift" })?.replacement == "let b = 3")
        #expect(try root.read("A.swift").text == "let a = 1")
        #expect(try root.read("B.swift").text == "let b = 1")
        #expect(try root.read("C.swift").text == "let c = 1")
        try f.write("A.swift", "let a = 4")
        #expect(throws: ProjectProblem.self) { _ = try context.recheck(first.id, in: index, currentScope: scope) }
    }
}
