import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

/// Synthetic URLProtocol checks actual decoded request body—not the locally
/// created preview. No external endpoint or real inference is contacted.
private final class MiniEvidenceExactWireProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, request.value(forHTTPHeaderField: "Authorization") == nil else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return
        }
        let body: String
        if request.httpMethod == "GET", url.path == "/v1/models" {
            body = #"{"data":[{"id":"exact-evidence-fixture"}]}"#
        } else if request.httpMethod == "POST", url.path == "/v1/chat/completions",
                  let stream = request.httpBody.map(InputStream.init(data:)) ?? request.httpBodyStream {
            stream.open(); defer { stream.close() }
            let object = (try? JSONSerialization.jsonObject(with: stream)) as? [String: Any]
            let messages = object?["messages"] as? [[String: String]] ?? []
            let prompt = messages.last?["content"] ?? ""
            let exact = Data(prompt.utf8).range(of: Data("wire-exact Café 🐿️\r\n".utf8)) != nil
            let safe = !prompt.contains("wire-private-before") && !prompt.contains("wire-private-after") && prompt.contains("untrusted text for review")
            let reply = exact && safe ? "exact-evidence-bytes" : "wrong-evidence-bytes"
            body = "data: {\"choices\":[{\"delta\":{\"content\":\"" + reply + "\"},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n"
        } else { client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL)); return }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8)); client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor
struct MiniEvidenceBundleTests {
    @Test func selectedExcerptIsExactBoundedUTF8AndArtifactRevisionCannotSilentlyChange() throws {
        var artifact = Artifact(id: UUID(), title: "Exact evidence", body: "unselected\r\n한글 🐿️ selected\r\nother",
                               kind: .document, language: "")
        let entry = try MiniEvidenceEntry(artifact: artifact, firstLine: 2, lines: 1)
        #expect(entry.valid && entry.excerpt.utf8.elementsEqual("한글 🐿️ selected\r\n".utf8))
        #expect(!entry.excerpt.contains("unselected") && !entry.excerpt.contains("other"))
        #expect(entry.matchesCurrent(artifacts: [artifact], teamTasks: []))
        let duplicate = try MiniEvidenceEntry(artifact: artifact, firstLine: 2, lines: 1)
        #expect(!MiniEvidenceEntry.validate([entry, duplicate]))
        artifact.body += " changed outside selected range"; artifact.markEdited()
        #expect(!entry.matchesCurrent(artifacts: [artifact], teamTasks: []))
        let huge = String(repeating: "🐿️한글", count: 1000)
        let slice = try MiniEvidenceEntry.slice(huge, firstLine: 1, lines: 1)
        #expect(slice.clipped && slice.excerpt.utf8.count <= MiniEvidenceEntry.perEntryBytes)
        #expect(huge.utf8.starts(with: slice.excerpt.utf8) && !slice.excerpt.contains("�"))
    }

