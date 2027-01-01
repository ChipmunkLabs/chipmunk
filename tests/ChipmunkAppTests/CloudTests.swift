import Foundation
import Security
import Testing
import ChipmunkCore
@testable import ChipmunkApp

private final class FixtureCloud: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url else { return }
        var body = "", status = 200
        let list = ["/v1/models", "/v1beta/models", "/v1/language-models"].contains(url.path)
        if url.host == "api.openai.com", request.value(forHTTPHeaderField: "Authorization") == "Bearer example" {
            if list { body = #"{"data":[{"id":"chat-a"},{"id":"spent"}]}"# }
            else if url.path == "/v1/responses" {
                let stream = request.httpBody.map(InputStream.init(data:)) ?? request.httpBodyStream
                stream?.open()
                defer { stream?.close() }
                let obj = stream.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                let turns = obj?["input"] as? [[String: String]]
                if obj?["model"] as? String == "spent" { status = 429; body = "do not repeat this service error" }
                else if turns?.count == 1, turns?.first?["content"] == "partial-counted" {
                    body = """
                    data: {"type":"response.output_text.delta","delta":"partial answer"}

                    data: {"type":"response.incomplete","response":{"incomplete_details":{"reason":"max_output_tokens"},"usage":{"input_tokens":23,"output_tokens":7}}}

                    """ + "\n"
                }
                else if turns?.count == 1, turns?.first?["content"] == "send this", obj?["store"] as? Bool == false {
                    body = """
                    data: {"type":"response.output_text.delta","delta":"Hi"}

                    data: {"type":"response.output_text.delta","delta":" there"}

                    data: {"type":"response.completed","response":{"status":"completed","usage":{"input_tokens":12,"output_tokens":2}}}

                    """
                } else { status = 400 }
            } else { status = 404 }
        } else if url.host == "generativelanguage.googleapis.com",
                  request.value(forHTTPHeaderField: "x-goog-api-key") == "gemini-fixture",
                  request.value(forHTTPHeaderField: "Authorization") == nil {
            if list {
                if URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains(where: { $0.name == "pageToken" && $0.value == "next" }) == true {
                    body = #"{"models":[{"name":"models/gemini-second","supportedGenerationMethods":["generateContent"]}]}"#
                } else {
                    body = #"{"models":[{"name":"models/gemini-text","supportedGenerationMethods":["generateContent"]},{"name":"models/gemini-image","supportedGenerationMethods":["generateContent"]},{"name":"models/gemini-embedding","supportedGenerationMethods":["embedContent"]}],"nextPageToken":"next"}"#
                }
            } else if url.path == "/v1beta/models/gemini-text:streamGenerateContent", url.query == "alt=sse" {
                body = """
                data: {"candidates":[{"index":0,"content":{"role":"model","parts":[{"text":"hidden","thought":true},{"text":"Gemini "}]} }]}
                
                data: {"candidates":[{"content":{"parts":[{"text":"reply"}]},"finishReason":"STOP","index":0}]}
                
                data: {"usageMetadata":{"promptTokenCount":12,"candidatesTokenCount":2,"thoughtsTokenCount":3}}
                
                """ + "\n"
            } else { status = 400 }
        } else if url.host == "api.grok.com",
                  request.value(forHTTPHeaderField: "Authorization") == "Bearer grok-fixture" {
            if list {
                body = #"{"models":[{"id":"grok-text","input_modalities":["text"],"output_modalities":["text"]},{"id":"grok-image","input_modalities":["text"],"output_modalities":["image"]}]}"#
            } else if url.path == "/v1/responses" {
                body = """
                data: {"type":"response.output_text.delta","delta":"Grok reply"}
                
                data: {"type":"response.completed","response":{"status":"completed","usage":{"input_tokens":9,"output_tokens":4}}}
                
                data: [DONE]
                
                """
            } else { status = 400 }
        } else { status = 401 }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: [
            "Content-Type": list ? "application/json" : "text/event-stream"
        ])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor
