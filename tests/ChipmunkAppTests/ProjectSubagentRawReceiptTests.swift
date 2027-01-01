import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

@MainActor
struct ProjectSubagentRawReceiptTests {
    @Test func forgedCanonicalAliasCannotMatchExactSourceCandidateHistoryOrOpenTarget() async throws {
        let fixture = ScratchProject(); defer { fixture.cleanup() }
        try fixture.write("café.swift", "let value = 1\n")
        let root = try ProjectFolderScope(fixture.url), index = try await ProjectIndex.load(root)
        let rawPath = try #require(index.entries.first(where: { $0.id == "café.swift" })?.id)
        let composed = rawPath.precomposedStringWithCanonicalMapping, decomposed = rawPath.decomposedStringWithCanonicalMapping
        let alias = rawPath.utf8.elementsEqual(composed.utf8) ? decomposed : composed
        #expect(rawPath == alias && !rawPath.utf8.elementsEqual(alias.utf8))
        let scope = ProjectSubagentScope(root: root, endpoint: .onDevice)
        let request = try ProjectQuestion(question: "Review exact Unicode path candidate", names: [rawPath], index: index)
        let plan = try ProjectSubagentPlan(request: request, workers: [.reviewer, .tester], synthesizes: false, format: .patchCandidates)
        let history = ProjectSubagentHistory(directory: fixture.parent.appendingPathComponent("history"))
        let review = ProjectSubagentReview(plan: plan, modelName: "Synthetic raw receipt", history: history, scope: scope)
        let raw = #"[{"number":1,"old":"let value = 1","new":"let value = 2"}]"#
        await review.run(stillCurrent: { true }, send: { _, _, _ in raw })
        let record = try history.currentReportForEvidence(review.id, in: scope)
        let source = try #require(record.sourceReceipts?.first)
        let result = try #require(record.completedWorkers.first)
        let packet = try #require(result.candidate), originalChange = try #require(packet.changes.first)
        #expect(record.valid && packet.accepted && packet.valid(raw: raw, paths: record.paths))
        // The digest is intentionally held unchanged. Only the raw spelling
        // is forged, so ordinary String equality would incorrectly accept it.
        var encoded = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(source)) as? [String: Any])
        encoded["path"] = alias
        let forgedSource = try JSONDecoder().decode(ProjectSubagentSourceReceipt.self, from: JSONSerialization.data(withJSONObject: encoded))
        #expect(forgedSource.path == source.path && forgedSource.digest == source.digest && forgedSource != source)
        var altered = record; altered.sourceReceipts = [forgedSource]
        #expect(!altered.valid)
        let change = ProjectSubagentCandidatePacket.Change(path: alias, replacementDigest: originalChange.replacementDigest,
            replacementBytes: originalChange.replacementBytes)
        #expect(change.path == originalChange.path && change != originalChange)
        let forgedPacket = ProjectSubagentCandidatePacket(rawDigest: packet.rawDigest, changes: [change], issue: nil)
        #expect(!forgedPacket.valid(raw: raw, paths: record.paths))
        #expect(throws: ProjectProblem.self) { _ = try forgedPacket.recheckedEdits(raw: raw, files: request.files) }
        var alteredCandidate = record
        alteredCandidate.results[0].candidate = forgedPacket
        #expect(!alteredCandidate.valid)
        let context = try ProjectSubagentCandidateContext(record: record, scope: scope, index: index)
        let origin = try context.origin(result.id, in: index, currentScope: scope)
        let forgedOrigin = ProjectSubagentCandidateOrigin(reviewID: origin.reviewID, resultID: origin.resultID,
            scope: origin.scope, rawDigest: origin.rawDigest, sources: origin.sources, changes: [change])
        #expect(origin.matches(record) && !forgedOrigin.valid && !forgedOrigin.matches(record))
        let peerID = UUID()
        let agreement = ProjectSubagentCandidateAgreement(entries: [.init(id: result.id, changes: [originalChange]), .init(id: peerID, changes: [change])])
        let pair = try #require(agreement.pair(result.id, peerID))
        #expect(pair.disjoint && !pair.exactSameCandidate && pair.identicalPaths.isEmpty)
        #expect(pair.onlyFirstPaths.first?.utf8.elementsEqual(rawPath.utf8) == true)
        #expect(pair.onlySecondPaths.first?.utf8.elementsEqual(alias.utf8) == true)
        let field = try root.read(rawPath)
        let target = ProjectSubagentSourceTarget(root: root, snapshot: index.snapshot, session: "raw-chat",
            path: alias, line: 1, version: CodingSourceVersion(field))
        #expect(throws: ProjectProblem.self) { _ = try target.validate(index: index, session: "raw-chat") }
        let good = ProjectSubagentSourceTarget(root: root, snapshot: index.snapshot, session: "raw-chat",
            path: rawPath, line: 1, version: CodingSourceVersion(field))
        let found = try good.validate(index: index, session: "raw-chat")
        #expect(found.id.utf8.elementsEqual(rawPath.utf8))
        let repeatLink = ProjectSubagentRepeatLink(baselineID: record.id, baselineReceipts: [forgedSource])
        #expect(!repeatLink.valid(for: UUID(), paths: record.paths))
        #expect(try root.read(rawPath).text == "let value = 1\n")
        #expect(history.candidateDecisions.isEmpty)
    }
    @Test func selectedCanonicalAliasCannotInheritExactLocalSearchHit() async throws {
        let fixture = ScratchProject(); defer { fixture.cleanup() }
        try fixture.write("A.swift", "let fee = calculateFee(3)")
        try fixture.write("café.swift", "func calculateFee(_ amount: Int) -> Int { amount + 1 }")
        let root = try ProjectFolderScope(fixture.url), index = try await ProjectIndex.load(root)
        let rawPath = try #require(index.entries.first(where: { $0.id == "café.swift" })?.id)
        let composed = rawPath.precomposedStringWithCanonicalMapping, decomposed = rawPath.decomposedStringWithCanonicalMapping
        let alias = rawPath.utf8.elementsEqual(composed.utf8) ? decomposed : composed
        let scope = ProjectSubagentScope(root: root, endpoint: .onDevice)
        let authority = try ProjectSubagentSourceAuthority(index: index, names: ["A.swift"])
        let request = try ProjectQuestion(question: "Find exact implementation", names: ["A.swift"], index: index)
        let plan = try ProjectSubagentPlan(request: request, workers: [.reviewer, .tester], synthesizes: false,
            format: .sourceLocated, sourceAuthority: authority)
        let history = ProjectSubagentHistory(directory: fixture.parent.appendingPathComponent("search-history"))
        let review = ProjectSubagentReview(plan: plan, modelName: "Synthetic raw search", history: history, scope: scope)
        await review.run(stillCurrent: { true }, send: { _, _, _ in
            #"{"summary":"Find implementation","findings":[],"searchRequests":[{"query":"calculateFee","reason":"Exact implementation"}]}"#
        })
        let parent = try history.currentReportForEvidence(review.id, in: scope)
        let setup = try ProjectSubagentExpandedSetup(from: parent, currentScope: scope, index: index)
        let suggestion = try #require(setup.querySuggestions.first)
        let search = try ProjectSubagentLiteralSearchPlan(origin: parent, resultID: suggestion.resultID,
            number: suggestion.requestNumber, request: suggestion.request, currentScope: scope, index: index, selected: [rawPath])
        let receipt = try await ProjectSubagentLiteralSearchReceipt.scan(search)
        let selection = try ProjectSubagentSearchSelection(receipt: receipt, paths: [rawPath])
        #expect(rawPath == alias && !rawPath.utf8.elementsEqual(alias.utf8))
        let exact = try setup.validatedSearches([selection], selected: [rawPath], in: index, scope: scope)
        let forged = try setup.validatedSearches([selection], selected: [alias], in: index, scope: scope)
        #expect(exact.count == 1 && exact[0].path.utf8.elementsEqual(rawPath.utf8))
        #expect(forged.isEmpty)
        #expect(throws: ProjectProblem.self) { try setup.validateSelected([alias], in: index, scope: scope, searchSelections: [selection]) }
        #expect(history.reports(in: scope).count == 1)
    }

}
