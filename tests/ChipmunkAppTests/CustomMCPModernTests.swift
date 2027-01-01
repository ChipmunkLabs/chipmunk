import Foundation
import Testing
@testable import ChipmunkApp

private actor ModernMCPFixture {
    let endpoint = "http://127.0.0.1:3000/mcp"
    let version = "2026-07-28"
    var methods: [String] = []
    var calls = 0
    var changed = false
    var badVersion = false
    var inputRequired = false
    var invalidCache = false
    var invalidSession = false
    var lastHeader: String?

    func changeServer() { changed = true }
    func setBadVersion() { badVersion = true }
    func setInputRequired() { inputRequired = true }
    func setInvalidCache() { invalidCache = true }
    func setInvalidSession() { invalidSession = true }

    func send(_ request: URLRequest, id: Int?) async throws -> CustomMCPHTTPReply {
        let url = try #require(request.url)
        #expect(url.absoluteString == endpoint && request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
        #expect(request.value(forHTTPHeaderField: "Mcp-Session-Id") == nil)
        #expect(request.value(forHTTPHeaderField: "MCP-Protocol-Version") == version)
        let body = try #require(request.httpBody)
        let object = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        let method = try #require(object["method"] as? String)
        methods.append(method)
        #expect(request.value(forHTTPHeaderField: "Mcp-Method") == method)
        let params = try #require(object["params"] as? [String: Any])
        let meta = try #require(params["_meta"] as? [String: Any])
        #expect(meta["io.modelcontextprotocol/protocolVersion"] as? String == version)
        #expect((meta["io.modelcontextprotocol/clientCapabilities"] as? [String: Any])?.isEmpty == true)
        let clientInfo = try #require(meta["io.modelcontextprotocol/clientInfo"] as? [String: Any])
        #expect(clientInfo["name"] as? String == "Chipmunk")
        var result: [String: Any] = ["resultType":"complete", "_meta":["io.modelcontextprotocol/serverInfo":["name":"Modern fixture", "version":changed ? "2" : "1"]]]
        switch method {
        case "server/discover":
            #expect(request.value(forHTTPHeaderField: "Mcp-Name") == nil)
            result["supportedVersions"] = [badVersion ? "2025-11-25" : version]
            result["capabilities"] = ["tools": [:]]
            result["ttlMs"] = invalidCache ? -1 : 0
            result["cacheScope"] = "private"
        case "tools/list":
            #expect(request.value(forHTTPHeaderField: "Mcp-Name") == nil)
            result["tools"] = [
                ["name":"header_fixture", "description":"Read exact synthetic input", "inputSchema":["type":"object", "properties":["text":["type":"string", "x-mcp-header":"Text"], "nested":["type":"object", "properties":["count":["type":"integer", "x-mcp-header":"Count"]]]], "required":["text"]]],
                ["name":"invalid_fixture", "inputSchema":["type":"object", "properties":["x":["type":"string", "x-mcp-header":"Bad\r\nHeader"]]]]
            ]
            result["ttlMs"] = 0
            result["cacheScope"] = "private"
        case "tools/call":
            calls += 1
            #expect(request.value(forHTTPHeaderField: "Mcp-Name") == "header_fixture")
            #expect(params["name"] as? String == "header_fixture")
            let arguments = try #require(params["arguments"] as? [String: Any])
            let text = try #require(arguments["text"] as? String)
            let expected = CustomMCPModernHeaders.encode(text)
            lastHeader = request.value(forHTTPHeaderField: "Mcp-Param-Text")
            #expect(lastHeader == expected)
            if let nested = arguments["nested"] as? [String: Any], let count = nested["count"] as? Int {
                #expect(request.value(forHTTPHeaderField: "Mcp-Param-Count") == String(count))
            }
            if inputRequired {
                result["resultType"] = "input_required"
                result["requestState"] = "untrusted continuation"
            } else {
                result["content"] = [["type":"text", "text":text]]
                result["isError"] = false
            }
        default:
            Issue.record("Modern explicit mode reached unexpected method \(method)")
            throw CustomMCPProblem.malformed
        }
        let data = try JSONSerialization.data(withJSONObject: ["jsonrpc":"2.0", "id":id ?? -1, "result":result])
        return .init(status: 200, url: url, data: data, contentType: "application/json", sessionID: invalidSession ? "legacy-session" : nil)
    }
}

@MainActor
struct CustomMCPModernTests {
    private func settle(_ registry: CustomMCPRegistry) async throws {
        for _ in 0..<200 where registry.activeID != nil { try await Task.sleep(for: .milliseconds(10)) }
        try #require(registry.activeID == nil)
    }