struct CloudTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private func model() async -> ChatViewModel {
        let options = URLSessionConfiguration.ephemeral
        options.protocolClasses = [FixtureCloud.self]
        let model = ChatViewModel(store: SessionStore(directory: root), cloudSession: URLSession(configuration: options), autoLoad: false)
        await model.accounts.connect(.openAI, key: "example")?.value
        return model
    }

    private func waitForReply(_ m: ChatViewModel) async throws {
        for _ in 0..<400 where m.isGenerating { try await Task.sleep(nanoseconds: 5_000_000) }
        try #require(!m.isGenerating)
    }

    @Test func approvedSnapshotExcludesPreviousContextAndStoresReceipt() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let m = await model()
        #expect(m.accounts.connections[.openAI]?.models == ["chat-a", "spent"])
        await m.newSession()
        for _ in 0..<2 {
            m.draftPrompt = "send this"
            let turn = try m.previewCloud(.openAI, modelID: "chat-a", include: [], budget: 1024)
            try m.confirmCloud(turn)
            #expect(throws: CloudIssue.self) { try m.confirmCloud(turn) }
            try await waitForReply(m)
            #expect(m.current?.messages.last?.content == "Hi there")
            #expect(m.current?.messages.last?.receipt?.outputTokens == 2)
        }
        #expect(m.current?.messages.count == 4)
        let usage = m.usage.snapshot()
        #expect(usage.day.requests == 2 && usage.day.completed == 2)
        #expect(usage.day.knownInputTokens == 24 && usage.day.knownOutputTokens == 4)
        #expect(usage.routes.first(where: { $0.route == .openAI })?.day.requests == 2)
        #expect(m.connection == .unavailable)
        let saved = try await SessionStore(directory: root).load(id: #require(m.current?.id))
        #expect(saved.messages.last?.receipt?.provider == "OpenAI API")
        #expect(saved.messages.last?.receipt?.inputTokens == 12)
        #expect(!String(decoding: try JSONEncoder().encode(saved), as: UTF8.self).contains("example"))
    }

    @Test func rejectedCloudReviewCannotBeReusedAfterExactDraftRestored() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let m=await model()
        m.draftPrompt="send this"
        let previous=try m.previewCloud(.openAI,modelID:"chat-a",include:[],budget:1024)
        m.draftPrompt="different"
        #expect(throws:CloudIssue.expired){try m.confirmCloud(previous)}
        m.draftPrompt="send this"
        #expect(throws:CloudIssue.expired){try m.confirmCloud(previous)}
        #expect(m.current==nil && m.usage.snapshot().day.requests==0)
        let fresh=try m.previewCloud(.openAI,modelID:"chat-a",include:[],budget:1024)
        try m.confirmCloud(fresh)
        try await waitForReply(m)
        #expect(m.current?.messages.last?.content=="Hi there" && m.usage.snapshot().day.completed==1)
    }

    @Test func cloudReviewLifetimeCannotBeExtendedByWallClockRollback() throws {
        let date=Date(),clock=ContinuousClock.now
        let turn=CloudTurn(provider:.openAI,model:"chat-a",connection:UUID(),chatID:nil,nextEvent:nil,
            prompt:"synthetic",context:[],instructions:"fixture",budget:1024,expires:date.addingTimeInterval(300),
            reviewedAt:date,monotonicStart:clock)
        #expect(turn.isUnexpired(now:date.addingTimeInterval(1),monotonic:clock.advanced(by:.seconds(299))))
        #expect(!turn.isUnexpired(now:date.addingTimeInterval(-1),monotonic:clock))
        #expect(!turn.isUnexpired(now:date.addingTimeInterval(1),monotonic:clock.advanced(by:.seconds(300))))
    }

    @Test func staleExpiredRevokedAndLocalOnlyRequestsDoNotSend() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let m = await model()
        let project = m.projects.create("Strict")
        let id = try #require(project)
        await m.newSession(in: id)
        m.draftPrompt = "send this"
        let plan = try m.previewCloud(.openAI, modelID: "chat-a", include: [], budget: 1024)
        m.draftPrompt = "do not share"
        #expect(throws: CloudIssue.expired) { try m.confirmCloud(plan) }
        m.draftPrompt = "send this"
        let expired = try m.previewCloud(.openAI, modelID: "chat-a", include: [], budget: 512, at: Date.distantPast)
        #expect(throws: CloudIssue.expired) { try m.confirmCloud(expired) }
        m.projects.toggleLocalOnly(id)
        #expect(throws: CloudIssue.expired) { try m.confirmCloud(plan) }
        m.projects.toggleLocalOnly(id)
        m.accounts.disconnect(.openAI)
        #expect(throws: CloudIssue.expired) { try m.confirmCloud(plan) }
        #expect(m.current?.messages.isEmpty == true)
        #expect(m.draftPrompt == "send this")
    }

    @Test func orphanedProjectMembershipBlocksCloudPreviewAndPreviouslyApprovedRequest() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let m = await model()
        await m.newSession()
        let id = try #require(m.current?.id)
        m.draftPrompt = "send this"
        #expect(m.cloudAllowed)
        let previous = try m.previewCloud(.openAI, modelID: "chat-a", include: [], budget: 1024)
        m.projects = try PropertyListDecoder().decode(ChatProjects.self,
            from: ProjectMembershipFixture.orphaned(id))
        #expect(!m.projects.valid && m.projects.project(for: id) == nil)
        #expect(!m.cloudAllowed)
        #expect(throws: CloudIssue.denied) {
            _ = try m.previewCloud(.openAI, modelID: "chat-a", include: [], budget: 1024)
        }
        #expect(throws: CloudIssue.expired) { try m.confirmCloud(previous) }
        #expect(m.current?.messages.isEmpty == true)
        #expect(m.draftPrompt == "send this")
        #expect(m.usage.snapshot().day.requests == 0)
    }

    @Test func actualCloudFailureKeepsProviderReportedUsageInLedgerAndSavedReceipt() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let m = await model()
        m.draftPrompt = "partial-counted"
        try m.confirmCloud(m.previewCloud(.openAI, modelID: "chat-a", include: [], budget: 1024))
        try await waitForReply(m)
        #expect(m.current?.messages.last?.state == .interrupted)
        #expect(m.current?.messages.last?.content == "partial answer")
        #expect(m.current?.messages.last?.receipt?.inputTokens == 23)
        #expect(m.current?.messages.last?.receipt?.outputTokens == 7)
        let usage = m.usage.snapshot().day
        #expect(usage.requests == 1 && usage.interrupted == 1 && usage.completed == 0)
        #expect(usage.knownInputTokens == 23 && usage.knownOutputTokens == 7)
        let saved = try await SessionStore(directory: root).load(id: #require(m.current?.id))
        #expect(saved.messages.last?.receipt?.inputTokens == 23 && saved.messages.last?.receipt?.outputTokens == 7)
        #expect(!m.canRetryLastReply)
    }

    @Test func spentAccountIsNotRetriedOrSilentlyRerouted() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let m = await model()
        m.draftPrompt = "send this"
        try m.confirmCloud(m.previewCloud(.openAI, modelID: "spent", include: [], budget: 1024))
        try await waitForReply(m)
        #expect(m.current?.messages.last?.state == .failed)
        #expect(!m.canRetryLastReply)
        #expect(m.errorNotice?.message == CloudIssue.quota.localizedDescription)
        #expect(m.current?.messages.last?.receipt?.remote == true)
        #expect(m.current?.messages.count == 2)
        #expect(m.usage.snapshot().day.failed == 1 && m.usage.snapshot().day.requests == 1)
        #expect(m.usage.snapshot().day.knownInputTokens == nil)
        m.retryLastReply()
        #expect(!m.isGenerating)
    }

    @Test func requestsUseProviderSpecificLimitsAndStreamingCompletion() throws {
        func proposal(_ provider: CloudProvider) -> CloudTurn {
            CloudTurn(provider: provider, model: "sample", connection: UUID(), chatID: nil, nextEvent: nil,
                      prompt: "Question", context: [], instructions: "Help", budget: 1024, expires: Date.distantFuture)
        }
        let auth = try CloudTransport.request(.anthropic, token: "example", turn: proposal(.anthropic))
        #expect(auth.value(forHTTPHeaderField: "x-api-key") == "example")
        #expect(auth.value(forHTTPHeaderField: "Authorization") == nil)
        let plan = try #require(try JSONSerialization.jsonObject(with: proposal(.plan).body()) as? [String: Any])
        #expect(plan["store"] as? Bool == false && plan["stream"] as? Bool == true && plan["max_output_tokens"] == nil)
        var stream = CloudStream(turn: proposal(.anthropic))
        _ = try stream.consume(#"data: {"type":"message_start","message":{"usage":{"input_tokens":10}}}"#)
        let text = try stream.consume(#"data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"reply"}}"#)
        #expect(text == "reply")
        _ = try stream.consume(#"data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":1}}"#)
        _ = try stream.consume(#"data: {"type":"message_stop"}"#)
        #expect(stream.complete && stream.receipt.inputTokens == 10 && stream.receipt.outputTokens == 1)
        var truncated = CloudStream(turn: proposal(.openAI))
        #expect(throws: CloudIssue.interrupted) { try truncated.consume(#"data: {"type":"response.incomplete"}"#) }
    }

    @Test func newProvidersRequireExactDistinctRoutingAndRecordUsage() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let m = await model()
        await m.accounts.connect(.gemini, key: "gemini-fixture")?.value
        await m.accounts.connect(.grok, key: "grok-fixture")?.value
        #expect(m.accounts.connections[.gemini]?.models == ["gemini-second", "gemini-text"])
        #expect(m.accounts.connections[.grok]?.models == ["grok-text"])
        await m.newSession()
        m.draftPrompt = "send this"
        let gemini = try m.previewCloud(.gemini, modelID: "gemini-text", include: [], budget: 1024)
        let geminiRequest = try CloudTransport.request(.gemini, token: "gemini-fixture", turn: gemini)
        #expect(geminiRequest.url?.host == "generativelanguage.googleapis.com")
        #expect(geminiRequest.url?.absoluteString.contains("gemini-fixture") == false)
        let body = try #require(try JSONSerialization.jsonObject(with: gemini.body()) as? [String: Any])
        #expect((body["generationConfig"] as? [String: Any])?["maxOutputTokens"] as? Int == 1024)
        #expect(body["tools"] == nil && body["systemInstruction"] != nil)
        try m.confirmCloud(gemini)
        try await waitForReply(m)
        #expect(m.current?.messages.last?.content == "Gemini reply")
        #expect(m.current?.messages.last?.receipt?.outputTokens == 5)
        m.draftPrompt = "send this"
        let grok = try m.previewCloud(.grok, modelID: "grok-text", include: [], budget: 1024)
        let grokRequest = try CloudTransport.request(.grok, token: "grok-fixture", turn: grok)
        #expect(grokRequest.url?.absoluteString == "https://api.grok.com/v1/responses")
        let grokBody = try #require(try JSONSerialization.jsonObject(with: grok.body()) as? [String: Any])
        #expect(grokBody["store"] as? Bool == false && grokBody["max_output_tokens"] as? Int == 1024)
        #expect((grokBody["input"] as? [[String: String]])?.count == 1)
        #expect(throws: CloudIssue.denied) { _ = try CloudTransport.request(.gemini, token: "example", turn: grok) }
        try m.confirmCloud(grok)
        try await waitForReply(m)
        #expect(m.current?.messages.last?.content == "Grok reply")
        let summary = m.usage.snapshot()
        #expect(summary.routes.first(where: { $0.route == .gemini })?.day.knownOutputTokens == 5)
        #expect(summary.routes.first(where: { $0.route == .grok })?.day.knownOutputTokens == 4)
        #expect(summary.routes.first(where: { $0.route == .openAI })?.day.requests == 0)
    }

    @Test func geminiRequiresCleanStopAndRejectsModelPathInjection() throws {
        func turn(_ model: String) -> CloudTurn {
            CloudTurn(provider: .gemini, model: model, connection: UUID(), chatID: nil, nextEvent: nil,
                      prompt: "Question", context: [], instructions: "Help", budget: 1024, expires: Date.distantFuture)
        }
        for name in ["../other", "foo/bar", "foo?key=bad", "a%2Fb", "..", "foo:evil"] {
            #expect(throws: CloudIssue.invalid) { _ = try CloudTransport.request(.gemini, token: "example", turn: turn(name)) }
        }
        var parser = CloudStream(turn: turn("gemini-text"))
        let delta = try parser.consume(#"data: {"candidates":[{"content":{"parts":[{"text":"hello"}]}}]}"#)
        #expect(delta == "hello")
        #expect(throws: CloudIssue.interrupted) { try parser.endOfStream() }
        #expect(throws: CloudIssue.outputLimit) {
            _ = try parser.consume(#"data: {"candidates":[{"finishReason":"MAX_TOKENS"}]}"#)
        }
        var tool = CloudStream(turn: turn("gemini-text"))
        #expect(throws: CloudIssue.unsupportedOutput) {
            _ = try tool.consume(#"data: {"candidates":[{"content":{"parts":[{"functionCall":{"name":"unexpected"}}]}}]}"#)
        }
        var blocked = CloudStream(turn: turn("gemini-text"))
        #expect(throws: CloudIssue.filtered) {
            _ = try blocked.consume(#"data: {"promptFeedback":{"blockReason":"SAFETY"}}"#)
        }
    }

    @Test func rememberedAPIKeysRequireExplicitReconnectAndCanBeForgottenOrReset() async throws {
        let name = "CloudKeyFixture-" + UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: name))
        defer { prefs.removePersistentDomain(forName: name) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FixtureCloud.self]
        let session = URLSession(configuration: configuration)
        let vault = CloudKeyVault.memory()
        let initial = CloudAccounts(preferences: prefs, session: session, keyVault: vault)
        await initial.connect(.gemini, key: "gemini-fixture", remember: true)?.value
        #expect(initial.isSaved(.gemini))
        #expect(initial.connections[.gemini] != nil)
        let id = try #require(initial.savedKeys[.gemini])
        #expect(!String(describing: prefs.persistentDomain(forName: name)).contains("gemini-fixture"))
        #expect(throws: CredentialError.self) { _ = try vault.load(.grok, id: id) }
        initial.disconnect(.gemini)
        #expect(initial.connections[.gemini] == nil && initial.isSaved(.gemini))

        let reopened = CloudAccounts(preferences: prefs, session: session, keyVault: vault)
        #expect(reopened.connections.isEmpty && reopened.loading == nil && reopened.isSaved(.gemini))
        #expect(reopened.connect(.gemini, key: "gemini-fixture") == nil)
        await reopened.connect(.gemini, key: "", useSaved: true)?.value
        #expect(reopened.connections[.gemini] != nil)
        reopened.forget(.gemini)
        #expect(reopened.connections[.gemini] == nil && !reopened.isSaved(.gemini))
        #expect(throws: CredentialError.self) { _ = try vault.load(.gemini, id: id) }
        await reopened.connect(.grok, key: "grok-fixture", remember: true)?.value
        let grokID = try #require(reopened.savedKeys[.grok])
        try reopened.reset()
        #expect(reopened.connections.isEmpty && reopened.savedKeys.isEmpty)
        #expect(throws: CredentialError.self) { _ = try vault.load(.grok, id: grokID) }
        #expect(CloudAccounts(preferences: prefs, session: session, keyVault: vault).savedKeys.isEmpty)
    }

    @MainActor @Test func verifiedPlanRegistrationDoesNotOverwriteAnotherLocalSignIn() throws {
        let name="ChipmunkSyntheticPlan-"+UUID().uuidString
        let prefs=try #require(UserDefaults(suiteName:name))
        defer{prefs.removePersistentDomain(forName:name)}
        let host="urn:uuid:"+UUID().uuidString.lowercased()
        prefs.set(host,forKey:ChatGPTPlan.hostKey)
        func fixture(_ client:String)->ChatGPTPlan {
            .init(clientID:client,identity:"synthetic",display:"Fixture",access:"fixture",refresh:"fixture",expiry:Date().addingTimeInterval(60))
        }
        #expect(prefs.string(forKey:ChatGPTPlan.clientKey)==nil)
        #expect(!ChatGPTPlan.validClientID("fauté") && !ChatGPTPlan.validClientID(ChatGPTPlan.dynamic))
        try ChatGPTPlan.commitVerifiedRegistration(fixture("client_a"),preferences:prefs,host:host,previous:nil)
        #expect(prefs.string(forKey:ChatGPTPlan.clientKey)=="client_a")
        #expect(throws:CloudIssue.identity){
            try ChatGPTPlan.commitVerifiedRegistration(fixture("client_b"),preferences:prefs,host:host,previous:nil)
        }
        #expect(prefs.string(forKey:ChatGPTPlan.clientKey)=="client_a")
        try ChatGPTPlan.commitVerifiedRegistration(fixture("client_a"),preferences:prefs,host:host,previous:"client_a")
        #expect(throws:CloudIssue.identity){
            try ChatGPTPlan.commitVerifiedRegistration(fixture("client_b"),preferences:prefs,host:host,previous:"client_a")
        }
        #expect(prefs.string(forKey:ChatGPTPlan.clientKey)=="client_a")
    }

    @Test func identityIsSeparateFromPlanAndNoCallbackIsReused() throws {
        #expect(!ChatGPTPlan.hasPlanPermission("openid email"))
        #expect(ChatGPTPlan.hasPlanPermission(ChatGPTPlan.scope))
        let url = try ChatGPTPlan.authorization(host: "urn:uuid:sample", existing: nil, state: "test", nonce: "one", verifier: "opaque")
        #expect(url.host == "auth.openai.com" && !url.absoluteString.contains("opaque"))
        let request = "GET /?state=test&code=one&client_id=registration HTTP/1.1\r\nHost: 127.0.0.1:53682\r\n\r\n"
        let grant = try PluginSignIn.parse(Data(request.utf8), state: "test")?.get()
        #expect(grant?.clientID == "registration")
        #expect(PluginSignIn.parse(Data(request.utf8), state: "wrong") == nil)
        let data = Data(#"{"sub":"user","iss":"https://auth.openai.com","aud":"app","nonce":"single","exp":20,"iat":2}"#.utf8)
        let identity = try JSONDecoder().decode(PlanIdentity.self, from: data)
        #expect(identity.valid(client: "app", nonce: "single", now: 5))
        #expect(!identity.valid(client: "other", nonce: "single", now: 5))
        #expect(!identity.valid(client: "app", nonce: "wrong", now: 5))
        #expect(!identity.valid(client: "app", nonce: "single", now: 20))
        #expect(throws: CloudIssue.identity) { try PlanIdentity.verify("bad", keys: Data(), client: "app", nonce: "one") }
    }
}
