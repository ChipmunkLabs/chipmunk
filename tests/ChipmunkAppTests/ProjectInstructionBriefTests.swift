import ChipmunkCore
import Foundation
import Testing
@testable import ChipmunkApp

private final class BriefCloudFixture: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url else { return }
        var status = 401
        var body = ""
        if url.host == "api.openai.com", request.value(forHTTPHeaderField: "Authorization") == "Bearer brief-fixture" {
            if request.httpMethod == "GET", url.path == "/v1/models" {
                status = 200; body = #"{"data":[{"id":"chat-a"}]}"#
            } else if request.httpMethod == "POST", url.path == "/v1/responses" {
                let stream = request.httpBody.map(InputStream.init(data:)) ?? request.httpBodyStream
                stream?.open()
                defer { stream?.close() }
                let object = stream.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                let system = object?["instructions"] as? String ?? ""
                let messages = object?["input"] as? [[String: String]] ?? []
                let sent = messages.map { $0["content"] ?? "" }.joined()
                var response: String?
                if messages.count == 1 && !sent.contains("project-brief-fixture-alpha") && !sent.contains("project-brief-fixture-beta") {
                    if sent == "Cloud ordinary", !system.contains("project-brief-fixture-alpha") { response = "No brief" }
                    if sent == "Cloud reviewed", system.contains("> project-brief-fixture-alpha"),
                       !system.contains("project-brief-fixture-beta") { response = "Reviewed brief accepted" }
                }
                if let response, object?["store"] as? Bool == false {
                    status = 200
                    body = """
                    data: {"type":"response.output_text.delta","delta":"\(response)"}

                    data: {"type":"response.completed","response":{"status":"completed","usage":{"input_tokens":20,"output_tokens":4}}}

                    """ + "\n"
                } else { status = 400 }
            }
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: [
            "Content-Type": url.path == "/v1/models" ? "application/json" : "text/event-stream"
        ])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor
struct ProjectInstructionBriefTests {
    private let alpha = "project-brief-fixture-alpha"
    private let beta = "project-brief-fixture-beta"

    private func projectPair(_ model: ChatViewModel) throws -> (UUID, UUID) {
        let first = model.projects.create("Alpha")
        let second = model.projects.create("Beta")
        let a = try #require(first)
        let b = try #require(second)
        let savedA = model.projects.setInstructionBrief(alpha, for: a, expectedRevision: nil)
        let savedB = model.projects.setInstructionBrief(beta, for: b, expectedRevision: nil)
        #expect(savedA && savedB)
        return (a, b)
    }

    private func localPlan(_ model: ChatViewModel, include: Bool) throws -> LocalContextPlan {
        try LocalContextPlan(session: model.current, endpoint: model.endpoint, clientID: try #require(model.reviewedLocalClientID), model: model.selectedModel,
                             instructions: model.replyStyle.instructions, effort: model.selectedEffort,
                             draft: model.draftPrompt, selectedGroups: [],
                             project: model.projects.project(for: model.current?.id), includeProjectBrief: include)
    }

