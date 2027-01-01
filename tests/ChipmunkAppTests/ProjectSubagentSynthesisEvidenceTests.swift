import Foundation
import Testing
@testable import ChipmunkApp

@MainActor
struct ProjectSubagentSynthesisEvidenceTests {
    private struct Reply: Encodable {
        let summary: String
        let findings: [ProjectSubagentClaim]
    }

    @Test func insufficientBudgetReportsOmittedBlockersBeforeAnyOptionalFindingOrSummary() throws {
        let fixture = ScratchProject()
        defer { fixture.cleanup() }
        try fixture.write("A.swift", (1...5).map { "let marker\($0) = \($0)" }.joined(separator: "\n"))
        let root = try ProjectFolderScope(fixture.url)
        let source = try root.read("A.swift")
        let roles: [ProjectSubagentRole] = [.reviewer, .tester]
        var results: [ProjectSubagentResult] = []
        for (roleIndex, role) in roles.enumerated() {
            let claims = (1...5).map { index in
                ProjectSubagentClaim(file: 1, quote: "let marker\(index) = \(index)",
                    priority: roleIndex == 0 && index == 1 ? .suggestion : .blocker,
                    title: roleIndex == 0 && index == 1 ? "OPTIONAL_LOW_PRIORITY" : "Blocker \(roleIndex)-\(index)",
                    detail: String(repeating: "critical detail ", count: 67), check: String(repeating: "confirm boundary ", count: 20))
            }
            let raw = String(decoding: try JSONEncoder().encode(Reply(summary: "OPTIONAL_SUMMARY", findings: claims)), as: UTF8.self)
            var result = ProjectSubagentResult(role: role)
            result.state = .complete; result.text = raw
            result.evidence = ProjectSubagentEvidencePacket.evaluate(raw, files: [source])
            try #require(result.evidence?.issue == nil)
            results.append(result)
        }
        let packed = try ProjectSubagentSynthesisEvidence.prepare(completed: results, paths: ["A.swift"])
        let blockers = try #require(packed.receipt.coverage.first(where: { $0.priority == .blocker }))
        let suggestions = try #require(packed.receipt.coverage.first(where: { $0.priority == .suggestion }))
        #expect(blockers.total == 9 && blockers.included > 0)
        #expect(blockers.omitted > 0 || packed.receipt.compactCount > 0)
        #expect(suggestions.total == 1 && suggestions.included == 0 && suggestions.omitted == 1)
        #expect(!packed.quotedEvidence.contains("OPTIONAL_LOW_PRIORITY") && !packed.quotedEvidence.contains("OPTIONAL_SUMMARY"))
        #expect(packed.receipt.includedSummaries == 0)
        #expect(packed.quotedEvidence.contains("Blocker \(blockers.included)/9 included, \(blockers.omitted) omitted"))
        #expect(packed.quotedEvidence.contains(packed.receipt.summary) && packed.quotedEvidence.utf8.count <= packed.receipt.byteBudget)
        #expect(packed.receipt.valid && packed.receipt.included.allSatisfy { $0.priority == .blocker })
        let repeated = try ProjectSubagentSynthesisEvidence.prepare(completed: results, paths: ["A.swift"])
        #expect(packed.quotedEvidence == repeated.quotedEvidence && packed.receipt == repeated.receipt)
    }
}
