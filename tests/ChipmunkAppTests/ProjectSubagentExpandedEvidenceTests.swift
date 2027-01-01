import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

@MainActor
struct ProjectSubagentExpandedEvidenceTests {
    @Test func prefillRetainsOwnerChoicesButDoesNotReadOldOrMissingSourcesOrPriorAnswers() async throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        try f.write("A.swift", "let first = OLD_VALUE")
        try f.write("Missing.swift", "let oldReference = 1")
        let root = try ProjectFolderScope(f.url)
        let oldIndex = ProjectIndex(root: root, entries: [.init(id: "A.swift"), .init(id: "Missing.swift")])
        let endpoint = try #require(LocalAPIEndpoint("http://localhost:1234/v1"))
        let scope = ProjectSubagentScope(root: root, endpoint: endpoint)
        let request = try ProjectQuestion(question: "Review dependencies", names: ["A.swift", "Missing.swift"], index: oldIndex)
        let lineup: [ProjectSubagentWorkerSetup] = [
            .init(role: .investigator, modelID: "first", focus: "Trace dependencies"),
            .init(role: .tester, modelID: "second", focus: "Check boundary cases")
        ]
        let plan = try ProjectSubagentPlan(request: request, workers: [.investigator, .tester], synthesizes: false,
                                           workerSetups: lineup)
        let history = ProjectSubagentHistory(directory: f.parent.appendingPathComponent("history"))
        let review = ProjectSubagentReview(plan: plan, modelName: "first", history: history, scope: scope)
        await review.run(stillCurrent: { true }, modelsAvailable: { _ in true }, routedSend: { _, _, _, receive in
            receive("DO_NOT_REUSE_PRIOR_ANSWER"); return "DO_NOT_REUSE_PRIOR_ANSWER"
        })
        let record = try history.currentReportForEvidence(review.id, in: scope)
        try f.write("A.swift", "let first = NEW_VALUE")
        try FileManager.default.removeItem(at: f.url.appendingPathComponent("Missing.swift"))
        try f.write("New.swift", "let newReference = 7")
        let current = ProjectIndex(root: root, entries: [.init(id: "A.swift"), .init(id: "New.swift")])
        // A removed old source does not mean an automatic read failure: this
        // operation only presents editable current path choices and warnings.
        let setup = try ProjectSubagentExpandedSetup(from: record, currentScope: scope, index: current)
        #expect(setup.names == ["A.swift"] && setup.missingPaths == ["Missing.swift"])
        #expect(setup.brief == "Review dependencies")
        #expect(setup.roles == [.investigator, .tester] && setup.workerSetups == lineup)
        #expect(!setup.brief.contains("DO_NOT_REUSE_PRIOR_ANSWER"))
        #expect(history.reports(in: scope).count == 1)
        #expect(throws: ProjectProblem.self) {
            _ = try ProjectSubagentExpandedSetup(from: record,
                currentScope: ProjectSubagentScope(root: root, endpoint: .onDevice), index: current)
        }
        // Only a new ordinary source review reads explicitly chosen current
        // files; no baseline output, receipt or old source content is reused.
        let fresh = try ProjectQuestion(question: setup.brief, names: setup.names.union(["New.swift"]), index: current)
        let expanded = try ProjectSubagentPlan(request: fresh, workers: ProjectSubagentRole.allCases.filter(setup.roles.contains),
                                               synthesizes: setup.synthesis, execution: setup.execution,
                                               format: setup.format, workerSetups: setup.workerSetups)
        #expect(expanded.continuation == nil && expanded.repetition == nil)
        #expect(expanded.workerPrompt.contains("NEW_VALUE") && expanded.workerPrompt.contains("newReference"))
        #expect(!expanded.workerPrompt.contains("OLD_VALUE") && !expanded.workerPrompt.contains("DO_NOT_REUSE_PRIOR_ANSWER"))
        #expect(expanded.startingResults().allSatisfy { $0.state == .queued && $0.text.isEmpty })
        #expect(history.reports(in: scope).count == 1)
    }

    @Test func typedMissingEvidenceRemainsUntrustedUntilOwnerSelectsExactIndexedPathAndNewCalls() async throws {
        let fixture = ScratchProject()
        defer { fixture.cleanup() }
        try fixture.write("A.swift", "let original = 7")
        try fixture.write("Later.swift", "let NEW_SELECTED_SOURCE_MARKER = 9")
        try fixture.write("Unselected.swift", "let NEVER_FORWARD_UNSELECTED = 1")
        let root = try ProjectFolderScope(fixture.url)
        let endpoint = try #require(LocalAPIEndpoint("http://localhost:1234/v1"))
        let scope = ProjectSubagentScope(root: root, endpoint: endpoint)
        let index = ProjectIndex(root: root, entries: [.init(id: "A.swift"), .init(id: "Later.swift"), .init(id: "Ghost.swift"), .init(id: "Unselected.swift")])
        let original = try ProjectQuestion(question: "Review the owner brief and identify missing evidence.", names: ["A.swift"], index: index)
        let history = ProjectSubagentHistory(directory: fixture.parent.appendingPathComponent("history"))
        let plan = try ProjectSubagentPlan(request: original, workers: [.reviewer, .tester], synthesizes: false, format: .sourceLocated)
        let review = ProjectSubagentReview(plan: plan, modelName: "first", history: history, scope: scope)
        let reviewer = #"{"summary":"OLD_RAW_RESPONSE_NEVER_REUSE","findings":[],"additionalEvidence":[{"path":"Later.swift","reason":"UNTRUSTED_MODEL_REASON: inspect dependency"},{"path":"../secrets.txt","reason":"Unsupported request"},{"path":"Missing.swift","reason":"Not indexed"}]}"#
        let tester = #"{"summary":"Second previous response","findings":[],"additionalEvidence":[{"path":"A.swift","reason":"Already reviewed"},{"path":"Ghost.swift","reason":"Indexed metadata only"},{"path":"Later.swift","reason":"Also inspect dependency"}]}"#
        var originalPrompts: [String] = []
        await review.run(stillCurrent: { true }, send: { _, prompt, receive in
            originalPrompts.append(prompt)
            let reply = originalPrompts.count == 1 ? reviewer : tester
            receive(reply); return reply
        })
        #expect(review.historySaved && review.completedCount == 2)
        #expect(originalPrompts.count == 2 && originalPrompts.allSatisfy { !$0.contains("NEW_SELECTED_SOURCE_MARKER") && !$0.contains("NEVER_FORWARD_UNSELECTED") })
        let report = try history.currentReportForEvidence(review.id, in: scope)
        let reopened = ProjectSubagentHistory(directory: fixture.parent.appendingPathComponent("history"))
        #expect(reopened.report(report.id, in: scope) == report)
        #expect(report.results[0].evidence?.schemaVersion == 3)
        #expect(report.results[0].evidence?.evidenceRequests.count == 3)
        #expect(report.report.contains("Suggested additional evidence") && report.report.contains("Unsupported path"))
        let setup = try ProjectSubagentExpandedSetup(from: report, currentScope: scope, index: index)
        #expect(setup.names == ["A.swift"])
        #expect(setup.suggestions.count == 6)
        #expect(setup.suggestions.filter { $0.request.path == "Later.swift" && $0.availability == .selectable }.count == 2)
        #expect(setup.suggestions.first(where: { $0.request.path == "../secrets.txt" })?.availability == .unsupported)
        #expect(setup.suggestions.first(where: { $0.request.path == "Missing.swift" })?.availability == .unavailable)
        #expect(setup.suggestions.first(where: { $0.request.path == "A.swift" })?.availability == .alreadyReviewed)
        #expect(throws: ProjectProblem.self) { try setup.validateSelected(["A.swift", "../secrets.txt"], in: index, scope: scope) }
        #expect(throws: ProjectProblem.self) { try setup.validateSelected(["A.swift", "Missing.swift"], in: index, scope: scope) }
        #expect(throws: ProjectProblem.self) { try setup.validateSelected(["A.swift", "Unselected.swift"], in: index, scope: scope) }
        // An index-only path that vanished from disk is not read by the
        // expansion preview. Only explicit ordinary source review discovers
        // the missing file, and no model call is made on that failure.
        try setup.validateSelected(["A.swift", "Ghost.swift"], in: index, scope: scope)
        #expect(throws: ProjectProblem.self) { _ = try ProjectQuestion(question: setup.brief, names: ["A.swift", "Ghost.swift"], index: index) }
        #expect(history.reports(in: scope).count == 1)
        try setup.validateSelected(["A.swift", "Later.swift"], in: index, scope: scope)
        let fresh = try ProjectQuestion(question: setup.brief, names: ["A.swift", "Later.swift"], index: index)
        let nextPlan = try ProjectSubagentPlan(request: fresh, workers: ProjectSubagentRole.allCases.filter(setup.roles.contains),
            synthesizes: setup.synthesis, execution: setup.execution, format: setup.format, workerSetups: setup.workerSetups)
        #expect(nextPlan.continuation == nil && nextPlan.repetition == nil)
        let next = ProjectSubagentReview(plan: nextPlan, modelName: "first", history: history, scope: scope)
        var newPrompts: [String] = []
        await next.run(stillCurrent: { true }, modelsAvailable: { _ in true }, routedSend: { _, _, prompt, receive in
            newPrompts.append(prompt)
            let reply = #"{"summary":"Fresh independent review","findings":[]}"#
            receive(reply); return reply
        })
        #expect(next.completedCount == 2 && next.historySaved && newPrompts.count == 2)
        #expect(newPrompts.allSatisfy { $0.contains("NEW_SELECTED_SOURCE_MARKER") && !$0.contains("NEVER_FORWARD_UNSELECTED") && !$0.contains("OLD_RAW_RESPONSE_NEVER_REUSE") && !$0.contains("UNTRUSTED_MODEL_REASON") })
        #expect(history.reports(in: scope).count == 2)
        #expect(history.report(report.id, in: scope) == report)
        #expect(try root.read("A.swift").text == "let original = 7")
        #expect(try root.read("Later.swift").text == "let NEW_SELECTED_SOURCE_MARKER = 9")
    }

    @Test func malformedAdditionalEvidenceCannotBePromotedAndLegacyPacketsRemainValid() throws {
        let fixture = ScratchProject()
        defer { fixture.cleanup() }
        try fixture.write("A.swift", "let a = 1")
        let root = try ProjectFolderScope(fixture.url)
        let file = try root.read("A.swift")
        let legacy = #"{"summary":"historical","findings":[]}"#
        let old = ProjectSubagentEvidencePacket.evaluate(legacy, files: [file])
        #expect(old.schemaVersion == 2 && old.valid(raw: legacy, paths: ["A.swift"]))
        let invalid = [
            #"{"summary":"x","findings":[],"additionalEvidence":[{"path":"A.swift","reason":"x","tool":"read"}]}"#,
            #"{"summary":"x","findings":[],"additionalEvidence":[{"path":"A.swift","reason":"x"},{"path":"A.swift","reason":"y"}]}"#,
            #"{"summary":"x","findings":[],"additionalEvidence":[{"path":"A.swift","path":"B.swift","reason":"x"}]}"#
        ]
        for raw in invalid {
            let packet = ProjectSubagentEvidencePacket.evaluate(raw, files: [file])
            #expect(packet.issue != nil && packet.evidenceRequests.isEmpty && packet.valid(raw: raw, paths: ["A.swift"]))
        }
        let raw = #"{"summary":"x","findings":[],"additionalEvidence":[{"path":".ssh/id_rsa","reason":"Untrusted guess"}]}"#
        let packet = ProjectSubagentEvidencePacket.evaluate(raw, files: [file])
        #expect(packet.issue == nil && packet.valid(raw: raw, paths: ["A.swift"]))
        #expect(packet.evidenceRequests.first?.eligibleRelativePath == false)
        var forged = packet
        forged.additionalEvidence = [.init(path: "A.swift", reason: "Substituted reason")]
        #expect(!forged.valid(raw: raw, paths: ["A.swift"]))
        #expect(!forged.sameObservations(as: packet))
    }

}