    @Test func projectBriefMigrationPersistenceAndRevisionCheckedEdit() throws {
        let prefsName = UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: prefsName))
        defer { prefs.removePersistentDomain(forName: prefsName) }
        let oldID = UUID()
        let old = Data("""
        {"folders":[{"id":"\(oldID.uuidString)","name":"Legacy"}],"membership":{}}
        """.utf8)
        let migrated = try JSONDecoder().decode(ChatProjects.self, from: old)
        #expect(migrated.valid && migrated.folders.first?.instructionBrief == nil)
        var projects = migrated
        let otherID = projects.create("Other")
        let other = try #require(otherID)
        let saved = projects.setInstructionBrief("A project-only instruction", for: oldID, expectedRevision: nil)
        #expect(saved)
        let revision = try #require(projects.folders.first?.instructionBrief?.revision)
        let wrongRevision = projects.setInstructionBrief("Must not overwrite", for: oldID, expectedRevision: nil)
        #expect(!wrongRevision)
        let oversized = projects.setInstructionBrief(String(repeating: "é", count: 2049), for: oldID, expectedRevision: revision)
        #expect(!oversized)
        projects.save(to: prefs)
        var loaded = ChatProjects.load(from: prefs)
        #expect(loaded.valid && loaded.folders.first?.instructionBrief?.text == "A project-only instruction")
        #expect(loaded.folders.first(where: { $0.id == other })?.instructionBrief == nil)
        let captured = try #require(ProjectBriefReview(project: loaded.folders.first))
        let removed = loaded.setInstructionBrief(" ", for: oldID, expectedRevision: revision)
        #expect(removed && !captured.matches(loaded.folders.first))
        let readded = loaded.setInstructionBrief("A project-only instruction", for: oldID, expectedRevision: nil)
        #expect(readded && !captured.matches(loaded.folders.first))
        #expect(loaded.unlinked().folders.first?.instructionBrief?.text == "A project-only instruction")
    }

    @Test func actualLocalContextIncludesOnlyChosenProjectBriefAndOrdinaryLinkedSendsNeverIncludeIt() async throws {
        let fixture = await WorkspaceModelFixture()
        defer { fixture.cleanup() }
        let model = fixture.model
        let (a, b) = try projectPair(model)
        await model.newSession(in: a)
        model.draftPrompt = "Ordinary"
        model.sendDraft()
        try await fixture.finish()
        #expect(model.current?.messages.last?.content == "first")
        model.draftPrompt = "Reviewed one"
        let reviewed = try localPlan(model, include: true)
        #expect(reviewed.instructions?.contains("> " + alpha) == true)
        try model.confirmLocalContext(reviewed)
        try await fixture.finish()
        #expect(model.current?.messages.last?.content == "first saw-brief-a")
        #expect(model.current?.messages.last?.receipt?.projectBriefReviewed == true)
        model.draftPrompt = "Reviewed without brief"
        try model.confirmLocalContext(localPlan(model, include: false))
        try await fixture.finish()
        #expect(model.current?.messages.last?.content == "first")
        #expect(model.current?.messages.last?.receipt?.projectBriefReviewed == nil)
        let session = try #require(model.current)
        try await model.acceptLinkedPrompt("Linked device prompt", change: UUID(), session: session, device: UUID(), model: model.selectedModel)
        try await fixture.finish()
        #expect(model.current?.messages.last?.content == "first")
        let chatID = try #require(model.current?.id)
        model.projects.move(chatID, to: b)
        model.draftPrompt = "Beta only"
        try model.confirmLocalContext(localPlan(model, include: true))
        try await fixture.finish()
        #expect(model.current?.messages.last?.content == "first saw-brief-b")
        let stored = try await SessionStore(directory: fixture.directory.appendingPathComponent("sessions")).load(id: chatID)
        #expect(!stored.messages.contains { $0.content.contains(alpha) || $0.content.contains(beta) })
        #expect(stored.messages.last?.receipt?.projectBriefReviewed == true)
    }

    @Test func staleBriefEditionRevocationAndMovedProjectNeverAuthorizeOldPreview() async throws {
        let fixture = await WorkspaceModelFixture()
        defer { fixture.cleanup() }
        let model = fixture.model
        let (a, b) = try projectPair(model)
        await model.newSession(in: a)
        model.draftPrompt = "Review me"
        let old = try localPlan(model, include: true)
        let revision = try #require(model.projects.project(for: model.current?.id)?.instructionBrief?.revision)
        let changed = model.projects.setInstructionBrief("Updated", for: a, expectedRevision: revision)
        #expect(changed)
        #expect(throws: LocalContextPlan.Issue.stale) { try model.confirmLocalContext(old) }
        let edited = try localPlan(model, include: true)
        let chatID = try #require(model.current?.id)
        model.projects.move(chatID, to: b)
        #expect(throws: LocalContextPlan.Issue.stale) { try model.confirmLocalContext(edited) }
        let revoked = try localPlan(model, include: true)
        let bRevision = try #require(model.projects.project(for: model.current?.id)?.instructionBrief?.revision)
        let removed = model.projects.setInstructionBrief("", for: b, expectedRevision: bRevision)
        #expect(removed)
        #expect(throws: LocalContextPlan.Issue.stale) { try model.confirmLocalContext(revoked) }
        #expect(model.draftPrompt == "Review me" && model.current?.messages.isEmpty == true)
        #expect(model.usage.snapshot().day.requests == 0)
    }

    @Test func reviewedRetryRequiresFreshBriefConsent() async throws {
        let fixture = await WorkspaceModelFixture()
        defer { fixture.cleanup() }
        let model = fixture.model
        let (a, _) = try projectPair(model)
        await model.newSession(in: a)
        model.draftPrompt = "break-stream"
        try model.confirmLocalContext(localPlan(model, include: true))
        try await fixture.finish()
        #expect(model.current?.messages.last?.content == "first saw-brief-a")
        let session = try #require(model.current)
        let firstRetry = try LocalContextRetryPlan(session: session, endpoint: model.endpoint, clientID: try #require(model.reviewedLocalClientID), model: model.selectedModel,
                                                   instructions: model.replyStyle.instructions, effort: model.selectedEffort,
                                                   project: model.projects.project(for: session.id))
        #expect(firstRetry.projectBrief == nil)
        try model.confirmLocalRetry(firstRetry)
        try await fixture.finish()
        #expect(model.current?.messages.last?.content == "first")
        let failed = try #require(model.current)
        model.selectedModel = "second"
        let explicit = try LocalContextRetryPlan(session: failed, endpoint: model.endpoint, clientID: try #require(model.reviewedLocalClientID), model: model.selectedModel,
                                                  instructions: model.replyStyle.instructions, effort: model.selectedEffort,
                                                  project: model.projects.project(for: failed.id), includeProjectBrief: true)
        try model.confirmLocalRetry(explicit)
        try await fixture.finish()
        #expect(model.current?.messages.last?.content == "second saw-brief-a")
        #expect(model.current?.messages.last?.receipt?.projectBriefReviewed == true)
        #expect(model.current?.messages.filter { $0.role == .user }.count == 1)
    }

    @Test func cloudNeedsSeparateExactBriefApprovalAndExportedHistoryOmitsRawText() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let options = URLSessionConfiguration.ephemeral
        options.protocolClasses = [BriefCloudFixture.self]
        let session = URLSession(configuration: options)
        defer { session.invalidateAndCancel() }
        let model = ChatViewModel(store: SessionStore(directory: dir), cloudSession: session, autoLoad: false)
        await model.accounts.connect(.openAI, key: "brief-fixture")?.value
        let (a, _) = try projectPair(model)
        await model.newSession(in: a)
        model.draftPrompt = "Cloud ordinary"
        let noBrief = try model.previewCloud(.openAI, modelID: "chat-a", include: [], budget: 1024)
        #expect(noBrief.projectBrief == nil && !noBrief.instructions.contains(alpha))
        try model.confirmCloud(noBrief)
        try await finish(model)
        #expect(model.current?.messages.last?.content == "No brief")
        model.draftPrompt = "Cloud reviewed"
        let consent = try model.previewCloud(.openAI, modelID: "chat-a", include: [], budget: 1024, includeProjectBrief: true)
        #expect(consent.projectBrief?.text == alpha && consent.instructions.contains("> " + alpha))
        let revision = try #require(model.projects.project(for: model.current?.id)?.instructionBrief?.revision)
        let edit = model.projects.setInstructionBrief(alpha + "\nchanged", for: a, expectedRevision: revision)
        #expect(edit)
        #expect(throws: CloudIssue.expired) { try model.confirmCloud(consent) }
        let changedRevision = try #require(model.projects.project(for: model.current?.id)?.instructionBrief?.revision)
        let restore = model.projects.setInstructionBrief(alpha, for: a, expectedRevision: changedRevision)
        #expect(restore)
        let fresh = try model.previewCloud(.openAI, modelID: "chat-a", include: [], budget: 1024, includeProjectBrief: true)
        try model.confirmCloud(fresh)
        try await finish(model)
        #expect(model.current?.messages.last?.content == "Reviewed brief accepted")
        #expect(model.current?.messages.last?.receipt?.projectBriefReviewed == true)
        let id = try #require(model.current?.id)
        let stored = try await SessionStore(directory: dir).load(id: id)
        let json = String(decoding: try JSONEncoder().encode(stored), as: UTF8.self)
        #expect(!json.contains(alpha) && !json.contains(beta))
        model.draftPrompt = "Cloud denied"
        model.projects.toggleLocalOnly(a)
        #expect(throws: CloudIssue.denied) {
            _ = try model.previewCloud(.openAI, modelID: "chat-a", include: [], budget: 1024, includeProjectBrief: true)
        }
        #expect(model.usage.snapshot().day.requests == 2)
    }

    private func finish(_ model: ChatViewModel) async throws {
        for _ in 0..<500 where model.isGenerating { try await Task.sleep(for: .milliseconds(5)) }
        try #require(!model.isGenerating)
    }
}
