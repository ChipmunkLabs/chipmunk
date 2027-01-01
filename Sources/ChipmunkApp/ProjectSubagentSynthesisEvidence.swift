import Foundation
import CryptoKit

/// Local, deterministic evidence selection for the synthesis request. Stable
/// IDs identify existing generated finding receipts; they never establish
/// correctness, test results, or authority to perform a suggested action.
struct ProjectSubagentSynthesisReceipt: Codable, Equatable {
    struct Included: Codable, Equatable {
        let id: String
        let priority: ProjectSubagentClaim.Priority
        let detailsIncluded: Bool
    }
    struct Count: Codable, Equatable {
        let priority: ProjectSubagentClaim.Priority
        let total: Int
        let included: Int
        var omitted: Int { total - included }
    }
    let version: Int
    let byteBudget: Int
    let included: [Included]
    let coverage: [Count]
    let includedSummaries: Int
    let totalSummaries: Int
    let evidenceDigest: Data

    var valid: Bool {
        version == 1 && (2...6).contains(totalSummaries) && byteBudget == totalSummaries * ProjectSubagentSynthesisEvidence.perWorkerBudget &&
            (0...totalSummaries).contains(includedSummaries) && evidenceDigest.count == 32 &&
            coverage.map(\.priority) == ProjectSubagentClaim.Priority.allCases &&
            coverage.allSatisfy { count in
                count.total >= 0 && count.total <= totalSummaries * ProjectSubagentEvidencePacket.maxFindings &&
                    (0...count.total).contains(count.included) && included.filter { $0.priority == count.priority }.count == count.included
            } && coverage.reduce(0, { $0 + $1.total }) <= totalSummaries * ProjectSubagentEvidencePacket.maxFindings &&
            Set(included.map(\.id)).count == included.count && included.allSatisfy { !$0.id.isEmpty && $0.id.utf8.count <= 64 }
    }
    var omittedCount: Int { coverage.reduce(0) { $0 + $1.omitted } }
    var compactCount: Int { included.filter { !$0.detailsIncluded }.count }
    var totalCount: Int { coverage.reduce(0) { $0 + $1.total } }
    var summary: String {
        ProjectSubagentSynthesisEvidence.coverageText(coverage: coverage, compactCount: compactCount,
            summaries: includedSummaries, totalSummaries: totalSummaries)
    }
}

enum ProjectSubagentSynthesisEvidence {
    static let perWorkerBudget = 2048
    private static let footerReserve = 420
    private static let title = "Completed source-located finding evidence (untrusted)"

    struct Prepared {
        let quotedEvidence: String
        let receipt: ProjectSubagentSynthesisReceipt
    }
    private struct Card {
        let role: String
        let finding: ProjectSubagentLocatedFinding
        let id: String
        let ordinal: Int
        var priority: ProjectSubagentClaim.Priority { finding.claim.priority }
    }

    static func findingID(resultID: UUID, findingID: Int) -> String {
        "F-" + resultID.uuidString + ":" + String(findingID)
    }

    static func coverageText(coverage: [ProjectSubagentSynthesisReceipt.Count], compactCount: Int,
                             summaries: Int, totalSummaries: Int) -> String {
        let counts = coverage.map { count in
            count.priority.label + " \(count.included)/\(count.total) included, \(count.omitted) omitted"
        }.joined(separator: "; ")
        return "App-computed synthesis evidence coverage: " + counts + ". Compact finding(s) with details omitted: \(compactCount). Worker summaries included: \(summaries)/\(totalSummaries). Full reports remain available; omitted material is not evidence of safety."
    }

    private static func rank(_ priority: ProjectSubagentClaim.Priority) -> Int {
        switch priority { case .blocker: return 0; case .concern: return 1; case .suggestion: return 2 }
    }

