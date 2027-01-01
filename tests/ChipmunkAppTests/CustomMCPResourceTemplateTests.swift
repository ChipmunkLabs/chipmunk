import Foundation
import Testing
@testable import ChipmunkApp

private actor TemplateResourceMCPFixture {
    let mode: CustomMCPProtocolMode
    let uri = "memory://fixture/note/%ED%95%9C%EA%B8%80%2F%3F%25%20x"
    var methods: [String] = []
    var listed = 0
    var reads = 0
    var changed = false
    var wrongURI = false
    var binary = false
    var holdRead = false
    var holdList = false
    var duplicateCursor = false
    var lastReadHeader: String?

    init(mode: CustomMCPProtocolMode) { self.mode = mode }
    func change() { changed = true }
    func wrong() { wrongURI = true }
    func useBinary() { binary = true; wrongURI = false }
    func blockRead() { holdRead = true }
    func blockList() { holdList = true }
    func repeatCursor() { duplicateCursor = true }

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
        var response: [String: Any] = [:]
        if modern {
            #expect(request.value(forHTTPHeaderField: "MCP-Protocol-Version") == "2026-07-28")
            #expect(request.value(forHTTPHeaderField: "Mcp-Method") == method)
            #expect(request.value(forHTTPHeaderField: "Mcp-Session-Id") == nil)
            let meta = try #require(params["_meta"] as? [String: Any])
            #expect(meta["io.modelcontextprotocol/protocolVersion"] as? String == "2026-07-28")
            #expect((meta["io.modelcontextprotocol/clientCapabilities"] as? [String: Any])?.isEmpty == true)
            response["resultType"] = "complete"
            response["_meta"] = ["io.modelcontextprotocol/serverInfo": ["name":"Resource fixture", "version":"1"]]
        }
        switch method {
        case "initialize":
            #expect(!modern)
            response = ["protocolVersion":"2025-11-25", "capabilities":["resources":[:]], "serverInfo":["name":"Resource fixture","version":"1"]]
        case "notifications/initialized", "notifications/cancelled":
            #expect(!modern)
            return .init(status: 202, url: url, data: Data(), contentType: nil, sessionID: "resource-session")
        case "server/discover":
            #expect(modern)
            response["supportedVersions"] = ["2026-07-28"]
            response["capabilities"] = ["resources":[:]]
            response["ttlMs"] = 0; response["cacheScope"] = "private"
        case "resources/templates/list":
            listed += 1
            if holdList { try await Task.sleep(for: .seconds(60)) }
            let descriptor: [String: Any] = ["uriTemplate":"memory://fixture/note/{key}", "name":"Synthetic template", "description":changed ? "Changed" : "Reviewed", "mimeType":"text/plain"]
            response["resourceTemplates"] = params["cursor"] == nil ? [descriptor, ["uriTemplate":"memory://{host}/note", "name":"Unsupported"]] : []
            if duplicateCursor { response["nextCursor"] = "same" }
            if modern { response["ttlMs"] = 0; response["cacheScope"] = "private" }
        case "resources/read":
            reads += 1
            #expect((params["uri"] as? String)?.utf8.elementsEqual(uri.utf8) == true)
            if modern {
                lastReadHeader = request.value(forHTTPHeaderField: "Mcp-Name")
                #expect(lastReadHeader == CustomMCPModernHeaders.encode(uri))
                response["ttlMs"] = 0; response["cacheScope"] = "private"
            }
            if holdRead { try await Task.sleep(for: .seconds(60)) }
            if binary {
                response["contents"] = [["uri":uri, "mimeType":"application/octet-stream", "blob":"c2Vuc2l0aXZlLWJpbmFyeQ=="]]
            } else {
                response["contents"] = [["uri":wrongURI ? "fixture://unreviewed/other" : uri, "mimeType":"text/plain", "text":"private synthetic resource text"]]
            }
        default:
            Issue.record("Unexpected resource fixture method \(method)")
            throw CustomMCPProblem.malformed
        }
        let data = try JSONSerialization.data(withJSONObject: ["jsonrpc":"2.0","id":id ?? -1,"result":response])
        return .init(status: 200, url: url, data: data, contentType: "application/json", sessionID: modern ? nil : "resource-session")
    }
}

@MainActor
struct CustomMCPResourceTemplateTests {
    private func settle(_ registry: CustomMCPRegistry) async throws {
        for _ in 0..<300 where registry.activeID != nil { try await Task.sleep(for: .milliseconds(10)) }
        try #require(registry.activeID == nil)
    }

