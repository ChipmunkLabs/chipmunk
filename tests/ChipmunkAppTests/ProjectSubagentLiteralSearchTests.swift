import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

@MainActor
struct ProjectSubagentLiteralSearchTests {
    private let reply = #"{"summary":"PRIOR_RAW_SUMMARY_NOT_FORWARDED","findings":[],"searchRequests":[{"query":"calculateFee","reason":"PRIOR_QUERY_REASON_NOT_FORWARDED"}]}"#

    private func sourceReport(fixture: ScratchProject, index: ProjectIndex, history: ProjectSubagentHistory,
                              names: Set<String> = ["A.swift"]) async throws -> (ProjectSubagentRecord, ProjectSubagentScope) {
        let scope = ProjectSubagentScope(root: index.root, endpoint: .onDevice)
        let authority = try ProjectSubagentSourceAuthority(index: index, names: names)
        try await authority.validate()
        let request = try ProjectQuestion(question: "Find the missing relevant implementation", names: names, index: index)
        let plan = try ProjectSubagentPlan(request: request, workers: [.reviewer, .tester], synthesizes: false,
                                          format: .sourceLocated, sourceAuthority: authority)
        let review = ProjectSubagentReview(plan: plan, modelName: "Fixture", history: history, scope: scope)
        await review.run(stillCurrent: { true }, send: { _, _, _ in reply })
        return (try history.currentReportForEvidence(review.id, in: scope), scope)
    }