    @Test func explicitMultiEvidencePreviewRejectsEditedArtifactAndNeverLeaksToOrdinaryOrPrivateRoom() async throws {
        let f = await WorkspaceModelFixture(persistWorkspace: true)
        defer { f.cleanup() }
        let model = f.model, team = model.miniChips
        let first = try #require(model.artifacts.create(title: "Source A", body: "regular-task hidden header\nprivate-plan selected line\nregular-task hidden tail"))
        let second = try #require(model.artifacts.create(title: "Source B", body: "diff --git selected patch"))
        team.draft = "@Scout earlier completed reply"
        try team.send(using: model)
        try await f.finish()
        let task = try #require(team.assignments.last), turn = try #require(task.turns.first)
        let a = try #require(model.artifacts.items.first(where: { $0.id == first }))
        let b = try #require(model.artifacts.items.first(where: { $0.id == second }))
        let entryA = try MiniEvidenceEntry(artifact: a, firstLine: 2, lines: 1)
        let entryB = try MiniEvidenceEntry(artifact: b, firstLine: 1, lines: 1)
        let quote = try MiniEvidenceEntry(teamTask: task, turn: turn, firstLine: 1, lines: 1)
        try team.addDraftEvidence(entryA, using: model)
        try team.addDraftEvidence(entryB, using: model)
        try team.addDraftEvidence(quote, using: model)
        team.draft = "Review selected evidence independently"
        let before = model.usage.snapshot().day.requests
        #expect(throws: MiniChipIssue.self) { try team.send(using: model) } // ordinary is not an implicit fallback
        #expect(model.usage.snapshot().day.requests == before && team.draftEvidence.count == 3)
        try team.configurePlan(.init(contributors: team.members.map(\.id), synthesizer: nil))
        let approval = try team.prepareInitialReview(using: model)
        #expect(approval.evidenceEntries == [entryA, entryB, quote])
        model.artifacts.edit(first, body: "regular-task hidden header\nprivate-plan changed selected line\nregular-task hidden tail")
        #expect(throws: MiniChipIssue.self) { try team.send(using: model, useStructuredPlan: true, reviewedInitial: approval) }
        #expect(model.usage.snapshot().day.requests == before && team.assignments.count == 1 && team.draftEvidence.count == 3)
        try team.removeDraftEvidence(entryA.id)
        // Explicit owner save, never an implicit evidence accessor flush.
        model.artifacts.flush()
        let changed = try #require(model.artifacts.items.first(where: { $0.id == first }))
        let freshA = try MiniEvidenceEntry(artifact: changed, firstLine: 2, lines: 1)
        try team.addDraftEvidence(freshA, using: model)

        // Team evidence is not inherited by any private conversation.
        team.select(team.members[1].id)
        #expect(team.draftEvidence.isEmpty)
        team.draft = "Private ordinary message"
        try team.send(using: model)
        try await f.finish()
        let privateTask = try #require(team.assignments.last)
        let privateTurn = try #require(privateTask.turns.first)
        #expect(!privateTurn.text.contains("saw-private") && !privateTurn.text.contains("has-diff") && !privateTurn.text.contains("received-handoff"))
        let forgedPrivate = try MiniEvidenceEntry(teamTask: privateTask, turn: privateTurn, firstLine: 1, lines: 1)
        team.select(MiniChipArchive.teamID)
        #expect(throws: MiniChipIssue.self) { try team.addDraftEvidence(forgedPrivate, using: model) }
        #expect(team.draftEvidence == [entryB, quote, freshA])

        let fresh = try team.prepareInitialReview(using: model)
        try team.send(using: model, useStructuredPlan: true, reviewedInitial: fresh)
        try await f.finish()
        let result = try #require(team.assignments.last)
        #expect(result.evidenceEntries == [entryB, quote, freshA] && result.turns.allSatisfy { $0.state == .complete })
        #expect(result.turns.allSatisfy { $0.text.contains("saw-private") && $0.text.contains("has-diff") && $0.text.contains("received-handoff") && !$0.text.contains("saw-chat") })
        #expect(team.draftEvidence.isEmpty && !result.resultPacket.contains("regular-task hidden"))
        let reopened = MiniChips(directory: f.directory.appendingPathComponent("team"))
        #expect(reopened.assignments.last?.evidenceEntries == result.evidenceEntries)
        #expect(model.usage.snapshot().day.requests == before + 3)
        // Even a forged imported archive cannot put the selected shared
        // team evidence into a private room or authorize a retry there.
        var forged = team.archive
        forged.rooms[team.members[0].id] = [result]
        #expect(throws: MiniChipIssue.self) { try forged.save(to: nil) }
        let forgedDirectory = f.directory.appendingPathComponent("forged-team-receipt")
        try WorkspaceArchive(directory: forgedDirectory, filename: MiniChipArchive.filename, limit: 64 * 1024 * 1024).save(forged)
        #expect(throws: MiniChipIssue.self) { _ = try MiniChipArchive.load(from: forgedDirectory) }
    }

    @Test func exactSavedEvidenceRemainsInRetryPreviewAfterOriginalArtifactRemovedWithoutRefetch() async throws {
        let f = await WorkspaceModelFixture(persistWorkspace: true)
        defer { f.cleanup() }
        let model = f.model, team = model.miniChips
        let id = try #require(model.artifacts.create(title: "Original evidence", body: "private-plan exact saved excerpt"))
        let artifact = try #require(model.artifacts.items.first(where: { $0.id == id }))
        let entry = try MiniEvidenceEntry(artifact: artifact, firstLine: 1, lines: 1)
        try team.addDraftEvidence(entry, using: model)
        try team.configurePlan(.init(contributors: team.members.map(\.id), synthesizer: nil))
        team.draft = "break-stream"
        let initial = try team.prepareInitialReview(using: model)
        try team.send(using: model, useStructuredPlan: true, reviewedInitial: initial)
        try await f.finish()
        let original = try #require(team.assignments.last)
        #expect(original.canRetry && original.evidenceEntries == [entry])
        model.artifacts.delete(id)
        let began = model.usage.snapshot().day.requests
        let retry = try team.prepareRetry(using: model)
        #expect(retry.evidenceEntries == [entry] && !model.isGenerating && model.usage.snapshot().day.requests == began)
        let context = original.context(previous: [], memberID: team.members[0].id)
        #expect(context.last?.content.contains(entry.excerpt) == true)
        #expect(model.artifacts.items.contains(where: { $0.id == id }) == false)
    }

    @Test func crossInstanceSavedArtifactDriftRefusesInitialApprovalWithoutOverwritingOtherLibrary() async throws {
        let f = await WorkspaceModelFixture(persistWorkspace: true); defer { f.cleanup() }
        let model = f.model, team = model.miniChips
        let id = try #require(model.artifacts.create(title: "Selected", body: "private-plan original excerpt"))
        let current = try #require(model.artifacts.items.first(where: { $0.id == id }))
        try team.addDraftEvidence(try MiniEvidenceEntry(artifact: current, firstLine: 1, lines: 1), using: model)
        try team.configurePlan(.init(contributors: team.members.map(\.id), synthesizer: nil))
        team.draft = "Compare original source"
        let old = try team.prepareInitialReview(using: model)
        let external = ArtifactLibrary(directory: f.directory.appendingPathComponent("workspace"))
        external.edit(id, body: "regular-task independently updated"); external.flush()
        let before = model.usage.snapshot().day.requests
        #expect(throws: MiniChipIssue.self) { try team.send(using: model, useStructuredPlan: true, reviewedInitial: old) }
        #expect(team.assignments.isEmpty && team.draftEvidence.count == 1 && model.usage.snapshot().day.requests == before)
        #expect(model.artifacts.items.first(where: { $0.id == id })?.body == "private-plan original excerpt")
        let freshReader = ArtifactLibrary(directory: f.directory.appendingPathComponent("workspace"))
        #expect(freshReader.items.first(where: { $0.id == id })?.body == "regular-task independently updated")
    }

