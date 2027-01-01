import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

@MainActor
struct ProjectSubagentEvidenceTests {
    private struct Reply: Codable {
        let summary: String
        let findings: [ProjectSubagentClaim]
    }

    private func claim(_ quote: String, file: Int = 1, title: String = "Inspect the source") -> ProjectSubagentClaim {
        .init(file: file, quote: quote, priority: .concern, title: title,
              detail: "Consider a focused correction.", check: "Add a regression test.")
    }

    private func response(_ findings: [ProjectSubagentClaim]) throws -> String {
        String(decoding: try JSONEncoder().encode(Reply(summary: "Review summary", findings: findings)), as: UTF8.self)
    }

    private func project(_ fixture: ScratchProject, twoFiles: Bool = false) throws -> (ProjectIndex, ProjectQuestion) {
        try fixture.write("Source.swift", "// line one\r\nlet unique = 7\r\nlet repeated = 1\r\nlet repeated = 1\r\nlet café = 5\r\n")
        if twoFiles { try fixture.write("Tests.swift", "let verification = true\n") }
        let root = try ProjectFolderScope(fixture.url)
        var entries = [ProjectEntry(id: "Source.swift")]
        if twoFiles { entries.append(.init(id: "Tests.swift")) }
        let index = ProjectIndex(root: root, entries: entries)
        let question = try ProjectQuestion(question: "Repair a failing regression.", names: Set(entries.map(\.id)), index: index)
        return (index, question)
    }

    @Test func locatesUniqueVerbatimQuotesAndSeparatesAbsentAmbiguousAndUnavailableSource() throws {
        let fixture = ScratchProject()
        defer { fixture.cleanup() }
        let (_, request) = try project(fixture)
        let raw = try response([
            claim("let unique = 7\r\nlet repeated = 1", title: "Multiline excerpt"),
            claim("let repeated = 1", title: "Repeated excerpt"),
            claim("let cafe\u{0301} = 5", title: "Different UTF-8 bytes"),
            claim("invented quote", file: 2, title: "Unavailable manifest entry"),
            claim("let café = 5", title: "Exact Unicode excerpt")
        ])
        let packet = ProjectSubagentEvidencePacket.evaluate("```json\n" + raw + "\n```", files: request.files)
        #expect(packet.issue == nil && packet.matchedCount == 2)
        #expect(packet.findings.map(\.location) == [.matched(firstLine: 2, lastLine: 3), .ambiguous, .absent, .unavailableFile, .matched(firstLine: 5, lastLine: 5)])
        #expect(packet.valid(raw: raw, paths: ["Source.swift"]))
        let report = packet.report(raw: raw, paths: ["Source.swift"])
        #expect(report.contains("Source.swift:2–3") && report.contains("Source.swift:5"))
        #expect(report.contains("excerpt not found") && report.contains("occurs more than once"))
        #expect(report.contains("Unreviewed file #2") && report.contains("not model conclusions"))
    }

    @Test func malformedOrDuplicateFindingsRemainRawAndAreNotPromoted() throws {
        let fixture = ScratchProject()
        defer { fixture.cleanup() }
        let (_, request) = try project(fixture)
        let good = try response([claim("let unique = 7")])
        let invalid = [
            "Extra prose\n" + good,
            good.replacingOccurrences(of: "\"summary\":", with: "\"tool\":\"run\",\"summary\":"),
            try response([claim("let unique = 7"), claim("let unique = 7")]),
            try response([claim("let unique = 7", file: 0)]),
            try response([claim("\nlet unique = 7")]),
            try response([claim("let unique = 7", title: String(repeating: "x", count: 161))])
        ]
        for raw in invalid {
            let packet = ProjectSubagentEvidencePacket.evaluate(raw, files: request.files)
            #expect(packet.issue != nil && packet.findings.isEmpty)
            #expect(packet.report(raw: raw, paths: ["Source.swift"]).contains(raw))
            #expect(packet.valid(raw: raw, paths: ["Source.swift"]))
        }
        let empty = try response([])
        #expect(ProjectSubagentEvidencePacket.evaluate(empty, files: request.files).issue == nil)
    }