    @Test func literalSearchOnlyOwnerSelectedScopeThenFreshExactPathReviewBindsParentAndNoPriorText() async throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        try f.write("A.swift", "let fee = calculateFee(3)")
        try f.write("B.swift", "// implementation\nfunc calculateFee(_ amount: Int) -> Int { amount + 1 }")
        try f.write("C.swift", "EXPLICITLY_SCANNED_BUT_NO_MATCH")
        try f.write("Unselected.swift", "calculateFee UNSELECTED_SECRET_MARKER")
        try f.write("Hidden.swift", "calculateFee IGNORED_SECRET_MARKER")
        try f.write(".gitignore", "Hidden.swift\n")
        _ = try await f.git(["init", "-q"])
        let root = try ProjectFolderScope(f.url), index = try await ProjectIndex.load(root)
        let history = ProjectSubagentHistory(directory: f.parent.appendingPathComponent("search-history"))
        let (parent, scope) = try await sourceReport(fixture: f, index: index, history: history)
        #expect(parent.completedCount == 2 && parent.completedWorkers.allSatisfy { $0.evidence?.schemaVersion == 4 })
        let setup = try ProjectSubagentExpandedSetup(from: parent, currentScope: scope, index: index)
        let suggestion = try #require(setup.querySuggestions.first)
        #expect(suggestion.available && setup.suggestions.isEmpty && setup.names == ["A.swift"])
        #expect(throws: ProjectProblem.self) {
            _ = try ProjectSubagentLiteralSearchPlan(origin: parent, resultID: suggestion.resultID, number: suggestion.requestNumber,
                    request: suggestion.request, currentScope: scope, index: index, selected: ["Hidden.swift"])
        }
        let plan = try ProjectSubagentLiteralSearchPlan(origin: parent, resultID: suggestion.resultID, number: suggestion.requestNumber,
                request: suggestion.request, currentScope: scope, index: index, selected: ["B.swift", "C.swift"])
        // Merely constructing the suggestion and search plan cannot produce
        // a model call or a new durable report. The owner now explicitly runs.
        #expect(history.reports(in: scope).count == 1)
        let receipt = try await ProjectSubagentLiteralSearchReceipt.scan(plan)
        #expect(receipt.hits.map(\.source.path) == ["B.swift"] && receipt.hits.first?.line == 2)
        #expect(receipt.scannedCount == 2 && receipt.skippedCount == 0 && receipt.notScanned == 0 && !receipt.partial)
        #expect(receipt.hits[0].matches(try root.read("B.swift"), query: suggestion.request.query))
        let exactReadBudget = try root.read("B.swift").byteCount * 2 + root.read("C.swift").byteCount
        #expect(receipt.bytesRead == exactReadBudget) // includes the exact post-scan hit recheck
        #expect(!receipt.hits[0].excerpt.contains("UNSELECTED_SECRET_MARKER"))
        let selection = try ProjectSubagentSearchSelection(receipt: receipt, paths: ["B.swift"])
        let names: Set<String> = ["A.swift", "B.swift"]
        let preparedDraft = try ProjectSubagentInvestigationDraft.prepare(setup: setup, selected: names,
            index: index, scope: scope, searchSelections: [selection])
        let draft = try #require(preparedDraft)
        let question = try ProjectQuestion(question: setup.brief, names: names, index: index)
        let link = try draft.link(for: question, history: history, index: index, scope: scope)
        #expect(link.acceptedRequests.isEmpty && link.searches.count == 1 && link.acceptedPaths == ["B.swift"])
        let exactHit = ProjectSubagentSourceReceipt(try root.read("B.swift"))
        #expect(link.matches(parent) && link.searches[0].source == exactHit)
        let authority = try ProjectSubagentSourceAuthority(index: index, names: names)
        let followupPlan = try ProjectSubagentPlan(request: question, workers: [.reviewer, .tester], synthesizes: false,
                                                format: .sourceLocated, investigation: link, sourceAuthority: authority)
        let next = ProjectSubagentReview(plan: followupPlan, modelName: "Fixture", history: history, scope: scope)
        var calls = 0
        await next.run(stillCurrent: { true }, send: { _, prompt, _ in
            calls += 1
            #expect(prompt.contains("func calculateFee"))
            #expect(!prompt.contains("PRIOR_RAW_SUMMARY_NOT_FORWARDED") && !prompt.contains("PRIOR_QUERY_REASON_NOT_FORWARDED"))
            #expect(!prompt.contains("UNSELECTED_SECRET_MARKER") && !prompt.contains("IGNORED_SECRET_MARKER") && !prompt.contains("EXPLICITLY_SCANNED_BUT_NO_MATCH"))
            return #"{"summary":"Fresh exact follow-up","findings":[]}"#
        })
        let retained = try history.currentReportForEvidence(next.id, in: scope)
        #expect(calls == 2 && retained.investigationLink == link && retained.matchesInvestigationParent(parent))
        let reopened = ProjectSubagentHistory(directory: f.parent.appendingPathComponent("search-history"))
        #expect(reopened.report(retained.id, in: scope)?.investigationLink == link)
        // A changed hit is stale even if it still contains the same symbol.
        try f.write("B.swift", "// changed\nfunc calculateFee(_ amount: Int) -> Int { amount + 2 }")
        let updated = try ProjectQuestion(question: setup.brief, names: names, index: index)
        #expect(throws: ProjectProblem.self) { _ = try draft.link(for: updated, history: history, index: index, scope: scope) }
        try f.write(".gitignore", "Hidden.swift\nB.swift\n")
        await #expect(throws: ProjectProblem.self) { _ = try await ProjectSubagentLiteralSearchReceipt.scan(plan) }
    }

    @Test func typedQueryPacketRejectsDuplicateUnknownOrUnboundedSuggestionsAndPreservesLegacy() throws {
        let f = ScratchProject(); defer { f.cleanup() }
        try f.write("A.swift", "let fee = calculateFee(3)")
        let file = try ProjectFolderScope(f.url).read("A.swift")
        let old = #"{"summary":"ok","findings":[]}"#
        #expect(ProjectSubagentEvidencePacket.evaluate(old, files: [file]).schemaVersion == 2)
        let pathOnly = #"{"summary":"ok","findings":[],"additionalEvidence":[{"path":"B.swift","reason":"context"}]}"#
        #expect(ProjectSubagentEvidencePacket.evaluate(pathOnly, files: [file]).schemaVersion == 3)
        let typed = #"{"summary":"ok","findings":[],"additionalEvidence":[{"path":"B.swift","reason":"context"}],"searchRequests":[{"query":"calculateFee","reason":"discover definition"}]}"#
        let packet = ProjectSubagentEvidencePacket.evaluate(typed, files: [file])
        #expect(packet.schemaVersion == 4 && packet.valid(raw: typed, paths: ["A.swift"]))
        #expect(packet.evidenceRequests.count == 1 && packet.searchRequests.count == 1)
        var forged = packet; forged.literalSearches = [.init(query: "different", reason: "discover definition")]
        #expect(!forged.valid(raw: typed, paths: ["A.swift"]) && !forged.sameObservations(as: packet))
        let invalid = [
            #"{"summary":"x","findings":[],"searchRequests":[{"query":"abc","reason":"r","scope":"all"}]}"#,
            #"{"summary":"x","findings":[],"searchRequests":[{"query":"abc","reason":"r"},{"query":"abc","reason":"s"}]}"#,
            #"{"summary":"x","findings":[],"searchRequests":[{"query":"abc","query":"def","reason":"r"}]}"#,
            #"{"summary":"x","findings":[],"searchRequests":[{"query":"   ","reason":"r"}]}"#,
            #"{"summary":"x","findings":[],"searchRequests":null}"#
        ]
        for raw in invalid {
            let rejected = ProjectSubagentEvidencePacket.evaluate(raw, files: [file])
            #expect(rejected.issue != nil && rejected.searchRequests.isEmpty && rejected.valid(raw: raw, paths: ["A.swift"]))
        }
    }

    @Test func boundedLiteralSearchReportsUnscannedScopeAndRefusesChangedCurrentContext() async throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        try f.write("A.swift", "let fee = calculateFee(3)")
        for n in 0..<35 { try f.write(String(format: "Source%02d.swift", n), "func calculateFee() {}") }
        let root = try ProjectFolderScope(f.url), index = try await ProjectIndex.load(root)
        let history = ProjectSubagentHistory(directory: f.parent.appendingPathComponent("history"))
        let (parent, scope) = try await sourceReport(fixture: f, index: index, history: history)
        let setup = try ProjectSubagentExpandedSetup(from: parent, currentScope: scope, index: index)
        let suggestion = try #require(setup.querySuggestions.first)
        let names = Set(index.entries.filter { !$0.missing && $0.id.hasPrefix("Source") }.map(\.id))
        #expect(names.count == 35)
        let plan = try ProjectSubagentLiteralSearchPlan(origin: parent, resultID: suggestion.resultID, number: suggestion.requestNumber,
            request: suggestion.request, currentScope: scope, index: index, selected: names)
        await #expect(throws: ProjectProblem.self) { _ = try await ProjectSubagentLiteralSearchReceipt.scan(plan, stillCurrent: { false }) }
        let receipt = try await ProjectSubagentLiteralSearchReceipt.scan(plan)
        #expect(receipt.hits.count == 30 && receipt.scannedCount == 30 && receipt.notScanned == 5 && receipt.partial)
        #expect(receipt.bytesRead < ProjectSubagentLiteralSearchPlan.maxBytes && history.reports(in: scope).count == 1)
    }

    @Test func failedInvalidUTF8ReadsAlsoConsumeBoundedSearchBudget() async throws {
        let f = ScratchProject(); defer { f.cleanup() }
        try f.write("A.swift", "let fee = calculateFee(3)")
        let invalid = Data(repeating: 0xff, count: ProjectSubagentLiteralSearchPlan.maxFileBytes)
        for n in 0..<100 {
            let name = String(format: "Binary%03d.swift", n)
            try invalid.write(to: f.url.appendingPathComponent(name))
        }
        let root = try ProjectFolderScope(f.url), index = try await ProjectIndex.load(root)
        let history = ProjectSubagentHistory(directory: f.parent.appendingPathComponent("search-history"))
        let (parent, scope) = try await sourceReport(fixture: f, index: index, history: history)
        let setup = try ProjectSubagentExpandedSetup(from: parent, currentScope: scope, index: index)
        let suggestion = try #require(setup.querySuggestions.first)
        let names = Set(index.entries.filter { !$0.missing && $0.id.hasPrefix("Binary") }.map(\.id))
        #expect(names.count == 100)
        let plan = try ProjectSubagentLiteralSearchPlan(origin: parent, resultID: suggestion.resultID, number: suggestion.requestNumber,
            request: suggestion.request, currentScope: scope, index: index, selected: names)
        let receipt = try await ProjectSubagentLiteralSearchReceipt.scan(plan)
        #expect(receipt.hits.isEmpty && receipt.scannedCount == 0 && receipt.skippedCount > 0 && receipt.notScanned > 0 && receipt.partial)
        #expect(receipt.skippedCount + receipt.notScanned == 100)
        #expect(receipt.bytesRead <= ProjectSubagentLiteralSearchPlan.maxBytes && receipt.bytesRead > 3 * 1024 * 1024)
        #expect(history.reports(in: scope).count == 1)
    }


    @Test func localSnippetClipsOnlyCompleteUnicodeTextUnitsWhileExactHitRemainsValid() async throws {
        let f = ScratchProject(); defer { f.cleanup() }
        try f.write("A.swift", "let fee = calculateFee(3)")
        let source = String(repeating: "🐿️한글", count: 80) + "xcalculateFeex" + String(repeating: "é한🐿️", count: 80)
        try f.write("B.swift", source)
        let root = try ProjectFolderScope(f.url), index = try await ProjectIndex.load(root)
        let history = ProjectSubagentHistory(directory: f.parent.appendingPathComponent("search-history"))
        let (parent, scope) = try await sourceReport(fixture: f, index: index, history: history)
        let setup = try ProjectSubagentExpandedSetup(from: parent, currentScope: scope, index: index)
        let query = try #require(setup.querySuggestions.first)
        let plan = try ProjectSubagentLiteralSearchPlan(origin: parent, resultID: query.resultID, number: query.requestNumber,
            request: query.request, currentScope: scope, index: index, selected: ["B.swift"])
        let receipt = try await ProjectSubagentLiteralSearchReceipt.scan(plan)
        let hit = try #require(receipt.hits.first)
        #expect(hit.excerpt.contains(query.request.query) && !hit.excerpt.contains("�"))
        #expect(hit.excerpt.utf8.count <= 240 + query.request.query.utf8.count)
        let exact = try root.read("B.swift")
        #expect(hit.matches(exact, query: query.request.query) && receipt.bytesRead == exact.byteCount * 2)
    }

}
