import Foundation
import Testing
@testable import ChipmunkApp

private actor PromptMCPFixture {
    let mode: CustomMCPProtocolMode
    let name = "review-한글"
    var methods: [String] = []
    var listed = 0
    var gets = 0
    var changed = false
    var invalidRole = false
    var inputRequired = false
    var holdGet = false
    var holdList = false
    var repeatCursor = false
    var lastHeader: String?
    var lastValues: [String: String] = [:]

    init(mode: CustomMCPProtocolMode) { self.mode = mode }
    func change() { changed = true }
    func useInvalidRole() { invalidRole = true }
    func requireInput() { inputRequired = true; invalidRole = false }
    func blockGet() { holdGet = true }
    func blockList() { holdList = true }
    func setRepeatCursor() { repeatCursor = true }

    func send(_ request: URLRequest, id: Int?) async throws -> CustomMCPHTTPReply {
        let url = try #require(request.url)
        #expect(url.absoluteString == "http://127.0.0.1:3000/mcp")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil && request.value(forHTTPHeaderField: "Cookie") == nil)
        if request.httpMethod == "DELETE" {
            #expect(mode == .legacyHandshake)
            return .init(status: 204, url: url, data: Data(), contentType: nil, sessionID: nil)
        }
        let body = try #require(request.httpBody)
        let packet = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        let method = try #require(packet["method"] as? String)
        let params = try #require(packet["params"] as? [String: Any])
        methods.append(method)
        let modern = mode == .stateless2026
        var result: [String: Any] = [:]
        if modern {
            #expect(request.value(forHTTPHeaderField: "MCP-Protocol-Version") == "2026-07-28")
            #expect(request.value(forHTTPHeaderField: "Mcp-Method") == method)
            #expect(request.value(forHTTPHeaderField: "Mcp-Session-Id") == nil)
            let meta = try #require(params["_meta"] as? [String: Any])
            #expect(meta["io.modelcontextprotocol/protocolVersion"] as? String == "2026-07-28")
            #expect((meta["io.modelcontextprotocol/clientCapabilities"] as? [String: Any])?.isEmpty == true)
            result["resultType"] = "complete"
            result["_meta"] = ["io.modelcontextprotocol/serverInfo":["name":"Prompt fixture","version":"1"]]
        }
        switch method {
        case "initialize":
            #expect(!modern)
            result = ["protocolVersion":"2025-11-25","capabilities":["prompts":[:]],"serverInfo":["name":"Prompt fixture","version":"1"]]
        case "notifications/initialized", "notifications/cancelled":
            #expect(!modern)
            return .init(status: 202, url: url, data: Data(), contentType: nil, sessionID: "prompt-session")
        case "server/discover":
            #expect(modern)
            result["supportedVersions"] = ["2026-07-28"]; result["capabilities"] = ["prompts":[:]]
            result["ttlMs"] = 0; result["cacheScope"] = "private"
        case "prompts/list":
            listed += 1
            if holdList { try await Task.sleep(for: .seconds(60)) }
            let valid: [String: Any] = ["name":name,"description":changed ? "Changed" : "Untrusted review instructions",
                                        "arguments":[["name":"topic","required":true],["name":"detail","required":false]],
                                        "icons":[["src":"https://fixture.invalid/never-fetch","mimeType":"image/png"]]]
            let invalid: [String: Any] = ["name":"invalid","arguments":[["name":"x"],["name":"x"]]]
            result["prompts"] = params["cursor"] == nil ? [valid, invalid] : []
            if repeatCursor { result["nextCursor"] = "same" }
            if modern { result["ttlMs"] = 0; result["cacheScope"] = "private" }
        case "prompts/get":
            gets += 1
            #expect((params["name"] as? String)?.utf8.elementsEqual(name.utf8) == true)
            let arguments = try #require(params["arguments"] as? [String: String])
            lastValues = arguments
            if modern {
                lastHeader = request.value(forHTTPHeaderField: "Mcp-Name")
                #expect(lastHeader == CustomMCPModernHeaders.encode(name))
            }
            if holdGet { try await Task.sleep(for: .seconds(60)) }
            if inputRequired {
                result["resultType"] = "input_required"
                result["requestState"] = "untrusted continuation"
            } else {
                result["description"] = "Synthetic prompt"
                result["messages"] = [
                    ["role":invalidRole ? "system" : "user","content":["type":"text","text":"Review \(arguments["topic"] ?? "")"]],
                    ["role":"assistant","content":["type":"text","text":"Synthetic assistant example"]],
                    ["role":"user","content":["type":"resource","resource":["uri":"https://fixture.invalid/never-fetch","text":"withheld-embedded-sentinel","mimeType":"text/plain"]]],
                    ["role":"user","content":["type":"image","data":"withheld-image-sentinel","mimeType":"image/png"]]
                ]
            }
        default:
            Issue.record("Unexpected prompt fixture method \(method)")
            throw CustomMCPProblem.malformed
        }
        let data = try JSONSerialization.data(withJSONObject: ["jsonrpc":"2.0","id":id ?? -1,"result":result])
        return .init(status: 200, url: url, data: data, contentType: "application/json", sessionID: modern ? nil : "prompt-session")
    }
}