    @Test func structuredReviewFailsMalformedWorkerAndExplicitContinuationRetriesOnlyThatRole() async throws {
        let fixture = ScratchProject()
        defer { fixture.cleanup() }
        let (index, request) = try project(fixture)
        let scope = ProjectSubagentScope(root: request.root, endpoint: .onDevice)
        let plan = try ProjectSubagentPlan(request: request, workers: [.reviewer, .tester], synthesizes: true, format: .sourceLocated)
        let store = ProjectSubagentHistory(directory: nil)
        let first = ProjectSubagentReview(plan: plan, modelName: "Fixture", history: store, scope: scope)
        let valid = try response([claim("let unique = 7")])
        var count = 0
        await first.run(stillCurrent: { true }, send: { system, prompt, _ in
            count += 1
            #expect(system.contains("JSON object") && prompt.contains("File 1 · Source.swift"))
            return count == 1 ? valid : "MALFORMED_FIRST_TESTER"
        })
        #expect(count == 2 && first.historySaved)
        #expect(first.results.map(\.state) == [.complete, .failed, .skipped])
        let origin = try #require(store.report(first.id, in: scope))
        #expect(origin.results[0].evidence?.matchedCount == 1)
        #expect(origin.results[1].evidence?.issue != nil && origin.canContinue)
        let nextPlan = try ProjectSubagentPlan(continuing: origin, currentScope: scope, modelName: "Fixture", index: index)
        #expect(nextPlan.format == .sourceLocated && nextPlan.callCount == 2)
        let next = ProjectSubagentReview(plan: nextPlan, modelName: "Fixture", history: store, scope: scope)
        var prompts: [String] = []
        await next.run(stillCurrent: { true }, send: { system, prompt, _ in
            prompts.append(prompt)
            if system.contains("Synthesize") {
                #expect(prompt.contains("exact excerpt located") && prompt.contains("Source.swift:2"))
                #expect(!prompt.contains("MALFORMED_FIRST_TESTER"))
                return "Fresh synthesis, review only."
            }
            return valid
        })
        #expect(prompts.count == 2 && next.historySaved && next.completedCount == 3)
        let child = try #require(store.report(next.id, in: scope))
        #expect(child.valid && child.reviewFormat == .sourceLocated)
        #expect(child.report.contains("Source-location check: 1 of 1") && child.report.contains("Retained prior completed receipt"))
        #expect(store.report(first.id, in: scope) == origin)
    }

    @Test func handoffRequiresExplicitGoalSelectedReviewedFilesAndFreshAllOriginalSources() async throws {
        let fixture = ScratchProject()
        defer { fixture.cleanup() }
        let (index, request) = try project(fixture, twoFiles: true)
        let plan = try ProjectSubagentPlan(request: request, workers: [.reviewer, .tester], synthesizes: false, format: .sourceLocated)
        let review = ProjectSubagentReview(plan: plan, modelName: "Fixture")
        let response = try response([claim("let unique = 7", title: "Check unique constant"), claim("invented quote", title: "Unsupported claim")])
        await review.run(stillCurrent: { true }, send: { _, _, _ in response })
        let context = try ProjectSubagentHandoffContext(review: review, index: index)
        #expect(context.findings.count == 2) // only one located finding from each independent role
        let selected = Set([try #require(context.findings.first?.id)])
        let goal = try context.suggestedGoal(for: selected)
        #expect(goal.contains("Check unique constant") && !goal.contains("Unsupported claim"))
        #expect(throws: ProjectProblem.self) { try context.handoff(goal: goal, names: ["Tests.swift"], selected: selected, index: index) }
        let forged = ProjectSubagentHandoffContext.Finding.ID(receipt: UUID(), finding: 1)
        #expect(throws: ProjectProblem.self) { try context.handoff(goal: goal, names: ["Source.swift"], selected: [forged], index: index) }
        let handoff = try context.handoff(goal: "Owner approves fresh goal", names: ["Source.swift"], selected: selected, index: index)
        #expect(handoff.goal == "Owner approves fresh goal" && handoff.names == ["Source.swift"])
        try handoff.validate(in: index)
        #expect(try request.root.read("Source.swift").sameVersion(as: request.files[0]))
        // Even an unselected original evidence source changing invalidates
        // a handoff: findings might have depended on its original snapshot.
        try fixture.write("Tests.swift", "let verification = false\n")
        #expect(throws: ProjectProblem.self) { try context.handoff(goal: goal, names: ["Source.swift"], selected: selected, index: index) }
    }

    @Test func historicalHandoffRecomputesExactQuoteInsteadOfTrustingStoredLocation() throws {
        let fixture = ScratchProject()
        defer { fixture.cleanup() }
        let (index, request) = try project(fixture)
        let scope = ProjectSubagentScope(root: request.root, endpoint: .onDevice)
        let raw = try response([claim("not in source", title: "Forged location")])
        let packet = ProjectSubagentEvidencePacket.evaluate(raw, files: request.files)
        let finding = try #require(packet.findings.first)
        let forgedPacket = ProjectSubagentEvidencePacket(summary: packet.summary,
            findings: [.init(id: finding.id, claim: finding.claim, location: .matched(firstLine: 2, lastLine: 2))], issue: nil)
        let created = Date()
        var first = ProjectSubagentResult(role: .reviewer)
        first.text = raw; first.state = .complete; first.evidence = forgedPacket
        var second = ProjectSubagentResult(role: .tester); second.state = .failed
        let record = ProjectSubagentRecord(id: UUID(), scope: scope, created: created, updated: created,
            title: "Historical report", modelName: "Fixture", brief: request.question, paths: ["Source.swift"],
            results: [first, second], phase: .finished, sourceReceipts: request.files.map(ProjectSubagentSourceReceipt.init),
            reviewFormat: .sourceLocated)
        #expect(record.valid) // location is an archived observation, not proof of current source
        let context = try ProjectSubagentHandoffContext(record: record, scope: scope, index: index)
        #expect(context.findings.isEmpty)
        let forgedID = ProjectSubagentHandoffContext.Finding.ID(receipt: first.id, finding: 1)
        #expect(throws: ProjectProblem.self) { try context.handoff(goal: "Task", names: ["Source.swift"], selected: [forgedID], index: index) }
        try fixture.write("Source.swift", "let changed = 9\n")
        #expect(throws: ProjectProblem.self) { try ProjectSubagentHandoffContext(record: record, scope: scope, index: index) }
    }
}