    @Test func explicitModernModeMirrorsOnlyReviewedHeadersAndNeverUsesLegacy() async throws {
        let fixture = ModernMCPFixture()
        let registry = CustomMCPRegistry(http: { try await fixture.send($0, id: $1) })
        try registry.add(name: "Modern fixture", endpoint: "http://localhost:3000/mcp", mode: .stateless2026)
        let definition = try #require(registry.definitions.first)
        #expect(definition.mode == .stateless2026)
        try await registry.discover(definition.id)
        let discovery = try #require(registry.discoveries[definition.id])
        #expect(discovery.server.protocolVersion == "2026-07-28" && discovery.server.supportedVersions == ["2026-07-28"])
        #expect(discovery.tools.map(\.name) == ["header_fixture"] && discovery.excludedTools == ["invalid_fixture"])
        #expect(await fixture.calls == 0)
        let preview = try registry.review(definition: definition.id, tool: "header_fixture", arguments: #"{"text":"Hello, 世界\n","nested":{"count":42}}"#)
        #expect(preview.mirroredHeaders.map(\.name) == ["Mcp-Param-Count", "Mcp-Param-Text"])
        #expect(preview.mirroredHeaders[0].value == "42")
        #expect(preview.mirroredHeaders[1].value == "=?base64?" + Data("Hello, 世界\n".utf8).base64EncodedString() + "?=")
        #expect(registry.auditRecords.isEmpty)
        #expect(registry.confirm(preview.id))
        #expect(!registry.confirm(preview.id))
        try await settle(registry)
        guard case .completed(let output, false) = registry.outcome(preview.id) else { Issue.record("Missing modern response"); return }
        #expect(output.contains("Hello, 世界"))
        #expect(await fixture.methods == ["server/discover", "tools/list", "server/discover", "tools/list", "tools/call"])
        #expect(await fixture.calls == 1)
        #expect(await fixture.lastHeader == preview.mirroredHeaders[1].value)
        #expect(registry.auditRecords.first?.serverFingerprint == discovery.server.fingerprint)
    }

    @Test func modernModeRejectsUnsupportedVersionInvalidCacheAndLegacySessionWithoutFallback() async throws {
        for issue in 0..<3 {
            let fixture = ModernMCPFixture()
            if issue == 0 { await fixture.setBadVersion() }
            else if issue == 1 { await fixture.setInvalidCache() }
            else { await fixture.setInvalidSession() }
            let registry = CustomMCPRegistry(http: { try await fixture.send($0, id: $1) })
            try registry.add(name: "Modern rejected", endpoint: "http://localhost:3000/mcp", mode: .stateless2026)
            let definition = try #require(registry.definitions.first)
            await #expect(throws: CustomMCPProblem.self) { try await registry.discover(definition.id) }
            #expect(registry.discoveries.isEmpty)
            #expect(await fixture.methods == ["server/discover"])
            #expect(await fixture.calls == 0)
        }
    }

    @Test func modernMetadataChangeStopsBeforeCallAndInputRequiredNeverRetries() async throws {
        let fixture = ModernMCPFixture()
        let registry = CustomMCPRegistry(http: { try await fixture.send($0, id: $1) })
        try registry.add(name: "Modern stale", endpoint: "http://localhost:3000/mcp", mode: .stateless2026)
        let definition = try #require(registry.definitions.first)
        try await registry.discover(definition.id)
        let stale = try registry.review(definition: definition.id, tool: "header_fixture", arguments: #"{"text":"synthetic"}"#)
        await fixture.changeServer()
        #expect(registry.confirm(stale.id))
        try await settle(registry)
        #expect(registry.auditRecords.first?.state == .notSent)
        #expect(await fixture.methods == ["server/discover", "tools/list", "server/discover"])
        #expect(await fixture.calls == 0)
        try await registry.discover(definition.id)
        let continuation = try registry.review(definition: definition.id, tool: "header_fixture", arguments: #"{"text":"synthetic"}"#)
        await fixture.setInputRequired()
        #expect(registry.confirm(continuation.id))
        try await settle(registry)
        #expect(registry.outcome(continuation.id) == .uncertain)
        #expect(registry.auditRecords.first?.state == .uncertain)
        #expect(!registry.confirm(continuation.id))
        #expect(await fixture.calls == 1)
        #expect(await fixture.methods.last == "tools/call")
    }

    @Test func modernHeadersRejectInvalidSchemasAndPreserveExactPrimitiveEncoding() throws {
        func object(_ text: String) throws -> [String: Any] { try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]) }
        let schema = try object(#"{"type":"object","properties":{"region":{"type":"string","x-mcp-header":"Region"},"nested":{"type":"object","properties":{"name":{"type":"string","x-mcp-header":"Nested-Name"},"enabled":{"type":"boolean","x-mcp-header":"Enabled"},"count":{"type":"integer","x-mcp-header":"Count"}}},"note":{"type":"string","x-mcp-header":"Note"}},"default":{"x-mcp-header":"literal value, not schema"}}"#)
        let templates = try CustomMCPModernHeaders.templates(schema: schema)
        let arguments = try object(#"{"region":"us-west1","nested":{"name":"Hello, 世界\n","enabled":false,"count":9007199254740991},"note":null}"#)
        let headers = try CustomMCPModernHeaders.mirrored(templates, arguments: arguments)
        #expect(headers.map(\.name) == ["Mcp-Param-Count", "Mcp-Param-Enabled", "Mcp-Param-Nested-Name", "Mcp-Param-Region"])
        #expect(headers.map(\.value) == ["9007199254740991", "false", "=?base64?" + Data("Hello, 世界\n".utf8).base64EncodedString() + "?=", "us-west1"])
        for text in ["=?base64?literal?=", "", " padded ", "a\tb", "a\r\nb"] {
            #expect(CustomMCPModernHeaders.encode(text) == "=?base64?" + Data(text.utf8).base64EncodedString() + "?=")
        }
        for raw in [
            #"{"type":"object","x-mcp-header":"Root"}"#,
            #"{"type":"object","properties":{"x":{"type":"string","x-mcp-header":"A"},"y":{"type":"string","x-mcp-header":"a"}}}"#,
            #"{"type":"object","properties":{"x":{"type":"string","x-mcp-header":"Bad\r\nHeader"}}}"#,
            #"{"type":"object","properties":{"x":{"type":"number","x-mcp-header":"Number"}}}"#,
            #"{"type":"object","properties":{"x":{"type":"array","items":{"type":"string","x-mcp-header":"Array"}}}}"#,
            #"{"type":"object","$defs":{"x":{"type":"string","x-mcp-header":"Definition"}}}"#,
            #"{"type":"object","oneOf":[{"properties":{"x":{"type":"string","x-mcp-header":"Composition"}}}]}"#,
        ] {
            let invalid = try object(raw)
            #expect(throws: CustomMCPProblem.self) { try CustomMCPModernHeaders.templates(schema: invalid) }
        }
        for raw in [#"{"nested":{"count":9007199254740992}}"#, #"{"nested":{"count":true}}"#, #"{"nested":{"enabled":1}}"#] {
            let invalid = try object(raw)
            #expect(throws: CustomMCPProblem.self) { try CustomMCPModernHeaders.mirrored(templates, arguments: invalid) }
        }
    }

    @Test func modernPortableManifestAndArchivePreserveExplicitModeWithoutGrant() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MCPModernArchive-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let registry = CustomMCPRegistry(directory: root)
        try registry.add(name: "Legacy", endpoint: "http://localhost:3000/mcp")
        try registry.add(name: "Modern", endpoint: "http://localhost:3000/mcp", mode: .stateless2026)
        let restored = CustomMCPRegistry(directory: root)
        #expect(restored.definitions.map(\.mode) == [.legacyHandshake, .stateless2026])
        #expect(restored.enabledProfiles.isEmpty && restored.discoveries.isEmpty)
        let legacy = try restored.exportManifest(definition: restored.definitions[0].id, scope: .workspace)
        let modern = try restored.exportManifest(definition: restored.definitions[1].id, scope: .workspace)
        #expect(legacy.version == 1 && modern.version == 2)
        #expect(!String(decoding: try legacy.encoded(), as: UTF8.self).contains("protocolMode"))
        #expect(try CustomMCPManifest.decode(modern.encoded()) == modern)
        let imported = CustomMCPRegistry()
        let preview = try imported.prepareImport(modern, scope: .workspace)
        let id = try imported.confirmImport(preview.id)
        #expect(imported.definitions.first(where: { $0.id == id })?.mode == .stateless2026)
        #expect(imported.discoveries.isEmpty && imported.enabledProfiles.isEmpty)
        let malformed = #"{"format":"chipmunk-local-mcp","version":1,"name":"Wrong mode","endpoint":"http://127.0.0.1:3000/mcp","profiles":[],"protocolMode":"2026-07-28"}"#
        #expect(throws: CustomMCPManifest.Issue.self) { try CustomMCPManifest.decode(Data(malformed.utf8)) }
    }
}
