import Foundation
import Testing
@testable import ChipmunkApp

private actor ResourceMCPFixture {
    let mode: CustomMCPProtocolMode
    let uri = "https://fixture.invalid/not-fetched/한글"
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
        case "resources/list":
            listed += 1
            if holdList { try await Task.sleep(for: .seconds(60)) }
            let descriptor: [String: Any] = ["uri":uri, "name":"Synthetic resource", "description":changed ? "Changed" : "Reviewed",
                 "mimeType":"text/plain", "icons":[["src":"https://fixture.invalid/never-load","mimeType":"image/png"]]]
            response["resources"] = params["cursor"] == nil ? [descriptor, ["uri":"invalid URI","name":"Invalid"]] : []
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
struct CustomMCPResourceTests {
    private func settle(_ registry: CustomMCPRegistry) async throws {
        for _ in 0..<300 where registry.activeID != nil { try await Task.sleep(for: .milliseconds(10)) }
        try #require(registry.activeID == nil)
    }

    @Test func legacyAndModernResourceOnlyServersRequireScopedOwnerGrantAndExactReviewedRead() async throws {
        for mode in [CustomMCPProtocolMode.legacyHandshake, .stateless2026] {
            let fixture = ResourceMCPFixture(mode: mode)
            let registry = CustomMCPRegistry(http: { try await fixture.send($0, id: $1) })
            try registry.add(name: "Synthetic resources", endpoint: "http://localhost:3000/mcp", mode: mode)
            let id = try #require(registry.definitions.first?.id)
            let owner = UUID(), project = CustomMCPScope.project(UUID()), origin = CustomMCPResultOrigin.chat("original")
            try await registry.discoverResources(id, owner: owner, scope: project, origin: origin)
            let catalog = try #require(registry.resources(owner: owner, definitionID: id, scope: project, origin: origin))
            #expect(catalog.resources.count == 1 && catalog.excludedCount == 1)
            #expect(catalog.server.capabilities == ["resources"])
            let resource = try #require(catalog.resources.first)
            #expect(resource.uri.utf8.elementsEqual(fixture.uri.utf8))
            #expect(registry.resources(owner: UUID(), definitionID: id, scope: project, origin: origin) == nil)
            #expect(registry.resources(owner: owner, definitionID: id, scope: .workspace, origin: origin) == nil)
            #expect(registry.resources(owner: owner, definitionID: id, scope: project, origin: .chat("other")) == nil)
            #expect(await fixture.reads == 0 && registry.auditRecords.isEmpty)
            #expect(throws: CustomMCPResourceIssue.grant) {
                _ = try registry.reviewResource(resource.id, owner: owner, definitionID: id, scope: project, origin: origin)
            }
            let grant = try registry.enableResource(resource.id, owner: owner, definitionID: id, scope: project, origin: origin)
            #expect(registry.resourceGrantCount(in: project) == 1 && registry.enabledProfiles.isEmpty)
            let review = try registry.reviewResource(resource.id, owner: owner, definitionID: id, scope: project, origin: origin)
            #expect(review.resource == resource && review.operation == .resourceRead && review.resourceGrantID == grant)
            #expect(!registry.confirm(review.id, resourceOwner: UUID(), authorized: { $0 == project }))
            #expect(!registry.confirm(review.id, authorized: { $0 == project }))
            #expect(await fixture.reads == 0 && registry.auditRecords.isEmpty)
            #expect(registry.confirm(review.id, resourceOwner: owner, authorized: { $0 == project }))
            #expect(!registry.confirm(review.id, resourceOwner: owner, authorized: { $0 == project }))
            try await settle(registry)
            guard case .completed(let result, false) = registry.outcome(review.id) else { Issue.record("Expected exact resource response"); continue }
            #expect(result.contains("private synthetic resource text"))
            #expect(await fixture.reads == 1)
            #expect(registry.auditRecords.first?.operation == .resourceRead && registry.auditRecords.first?.resourceGrantID == grant)
            #expect(registry.auditRecords.first?.profileID == nil && registry.auditRecords.first?.scope == project)
            let methods = await fixture.methods
            #expect(!methods.contains("tools/list") && !methods.contains("tools/call"))
            if mode == .stateless2026 {
                #expect(methods == ["server/discover","resources/list","server/discover","resources/list","resources/read"])
                #expect(await fixture.lastReadHeader == CustomMCPModernHeaders.encode(resource.uri))
            }
            let blocks = registry.resultTextBlocks(review.id, origin: origin, scope: project)
            #expect(blocks.count == 1 && blocks.first?.text == "private synthetic resource text")
            #expect(registry.resultTextBlocks(review.id, origin: .chat("other"), scope: project).isEmpty)
            let plan = try registry.reviewResultDraft(review.id, selected: [0], origin: origin, scope: project, draft: "Owner draft")
            #expect(plan.addition.contains("private synthetic resource text"))
            #expect(!plan.addition.contains(fixture.uri))
            let inserted = try registry.confirmResultDraft(plan.id, origin: origin, scope: project, draft: "Owner draft")
            #expect(inserted.hasPrefix("Owner draft") && inserted.contains("private synthetic resource text"))
            let exported = try registry.exportReceipts(in: project, selected: [review.id])
            let redacted = String(decoding: try exported.encoded(), as: UTF8.self)
            #expect(exported.version == 2 && redacted.contains("resource-read"))
            #expect(!redacted.contains("fixture.invalid") && !redacted.contains("private synthetic resource text") && !redacted.contains(grant.uuidString))
            registry.revokeProfiles(in: project)
            #expect(registry.resourceGrantCount(in: project) == 0)
            #expect(registry.resources(owner: owner, definitionID: id, scope: project, origin: origin) == nil)
            #expect(registry.resultTextBlocks(review.id, origin: origin, scope: project).isEmpty)
        }
    }

    @Test func resourceMetadataChangeStopsBeforeReadAndDifferentReturnedURIIsWithheld() async throws {
        let fixture = ResourceMCPFixture(mode: .stateless2026)
        let registry = CustomMCPRegistry(http: { try await fixture.send($0, id: $1) })
        try registry.add(name: "Fixture", endpoint: "http://localhost:3000/mcp", mode: .stateless2026)
        let id = try #require(registry.definitions.first?.id), owner = UUID()
        try await registry.discoverResources(id, owner: owner, scope: .workspace, origin: nil)
        let resource = try #require(registry.resources(owner: owner, definitionID: id, scope: .workspace, origin: nil)?.resources.first)
        let stale = try registry.reviewResource(resource.id, owner: owner, definitionID: id, scope: .workspace, origin: nil)
        await fixture.change()
        #expect(registry.confirm(stale.id, resourceOwner: owner))
        try await settle(registry)
        #expect(await fixture.reads == 0 && registry.auditRecords.first?.state == .notSent)
        #expect(registry.resources(owner: owner, definitionID: id, scope: .workspace, origin: nil) == nil)
        try await registry.discoverResources(id, owner: owner, scope: .workspace, origin: nil)
        let review = try registry.reviewResource(resource.id, owner: owner, definitionID: id, scope: .workspace, origin: nil)
        await fixture.wrong()
        #expect(registry.confirm(review.id, resourceOwner: owner))
        try await settle(registry)
        #expect(registry.outcome(review.id) == .uncertain)
        #expect(registry.auditRecords.first?.state == .uncertain)
        #expect(await fixture.reads == 1 && !registry.confirm(review.id, resourceOwner: owner))
        await fixture.useBinary()
        let binary = try registry.reviewResource(resource.id, owner: owner, definitionID: id, scope: .workspace, origin: nil)
        #expect(registry.confirm(binary.id, resourceOwner: owner))
        try await settle(registry)
        guard case .completed(let result, false) = registry.outcome(binary.id) else { Issue.record("Expected binary-withheld summary"); return }
        #expect(result.contains("binaryBlocksWithheld") && !result.contains("c2Vuc2l0aXZlLWJpbmFyeQ=="))
        #expect(await fixture.reads == 2)
    }

    @Test func resourceRevocationCancelsActiveReadAndNeverRetries() async throws {
        let fixture = ResourceMCPFixture(mode: .stateless2026)
        let registry = CustomMCPRegistry(http: { try await fixture.send($0, id: $1) })
        try registry.add(name: "Fixture", endpoint: "http://localhost:3000/mcp", mode: .stateless2026)
        let id = try #require(registry.definitions.first?.id), owner = UUID(), scope = CustomMCPScope.project(UUID())
        try await registry.discoverResources(id, owner: owner, scope: scope, origin: nil)
        let resource = try #require(registry.resources(owner: owner, definitionID: id, scope: scope, origin: nil)?.resources.first)
        let grant = try registry.enableResource(resource.id, owner: owner, definitionID: id, scope: scope, origin: nil)
        let review = try registry.reviewResource(resource.id, owner: owner, definitionID: id, scope: scope, origin: nil)
        await fixture.blockRead()
        #expect(registry.confirm(review.id, resourceOwner: owner, authorized: { $0 == scope }))
        for _ in 0..<200 where await fixture.reads == 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(await fixture.reads == 1)
        registry.disableResourceGrant(grant, owner: owner, scope: scope)
        try await settle(registry)
        #expect(registry.outcome(review.id) == .uncertain && registry.auditRecords.first?.state == .uncertain)
        #expect(registry.resourceGrantCount(in: scope) == 0)
        #expect(await fixture.reads == 1 && !registry.confirm(review.id, resourceOwner: owner, authorized: { $0 == scope }))
        #expect(!(await fixture.methods).contains("notifications/cancelled"))
    }

    @Test func catalogPaginationLoopAndScopeRevocationDoNotRetainMetadata() async throws {
        let fixture = ResourceMCPFixture(mode: .stateless2026)
        await fixture.repeatCursor()
        let registry = CustomMCPRegistry(http: { try await fixture.send($0, id: $1) })
        try registry.add(name: "Fixture", endpoint: "http://localhost:3000/mcp", mode: .stateless2026)
        let id = try #require(registry.definitions.first?.id), owner = UUID()
        await #expect(throws: CustomMCPProblem.self) {
            try await registry.discoverResources(id, owner: owner, scope: .workspace, origin: nil)
        }
        #expect(await fixture.listed == 2)
        #expect(await fixture.reads == 0)
        #expect(registry.resources(owner: owner, definitionID: id, scope: .workspace, origin: nil) == nil)

        let blocked = ResourceMCPFixture(mode: .legacyHandshake)
        await blocked.blockList()
        let other = CustomMCPRegistry(http: { try await blocked.send($0, id: $1) })
        try other.add(name: "Blocked", endpoint: "http://localhost:3000/mcp")
        let otherID = try #require(other.definitions.first?.id), project = CustomMCPScope.project(UUID())
        let task = Task { try await other.discoverResources(otherID, owner: owner, scope: project, origin: nil) }
        for _ in 0..<200 where await blocked.listed == 0 { try await Task.sleep(for: .milliseconds(10)) }
        other.revokeProfiles(in: project)
        await #expect(throws: (any Error).self) { try await task.value }
        #expect(!other.busy && other.resources(owner: owner, definitionID: otherID, scope: project, origin: nil) == nil)
        #expect(await blocked.reads == 0)
    }

    @Test func revisionAndOwningWindowForgetInvalidateResourceReviewAndSessionGrant() async throws {
        let fixture = ResourceMCPFixture(mode: .legacyHandshake)
        let registry = CustomMCPRegistry(http: { try await fixture.send($0, id: $1) })
        try registry.add(name: "Fixture", endpoint: "http://localhost:3000/mcp")
        let id = try #require(registry.definitions.first?.id), owner = UUID()
        let scope = CustomMCPScope.project(UUID())
        try await registry.discoverResources(id, owner: owner, scope: scope, origin: nil)
        let resource = try #require(registry.resources(owner: owner, definitionID: id, scope: scope, origin: nil)?.resources.first)
        _ = try registry.enableResource(resource.id, owner: owner, definitionID: id, scope: scope, origin: nil)
        let pending = try registry.reviewResource(resource.id, owner: owner, definitionID: id, scope: scope, origin: nil)
        registry.forgetResources(owner: UUID())
        #expect(registry.resourceGrantCount(in: scope) == 1)
        registry.forgetResources(owner: owner)
        #expect(!registry.confirm(pending.id, resourceOwner: owner, authorized: { $0 == scope }))
        #expect(registry.resourceGrantCount(in: scope) == 0)
        try await registry.discoverResources(id, owner: owner, scope: scope, origin: nil)
        _ = try registry.enableResource(resource.id, owner: owner, definitionID: id, scope: scope, origin: nil)
        let stale = try registry.reviewResource(resource.id, owner: owner, definitionID: id, scope: scope, origin: nil)
        let manifest = try CustomMCPManifest(name: "Fixture", endpoint: "http://localhost:3001/mcp", profiles: [], mode: .stateless2026)
        let update = try registry.prepareRevisionUpdate(manifest, replacing: id, scope: .workspace)
        _ = try registry.confirmRevision(update.id)
        #expect(registry.resourceGrantCount(in: scope) == 0)
        #expect(registry.resources(owner: owner, definitionID: id, scope: scope, origin: nil) == nil)
        #expect(!registry.confirm(stale.id, resourceOwner: owner, authorized: { $0 == scope }))
        #expect(await fixture.reads == 0)
    }

    @Test func URIIdentifiersAreOpaqueAndBounded() throws {
        for uri in ["file:///synthetic/report.txt", "https://fixture.invalid/path", "fixture://한글/value%20one", "git://repo/commit"] {
            #expect(CustomMCPResourceDescriptor.validURI(uri))
        }
        for uri in ["relative/path", "no scheme:bad", "file://bad name", "fixture://x\n", "fixture://x%zz", "fixture://" + String(repeating:"x",count:2048)] {
            #expect(!CustomMCPResourceDescriptor.validURI(uri))
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_CUSTOM_MCP_RESOURCE_LIVE"] == "1"))
    func realDisposableResourceOnlyLoopbackReadAndBinaryWithholding() async throws {
        let endpoint = try #require(ProcessInfo.processInfo.environment["CHIPMUNK_CUSTOM_MCP_ENDPOINT"])
        let mode: CustomMCPProtocolMode = ProcessInfo.processInfo.environment["CHIPMUNK_CUSTOM_MCP_RESOURCE_MODE"] == "modern" ? .stateless2026 : .legacyHandshake
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MCPNativeLive-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let registry = CustomMCPRegistry(directory: root)
        try registry.add(name: "Synthetic resource only", endpoint: endpoint, mode: mode)
        let id = try #require(registry.definitions.first?.id), owner = UUID(), scope = CustomMCPScope.project(UUID())
        try await registry.discoverResources(id, owner: owner, scope: scope, origin: nil)
        let catalog = try #require(registry.resources(owner: owner, definitionID: id, scope: scope, origin: nil))
        #expect(catalog.server.capabilities == ["resources"] && catalog.resources.count == 2)
        let text = try #require(catalog.resources.first(where: { $0.uri == "https://fixture.invalid/not-fetched" }))
        _ = try registry.enableResource(text.id, owner: owner, definitionID: id, scope: scope, origin: nil)
        let first = try registry.reviewResource(text.id, owner: owner, definitionID: id, scope: scope, origin: nil)
        #expect(registry.confirm(first.id, resourceOwner: owner, authorized: { $0 == scope }))
        try await settle(registry)
        guard case .completed(let output, false) = registry.outcome(first.id) else { Issue.record("Expected exact local synthetic resource"); return }
        #expect(output.contains("resource-read-1: exact synthetic report"))
        let blob = try #require(catalog.resources.first(where: { $0.uri == "fixture://synthetic/blob" }))
        _ = try registry.enableResource(blob.id, owner: owner, definitionID: id, scope: scope, origin: nil)
        let second = try registry.reviewResource(blob.id, owner: owner, definitionID: id, scope: scope, origin: nil)
        #expect(registry.confirm(second.id, resourceOwner: owner, authorized: { $0 == scope }))
        try await settle(registry)
        guard case .completed(let binary, false) = registry.outcome(second.id) else { Issue.record("Expected binary-withheld response"); return }
        #expect(binary.contains("binaryBlocksWithheld") && !binary.contains("synthetic-withheld-binary"))
        #expect(registry.auditRecords.count == 2 && registry.auditRecords.allSatisfy { $0.operation == .resourceRead })
        let restored = CustomMCPRegistry(directory: root)
        #expect(restored.auditRecords == registry.auditRecords && restored.resourceGrantCount(in: scope) == 0)
        #expect(restored.resources(owner: owner, definitionID: id, scope: scope, origin: nil) == nil && restored.outcome(first.id) == nil)
        print("Actual \(mode.label) resource-only server verified exact local read and binary withholding without direct URI fetch.")
    }
}