    @Test func manualExpansionOnlySimpleVariablesAndExactByteEncoding() throws {
        let template = try CustomMCPResourceTemplateDescriptor(["uriTemplate":"memory://fixture/note/{key}/{key}?lang={language}", "name":"Notes"])
        let expanded = try template.expanded(["key":"한글/?% x", "language":"en"])
        #expect(expanded.uri == "memory://fixture/note/%ED%95%9C%EA%B8%80%2F%3F%25%20x/%ED%95%9C%EA%B8%80%2F%3F%25%20x?lang=en")
        #expect(expanded.templateFingerprint == template.fingerprint)
        let joined=try template.expanded(["key":"می‌روم 👨‍👩‍👧","language":"ko"])
        #expect(joined.uri.contains("%E2%80%8C") && joined.uri.contains("%E2%80%8D"))
        #expect(throws:CustomMCPResourceTemplateDescriptor.Issue.values){_ = try template.expanded(["key":"invisible\u{200B}","language":"ko"])}
        #expect(throws: CustomMCPResourceTemplateDescriptor.Issue.values) { _ = try template.expanded(["key":".","language":"en"]) }
        #expect(throws: CustomMCPResourceTemplateDescriptor.Issue.values) { _ = try template.expanded(["key":"..","language":"en"]) }
        #expect(throws: CustomMCPResourceTemplateDescriptor.Issue.values) { _ = try template.expanded(["key":"x"]) }
        #expect(throws: CustomMCPResourceTemplateDescriptor.Issue.values) { _ = try template.expanded(["key":"x","language":"en","extra":"x"]) }
        for raw in ["{key}://fixture/note","memory://{host}/note","memory://fixture/{+key}","memory://fixture/{?key}","memory://fixture/{key:3}","memory://fixture/{key*}","memory://fixture/{key,a}","memory://fixture/{key","memory://fixture/{key}/}"] {
            #expect(throws: CustomMCPResourceTemplateDescriptor.Issue.unsupported) {
                _ = try CustomMCPResourceTemplateDescriptor(["uriTemplate":raw,"name":"Unsupported"])
            }
        }
    }

    @Test func templateOnlyCatalogApprovalsAreDistinctAndRecheckedBeforeOneRead() async throws {
        for mode in [CustomMCPProtocolMode.legacyHandshake, .stateless2026] {
            let fixture = TemplateResourceMCPFixture(mode: mode)
            let registry = CustomMCPRegistry(http: { try await fixture.send($0, id: $1) })
            try registry.add(name: "Synthetic templates", endpoint: "http://localhost:3000/mcp", mode: mode)
            let id = try #require(registry.definitions.first?.id), owner = UUID()
            let scope = CustomMCPScope.project(UUID()), origin = CustomMCPResultOrigin.chat("owner")
            try await registry.discoverResources(id, owner: owner, scope: scope, origin: origin, templatesOnly: true)
            let catalog = try #require(registry.resources(owner: owner, definitionID: id, scope: scope, origin: origin))
            #expect(catalog.isTemplateCatalog && catalog.resources.isEmpty && catalog.templates.count == 1 && catalog.excludedCount == 1)
            let template = try #require(catalog.templates.first)
            #expect(await fixture.reads == 0 && registry.auditRecords.isEmpty)
            let values = ["key":"한글/?% x"]
            #expect(throws: CustomMCPResourceIssue.catalog) {
                _ = try registry.enableResource(template.id, owner: owner, definitionID: id, scope: scope, origin: origin)
            }
            #expect(throws: CustomMCPResourceIssue.grant) {
                _ = try registry.reviewResourceTemplate(template.id, values: values, owner: owner, definitionID: id, scope: scope, origin: origin)
            }
            let grant = try registry.enableResourceTemplate(template.id, owner: owner, definitionID: id, scope: scope, origin: origin)
            let review = try registry.reviewResourceTemplate(template.id, values: values, owner: owner, definitionID: id, scope: scope, origin: origin)
            #expect(review.resource?.uri == fixture.uri && review.resourceTemplate == template && review.operation == .resourceTemplateRead)
            #expect(!registry.confirm(review.id, resourceOwner: UUID()))
            #expect(registry.confirm(review.id, resourceOwner: owner, authorized: { $0 == scope }))
            #expect(!registry.confirm(review.id, resourceOwner: owner, authorized: { $0 == scope }))
            try await settle(registry)
            #expect(await fixture.reads == 1)
            guard case .completed(let response, false) = registry.outcome(review.id) else { Issue.record("Expected exact synthetic read"); continue }
            #expect(response.contains("private synthetic resource text"))
            #expect(registry.auditRecords.first?.operation == .resourceTemplateRead && registry.auditRecords.first?.resourceGrantID == grant)
            let exported = try registry.exportReceipts(in: scope, selected: [review.id])
            let redacted = String(decoding: try exported.encoded(), as: UTF8.self)
            #expect(redacted.contains("resource-template-read") && !redacted.contains("한글") && !redacted.contains(fixture.uri) && !redacted.contains(template.uriTemplate))
            #expect(registry.auditRecords.first?.descriptorDigest == template.fingerprint)
            #expect(redacted.contains(template.fingerprint) && !redacted.contains(review.resource?.fingerprint ?? "unexpected-missing-fingerprint"))
            #expect(registry.resultTextBlocks(review.id, origin: origin, scope: scope).count == 1)
            registry.disableResourceGrant(grant, owner: owner, scope: scope)
            #expect(registry.resultTextBlocks(review.id, origin: origin, scope: scope).isEmpty)
            let methods = await fixture.methods
            #expect(!methods.contains("resources/list") && !methods.contains("tools/call"))
            if mode == .stateless2026 { #expect(methods == ["server/discover","resources/templates/list","server/discover","resources/templates/list","resources/read"]) }
        }
    }

    @Test func changedTemplateStopsBeforeDispatchAndNoBroadenedFallback() async throws {
        let fixture = TemplateResourceMCPFixture(mode: .stateless2026)
        let registry = CustomMCPRegistry(http: { try await fixture.send($0, id: $1) })
        try registry.add(name:"Templates", endpoint:"http://localhost:3000/mcp", mode:.stateless2026)
        let id = try #require(registry.definitions.first?.id), owner = UUID()
        try await registry.discoverResources(id, owner: owner, scope: .workspace, origin: nil, templatesOnly: true)
        let descriptor = try #require(registry.resources(owner:owner, definitionID:id, scope:.workspace, origin:nil)?.templates.first)
        let review = try registry.reviewResourceTemplate(descriptor.id, values:["key":"한글/?% x"], owner:owner, definitionID:id, scope:.workspace, origin:nil)
        await fixture.change()
        #expect(registry.confirm(review.id, resourceOwner:owner))
        try await settle(registry)
        #expect(await fixture.reads == 0 && registry.auditRecords.first?.state == .notSent)
        #expect(!(await fixture.methods).contains("resources/list"))
        #expect(!registry.confirm(review.id, resourceOwner:owner))
    }
}