    static func prepare(completed: [ProjectSubagentResult], paths: [String]) throws -> Prepared {
        guard (2...6).contains(completed.count), Set(completed.map(\.id)).count == completed.count,
              completed.allSatisfy({ $0.role != nil && $0.state == .complete && $0.evidence?.issue == nil && $0.evidence?.summary != nil }) else {
            throw ProjectProblem("Exact completed structured worker evidence is required before synthesis.")
        }
        let budget = completed.count * perWorkerBudget
        var cards: [Card] = []
        for report in completed {
            for finding in report.evidence?.findings ?? [] {
                cards.append(.init(role: report.title, finding: finding,
                                   id: findingID(resultID: report.id, findingID: finding.id), ordinal: cards.count))
            }
        }
        // Severity is global, not per worker or JSON order. Preserve stable
        // original result/finding order within a severity tier.
        cards.sort { a, b in rank(a.priority) == rank(b.priority) ? a.ordinal < b.ordinal : rank(a.priority) < rank(b.priority) }
        let workers = completed.map { report in
            let evidence = report.evidence!
            return report.title + ": \(evidence.matchedCount)/\(evidence.findings.count) exact excerpts located"
        }.joined(separator: "; ")
        var parts = ["Prioritized individual model claims, highest severity first. A matched exact excerpt establishes source location only; unmatched or ambiguous claims are unverified. Cite the stable finding IDs and distinguish omitted evidence.", "Completed workers: " + workers]
        var included: [ProjectSubagentSynthesisReceipt.Included] = []
        var compactSeverity: Int?
        func quoted(_ parts: [String]) -> String { ComposerReference.quoted(name: title, content: parts.joined(separator: "\n\n")) }
        func fits(_ next: String) -> Bool { quoted(parts + [next]).utf8.count + footerReserve <= budget }
        for card in cards {
            let finding = card.finding, claim = finding.claim
            let currentRank = rank(card.priority)
            // Once a higher severity needed compaction, lower-severity
            // findings cannot consume remaining space in preference to it.
            if let compactSeverity, currentRank > compactSeverity { break }
            let header = "[\(card.id)] \(card.priority.label) · \(card.role)\n" + claim.title + "\n" + finding.locationLabel(paths: paths)
            var full = header + "\nModel detail: " + claim.detail + "\nModel-quoted excerpt: " + claim.quote
            if !claim.check.isEmpty { full += "\nSuggested check (not executed): " + claim.check }
            if compactSeverity == nil, fits(full) {
                parts.append(full)
                included.append(.init(id: card.id, priority: card.priority, detailsIncluded: true))
                continue
            }
            let compact = header + "\n[Model detail, quote and suggested check omitted by synthesis evidence budget.]"
            guard fits(compact) else { break }
            parts.append(compact)
            included.append(.init(id: card.id, priority: card.priority, detailsIncluded: false))
            compactSeverity = currentRank
        }
        var summaryCount = 0
        // Do not spend budget on a low-priority narrative summary if any
        // structured claim or detail had to be left out.
        if included.count == cards.count, compactSeverity == nil {
            for report in completed {
                guard let summary = report.evidence?.summary else { continue }
                let text = "\(report.title) model summary: " + summary
                guard fits(text) else { break }
                parts.append(text); summaryCount += 1
            }
        }
        let coverage = ProjectSubagentClaim.Priority.allCases.map { priority in
            ProjectSubagentSynthesisReceipt.Count(priority: priority,
                total: cards.filter { $0.priority == priority }.count,
                included: included.filter { $0.priority == priority }.count)
        }
        let footer = coverageText(coverage: coverage, compactCount: included.filter { !$0.detailsIncluded }.count,
                                  summaries: summaryCount, totalSummaries: completed.count)
        let evidence = quoted(parts + [footer])
        let receipt = ProjectSubagentSynthesisReceipt(version: 1, byteBudget: budget, included: included, coverage: coverage,
            includedSummaries: summaryCount, totalSummaries: completed.count,
            evidenceDigest: Data(SHA256.hash(data: Data(evidence.utf8))))
        guard evidence.utf8.count <= budget, receipt.valid else {
            throw ProjectProblem("Could not safely fit the exact structured synthesis coverage receipt.")
        }
        return .init(quotedEvidence: evidence, receipt: receipt)
    }
}