@MainActor
struct CustomMCPPromptTests {
    private func settle(_ registry: CustomMCPRegistry) async throws {
        for _ in 0..<300 where registry.activeID != nil { try await Task.sleep(for: .milliseconds(10)) }
        try #require(registry.activeID == nil)
    }

    @Test func legacyAndModernPromptOnlyServersUseExactOwnerScopeGrantAndInertRoleLabels() async throws {
        for mode in [CustomMCPProtocolMode.legacyHandshake, .stateless2026] {
            let fixture = PromptMCPFixture(mode: mode)
            let registry = CustomMCPRegistry(http: { try await fixture.send($0, id: $1) })
            try registry.add(name: "Synthetic prompts", endpoint: "http://localhost:3000/mcp", mode: mode)
            let id = try #require(registry.definitions.first?.id), owner = UUID(), project = CustomMCPScope.project(UUID())
            let origin = CustomMCPResultOrigin.chat("original")
            try await registry.discoverPrompts(id, owner: owner, scope: project, origin: origin)
            let catalog = try #require(registry.prompts(owner: owner, definitionID: id, scope: project, origin: origin))
            #expect(catalog.server.capabilities == ["prompts"] && catalog.prompts.count == 1 && catalog.excludedCount == 1)
            let prompt = try #require(catalog.prompts.first)
            #expect(registry.prompts(owner: UUID(), definitionID: id, scope: project, origin: origin) == nil)
            #expect(registry.prompts(owner: owner, definitionID: id, scope: .workspace, origin: origin) == nil)
            #expect(registry.prompts(owner: owner, definitionID: id, scope: project, origin: .chat("other")) == nil)
            #expect(await fixture.gets == 0 && registry.auditRecords.isEmpty)
            #expect(throws: CustomMCPPromptIssue.grant) {
                _ = try registry.reviewPrompt(prompt.id, values: ["topic":"synthetic"], owner: owner, definitionID: id, scope: project, origin: origin)
            }
            let grant = try registry.enablePrompt(prompt.id, owner: owner, definitionID: id, scope: project, origin: origin)
            #expect(registry.promptGrantCount(in: project) == 1 && registry.resourceGrantCount(in: project) == 0 && registry.enabledProfiles.isEmpty)
            for invalid in [[:], ["topic":""], ["topic":"ok","unknown":"x"]] {
                #expect(throws: CustomMCPPromptIssue.arguments) {
                    _ = try registry.reviewPrompt(prompt.id, values: invalid, owner: owner, definitionID: id, scope: project, origin: origin)
                }
            }
            let review = try registry.reviewPrompt(prompt.id, values: ["topic":"synthetic exact input"], owner: owner, definitionID: id, scope: project, origin: origin)
            #expect(review.operation == .promptGet && review.promptGrantID == grant)
            #expect(!registry.confirm(review.id, promptOwner: UUID(), authorized: { $0 == project }))
            #expect(!registry.confirm(review.id, resourceOwner: owner, authorized: { $0 == project }))
            #expect(await fixture.gets == 0 && registry.auditRecords.isEmpty)
            #expect(registry.confirm(review.id, promptOwner: owner, authorized: { $0 == project }))
            #expect(!registry.confirm(review.id, promptOwner: owner, authorized: { $0 == project }))
            try await settle(registry)
            guard case .completed(let output, false) = registry.outcome(review.id) else { Issue.record("Expected exact prompt text"); continue }
            #expect(output.contains("Advertised user message") && output.contains("Advertised assistant message"))
            #expect(output.contains("Review synthetic exact input") && !output.contains("withheld-embedded-sentinel") && !output.contains("withheld-image-sentinel"))
            #expect(await fixture.gets == 1)
            #expect(await fixture.lastValues == ["topic":"synthetic exact input"])
            let methods = await fixture.methods
            #expect(!methods.contains("tools/call") && !methods.contains("resources/read"))
            if mode == .stateless2026 {
                #expect(methods == ["server/discover","prompts/list","server/discover","prompts/list","prompts/get"])
                #expect(await fixture.lastHeader == CustomMCPModernHeaders.encode(prompt.name))
            }
            #expect(registry.auditRecords.first?.operation == .promptGet && registry.auditRecords.first?.promptGrantID == grant)
            let blocks = registry.resultTextBlocks(review.id, origin: origin, scope: project)
            #expect(blocks.count == 2 && blocks[1].text.contains("Advertised assistant message"))
            #expect(registry.resultTextBlocks(review.id, origin: .chat("other"), scope: project).isEmpty)
            let plan = try registry.reviewResultDraft(review.id, selected: [1], origin: origin, scope: project, draft: "Owner draft")
            #expect(plan.addition.contains("Advertised assistant message") && !plan.addition.contains("Review synthetic exact input"))
            let inserted = try registry.confirmResultDraft(plan.id, origin: origin, scope: project, draft: "Owner draft")
            #expect(inserted.hasPrefix("Owner draft") && inserted.contains("Synthetic assistant example"))
            let exported = try registry.exportReceipts(in: project, selected: [review.id])
            let redacted = String(decoding: try exported.encoded(), as: UTF8.self)
            #expect(exported.version == 2 && redacted.contains("prompt-get"))
            #expect(!redacted.contains(prompt.name) && !redacted.contains("synthetic exact input") && !redacted.contains(grant.uuidString))
            registry.revokeProfiles(in: project)
            #expect(registry.promptGrantCount(in: project) == 0)
            #expect(registry.prompts(owner: owner, definitionID: id, scope: project, origin: origin) == nil)
            #expect(registry.resultTextBlocks(review.id, origin: origin, scope: project).isEmpty)
        }
    }

    @Test func changedPromptStopsBeforeGetAndSystemRoleOrInputRequiredNeverBecomesChatText() async throws {
        let fixture = PromptMCPFixture(mode: .stateless2026)
        let registry = CustomMCPRegistry(http: { try await fixture.send($0, id: $1) })
        try registry.add(name: "Fixture", endpoint: "http://localhost:3000/mcp", mode: .stateless2026)
        let id = try #require(registry.definitions.first?.id), owner = UUID(), origin = CustomMCPResultOrigin.chat("original")
        try await registry.discoverPrompts(id, owner: owner, scope: .workspace, origin: origin)
        let prompt = try #require(registry.prompts(owner: owner, definitionID: id, scope: .workspace, origin: origin)?.prompts.first)
        let stale = try registry.reviewPrompt(prompt.id, values: ["topic":"synthetic"], owner: owner, definitionID: id, scope: .workspace, origin: origin)
        await fixture.change()
        #expect(registry.confirm(stale.id, promptOwner: owner))
        try await settle(registry)
        #expect(await fixture.gets == 0 && registry.auditRecords.first?.state == .notSent)
        #expect(registry.prompts(owner: owner, definitionID: id, scope: .workspace, origin: origin) == nil)
        try await registry.discoverPrompts(id, owner: owner, scope: .workspace, origin: origin)
        let invalid = try registry.reviewPrompt(prompt.id, values: ["topic":"synthetic"], owner: owner, definitionID: id, scope: .workspace, origin: origin)
        await fixture.useInvalidRole()
        #expect(registry.confirm(invalid.id, promptOwner: owner))
        try await settle(registry)
        #expect(registry.outcome(invalid.id) == .uncertain)
        #expect(registry.resultTextBlocks(invalid.id, origin: origin, scope: .workspace).isEmpty)
        await fixture.requireInput()
        let continuation = try registry.reviewPrompt(prompt.id, values: ["topic":"synthetic"], owner: owner, definitionID: id, scope: .workspace, origin: origin)
        #expect(registry.confirm(continuation.id, promptOwner: owner))
        try await settle(registry)
        #expect(registry.outcome(continuation.id) == .uncertain && !registry.confirm(continuation.id, promptOwner: owner))
        #expect(await fixture.gets == 2)
    }

    @Test func promptGrantRevocationCancelsExactInFlightGetAndRevisionClearsCatalog() async throws {
        let fixture = PromptMCPFixture(mode: .stateless2026)
        let registry = CustomMCPRegistry(http: { try await fixture.send($0, id: $1) })
        try registry.add(name: "Fixture", endpoint: "http://localhost:3000/mcp", mode: .stateless2026)
        let id = try #require(registry.definitions.first?.id), owner = UUID(), scope = CustomMCPScope.project(UUID())
        try await registry.discoverPrompts(id, owner: owner, scope: scope, origin: nil)
        let prompt = try #require(registry.prompts(owner: owner, definitionID: id, scope: scope, origin: nil)?.prompts.first)
        let grant = try registry.enablePrompt(prompt.id, owner: owner, definitionID: id, scope: scope, origin: nil)
        let review = try registry.reviewPrompt(prompt.id, values: ["topic":"synthetic"], owner: owner, definitionID: id, scope: scope, origin: nil)
        await fixture.blockGet()
        #expect(registry.confirm(review.id, promptOwner: owner, authorized: { $0 == scope }))
        for _ in 0..<200 where await fixture.gets == 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(await fixture.gets == 1)
        registry.disablePromptGrant(grant, owner: owner, scope: scope)
        try await settle(registry)
        #expect(registry.outcome(review.id) == .uncertain && registry.auditRecords.first?.state == .uncertain)
        #expect(registry.promptGrantCount(in: scope) == 0)
        #expect(!(await fixture.methods).contains("notifications/cancelled"))
        #expect(await fixture.gets == 1)
        _ = try registry.enablePrompt(prompt.id, owner: owner, definitionID: id, scope: scope, origin: nil)
        let pending = try registry.reviewPrompt(prompt.id, values: ["topic":"synthetic"], owner: owner, definitionID: id, scope: scope, origin: nil)
        let manifest = try CustomMCPManifest(name: "Fixture", endpoint: "http://localhost:3001/mcp", profiles: [])
        let update = try registry.prepareRevisionUpdate(manifest, replacing: id, scope: .workspace)
        _ = try registry.confirmRevision(update.id)
        #expect(registry.prompts(owner: owner, definitionID: id, scope: scope, origin: nil) == nil && registry.promptGrantCount(in: scope) == 0)
        #expect(!registry.confirm(pending.id, promptOwner: owner, authorized: { $0 == scope }))
    }

    @Test func repeatedPromptCursorAndRevokedDiscoveryRetainNoCatalog() async throws {
        let fixture = PromptMCPFixture(mode: .stateless2026)
        await fixture.setRepeatCursor()
        let registry = CustomMCPRegistry(http: { try await fixture.send($0, id: $1) })
        try registry.add(name: "Fixture", endpoint: "http://localhost:3000/mcp", mode: .stateless2026)
        let id = try #require(registry.definitions.first?.id), owner = UUID()
        await #expect(throws: CustomMCPProblem.self) { try await registry.discoverPrompts(id, owner: owner, scope: .workspace, origin: nil) }
        #expect(await fixture.listed == 2)
        #expect(await fixture.gets == 0)
        #expect(registry.prompts(owner: owner, definitionID: id, scope: .workspace, origin: nil) == nil)
        let blocked = PromptMCPFixture(mode: .legacyHandshake)
        await blocked.blockList()
        let other = CustomMCPRegistry(http: { try await blocked.send($0, id: $1) })
        try other.add(name: "Blocked", endpoint: "http://localhost:3000/mcp")
        let otherID = try #require(other.definitions.first?.id), project = CustomMCPScope.project(UUID())
        let task = Task { try await other.discoverPrompts(otherID, owner: owner, scope: project, origin: nil) }
        for _ in 0..<200 where await blocked.listed == 0 { try await Task.sleep(for: .milliseconds(10)) }
        other.revokeProfiles(in: project)
        await #expect(throws: (any Error).self) { try await task.value }
        #expect(!other.busy && other.prompts(owner: owner, definitionID: otherID, scope: project, origin: nil) == nil)
        #expect(await blocked.gets == 0)
    }

    @Test func promptArgumentKeysMustMatchExactBytesAndRequiredFlagsMustBeBoolean() throws {
        #expect(!CustomMCPPromptDescriptor.validName("review\u{202E}spoof"))
        #expect(!CustomMCPResourceDescriptor.validURI("fixture://x\u{202E}spoof"))
        let prompt = try CustomMCPPromptDescriptor(["name":"fixture","arguments":[["name":"café","required":true]]])
        let decomposed = "cafe\u{301}"
        #expect(prompt.arguments.first?.name == decomposed)
        #expect(throws: CustomMCPPromptIssue.arguments) { _ = try prompt.checkedArguments([decomposed:"value"]) }
        #expect(throws: CustomMCPPromptIssue.arguments) { _ = try prompt.checkedArguments(["café":String(repeating:"x",count:4097)]) }
        #expect(try prompt.checkedArguments(["café":"exact"]).contains("exact"))
        #expect(throws: CustomMCPPromptIssue.incompatible) {
            _ = try CustomMCPPromptDescriptor(["name":"fixture","arguments":[["name":"x","required":1]]])
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_CUSTOM_MCP_PROMPT_LIVE"] == "1"))
    func realDisposablePromptOnlyLoopbackRetrievesInertTextWithoutResourceFetch() async throws {
        let endpoint = try #require(ProcessInfo.processInfo.environment["CHIPMUNK_CUSTOM_MCP_ENDPOINT"])
        let mode: CustomMCPProtocolMode = ProcessInfo.processInfo.environment["CHIPMUNK_CUSTOM_MCP_PROMPT_MODE"] == "modern" ? .stateless2026 : .legacyHandshake
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MCPNativeLive-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let registry = CustomMCPRegistry(directory: root)
        try registry.add(name: "Synthetic prompt only", endpoint: endpoint, mode: mode)
        let id = try #require(registry.definitions.first?.id), owner = UUID(), scope = CustomMCPScope.project(UUID())
        try await registry.discoverPrompts(id, owner: owner, scope: scope, origin: nil)
        let catalog = try #require(registry.prompts(owner: owner, definitionID: id, scope: scope, origin: nil))
        #expect(catalog.server.capabilities == ["prompts"] && catalog.prompts.count == 1)
        let prompt = try #require(catalog.prompts.first)
        _ = try registry.enablePrompt(prompt.id, owner: owner, definitionID: id, scope: scope, origin: nil)
        let review = try registry.reviewPrompt(prompt.id, values: ["topic":"synthetic-proof"], owner: owner, definitionID: id, scope: scope, origin: nil)
        #expect(registry.auditRecords.isEmpty)
        #expect(registry.confirm(review.id, promptOwner: owner, authorized: { $0 == scope }))
        try await settle(registry)
        guard case .completed(let output, false) = registry.outcome(review.id) else { Issue.record("Expected exact prompt retrieval"); return }
        #expect(output.contains("prompt-get-1: review synthetic-proof"))
        #expect(output.contains("Advertised assistant message") && !output.contains("withheld-embedded-synthetic") && !output.contains("fixture.invalid/never-fetch"))
        #expect(registry.auditRecords.count == 1 && registry.auditRecords.first?.operation == .promptGet)
        let restored = CustomMCPRegistry(directory: root)
        #expect(restored.auditRecords == registry.auditRecords && restored.promptGrantCount(in: scope) == 0)
        #expect(restored.prompts(owner: owner, definitionID: id, scope: scope, origin: nil) == nil && restored.outcome(review.id) == nil)
        print("Actual \(mode.label) prompt-only server verified exact inert text and withheld embedded content; no model or resource fetch.")
    }
}