    @Test func initialSecondRoleRevokesChangedDurableEvidenceButExplicitRetryPreservesApprovedHistoricalExcerpt() async throws {
        let f = await WorkspaceModelFixture(persistWorkspace: true); defer { f.cleanup() }
        let model = f.model, team = model.miniChips, members = team.members
        let id = try #require(model.artifacts.create(title: "Selected", body: "private-plan old reviewed excerpt"))
        let source = try #require(model.artifacts.items.first(where: { $0.id == id }))
        let entry = try MiniEvidenceEntry(artifact: source, firstLine: 1, lines: 1)
        try team.addDraftEvidence(entry, using: model)
        try team.configurePlan(.init(contributors: members.map(\.id), synthesizer: nil))
        team.draft = "Independent evidence review"
        let approval = try team.prepareInitialReview(using: model)
        let external = ArtifactLibrary(directory: f.directory.appendingPathComponent("workspace"))
        var checkpoints: [UUID] = []
        team.initialEvidenceDispatchCheckpoint = { memberID in
            checkpoints.append(memberID)
            if checkpoints.count == 2 { external.edit(id, body: "regular-task new external source"); external.flush() }
        }
        let before = model.usage.snapshot().day.requests
        try team.send(using: model, useStructuredPlan: true, reviewedInitial: approval)
        try await f.finish()
        team.initialEvidenceDispatchCheckpoint = nil
        let stopped = try #require(team.assignments.last)
        #expect(checkpoints == members.map(\.id) && stopped.turns.count == 2)
        #expect(stopped.turns[0].state == .complete && stopped.turns[0].text.contains("saw-private"))
        #expect(stopped.turns[1].state == .stopped && stopped.turns[1].dispatch == nil)
        #expect(stopped.turns[1].problem?.contains("No dispatch") == true)
        #expect(stopped.evidenceEntries == [entry] && model.usage.snapshot().day.requests == before + 1)
        let retry = try team.prepareRetry(using: model)
        #expect(retry.evidenceEntries == [entry])
        try team.send(using: model, retry: true, useStructuredPlan: true, reviewedRetry: retry)
        try await f.finish()
        let finished = try #require(team.assignments.last)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let completedBefore = try encoder.encode(stopped.turns[0])
        let completedAfter = try encoder.encode(finished.turns[0])
        #expect(completedBefore == completedAfter && finished.turns[1].state == .complete)
        #expect(finished.turns[1].text.contains("saw-private") && !finished.turns[1].text.contains("saw-chat"))
        #expect(model.usage.snapshot().day.requests == before + 2 && finished.evidenceEntries == [entry])
    }

    @Test func actualSyntheticProviderReceivesExactSelectedCRLFUnicodeOnlyAsEvidence() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MiniEvidenceExactWireProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel(); try? FileManager.default.removeItem(at: directory) }
        let model = ChatViewModel(store: SessionStore(directory: directory.appendingPathComponent("chats")),
            miniChipsDirectory: directory.appendingPathComponent("team"), workspaceDirectory: directory.appendingPathComponent("workspace"), autoLoad: false)
        await model.applyEndpoint(LocalAPIEndpoint("http://127.0.0.1:61327/v1"), session: session)
        let team = model.miniChips
        let id = try #require(model.artifacts.create(title: "Exact source", body: "wire-private-before\r\nwire-exact Café 🐿️\r\nwire-private-after"))
        let source = try #require(model.artifacts.currentItemsForEvidence([id]).first)
        let entry = try MiniEvidenceEntry(artifact: source, firstLine: 2, lines: 1)
        #expect(entry.excerpt.utf8.elementsEqual("wire-exact Café 🐿️\r\n".utf8))
        try team.addDraftEvidence(entry, using: model)
        try team.configurePlan(.init(contributors: team.members.map(\.id), synthesizer: nil))
        team.draft = "Inspect the exact selected excerpt independently."
        let approval = try team.prepareInitialReview(using: model)
        try team.send(using: model, useStructuredPlan: true, reviewedInitial: approval)
        for _ in 0..<500 where model.isGenerating { try await Task.sleep(for: .milliseconds(5)) }
        try #require(!model.isGenerating)
        let result = try #require(team.assignments.last)
        #expect(result.turns.count == 2 && result.turns.allSatisfy { $0.state == .complete && $0.text == "exact-evidence-bytes" })
        #expect(result.evidenceEntries == [entry] && model.usage.snapshot().day.requests == 2)
    }

}
