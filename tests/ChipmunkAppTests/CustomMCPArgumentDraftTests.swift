import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

@MainActor
struct CustomMCPArgumentDraftTests {
    private func tool(_ schema: String, name: String = "draft_fixture",
                      description: String = "Untrusted description for the selected tool only.") -> CustomMCPTool {
        .init(name: name, description: description,
              descriptor: "{\"name\":\"\(name)\",\"inputSchema\":\(schema),\"annotations\":{\"readOnlyHint\":false},\"unrelatedServerField\":\"do-not-forward\"}")
    }

    private var simple: CustomMCPTool {
        tool(#"{"type":"object","properties":{"key":{"type":"string","minLength":1},"text":{"type":"string","minLength":1}},"required":["key","text"],"additionalProperties":false}"#)
    }

    @Test func modelPacketContainsOnlyExplicitBriefAndSelectedInputMetadata() throws {
        let request = try CustomMCPArgumentDraft(tool: simple, mode: .legacyHandshake, brief: "Create exact synthetic note")
        let packet = try #require(try JSONSerialization.jsonObject(with: Data(request.prompt.utf8)) as? [String: Any])
        #expect(Set(packet.keys) == ["ownerRequest", "untrustedSelectedTool"])
        #expect(packet["ownerRequest"] as? String == "Create exact synthetic note")
        let selected = try #require(packet["untrustedSelectedTool"] as? [String: Any])
        #expect(Set(selected.keys) == ["name", "description", "inputSchema"])
        #expect(selected["name"] as? String == simple.name && selected["description"] as? String == simple.description)
        #expect(!request.prompt.contains("do-not-forward") && !request.prompt.contains("readOnlyHint"))
        #expect(CustomMCPArgumentDraft.instructions.contains("untrusted data"))
        #expect(throws: CustomMCPArgumentDraft.Issue.brief) {
            _ = try CustomMCPArgumentDraft(tool: simple, mode: .legacyHandshake, brief: String(repeating: "x", count: 4097))
        }
        #expect(throws: CustomMCPArgumentDraft.Issue.brief) {
            _ = try CustomMCPArgumentDraft(tool: simple, mode: .legacyHandshake, brief: " ")
        }
    }

    @Test func strictProposalRejectionDoesNotExtractMarkdownOrDuplicateParameters() throws {
        let request = try CustomMCPArgumentDraft(tool: simple, mode: .legacyHandshake, brief: "Set key k and text t")
        #expect(try request.result(#"{"arguments":{"key":"k","text":"t"}}"#) == .arguments(CustomMCPTransport.arguments(#"{"key":"k","text":"t"}"#)))
        #expect(try request.result(#"{"needsInput":"What is the note text?"}"#) == .needsInput("What is the note text?"))
        for invalid in [
            #"{"arguments":{"key":"k","text":"t"},"needsInput":"also"}"#,
            #"{"arguments":{"key":"first","key":"second","text":"t"}}"#,
            #"{"arguments":{"key":"first","\u006bey":"second","text":"t"}}"#,
            #"{"arguments":{"key":"k","text":"t"},"arguments":{"key":"other","text":"different"}}"#,
            #"{"arguments":{"key":"k","text":"t","unexpected":"extra"}}"#,
            #"{"arguments":{"key":"k","text":"t"}} extra"#,
            String(repeating: Character(UnicodeScalar(96)), count: 3) + #"json {"arguments":{"key":"k","text":"t"}}"#,
            #"{"needsInput":""}"#,
            #"{"arguments":{"key":true,"text":"t"}}"#,
            #"{"arguments":{"key":"k","text":"t",}}"#,
        ] {
            #expect(throws: (any Error).self) { _ = try request.result(invalid) }
        }
        #expect(throws: CustomMCPArgumentDraft.Issue.oversizedReply) {
            _ = try request.result(String(repeating: "x", count: 16 * 1024 + 1))
        }
        #expect(throws: CustomMCPProblem.self) {
            _ = try request.result(#"{"arguments":{"key":"k"}}"#)
        }
    }

    @Test func nestedStaticPropertiesAndModernHeaderValuesAreValidated() throws {
        let nested = tool(#"{"type":"object","properties":{"text":{"type":"string","x-mcp-header":"Text"},"nested":{"type":"object","properties":{"enabled":{"type":"boolean","x-mcp-header":"Enabled"},"count":{"type":"integer","x-mcp-header":"Count"},"items":{"type":"array","items":{"type":"string"}}},"required":["enabled","count"]}},"required":["text","nested"]}"#)
        let request = try CustomMCPArgumentDraft(tool: nested, mode: .stateless2026, brief: "Use the supplied synthetic values")
        let valid = #"{"arguments":{"text":"한글","nested":{"enabled":false,"count":42,"items":["one","two"]}}}"#
        let canonical = try CustomMCPTransport.arguments(#"{"nested":{"count":42,"enabled":false,"items":["one","two"]},"text":"한글"}"#)
        #expect(try request.result(valid) == .arguments(canonical))
        for invalid in [
            #"{"arguments":{"text":"x","nested":{"enabled":false,"count":9007199254740992}}}"#,
            #"{"arguments":{"text":"x","nested":{"enabled":1,"count":2}}}"#,
            #"{"arguments":{"text":"x","nested":{"enabled":false,"count":2,"count":3}}}"#,
            #"{"arguments":{"text":"x","nested":{"enabled":false,"count":2,"items":["one",false]}}}"#,
        ] { #expect(throws: (any Error).self) { _ = try request.result(invalid) } }
    }

    @Test func unsupportedSchemasStayManualAndUnknownPropertiesNeverEnterProposal() throws {
        for schema in [
            #"{"type":"object","$ref":"https://example.invalid/schema","properties":{}}"#,
            #"{"type":"object","properties":{"x":{"type":["string","null"]}}}"#,
            #"{"type":"object","properties":{"x":{"type":"array"}}}"#,
            #"{"type":"object","properties":{"x":{"type":"object","patternProperties":{".*":{"type":"string"}},"properties":{}}}}"#,
        ] {
            #expect(throws: CustomMCPArgumentDraft.Issue.unsupported) {
                _ = try CustomMCPArgumentDraft(tool: tool(schema), mode: .legacyHandshake, brief: "Synthetic")
            }
        }
        let open = tool(#"{"type":"object","properties":{"known":{"type":"string"}},"additionalProperties":true}"#)
        let request = try CustomMCPArgumentDraft(tool: open, mode: .legacyHandshake, brief: "Set known")
        #expect(throws: CustomMCPArgumentDraft.Issue.malformedReply) {
            _ = try request.result(#"{"arguments":{"known":"ok","unknown":"invented"}}"#)
        }
    }

    @Test func targetBindingRejectsDifferentDiscoveryScopeToolAndModel() throws {
        let definition = try CustomMCPDefinition(name: "Fixture", endpoint: "http://127.0.0.1:1234/mcp")
        let discovery = UUID()
        let project = CustomMCPScope.project(UUID())
        func target(id: UUID = discovery, scope: CustomMCPScope = project, modelID: String = "model", descriptor: CustomMCPTool? = nil,
                    route: LocalAPIEndpoint = .onDevice) -> CustomMCPArgumentDraftTarget {
            .init(definition: definition, discoveryID: id, serverFingerprint: "synthetic", tool: descriptor ?? simple,
                  scope: scope, origin: .chat("synthetic-chat"), route: route, model: modelID)
        }
        #expect(target() == target())
        #expect(target() != target(id: UUID()))
        #expect(target() != target(scope: .workspace))
        #expect(target() != target(modelID: "new-model"))
        #expect(target() != target(descriptor: tool(#"{"type":"object","properties":{}}"#)))
        #expect(target() != target(route: try #require(LocalAPIEndpoint("http://127.0.0.1:9090/v1"))))
        let runID = UUID(), recipe = UUID()
        var first = target(), second = target()
        first.runbookLink = .init(runbookID: recipe, runID: runID, step: 1, total: 2)
        second.runbookLink = .init(runbookID: recipe, runID: runID, step: 2, total: 2)
        #expect(first != target() && first != second)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_CUSTOM_MCP_DRAFT_DEVICE_LIVE"] == "1"))
    func realAppleDraftStaysInertUntilSeparatelyReviewedAndApproved() async throws {
        try #require(AppleOnDevice.available)
        let endpoint = try #require(ProcessInfo.processInfo.environment["CHIPMUNK_CUSTOM_MCP_ENDPOINT"])
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = ChatViewModel(store: SessionStore(directory: root.appendingPathComponent("chats")),
                                  miniChipsDirectory: root.appendingPathComponent("team"),
                                  workspaceDirectory: root.appendingPathComponent("workspace"), autoLoad: false)
        await model.applyEndpoint(.onDevice)
        try #require(model.selectedModel == AppleOnDevice.modelID)
        let registry = model.plugins.customPlugins
        try registry.add(name: "Fixture", endpoint: endpoint, mode: .stateless2026)
        let definition = try #require(registry.definitions.first)
        try await registry.discover(definition.id)
        let tool = try #require(registry.discoveries[definition.id]?.tools.first(where: { $0.name == "echo_fixture" }))
        let request = try CustomMCPArgumentDraft(tool: tool, mode: .stateless2026, brief: "Use exactly the literal string synthetic-draft-proof as the text argument.")
        var reply: CustomMCPArgumentDraft.Result?, generationIssue: Error?
        let admitted = model.runWorkspaceTask(for: .plugins) { client in
            do {
                reply = try await request.generate(client: client, model: AppleOnDevice.modelID) {
                    model.stopWorkspaceTask(for: .plugins)
                }
            } catch { generationIssue = error }
        }
        #expect(admitted)
        for _ in 0..<3600 where model.isGenerating { try await Task.sleep(for: .milliseconds(25)) }
        try #require(!model.isGenerating)
        if let generationIssue { throw generationIssue }
        let result = try #require(reply)
        guard case .arguments(let json) = result else { Issue.record("On-device model did not produce an argument draft"); return }
        #expect(json == (try CustomMCPTransport.arguments(#"{"text":"synthetic-draft-proof"}"#)))
        #expect(registry.auditRecords.isEmpty && registry.preview == nil && registry.activeID == nil)
        #expect(model.current == nil && model.sessions.isEmpty)
        let preview = try registry.review(definition: definition.id, tool: tool.name, arguments: json)
        #expect(preview.mirroredHeaders.first?.value == "synthetic-draft-proof")
        #expect(registry.auditRecords.isEmpty)
        #expect(registry.confirm(preview.id))
        #expect(!registry.confirm(preview.id))
        for _ in 0..<300 where registry.activeID != nil { try await Task.sleep(for: .milliseconds(100)) }
        guard case .completed(let output, false) = registry.outcome(preview.id) else { Issue.record("Expected explicitly approved MCP call"); return }
        #expect(output.contains("call-1: SYNTHETIC-DRAFT-PROOF"))
        let restored = CustomMCPRegistry(directory: root.appendingPathComponent("workspace"))
        #expect(restored.auditRecords == registry.auditRecords && restored.auditRecords.first?.state == .completed)
        #expect(restored.outcome(preview.id) == nil && restored.enabledProfiles.isEmpty)
        print("Actual Apple draft remained inert until separate exact review and one-shot modern fixture approval.")
    }
}

private final class DraftArgumentModelProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, request.value(forHTTPHeaderField: "Authorization") == nil,
              request.value(forHTTPHeaderField: "Cookie") == nil else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return
        }
        let reply: Data
        switch (request.httpMethod, url.path) {
        case ("GET", "/v1/models"):
            reply = Data(#"{"data":[{"id":"draft-fixture"}]}"#.utf8)
        case ("POST", "/v1/chat/completions"):
            let stream = request.httpBody.map(InputStream.init(data:)) ?? request.httpBodyStream
            stream?.open()
            defer { stream?.close() }
            guard let stream, let object = try? JSONSerialization.jsonObject(with: stream) as? [String: Any],
                  let messages = object["messages"] as? [[String: Any]] else {
                client?.urlProtocol(self, didFailWithError: URLError(.cannotDecodeContentData)); return
            }
            #expect(object["model"] as? String == "draft-fixture")
            #expect(messages.count == 2)
            #expect(messages.first?["role"] as? String == "system")
            #expect(messages.first?["content"] as? String == CustomMCPArgumentDraft.instructions)
            #expect(messages.last?["role"] as? String == "user")
            var oversize = false
            if let prompt = messages.last?["content"] as? String,
               let packet = try? JSONSerialization.jsonObject(with: Data(prompt.utf8)) as? [String: Any] {
                #expect(Set(packet.keys) == ["ownerRequest", "untrustedSelectedTool"])
                let user = packet["ownerRequest"] as? String
                oversize = user == "Use oversized response fixture"
                #expect(oversize || user == "Use exact synthetic values")
                #expect(!prompt.contains("private-sentinel"))
                #expect(!prompt.contains("do-not-forward"))
            } else { Issue.record("Missing explicit draft packet") }
            let text = oversize ? String(repeating: "x", count: 17 * 1024) : #"{"arguments":{"key":"fixture-key","text":"fixture-text"}}"#
            let delta = try! JSONSerialization.data(withJSONObject: ["choices":[["delta":["content":text]]]])
            reply = Data(("data: " + String(decoding: delta, as: UTF8.self) + "\n\ndata: {\"choices\":[{\"delta\":{},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n").utf8)
        default:
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL)); return
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor
extension CustomMCPArgumentDraftTests {
    @Test func productionWorkspaceModelRequestIncludesOnlyReviewedPacketAndDoesNotSendOrSave() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DraftArgumentModelProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let model = ChatViewModel(store: SessionStore(directory: root.appendingPathComponent("chats")),
                                  miniChipsDirectory: root.appendingPathComponent("team"),
                                  workspaceDirectory: root.appendingPathComponent("workspace"), autoLoad: false)
        let route = try #require(LocalAPIEndpoint("http://127.0.0.1:32767/v1"))
        await model.applyEndpoint(route, session: session)
        try #require(model.selectedModel == "draft-fixture")
        model.draftPrompt = "private-sentinel"
        model.chip.draft = "other-private-sentinel"
        let registry = CustomMCPRegistry()
        let request = try CustomMCPArgumentDraft(tool: simple, mode: .legacyHandshake, brief: "Use exact synthetic values")
        var result: CustomMCPArgumentDraft.Result?, generationIssue: Error?
        #expect(model.runWorkspaceTask(for: .plugins) { client in
            do { result = try await request.generate(client: client, model: "draft-fixture") { model.stopWorkspaceTask(for: .plugins) } }
            catch { generationIssue = error }
        })
        for _ in 0..<500 where model.isGenerating { try await Task.sleep(for: .milliseconds(10)) }
        try #require(!model.isGenerating)
        if let generationIssue { throw generationIssue }
        #expect(result == .arguments(try CustomMCPTransport.arguments(#"{"key":"fixture-key","text":"fixture-text"}"#)))
        #expect(registry.auditRecords.isEmpty && registry.preview == nil && registry.activeID == nil)
        #expect(model.draftPrompt == "private-sentinel" && model.chip.draft == "other-private-sentinel")
        #expect(model.sessions.isEmpty && model.current == nil)
        #expect(model.usage.snapshot().day.requests == 1)
    }
}

extension CustomMCPArgumentDraftTests {
    @Test func reusableStrictJSONAcceptsExactNumberGrammarAndRejectsAmbiguousKeys() throws {
        for valid in [
            #"{"n":0,"m":-0.25e+2,"x":2E-3,"t":true,"f":false,"null":null}"#,
            #"{"escaped":"\"\\\uD83D\uDE00","nested":[{"key":"value"}]}"#,
            #"{"name":"한글","items":[]}"#,
        ] {
            try CustomMCPStrictJSON.validateObject(Data(valid.utf8), maxBytes: 1024)
        }
        for invalid in [
            #"{"n":01}"#, #"{"n":+1}"#, #"{"n":1.}"#, #"{"n":1e}"#, #"{"n":NaN}"#,
            #"{"n":Infinity}"#, #"{"x":truefalse}"#, #"{"nested":{"a":1,"\u0061":2}}"#,
            #"{"escaped":"\uD800"}"#, #"{"n":1,}"#, #"{"n":1} {"n":2}"#, "[]",
        ] {
            #expect(throws: CustomMCPStrictJSON.Issue.self) {
                try CustomMCPStrictJSON.validateObject(Data(invalid.utf8), maxBytes: 1024)
            }
        }
        #expect(throws: CustomMCPStrictJSON.Issue.self) {
            try CustomMCPStrictJSON.validateObject(Data(#"{"a":{"b":{"c":1}}}"#.utf8), maxBytes: 1024, maxDepth: 1)
        }
        #expect(throws: CustomMCPStrictJSON.Issue.self) {
            try CustomMCPStrictJSON.validateObject(Data(#"{"a":[1,2,3]}"#.utf8), maxBytes: 1024, maxNodes: 2)
        }
    }
}

@MainActor
extension CustomMCPArgumentDraftTests {
    @Test func productionModelReplyOverflowStopsGenerationWithoutDraftOrToolDispatch() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DraftArgumentModelProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let model = ChatViewModel(store: SessionStore(directory: root.appendingPathComponent("chats")),
                                  miniChipsDirectory: root.appendingPathComponent("team"),
                                  workspaceDirectory: root.appendingPathComponent("workspace"), autoLoad: false)
        let route = try #require(LocalAPIEndpoint("http://127.0.0.1:32767/v1"))
        await model.applyEndpoint(route, session: session)
        try #require(model.selectedModel == "draft-fixture")
        model.draftPrompt = "private-sentinel"
        let request = try CustomMCPArgumentDraft(tool: simple, mode: .legacyHandshake, brief: "Use oversized response fixture")
        let registry = CustomMCPRegistry()
        var result: CustomMCPArgumentDraft.Result?, failure: Error?, stopped = false
        #expect(model.runWorkspaceTask(for: .plugins) { client in
            do {
                result = try await request.generate(client: client, model: "draft-fixture") {
                    stopped = true; model.stopWorkspaceTask(for: .plugins)
                }
            } catch { failure = error }
        })
        for _ in 0..<500 where model.isGenerating { try await Task.sleep(for: .milliseconds(10)) }
        try #require(!model.isGenerating)
        #expect(stopped && result == nil)
        #expect(failure as? CustomMCPArgumentDraft.Issue == .oversizedReply)
        #expect(model.draftPrompt == "private-sentinel" && model.sessions.isEmpty)
        #expect(registry.preview == nil && registry.auditRecords.isEmpty && registry.activeID == nil)
    }
}
