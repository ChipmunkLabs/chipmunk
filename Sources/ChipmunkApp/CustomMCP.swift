import Combine
import Foundation
import Darwin

enum CustomMCPProblem: LocalizedError {
    case invalidEndpoint, invalidDefinition, invalidArguments, argumentField(String), malformed, oversized, stale, redirect, unavailable, storage, policy, audit, persistenceRequired, invalidProfile, invalidRunbook, timedOut, unsupportedTask, unsupportedInteraction
    var errorDescription: String? {
        switch self {
        case .invalidEndpoint: return "Enter an HTTP loopback endpoint with an explicit port, such as http://127.0.0.1:3000/mcp. Use a plain ASCII path without escapes, backslashes, or dot segments. No credentials, query, or fragment."
        case .invalidDefinition: return "Choose a unique, nonempty plugin name (up to 80 characters). At most 24 custom plugins are supported."
        case .invalidArguments: return "Enter one JSON object with at most 32 KiB, no duplicate keys and no more than 20 nested levels. Chipmunk shows the parsed, canonical arguments before approval."
        case .argumentField(let name): return "Check the required value, type, or allowed range for \(name)."
        case .policy: return "This project is local-only, invalid, or has not enabled a matching tool profile for this session."
        case .audit: return "The custom plugin receipt could not be safely recorded. No further calls will be sent until storage is restored."
        case .persistenceRequired: return "Open a persistent local library before invoking custom MCP tools, reading resources or retrieving prompts. Catalog discovery remains available."
        case .invalidProfile: return "Choose a unique profile name and an exact currently discovered tool. Saved arguments are optional."
        case .invalidRunbook: return "Choose a unique runbook name and 2–8 saved tool profiles from this exact scope. Discover and enable each profile separately before starting."
        case .timedOut: return "The local MCP operation exceeded its time budget. If the call was dispatched, check the server before retrying."
        case .unsupportedTask: return "This tool requires an unsupported task-augmented execution mode. It was not dispatched."
        case .unsupportedInteraction: return "The server requires an additional interaction or continuation that Chipmunk does not support. No new or repeated call was sent."
        case .malformed: return "The local server returned an unsupported or malformed MCP response."
        case .oversized: return "The local response exceeds Chipmunk’s size or tool limit."
        case .stale: return "The endpoint, advertised server metadata, tool definition, or review changed. Discover and review again."
        case .redirect: return "Redirects are not allowed for local plugins."
        case .unavailable: return "Couldn’t reach this local MCP server. Check its address and whether it is running."
        case .storage: return "The custom plugin definitions could not be read or saved. Existing bytes were not replaced."
        }
    }
}

struct CustomMCPEndpoint: Hashable, Sendable {
    let url: URL
    init(_ text: String) throws {
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Parse a stable raw ASCII route, not Swift grapheme clusters:
        // a backslash or percent with a combining mark bypasses Character
        // membership tests. Never let URLComponents invent a percent escape
        // that would change the stored route or fail on the next reopen.
        guard !input.isEmpty, input.utf8.count <= 1024,
              input.utf8.allSatisfy({ (33...126).contains($0) && $0 != 37 && $0 != 92 }),
              var p = URLComponents(string: input), p.scheme?.lowercased() == "http",
              let host = p.percentEncodedHost?.lowercased(), ["localhost", "127.0.0.1", "[::1]"].contains(host),
              let port = p.port, (1...65535).contains(port), p.user == nil, p.password == nil,
              p.query == nil, p.fragment == nil, p.percentEncodedPath == p.path, p.path.utf8.first == 47,
              !p.path.utf8.split(separator: 47).contains(where: { $0.elementsEqual([46]) || $0.elementsEqual([46, 46]) })
        else { throw CustomMCPProblem.invalidEndpoint }
        p.scheme = "http"
        // Avoid DNS/hosts-file resolution entirely.
        p.host = host == "localhost" ? "127.0.0.1" : host
        guard let url = p.url else { throw CustomMCPProblem.invalidEndpoint }
        self.url = url
    }
}

struct CustomMCPDefinition: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let name: String
    let endpoint: String
    /// Missing in legacy archives; nil is the canonical handshake setting.
    let protocolMode: CustomMCPProtocolMode?
    /// Local revision identity and canonical data-only manifest fingerprint,
    /// not a publisher signature or remote server authentication.
    let revisionID: UUID?
    let manifestDigest: String?
    var mode: CustomMCPProtocolMode { protocolMode ?? .legacyHandshake }

    init(id: UUID = UUID(), name: String, endpoint: String, mode: CustomMCPProtocolMode = .legacyHandshake,
         revisionID: UUID? = nil, manifestDigest: String? = nil) throws {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.count <= 80,
              !ReviewedPluginTextSafety.unsafe(title),
              (revisionID == nil && manifestDigest == nil) || (revisionID != nil && manifestDigest.map(CustomMCPProfile.validDigest) == true) else {
            throw CustomMCPProblem.invalidDefinition
        }
        self.id = id
        self.name = title
        self.endpoint = try CustomMCPEndpoint(endpoint).url.absoluteString
        protocolMode = mode == .legacyHandshake ? nil : mode
        self.revisionID = revisionID; self.manifestDigest = manifestDigest
    }
    var valid: Bool {
        (try? Self(id: id, name: name, endpoint: endpoint, mode: mode, revisionID: revisionID, manifestDigest: manifestDigest)) == self
    }
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.name.utf8.elementsEqual(rhs.name.utf8) && lhs.endpoint.utf8.elementsEqual(rhs.endpoint.utf8)
            && lhs.protocolMode == rhs.protocolMode && lhs.revisionID == rhs.revisionID && lhs.manifestDigest == rhs.manifestDigest
    }
}

struct CustomMCPTool: Equatable, Identifiable, Sendable {
    let name: String
    let description: String
    /// Canonical full descriptor, including schema and annotations, not just the name.
    let descriptor: String
    var id: String { name }
    var hints: CustomMCPToolHints { .init(descriptor: descriptor) }
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.name.utf8.elementsEqual(rhs.name.utf8) && lhs.description.utf8.elementsEqual(rhs.description.utf8)
            && lhs.descriptor.utf8.elementsEqual(rhs.descriptor.utf8)
    }
}

struct CustomMCPDiscovery: Equatable, Sendable {
    let id = UUID()
    let server: CustomMCPServerSnapshot
    let tools: [CustomMCPTool]
    var excludedTools: [String] = []
}

struct CustomMCPPreview: Equatable, Sendable, Identifiable {
    let id = UUID()
    let definition: CustomMCPDefinition
    let discovery: UUID
    let server: CustomMCPServerSnapshot
    let tool: CustomMCPTool
    let arguments: String
    var scope: CustomMCPScope = .workspace
    var profileID: UUID? = nil
    var origin: CustomMCPResultOrigin? = nil
    var runbookLink: CustomMCPRunbookLink? = nil
    var mirroredHeaders: [CustomMCPMirroredHeader] = []
    var resource: CustomMCPResourceDescriptor? = nil
    var resourceTemplate: CustomMCPResourceTemplateDescriptor? = nil
    var resourceTemplateValues: [String: String]? = nil
    var resourceGrantID: UUID? = nil
    var resourceOwner: UUID? = nil
    var prompt: CustomMCPPromptDescriptor? = nil
    var promptGrantID: UUID? = nil
    var promptOwner: UUID? = nil
    var operation: CustomMCPInvocationKind? {
        if prompt != nil { return .promptGet }
        if resourceTemplate != nil { return .resourceTemplateRead }
        return resource == nil ? nil : .resourceRead
    }
    let expires = Date().addingTimeInterval(300)
}

enum CustomMCPOutcome: Equatable {
    case completed(String, isError: Bool)
    case notSent(String)
    case uncertain
}

struct CustomMCPHTTPReply: Sendable {
    let status: Int
    let url: URL
    let data: Data
    let contentType: String?
    let sessionID: String?
}

enum CustomMCPTransport {
    typealias Object = [String: Any]
    typealias HTTP = @Sendable (URLRequest, Int?) async throws -> CustomMCPHTTPReply
    static let responseLimit = 256 * 1024
    private static let versions = ["2025-11-25", "2025-06-18", "2025-03-26"]

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.connectionProxyDictionary = ["HTTPEnable": 0, "HTTPSEnable": 0, "SOCKSEnable": 0, "ProxyAutoConfigEnable": 0, "ProxyAutoDiscoveryEnable": 0]
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 20
        return URLSession(configuration: config, delegate: PluginHTTP.NoRedirects(), delegateQueue: nil)
    }()

    static func live(_ request: URLRequest, id: Int?) async throws -> CustomMCPHTTPReply {
        try Task.checkCancellation()
        guard let url = request.url, (try? CustomMCPEndpoint(url.absoluteString).url) == url,
              request.value(forHTTPHeaderField: "Authorization") == nil,
              request.value(forHTTPHeaderField: "Cookie") == nil else { throw CustomMCPProblem.invalidEndpoint }
        do {
            let (bytes, response) = try await session.bytes(for: request)
            defer { bytes.task.cancel() }
            guard let http = response as? HTTPURLResponse, let url = http.url else { throw CustomMCPProblem.malformed }
            if (300..<400).contains(http.statusCode) { throw CustomMCPProblem.redirect }
            guard (200..<300).contains(http.statusCode) else { throw CustomMCPProblem.unavailable }
            guard response.expectedContentLength <= responseLimit else { throw CustomMCPProblem.oversized }
            let type = http.mimeType?.lowercased()
            let streaming = type == "text/event-stream"
            var result = Data(), line = Data(), event = Data(), total = 0
            // Init notifications do not return a JSON-RPC reply.
            if id != nil {
                for try await byte in bytes {
                    total += 1
                    guard total <= responseLimit else { throw CustomMCPProblem.oversized }
                    if total % 4096 == 0 { try Task.checkCancellation() }
                    if !streaming { result.append(byte); continue }
                    if byte != 10 { line.append(byte); continue }
                    if line.last == 13 { line.removeLast() }
                    if line.isEmpty {
                        if let id, (try? rpcResult(event, id: id)) != nil { result = event; break }
                        // A server's error with this request ID also terminates the stream.
                        if let id, let value = try? JSONSerialization.jsonObject(with: event) as? Object,
                           value["id"] as? Int == id, value["error"] != nil { result = event; break }
                        event.removeAll(keepingCapacity: true)
                    } else if line.starts(with: "data:".utf8) {
                        if !event.isEmpty { event.append(10) }
                        event.append(line.dropFirst(5))
                    }
                    line.removeAll(keepingCapacity: true)
                }
                if streaming, result.isEmpty { result = event }
            }
            return .init(status: http.statusCode, url: url, data: result,
                         contentType: streaming ? "application/json" : type,
                         sessionID: http.value(forHTTPHeaderField: "Mcp-Session-Id"))
        } catch let issue as CustomMCPProblem { throw issue }
        catch { try Task.checkCancellation(); throw CustomMCPProblem.unavailable }
    }

    private static func checked(_ reply: CustomMCPHTTPReply, endpoint: URL) throws {
        guard !(300..<400).contains(reply.status), reply.url == endpoint else { throw CustomMCPProblem.redirect }
        guard (200..<300).contains(reply.status) else { throw CustomMCPProblem.unavailable }
        guard reply.data.count <= responseLimit else { throw CustomMCPProblem.oversized }
    }

    private static func json(_ object: Object, pretty: Bool = false) throws -> String {
        let options: JSONSerialization.WritingOptions = pretty ? [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes] : [.sortedKeys, .withoutEscapingSlashes]
        let bytes = try JSONSerialization.data(withJSONObject: object, options: options)
        guard let text = String(data: bytes, encoding: .utf8) else { throw CustomMCPProblem.malformed }
        return text
    }

    static func arguments(_ text: String) throws -> String {
        let bytes = Data(text.utf8)
        do { try CustomMCPStrictJSON.validateObject(bytes, maxBytes: 32 * 1024) }
        catch { throw CustomMCPProblem.invalidArguments }
        guard let object = try? JSONSerialization.jsonObject(with: bytes) as? Object,
              depthAllowed(object, depth: 0) else { throw CustomMCPProblem.invalidArguments }
        // Canonicalize once, then show precisely those parsed values before approval.
        let canonical = try json(object, pretty: true)
        guard canonical.utf8.count <= 32 * 1024 else { throw CustomMCPProblem.invalidArguments }
        return canonical
    }
    private static func depthAllowed(_ value: Any, depth: Int) -> Bool {
        guard depth <= 20 else { return false }
        if let object = value as? Object { return object.values.allSatisfy { depthAllowed($0, depth: depth + 1) } }
        if let list = value as? [Any] { return list.allSatisfy { depthAllowed($0, depth: depth + 1) } }
        return true
    }
    private static func rpcResult(_ data: Data, id: Int) throws -> Object {
        do { try CustomMCPStrictJSON.validateObject(data, maxBytes: responseLimit) }
        catch { throw CustomMCPProblem.malformed }
        guard let value = try? JSONSerialization.jsonObject(with: data) as? Object,
              value["jsonrpc"] as? String == "2.0", value["id"] as? Int == id,
              value["id"].map(CustomMCPSchema.boolean) == false,
              value["method"] == nil, value["error"] == nil, let result = value["result"] as? Object,
              depthAllowed(result, depth: 0) else { throw CustomMCPProblem.malformed }
        return result
    }
    private static func rpc(_ request: URLRequest, method: String, params: Object, id: Int?, http: HTTP) async throws -> CustomMCPHTTPReply {
        try Task.checkCancellation()
        var call = request
        var message: Object = ["jsonrpc": "2.0", "method": method, "params": params]
        if let id { message["id"] = id }
        call.httpBody = try JSONSerialization.data(withJSONObject: message)
        let reply = try await http(call, id)
        try checked(reply, endpoint: request.url!)
        if id != nil, reply.contentType != "application/json" { throw CustomMCPProblem.malformed }
        return reply
    }
    private struct Handshake: Sendable {
        let request: URLRequest
        let server: CustomMCPServerSnapshot
    }

    private static func initialize(_ definition: CustomMCPDefinition, http: HTTP, capability: String = "tools") async throws -> Handshake {
        let endpoint = try CustomMCPEndpoint(definition.endpoint).url
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let start = try await rpc(request, method: "initialize", params: [
            "protocolVersion": versions[0], "capabilities": Object(),
            "clientInfo": ["name": "Chipmunk", "version": "1.0"]], id: 1, http: http)
        let info = try rpcResult(start.data, id: 1)
        guard let version = info["protocolVersion"] as? String, versions.contains(version),
              let capabilities = info["capabilities"] as? Object, ["tools", "resources", "prompts"].contains(capability), capabilities[capability] is Object
        else {
            if capability == "resources" { throw CustomMCPResourceIssue.unsupported }
            if capability == "prompts" { throw CustomMCPPromptIssue.unsupported }
            throw CustomMCPProblem.malformed
        }
        let metadata = try CustomMCPServerSnapshot(protocolVersion: version, info: info, capabilities: capabilities)
        request.setValue(version, forHTTPHeaderField: "MCP-Protocol-Version")
        if let id = start.sessionID {
            guard !id.isEmpty, id.utf8.count <= 512, id.utf8.allSatisfy({ (33...126).contains($0) }) else {
                throw CustomMCPProblem.malformed
            }
            request.setValue(id, forHTTPHeaderField: "Mcp-Session-Id")
        }
        _ = try await rpc(request, method: "notifications/initialized", params: [:], id: nil, http: http)
        return Handshake(request: request, server: metadata)
    }
    private static func modernRequest(_ definition: CustomMCPDefinition) throws -> URLRequest {
        let endpoint = try CustomMCPEndpoint(definition.endpoint).url
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(CustomMCPModernProtocol.version, forHTTPHeaderField: "MCP-Protocol-Version")
        return request
    }

    private static func modernRPC(_ request: URLRequest, method: String, params: Object, id: Int,
                                  mirrored: [CustomMCPMirroredHeader] = [], http: HTTP) async throws -> Object {
        guard ["server/discover", "tools/list", "tools/call", "resources/list", "resources/templates/list", "resources/read", "prompts/list", "prompts/get"].contains(method), params["_meta"] == nil else { throw CustomMCPProblem.malformed }
        var call = request, body = params
        body["_meta"] = CustomMCPModernProtocol.requestMetadata
        call.setValue(method, forHTTPHeaderField: "Mcp-Method")
        if method == "tools/call" {
            guard let name = params["name"] as? String, CustomMCPProfile.validTool(name) else { throw CustomMCPProblem.malformed }
            call.setValue(CustomMCPModernHeaders.encode(name), forHTTPHeaderField: "Mcp-Name")
            for header in mirrored {
                call.setValue(header.value, forHTTPHeaderField: header.name)
            }
        } else if method == "resources/read" {
            guard mirrored.isEmpty, let uri = params["uri"] as? String, CustomMCPResourceDescriptor.validURI(uri) else { throw CustomMCPProblem.malformed }
            call.setValue(CustomMCPModernHeaders.encode(uri), forHTTPHeaderField: "Mcp-Name")
        } else if method == "prompts/get" {
            guard mirrored.isEmpty, let name = params["name"] as? String, CustomMCPPromptDescriptor.validName(name)
            else { throw CustomMCPProblem.malformed }
            call.setValue(CustomMCPModernHeaders.encode(name), forHTTPHeaderField: "Mcp-Name")
        } else if !mirrored.isEmpty { throw CustomMCPProblem.malformed }
        let reply = try await rpc(call, method: method, params: body, id: id, http: http)
        // A selected stateless route never accepts or echoes a legacy session.
        guard reply.sessionID == nil else { throw CustomMCPProblem.malformed }
        let result = try rpcResult(reply.data, id: id)
        try CustomMCPModernProtocol.requireComplete(result)
        return result
    }

    private struct ToolListing: Sendable {
        let tools: [CustomMCPTool]
        let excluded: [String]
    }

    private static func list(_ request: URLRequest, http: HTTP, modernServer: CustomMCPServerSnapshot? = nil) async throws -> ToolListing {
        var tools: [CustomMCPTool] = [], excluded: [String] = [], seenNames = Set<String>(), seenCursors = Set<String>()
        var cursor: String?, total = 0
        for page in 0..<5 {
            let params: Object = cursor.map { ["cursor": $0] } ?? [:]
            let result: Object
            if let server = modernServer {
                result = try await modernRPC(request, method: "tools/list", params: params, id: page + 2, http: http)
                try CustomMCPModernProtocol.requireCacheHints(result)
                try CustomMCPModernProtocol.verifyReportedIdentity(result, server: server)
            } else {
                let response = try await rpc(request, method: "tools/list", params: params, id: page + 2, http: http)
                result = try rpcResult(response.data, id: page + 2)
            }
            guard let supplied = result["tools"] as? [Object], seenNames.count + supplied.count <= 100 else { throw CustomMCPProblem.oversized }
            for value in supplied {
                guard let name = value["name"] as? String, CustomMCPProfile.validTool(name),
                      seenNames.insert(name).inserted, let schema = value["inputSchema"] as? Object,
                      schema["type"] as? String == "object" else { throw CustomMCPProblem.malformed }
                let description: String
                if let raw = value["description"] {
                    guard let text = raw as? String else { excluded.append(name); continue }
                    description = text
                } else { description = "" }
                guard description.utf8.count <= 4096 else { throw CustomMCPProblem.oversized }
                // A bidi override or hidden control in advertised metadata
                // can make the exact reviewed descriptor visually misleading.
                // Withhold the whole tool, never sanitize a different label
                // and then invoke the mismatched original descriptor.
                guard !ReviewedPluginTextSafety.unsafe(description,allowLineBreaks:true) else { excluded.append(name); continue }
                if let rawTitle=value["title"] {
                    guard let title=rawTitle as? String,title.utf8.count<=512,!ReviewedPluginTextSafety.unsafe(title) else{excluded.append(name);continue}
                }
                if let annotationTitle=(value["annotations"] as? Object)?["title"] {
                    guard let title=annotationTitle as? String,title.utf8.count<=512,!ReviewedPluginTextSafety.unsafe(title) else{excluded.append(name);continue}
                }
                guard ReviewedPluginTextSafety.schemaSafe(schema),
                      value["outputSchema"].map({ReviewedPluginTextSafety.schemaSafe($0)}) != false else{excluded.append(name);continue}
                let descriptor = try json(value, pretty: true)
                total += descriptor.utf8.count
                guard descriptor.utf8.count <= 32 * 1024, total <= 512 * 1024 else { throw CustomMCPProblem.oversized }
                if modernServer != nil {
                    do { _ = try CustomMCPModernHeaders.templates(schema: schema) }
                    catch { excluded.append(name); continue } // Invalid mirrored-header definition cannot be selected or invoked.
                }
                tools.append(CustomMCPTool(name: name, description: description, descriptor: descriptor))
            }
            guard let next = result["nextCursor"], !(next is NSNull) else { return ToolListing(tools: tools, excluded: excluded) }
            guard let value = next as? String, !value.isEmpty, value.utf8.count <= 1024,
                  !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
                  seenCursors.insert(value).inserted else { throw CustomMCPProblem.malformed }
            cursor = value
        }
        // Never authorize a tool from an incomplete discovery.
        throw CustomMCPProblem.oversized
    }
    private static func endSession(_ request: URLRequest, http: HTTP) async {
        guard request.value(forHTTPHeaderField: "Mcp-Session-Id") != nil, !Task.isCancelled else { return }
        var close = request
        close.httpMethod = "DELETE"
        close.timeoutInterval = 2
        _ = try? await http(close, nil)
    }
    /// Overall cooperative deadline, not merely one HTTP request timeout.
    /// Structured cancellation waits for the exact operation to finish its
    /// bounded protocol cleanup before another reviewed call can start.
    private static func bounded<T: Sendable>(_ maximum: Duration, operation: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(for: maximum)
                throw CustomMCPProblem.timedOut
            }
            defer { group.cancelAll() }
            guard let value = try await group.next() else { throw CustomMCPProblem.unavailable }
            return value
        }
    }

    static func discover(_ definition: CustomMCPDefinition, http: @escaping HTTP, timeout: Duration = .seconds(45)) async throws -> CustomMCPDiscovery {
        try await bounded(timeout) {
            if definition.mode == .stateless2026 {
                let request = try modernRequest(definition)
                let discovery = try await modernRPC(request, method: "server/discover", params: [:], id: 1, http: http)
                let server = try CustomMCPModernProtocol.snapshot(discovery)
                let listing = try await list(request, http: http, modernServer: server)
                return CustomMCPDiscovery(server: server, tools: listing.tools, excludedTools: listing.excluded)
            }
            let handshake = try await initialize(definition, http: http)
            let request = handshake.request
            do {
                let listing = try await list(request, http: http)
                await endSession(request, http: http)
                return CustomMCPDiscovery(server: handshake.server, tools: listing.tools, excludedTools: listing.excluded)
            } catch {
                if Task.isCancelled {
                    await Task.detached(priority: .utility) { await endSession(request, http: http) }.value
                } else { await endSession(request, http: http) }
                throw error
            }
        }
    }
    private struct ResourceListing: Sendable {
        let resources: [CustomMCPResourceDescriptor]
        let excluded: Int
    }

    private static func listResources(_ request: URLRequest, http: HTTP,
                                      modernServer: CustomMCPServerSnapshot? = nil) async throws -> ResourceListing {
        var resources: [CustomMCPResourceDescriptor] = [], excluded = 0, observed = 0, bytes = 0
        var seen = Set<String>(), cursors = Set<String>(), cursor: String?
        for page in 0..<5 {
            let params: Object = cursor.map { ["cursor": $0] } ?? [:]
            let result: Object
            if let server = modernServer {
                result = try await modernRPC(request, method: "resources/list", params: params, id: page + 2, http: http)
                try CustomMCPModernProtocol.requireCacheHints(result)
                try CustomMCPModernProtocol.verifyReportedIdentity(result, server: server)
            } else {
                let response = try await rpc(request, method: "resources/list", params: params, id: page + 2, http: http)
                result = try rpcResult(response.data, id: page + 2)
            }
            guard let supplied = result["resources"] as? [Object], observed + supplied.count <= 100 else { throw CustomMCPProblem.oversized }
            observed += supplied.count
            for raw in supplied {
                guard let uri = raw["uri"] as? String, CustomMCPResourceDescriptor.validURI(uri) else { excluded += 1; continue }
                guard seen.insert(uri).inserted else { throw CustomMCPProblem.malformed }
                guard let descriptor = try? CustomMCPResourceDescriptor(raw) else { excluded += 1; continue }
                bytes += descriptor.descriptor.utf8.count
                guard bytes <= 512 * 1024 else { throw CustomMCPProblem.oversized }
                resources.append(descriptor)
            }
            if let raw = result["nextCursor"] {
                guard let next = raw as? String, !next.isEmpty, next.utf8.count <= 1024,
                      cursors.insert(next).inserted else { throw CustomMCPProblem.malformed }
                cursor = next
            } else { return .init(resources: resources, excluded: excluded) }
        }
        throw CustomMCPProblem.oversized
    }

    private struct ResourceTemplateListing: Sendable {
        let templates: [CustomMCPResourceTemplateDescriptor]
        let excluded: Int
    }

    private static func listResourceTemplates(_ request: URLRequest, http: HTTP,
                                               modernServer: CustomMCPServerSnapshot? = nil) async throws -> ResourceTemplateListing {
        var templates: [CustomMCPResourceTemplateDescriptor] = [], excluded = 0, observed = 0, bytes = 0
        var seen = Set<String>(), cursors = Set<String>(), cursor: String?
        for page in 0..<5 {
            let params: Object = cursor.map { ["cursor": $0] } ?? [:]
            let result: Object
            if let server = modernServer {
                result = try await modernRPC(request, method: "resources/templates/list", params: params, id: page + 2, http: http)
                try CustomMCPModernProtocol.requireCacheHints(result)
                try CustomMCPModernProtocol.verifyReportedIdentity(result, server: server)
            } else {
                let response = try await rpc(request, method: "resources/templates/list", params: params, id: page + 2, http: http)
                result = try rpcResult(response.data, id: page + 2)
            }
            guard let supplied = result["resourceTemplates"] as? [Object], observed + supplied.count <= 100 else { throw CustomMCPProblem.oversized }
            observed += supplied.count
            for raw in supplied {
                guard let uri = raw["uriTemplate"] as? String, (1...CustomMCPResourceDescriptor.maxURIBytes).contains(uri.utf8.count) else { excluded += 1; continue }
                guard seen.insert(uri).inserted else { throw CustomMCPProblem.malformed }
                guard let descriptor = try? CustomMCPResourceTemplateDescriptor(raw) else { excluded += 1; continue }
                bytes += descriptor.descriptor.utf8.count
                guard bytes <= 512 * 1024 else { throw CustomMCPProblem.oversized }
                templates.append(descriptor)
            }
            if let raw = result["nextCursor"] {
                guard let next = raw as? String, !next.isEmpty, next.utf8.count <= 1024, cursors.insert(next).inserted else { throw CustomMCPProblem.malformed }
                cursor = next
            } else { return .init(templates: templates, excluded: excluded) }
        }
        throw CustomMCPProblem.oversized
    }

    /// Listing obtains only advertised resource metadata. It never follows
    /// a URI, loads an icon, reads a resource, or opens a local file.
    static func discoverResources(_ definition: CustomMCPDefinition, owner: UUID, scope: CustomMCPScope,
                                  origin: CustomMCPResultOrigin?, http: @escaping HTTP, templatesOnly: Bool = false,
                                  timeout: Duration = .seconds(45)) async throws -> CustomMCPResourceCatalog {
        try await bounded(timeout) {
            if definition.mode == .stateless2026 {
                let request = try modernRequest(definition)
                let result = try await modernRPC(request, method: "server/discover", params: [:], id: 1, http: http)
                let server = try CustomMCPModernProtocol.snapshot(result, capability: "resources")
                if templatesOnly {
                    let listing = try await listResourceTemplates(request, http: http, modernServer: server)
                    return .init(owner: owner, definition: definition, server: server, scope: scope, origin: origin,
                                 resources: [], excludedCount: listing.excluded, templates: listing.templates, isTemplateCatalog: true)
                }
                let listing = try await listResources(request, http: http, modernServer: server)
                return .init(owner: owner, definition: definition, server: server, scope: scope, origin: origin,
                             resources: listing.resources, excludedCount: listing.excluded)
            }
            let handshake = try await initialize(definition, http: http, capability: "resources")
            let request = handshake.request
            do {
                if templatesOnly {
                    let listing = try await listResourceTemplates(request, http: http)
                    await endSession(request, http: http)
                    return .init(owner: owner, definition: definition, server: handshake.server, scope: scope, origin: origin,
                                 resources: [], excludedCount: listing.excluded, templates: listing.templates, isTemplateCatalog: true)
                }
                let listing = try await listResources(request, http: http)
                await endSession(request, http: http)
                return .init(owner: owner, definition: definition, server: handshake.server, scope: scope, origin: origin,
                             resources: listing.resources, excludedCount: listing.excluded)
            } catch {
                if Task.isCancelled { await Task.detached(priority: .utility) { await endSession(request, http: http) }.value }
                else { await endSession(request, http: http) }
                throw error
            }
        }
    }

    private static func verifyResourceListing(_ preview: CustomMCPPreview, resource: CustomMCPResourceDescriptor,
                                              request: URLRequest, http: HTTP, modernServer: CustomMCPServerSnapshot? = nil) async throws {
        if let template = preview.resourceTemplate {
            guard let values = preview.resourceTemplateValues, resource.templateFingerprint == template.fingerprint,
                  try template.expanded(values) == resource else { throw CustomMCPProblem.stale }
            let listing = try await listResourceTemplates(request, http: http, modernServer: modernServer)
            guard listing.templates.contains(template) else { throw CustomMCPProblem.stale }
        } else {
            guard preview.resourceTemplateValues == nil, resource.templateFingerprint == nil else { throw CustomMCPProblem.stale }
            let listing = try await listResources(request, http: http, modernServer: modernServer)
            guard listing.resources.contains(resource) else { throw CustomMCPProblem.stale }
        }
    }

    /// Resource reads are a distinct method. A synthetic audit tool label
    /// cannot be used to dispatch a normal tool or authorize another URI.
    private static func readResource(_ preview: CustomMCPPreview, resource: CustomMCPResourceDescriptor, http: @escaping HTTP,
                                     beforeCall: @escaping @MainActor @Sendable () -> Bool) async throws -> CustomMCPOutcome {
        guard preview.resourceOwner != nil, preview.profileID == nil, preview.runbookLink == nil,
              preview.mirroredHeaders.isEmpty, preview.tool == resource.auditTool,
              let args = try? JSONSerialization.jsonObject(with: Data(preview.arguments.utf8)) as? Object,
              Set(args.keys) == ["uri"], let uri = args["uri"] as? String, uri.utf8.elementsEqual(resource.uri.utf8)
        else { throw CustomMCPProblem.stale }
        if preview.definition.mode == .stateless2026 {
            let request = try modernRequest(preview.definition)
            let result = try await modernRPC(request, method: "server/discover", params: [:], id: 1, http: http)
            let server = try CustomMCPModernProtocol.snapshot(result, capability: "resources")
            guard server == preview.server else { throw CustomMCPProblem.stale }
            try await verifyResourceListing(preview, resource: resource, request: request, http: http, modernServer: server)
            try Task.checkCancellation()
            guard await beforeCall() else { throw CustomMCPProblem.stale }
            let read = try await modernRPC(request, method: "resources/read", params: ["uri": uri], id: 1000, http: http)
            try CustomMCPModernProtocol.requireCacheHints(read)
            try CustomMCPModernProtocol.verifyReportedIdentity(read, server: server)
            return try CustomMCPResourcePresentation.outcome(read, requested: resource)
        }
        let handshake = try await initialize(preview.definition, http: http, capability: "resources")
        let request = handshake.request, callID = 1000
        var dispatched = false
        do {
            guard handshake.server == preview.server else { throw CustomMCPProblem.stale }
            try await verifyResourceListing(preview, resource: resource, request: request, http: http)
            try Task.checkCancellation()
            guard await beforeCall() else { throw CustomMCPProblem.stale }
            dispatched = true
            let response = try await rpc(request, method: "resources/read", params: ["uri": uri], id: callID, http: http)
            let outcome = try CustomMCPResourcePresentation.outcome(rpcResult(response.data, id: callID), requested: resource)
            await endSession(request, http: http)
            return outcome
        } catch {
            if Task.isCancelled {
                var cancellation = request; cancellation.timeoutInterval = 2
                let cancelRequest = cancellation
                let wasDispatched = dispatched
                await Task.detached(priority: .utility) {
                    if wasDispatched {
                        _ = try? await rpc(cancelRequest, method: "notifications/cancelled", params: ["requestId": callID], id: nil, http: http)
                    }
                    await endSession(request, http: http)
                }.value
            } else { await endSession(request, http: http) }
            throw error
        }
    }

    private struct PromptListing: Sendable {
        let prompts: [CustomMCPPromptDescriptor]
        let excluded: Int
    }

    private static func listPrompts(_ request: URLRequest, http: HTTP,
                                    modernServer: CustomMCPServerSnapshot? = nil) async throws -> PromptListing {
        var prompts: [CustomMCPPromptDescriptor] = [], excluded = 0, observed = 0, bytes = 0
        var seen = Set<String>(), cursors = Set<String>(), cursor: String?
        for page in 0..<5 {
            let params: Object = cursor.map { ["cursor": $0] } ?? [:]
            let result: Object
            if let server = modernServer {
                result = try await modernRPC(request, method: "prompts/list", params: params, id: page + 2, http: http)
                try CustomMCPModernProtocol.requireCacheHints(result)
                try CustomMCPModernProtocol.verifyReportedIdentity(result, server: server)
            } else {
                let response = try await rpc(request, method: "prompts/list", params: params, id: page + 2, http: http)
                result = try rpcResult(response.data, id: page + 2)
            }
            guard let supplied = result["prompts"] as? [Object], observed + supplied.count <= 100 else { throw CustomMCPProblem.oversized }
            observed += supplied.count
            for raw in supplied {
                guard let name = raw["name"] as? String, CustomMCPPromptDescriptor.validName(name) else { excluded += 1; continue }
                guard seen.insert(name).inserted else { throw CustomMCPProblem.malformed }
                guard let descriptor = try? CustomMCPPromptDescriptor(raw) else { excluded += 1; continue }
                bytes += descriptor.descriptor.utf8.count
                guard bytes <= 512 * 1024 else { throw CustomMCPProblem.oversized }
                prompts.append(descriptor)
            }
            if let raw = result["nextCursor"] {
                guard let next = raw as? String, !next.isEmpty, next.utf8.count <= 1024,
                      cursors.insert(next).inserted else { throw CustomMCPProblem.malformed }
                cursor = next
            } else { return .init(prompts: prompts, excluded: excluded) }
        }
        throw CustomMCPProblem.oversized
    }

    /// Prompt metadata only. Listing never retrieves or runs a prompt.
    static func discoverPrompts(_ definition: CustomMCPDefinition, owner: UUID, scope: CustomMCPScope,
                                origin: CustomMCPResultOrigin?, http: @escaping HTTP,
                                timeout: Duration = .seconds(45)) async throws -> CustomMCPPromptCatalog {
        try await bounded(timeout) {
            if definition.mode == .stateless2026 {
                let request = try modernRequest(definition)
                let result = try await modernRPC(request, method: "server/discover", params: [:], id: 1, http: http)
                let server = try CustomMCPModernProtocol.snapshot(result, capability: "prompts")
                let listing = try await listPrompts(request, http: http, modernServer: server)
                return .init(owner: owner, definition: definition, server: server, scope: scope, origin: origin,
                             prompts: listing.prompts, excludedCount: listing.excluded)
            }
            let handshake = try await initialize(definition, http: http, capability: "prompts")
            let request = handshake.request
            do {
                let listing = try await listPrompts(request, http: http)
                await endSession(request, http: http)
                return .init(owner: owner, definition: definition, server: handshake.server, scope: scope, origin: origin,
                             prompts: listing.prompts, excludedCount: listing.excluded)
            } catch {
                if Task.isCancelled { await Task.detached(priority: .utility) { await endSession(request, http: http) }.value }
                else { await endSession(request, http: http) }
                throw error
            }
        }
    }

    /// One explicit prompt get, never a model request, tool call, resource
    /// read, continuation or completion request. Text is retained as inert
    /// labelled data only after the same durable one-shot authorization.
    private static func getPrompt(_ preview: CustomMCPPreview, prompt: CustomMCPPromptDescriptor, http: @escaping HTTP,
                                  beforeCall: @escaping @MainActor @Sendable () -> Bool) async throws -> CustomMCPOutcome {
        guard preview.promptOwner != nil, preview.profileID == nil, preview.runbookLink == nil,
              preview.resource == nil, preview.resourceOwner == nil, preview.resourceGrantID == nil,
              preview.resourceTemplate == nil, preview.resourceTemplateValues == nil,
              preview.mirroredHeaders.isEmpty, preview.tool == prompt.auditTool,
              let args = try? JSONSerialization.jsonObject(with: Data(preview.arguments.utf8)) as? [String: String],
              try prompt.checkedArguments(args).utf8.elementsEqual(preview.arguments.utf8)
        else { throw CustomMCPProblem.stale }
        if preview.definition.mode == .stateless2026 {
            let request = try modernRequest(preview.definition)
            let result = try await modernRPC(request, method: "server/discover", params: [:], id: 1, http: http)
            let server = try CustomMCPModernProtocol.snapshot(result, capability: "prompts")
            guard server == preview.server else { throw CustomMCPProblem.stale }
            let listing = try await listPrompts(request, http: http, modernServer: server)
            guard listing.prompts.contains(prompt) else { throw CustomMCPProblem.stale }
            try Task.checkCancellation()
            guard await beforeCall() else { throw CustomMCPProblem.stale }
            let resultPrompt = try await modernRPC(request, method: "prompts/get", params: ["name": prompt.name, "arguments": args], id: 1000, http: http)
            try CustomMCPModernProtocol.verifyReportedIdentity(resultPrompt, server: server)
            return try CustomMCPPromptPresentation.outcome(resultPrompt, prompt: prompt)
        }
        let handshake = try await initialize(preview.definition, http: http, capability: "prompts")
        let request = handshake.request, callID = 1000
        var dispatched = false
        do {
            guard handshake.server == preview.server else { throw CustomMCPProblem.stale }
            let listing = try await listPrompts(request, http: http)
            guard listing.prompts.contains(prompt) else { throw CustomMCPProblem.stale }
            try Task.checkCancellation()
            guard await beforeCall() else { throw CustomMCPProblem.stale }
            dispatched = true
            let response = try await rpc(request, method: "prompts/get", params: ["name": prompt.name, "arguments": args], id: callID, http: http)
            let outcome = try CustomMCPPromptPresentation.outcome(rpcResult(response.data, id: callID), prompt: prompt)
            await endSession(request, http: http)
            return outcome
        } catch {
            if Task.isCancelled {
                var cancellation = request; cancellation.timeoutInterval = 2
                let cancelRequest = cancellation, wasDispatched = dispatched
                await Task.detached(priority: .utility) {
                    if wasDispatched { _ = try? await rpc(cancelRequest, method: "notifications/cancelled", params: ["requestId": callID], id: nil, http: http) }
                    await endSession(request, http: http)
                }.value
            } else { await endSession(request, http: http) }
            throw error
        }
    }

    static func call(_ preview: CustomMCPPreview, http: @escaping HTTP, timeout: Duration = .seconds(45),
                     beforeCall: @escaping @MainActor @Sendable () -> Bool) async throws -> CustomMCPOutcome {
        try await bounded(timeout) {
            if let prompt = preview.prompt {
                return try await getPrompt(preview, prompt: prompt, http: http, beforeCall: beforeCall)
            }
            guard preview.promptGrantID == nil, preview.promptOwner == nil else { throw CustomMCPProblem.stale }
            if let resource = preview.resource {
                return try await readResource(preview, resource: resource, http: http, beforeCall: beforeCall)
            }
            guard preview.resourceGrantID == nil, preview.resourceOwner == nil, preview.resourceTemplate == nil, preview.resourceTemplateValues == nil else { throw CustomMCPProblem.stale }
            if preview.definition.mode == .stateless2026 {
                return try await modernCall(preview, http: http, beforeCall: beforeCall)
            }
            return try await callUnbounded(preview, http: http, beforeCall: beforeCall)
        }
    }

    private static func callUnbounded(_ preview: CustomMCPPreview, http: @escaping HTTP,
                                      beforeCall: @escaping @MainActor @Sendable () -> Bool) async throws -> CustomMCPOutcome {
        let handshake = try await initialize(preview.definition, http: http)
        let request = handshake.request
        let callID = 1000 // Separate from initialization and bounded page IDs.
        var dispatched = false
        do {
            guard handshake.server == preview.server else { throw CustomMCPProblem.stale }
            let listing = try await list(request, http: http)
            guard preview.tool.hints.directCallSupported, preview.mirroredHeaders.isEmpty else { throw CustomMCPProblem.unsupportedTask }
            guard listing.tools.contains(preview.tool),
                  let arguments = try? JSONSerialization.jsonObject(with: Data(preview.arguments.utf8)) as? Object else {
                throw CustomMCPProblem.stale
            }
            // The full descriptor must still match; validate the same
            // canonical inputs again before dispatch.
            _ = try CustomMCPSchema.checked(preview.arguments, for: preview.tool)
            try Task.checkCancellation()
            guard await beforeCall() else { throw CustomMCPProblem.stale }
            dispatched = true
            let response = try await rpc(request, method: "tools/call", params: ["name": preview.tool.name, "arguments": arguments],
                                         id: callID, http: http)
            let result = try rpcResult(response.data, id: callID)
            let outcome = try resultOutcome(result)
            await endSession(request, http: http)
            return outcome
        } catch {
            if Task.isCancelled {
                // Best-effort protocol cancellation of this exact request
                // only if dispatched. It may arrive after the server has
                // acted. Session cleanup is not a tool call or retry.
                var cancellation = request
                cancellation.timeoutInterval = 2
                let cancelRequest = cancellation
                let didDispatch = dispatched
                await Task.detached(priority: .utility) {
                    if didDispatch {
                        _ = try? await rpc(cancelRequest, method: "notifications/cancelled",
                                           params: ["requestId": callID, "reason": "Chipmunk stopped its reviewed tool call"], id: nil, http: http)
                    }
                    await endSession(cancelRequest, http: http)
                }.value
            } else { await endSession(request, http: http) }
            throw error
        }
    }

    private static func resultOutcome(_ result: Object) throws -> CustomMCPOutcome {
        guard result["content"] is [Object],
              result["structuredContent"] == nil || result["structuredContent"] is Object,
              result["isError"] == nil || result["isError"].map(CustomMCPSchema.boolean) == true else { throw CustomMCPProblem.malformed }
        let text = try json(result, pretty: true)
        guard text.utf8.count <= responseLimit else { throw CustomMCPProblem.oversized }
        return .completed(text, isError: result["isError"] as? Bool == true)
    }

    /// One modern stateless request after fresh exact discovery and tool
    /// listing. Cancellation abandons the response stream; no session DELETE,
    /// notifications/cancelled, MRTR continuation, fallback or retry is sent.
    private static func modernCall(_ preview: CustomMCPPreview, http: @escaping HTTP,
                                   beforeCall: @escaping @MainActor @Sendable () -> Bool) async throws -> CustomMCPOutcome {
        let request = try modernRequest(preview.definition)
        let discovered = try await modernRPC(request, method: "server/discover", params: [:], id: 1, http: http)
        let server = try CustomMCPModernProtocol.snapshot(discovered)
        guard server == preview.server else { throw CustomMCPProblem.stale }
        let listing = try await list(request, http: http, modernServer: server)
        guard listing.tools.contains(preview.tool), preview.tool.hints.directCallSupported,
              let arguments = try? JSONSerialization.jsonObject(with: Data(preview.arguments.utf8)) as? Object else { throw CustomMCPProblem.stale }
        _ = try CustomMCPSchema.checked(preview.arguments, for: preview.tool)
        let templates = try CustomMCPModernHeaders.templates(schema: CustomMCPSchema.schema(preview.tool))
        let mirrored = try CustomMCPModernHeaders.mirrored(templates, arguments: arguments)
        guard mirrored == preview.mirroredHeaders else { throw CustomMCPProblem.stale }
        try Task.checkCancellation()
        guard await beforeCall() else { throw CustomMCPProblem.stale }
        let result = try await modernRPC(request, method: "tools/call", params: ["name": preview.tool.name, "arguments": arguments],
                                         id: 1000, mirrored: mirrored, http: http)
        try CustomMCPModernProtocol.verifyReportedIdentity(result, server: server)
        return try resultOutcome(result)
    }

}

@MainActor
final class CustomMCPRegistry: ObservableObject {
    /// Version 1 contained only definitions. Migration keeps definitions and
    /// creates no enabled profiles, approvals, or implicit tool grants.
    private struct Archive: Codable, Equatable {
        var version = 6
        let definitions: [CustomMCPDefinition]
        var profiles: [CustomMCPProfile]?
        var runbooks: [CustomMCPRunbook]?
        var previousRevisions: [CustomMCPRevisionSnapshot]?
    }
    private struct AuditArchive: Codable, Equatable {
        var version = 1
        let records: [CustomMCPAuditRecord]
    }
    private struct Receipt {
        let id: UUID
        let outcome: CustomMCPOutcome
        let definitionID: UUID?
        let discoveryID: UUID?
        let tool: String?
        let descriptorDigest: String?
        let scope: CustomMCPScope?
        let profileID: UUID?
        let origin: CustomMCPResultOrigin?
        let resource: CustomMCPResourceDescriptor?
        let resourceTemplate: CustomMCPResourceTemplateDescriptor?
        let resourceGrantID: UUID?
        let resourceOwner: UUID?
        let prompt: CustomMCPPromptDescriptor?
        let promptGrantID: UUID?
        let promptOwner: UUID?
    }
    private static let maxProfiles = 48
    private static let maxAudit = 200
    private let file: WorkspaceArchive
    private let journal: WorkspaceArchive
    private let http: CustomMCPTransport.HTTP
    private let operationTimeout: Duration
    let invocationsAllowed: Bool
    private let beforeAuditSave: @MainActor ([CustomMCPAuditRecord]) throws -> Void
    private let beforeAuditSync: @MainActor ([CustomMCPAuditRecord]) throws -> Void
    @Published private(set) var definitions: [CustomMCPDefinition] = []
    @Published private(set) var profiles: [CustomMCPProfile] = []
    @Published private(set) var runbooks: [CustomMCPRunbook] = []
    @Published private var previousRevisions: [CustomMCPRevisionSnapshot] = []
    @Published private(set) var revisionPreview: CustomMCPRevisionPreview?
    private var revisionClaim: CustomMCPRevisionClaim?
    @Published private(set) var runbookRun: CustomMCPRunbookRun?
    @Published private(set) var enabledProfiles: Set<UUID> = []
    @Published private(set) var auditRecords: [CustomMCPAuditRecord] = []
    @Published private(set) var storageIssue = false
    @Published private(set) var auditIssue = false
    @Published private(set) var discoveries: [UUID: CustomMCPDiscovery] = [:]
    @Published private(set) var discovering: UUID?
    @Published private var resourceCatalog: CustomMCPResourceCatalog?
    @Published private var resourceGrants: [CustomMCPResourceGrant] = []
    @Published private var resourceDiscoveryOwner: UUID?
    private var resourceDiscoveryDefinition: UUID?
    private var resourceDiscoveryScope: CustomMCPScope?
    private var resourceDiscoveryTask: Task<CustomMCPResourceCatalog, Error>?
    @Published private var promptCatalog: CustomMCPPromptCatalog?
    @Published private var promptGrants: [CustomMCPPromptGrant] = []
    @Published private var promptDiscoveryOwner: UUID?
    private var promptDiscoveryDefinition: UUID?
    private var promptDiscoveryScope: CustomMCPScope?
    private var promptDiscoveryTask: Task<CustomMCPPromptCatalog, Error>?
    @Published private(set) var preview: CustomMCPPreview?
    @Published private(set) var importPreview: CustomMCPImportPreview?
    @Published private(set) var resultDraftPreview: CustomMCPResultDraftPlan?
    @Published private(set) var activeID: UUID?
    @Published private var receipts: [Receipt] = []
    private var discoveryTask: Task<CustomMCPDiscovery, Error>?
    private var callTask: Task<Void, Never>?
    private var activePreview: CustomMCPPreview?
    private var operationWriter: FileHandle?
    private var dispatched = false

    init(directory: URL? = nil, operationTimeout: Duration = .seconds(45), allowInvocations: Bool = true,
         beforeAuditSave: @escaping @MainActor ([CustomMCPAuditRecord]) throws -> Void = { _ in },
         beforeAuditSync: @escaping @MainActor ([CustomMCPAuditRecord]) throws -> Void = { _ in },
         http: @escaping CustomMCPTransport.HTTP = { try await CustomMCPTransport.live($0, id: $1) }) {
        file = WorkspaceArchive(directory: directory, filename: "custom-mcp.json", limit: 4 * 1024 * 1024)
        journal = WorkspaceArchive(directory: directory, filename: "custom-mcp-audit.json", limit: 512 * 1024)
        self.http = http
        self.invocationsAllowed = allowInvocations
        self.beforeAuditSave = beforeAuditSave
        self.beforeAuditSync = beforeAuditSync
        self.operationTimeout = max(.milliseconds(1), min(operationTimeout, .seconds(45)))
        do {
            let archive = try readArchive()
            definitions = archive.definitions
            profiles = archive.profiles ?? []
            runbooks = archive.runbooks ?? []
            previousRevisions = archive.previousRevisions ?? []
        } catch { storageIssue = true }
        do {
            auditRecords = try readJournal()
            if auditRecords.contains(where: { !$0.state.terminal }) {
                // A second process may hold the writer while a live call is
                // underway. Never recover that pending entry without the lock.
                let writer = try file.acquireWriter()
                defer { WorkspaceArchiveStamp.releaseWriter(writer) }
                try recoverAuditLocked()
            }
        } catch { auditIssue = true }
    }

    var busy: Bool { discovering != nil || resourceDiscoveryOwner != nil || promptDiscoveryOwner != nil || activeID != nil }
    var runbookActive: Bool { runbookRun.map { !$0.phase.terminal } ?? false }
    private func readArchive() throws -> Archive {
        guard let archive = try file.load(Archive.self) else { return Archive(definitions: [], profiles: [], runbooks: [], previousRevisions: []) }
        let values = archive.profiles ?? [], recipes = archive.runbooks ?? [], previous = archive.previousRevisions ?? []
        let archivedProfiles = previous.flatMap(\.profiles)
        let localRevisionIDs = (archive.definitions + previous.map(\.definition)).compactMap(\.revisionID)
        guard [1, 2, 3, 4, 5, 6].contains(archive.version), archive.version != 1 || values.isEmpty,
              archive.version >= 3 || recipes.isEmpty,
              archive.version >= 4 || values.allSatisfy({ $0.serverFingerprint == nil }),
              archive.version >= 5 || archive.definitions.allSatisfy({ $0.mode == .legacyHandshake }),
              archive.version >= 6 || (previous.isEmpty && archive.definitions.allSatisfy({ $0.revisionID == nil && $0.manifestDigest == nil })),
              previous.count <= 24, Set(previous.map(\.id)).count == previous.count,
              previous.allSatisfy({ snapshot in
                  snapshot.valid && archive.definitions.contains(where: {
                      $0.id == snapshot.id && $0.name.utf8.elementsEqual(snapshot.definition.name.utf8)
                      && $0.revisionID != snapshot.definition.revisionID
                  })
              }),
              archivedProfiles.count <= Self.maxProfiles,
              Set((values + archivedProfiles).map(\.id)).count == values.count + archivedProfiles.count,
              Set(localRevisionIDs).count == localRevisionIDs.count,
              archive.definitions.count <= 24,
              Set(archive.definitions.map(\.id)).count == archive.definitions.count,
              Set(archive.definitions.map { $0.name.lowercased() }).count == archive.definitions.count,
              archive.definitions.allSatisfy(\.valid), values.count <= Self.maxProfiles,
              Set(values.map(\.id)).count == values.count,
              values.allSatisfy({ value in
                  value.valid && archive.definitions.contains(where: { $0.id == value.definitionID && $0.endpoint == value.endpoint })
                  && values.filter { $0.definitionID == value.definitionID && $0.scope == value.scope && $0.name.caseInsensitiveCompare(value.name) == .orderedSame }.count == 1
              }), recipes.count <= CustomMCPRunbook.maxSaved,
              Set(recipes.map(\.id)).count == recipes.count,
              recipes.allSatisfy({ recipe in
                  recipe.valid && recipes.filter { $0.scope == recipe.scope && $0.name.caseInsensitiveCompare(recipe.name) == .orderedSame }.count == 1
                  && recipe.profileIDs.allSatisfy { id in (values + archivedProfiles).first(where: { $0.id == id }).map { $0.scope == recipe.scope } ?? true }
              }) else { throw CustomMCPProblem.storage }
        return Archive(definitions: archive.definitions, profiles: values, runbooks: recipes, previousRevisions: previous)
    }
    private func readJournal() throws -> [CustomMCPAuditRecord] {
        guard let archive = try journal.load(AuditArchive.self) else { return [] }
        guard archive.version == 1, archive.records.count <= Self.maxAudit,
              Set(archive.records.map(\.id)).count == archive.records.count,
              archive.records.allSatisfy(\.valid),
              archive.records.filter({ !$0.state.terminal }).count <= 1,
              validRunbookAudit(archive.records)
        else { throw CustomMCPProblem.audit }
        return archive.records
    }

    private func validRunbookAudit(_ records: [CustomMCPAuditRecord]) -> Bool {
        let linked = records.compactMap { record -> (CustomMCPAuditRecord, CustomMCPRunbookLink)? in
            record.runbookLink.map { (record, $0) }
        }
        for group in Dictionary(grouping: linked, by: { $0.1.runID }).values {
            guard let first = group.first, Set(group.map { $0.1.step }).count == group.count,
                  group.allSatisfy({ $0.1.runbookID == first.1.runbookID && $0.1.total == first.1.total && $0.0.scope == first.0.scope })
            else { return false }
            let ordered = group.sorted { $0.1.step < $1.1.step }
            // The bounded journal may have evicted the earliest steps, but
            // an observed later step cannot follow an observed failed step.
            guard ordered.dropLast().allSatisfy({ $0.0.state == .completed }) else { return false }
        }
        return true
    }

    private func diskUnchanged() throws {
        guard file.directory != nil else { return }
        let archive = try readArchive()
        let expected = Archive(definitions: definitions, profiles: profiles, runbooks: runbooks, previousRevisions: previousRevisions)
        guard try CustomMCPRevisionSnapshot.exactBytes(archive) == CustomMCPRevisionSnapshot.exactBytes(expected) else { throw CustomMCPProblem.storage }
    }

    private func save(_ next: [CustomMCPDefinition], profiles nextProfiles: [CustomMCPProfile],
                      runbooks nextRunbooks: [CustomMCPRunbook]? = nil,
                      previousRevisions nextRevisions: [CustomMCPRevisionSnapshot]? = nil) throws {
        guard !storageIssue else { throw CustomMCPProblem.storage }
        let savedRunbooks = nextRunbooks ?? runbooks, savedRevisions = nextRevisions ?? previousRevisions
        let archive = Archive(definitions: next, profiles: nextProfiles, runbooks: savedRunbooks, previousRevisions: savedRevisions)
        // Capacity is a normal reversible constraint, not evidence that the
        // existing archive is damaged. Refuse before trying the disk writer.
        guard (try JSONEncoder().encode(archive)).count <= file.limit else { throw CustomMCPProblem.oversized }
        do {
            // A running call holds the same writer. Revocations from this
            // registry may update it safely; another process cannot race it.
            let writer = operationWriter == nil ? try file.acquireWriter() : nil
            defer { WorkspaceArchiveStamp.releaseWriter(writer) }
            try diskUnchanged()
            try file.save(archive)
            definitions = next
            profiles = nextProfiles
            runbooks = savedRunbooks
            previousRevisions = savedRevisions
        } catch { storageIssue = true; throw CustomMCPProblem.storage }
    }

    func add(name: String, endpoint: String, mode: CustomMCPProtocolMode = .legacyHandshake) throws {
        let definition = try CustomMCPDefinition(name: name, endpoint: endpoint, mode: mode)
        guard !busy, definitions.count < 24, !definitions.contains(where: { $0.name.caseInsensitiveCompare(definition.name) == .orderedSame })
        else { throw CustomMCPProblem.invalidDefinition }
        try save(definitions + [definition], profiles: profiles)
    }
    func remove(_ id: UUID) throws {
        guard !busy else { throw CustomMCPProblem.stale }
        let removed = Set(profiles.filter { $0.definitionID == id }.map(\.id))
        if let run = runbookRun, !run.phase.terminal, run.profiles.contains(where: { removed.contains($0.id) }) { stopRunbook(run.id) }
        try save(definitions.filter { $0.id != id }, profiles: profiles.filter { !removed.contains($0.id) },
                 previousRevisions: previousRevisions.filter { $0.id != id })
        if revisionPreview?.current.definition.id == id, let pending = revisionPreview?.id { discardRevision(pending) }
        enabledProfiles.subtract(removed)
        invalidateResourceState(definitionID: id)
        invalidatePromptState(definitionID: id)
        discoveries[id] = nil
        if preview?.definition.id == id { preview = nil }
        if let pending = resultDraftPreview, receipts.first(where: { $0.id == pending.callID })?.definitionID == id { resultDraftPreview = nil }
    }

    func reset() throws {
        guard !busy else { throw CustomMCPProblem.stale }
        let writer = try file.acquireWriter()
        defer { WorkspaceArchiveStamp.releaseWriter(writer) }
        enabledProfiles = []; discoveries = [:]; preview = nil; importPreview = nil; resultDraftPreview = nil; receipts = []; runbookRun = nil
        revisionPreview = nil; revisionClaim = nil
        invalidateResourceState()
        invalidatePromptState()
        do {
            try file.remove(); definitions = []; profiles = []; runbooks = []; previousRevisions = []; storageIssue = false
            try journal.remove(); try syncAuditDirectory(); auditRecords = []; auditIssue = false
        } catch { storageIssue = true; auditIssue = true; throw CustomMCPProblem.storage }
    }

    func discover(_ id: UUID, authorized: @escaping @MainActor () -> Bool = { true }) async throws {
        guard authorized() else { throw CustomMCPProblem.policy }
        guard !busy, !runbookActive, !storageIssue, let definition = definitions.first(where: { $0.id == id }) else { throw CustomMCPProblem.stale }
        invalidateResourceState(definitionID: id)
        invalidatePromptState(definitionID: id)
        discoveries[id] = nil
        enabledProfiles.subtract(profiles.filter { $0.definitionID == id }.map(\.id))
        if preview?.definition.id == id { preview = nil }
        if let pending = resultDraftPreview, receipts.first(where: { $0.id == pending.callID })?.definitionID == id { resultDraftPreview = nil }
        discovering = id
        let task = Task { [http, operationTimeout] in
            guard authorized() else { throw CustomMCPProblem.policy }
            return try await CustomMCPTransport.discover(definition, http: http, timeout: operationTimeout)
        }
        discoveryTask = task
        defer { discovering = nil; discoveryTask = nil }
        let discovery = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        try Task.checkCancellation()
        guard authorized(), definitions.contains(definition) else { throw CustomMCPProblem.stale }
        discoveries[id] = discovery
    }

    /// Saving is never a permission. Optional arguments are user-entered
    /// templates, stored in the local private archive only.
    @discardableResult
    func saveProfile(name: String, definition id: UUID, tool nameOfTool: String, scope: CustomMCPScope,
                     arguments: String? = nil) throws -> CustomMCPProfile {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !busy, !storageIssue, CustomMCPProfile.validLabel(title), profiles.count < Self.maxProfiles,
              let definition = definitions.first(where: { $0.id == id }),
              let discovery = discoveries[id], let tool = discovery.tools.first(where: { $0.name == nameOfTool }),
              tool.hints.directCallSupported,
              !profiles.contains(where: { $0.definitionID == id && $0.scope == scope && $0.name.caseInsensitiveCompare(title) == .orderedSame })
        else { throw CustomMCPProblem.invalidProfile }
        let saved = try arguments.map { try CustomMCPSchema.checked($0, for: tool) }
        let profile = CustomMCPProfile(id: UUID(), name: title, definitionID: id, endpoint: definition.endpoint,
                                       tool: tool.name, descriptorDigest: CustomMCPProfile.digest(tool.descriptor), scope: scope,
                                       savedArguments: saved, serverFingerprint: discovery.server.fingerprint)
        try save(definitions, profiles: profiles + [profile])
        return profile
    }

    /// Export carries only public template metadata and the exact loopback
    /// endpoint. No local IDs, scope, session grants, args, audit or results.
    func exportManifest(definition id: UUID, scope: CustomMCPScope, include: Set<UUID>? = nil) throws -> CustomMCPManifest {
        guard !busy, !storageIssue, let definition = definitions.first(where: { $0.id == id }) else { throw CustomMCPProblem.stale }
        let eligible = profiles.filter { $0.definitionID == id && $0.scope == scope }
        if let include, !include.isSubset(of: Set(eligible.map(\.id))) { throw CustomMCPProblem.stale }
        let templates = eligible.filter { include?.contains($0.id) ?? true }.map {
            CustomMCPManifest.Template(name: $0.name, tool: $0.tool, descriptorDigest: $0.descriptorDigest)
        }
        return try CustomMCPManifest(name: definition.name, endpoint: definition.endpoint, profiles: templates, mode: definition.mode)
    }

    /// Final new-file publication under the same local definition writer.
    /// The portable manifest bytes and explicit profile selection must still
    /// match the exact preview; never overwrite an existing destination.
    func publishManifestExport(_ expected: CustomMCPManifest, definition id: UUID, scope: CustomMCPScope,
                               selected: Set<UUID>, destination: ReviewedPrivateExportDestination) throws {
        guard !busy, !storageIssue else { throw CustomMCPProblem.stale }
        let writer = try file.acquireWriter()
        defer { WorkspaceArchiveStamp.releaseWriter(writer) }
        try diskUnchanged()
        let bytes = try expected.encoded()
        guard try exportManifest(definition: id, scope: scope, include: selected).encoded() == bytes else { throw CustomMCPProblem.stale }
        try destination.requireOutside(file.directory)
        try destination.publish(bytes, beforePublish: {
            try diskUnchanged()
            guard try exportManifest(definition: id, scope: scope, include: selected).encoded() == bytes else { throw CustomMCPProblem.stale }
            try destination.requireOutside(file.directory)
        })
    }

    func prepareImport(_ manifest: CustomMCPManifest, scope: CustomMCPScope) throws -> CustomMCPImportPreview {
        guard !busy, !storageIssue, definitions.count < 24,
              profiles.count + manifest.profiles.count <= Self.maxProfiles,
              !definitions.contains(where: { $0.name.caseInsensitiveCompare(manifest.name) == .orderedSame })
        else { throw CustomMCPManifest.Issue.conflict }
        _ = try manifest.encoded()
        let candidate = CustomMCPImportPreview(manifest: manifest, scope: scope)
        importPreview = candidate
        return candidate
    }

    func discardImport(_ id: UUID) { if importPreview?.id == id { importPreview = nil } }

    @discardableResult
    func confirmImport(_ id: UUID, authorized: (CustomMCPScope) -> Bool = { $0 == .workspace }) throws -> UUID {
        guard !busy, !storageIssue, let candidate = importPreview, candidate.id == id,
              candidate.expires > Date(), authorized(candidate.scope) else { throw CustomMCPProblem.stale }
        importPreview = nil
        let manifest = candidate.manifest
        guard definitions.count < 24, profiles.count + manifest.profiles.count <= Self.maxProfiles,
              !definitions.contains(where: { $0.name.caseInsensitiveCompare(manifest.name) == .orderedSame })
        else { throw CustomMCPManifest.Issue.conflict }
        let definition = try CustomMCPDefinition(name: manifest.name, endpoint: manifest.endpoint, mode: manifest.mode,
                                                revisionID: UUID(), manifestDigest: manifest.canonicalFingerprint())
        let imported = manifest.profiles.map { template in
            CustomMCPProfile(id: UUID(), name: template.name, definitionID: definition.id,
                             endpoint: definition.endpoint, tool: template.tool, descriptorDigest: template.descriptorDigest,
                             scope: candidate.scope, savedArguments: nil)
        }
        // One atomic local save. No discovery, enablement or calls run here.
        try save(definitions + [definition], profiles: profiles + imported)
        return definition.id
    }

    // MARK: - Explicit local manifest revision lifecycle

    private func currentRevision(_ id: UUID) -> CustomMCPRevisionSnapshot? {
        guard let definition = definitions.first(where: { $0.id == id }) else { return nil }
        return .init(definition: definition, profiles: profiles.filter { $0.definitionID == id })
    }

    func previousRevisionSummary(_ id: UUID, scope: CustomMCPScope) -> CustomMCPRevisionSummary? {
        guard scope == .workspace else { return nil }
        return previousRevisions.first(where: { $0.id == id })?.summary
    }

    func prepareRevisionUpdate(_ manifest: CustomMCPManifest, replacing id: UUID, scope: CustomMCPScope) throws -> CustomMCPRevisionPreview {
        guard scope == .workspace else { throw CustomMCPRevisionIssue.workspaceRequired }
        guard !busy, !runbookActive, !storageIssue, let current = currentRevision(id) else { throw CustomMCPRevisionIssue.stale }
        guard manifest.name.utf8.elementsEqual(current.definition.name.utf8) else { throw CustomMCPRevisionIssue.wrongPlugin }
        let fingerprint = try manifest.canonicalFingerprint()
        guard current.definition.manifestDigest != fingerprint else { throw CustomMCPRevisionIssue.sameManifest }
        let definition = try CustomMCPDefinition(id: id, name: manifest.name, endpoint: manifest.endpoint, mode: manifest.mode,
                                                revisionID: UUID(), manifestDigest: fingerprint)
        let incoming = manifest.profiles.map { template in
            CustomMCPProfile(id: UUID(), name: template.name, definitionID: id, endpoint: definition.endpoint,
                             tool: template.tool, descriptorDigest: template.descriptorDigest, scope: .workspace, savedArguments: nil)
        }
        return try prepareRevision(kind: .update, current: current, replacement: .init(definition: definition, profiles: incoming),
                                   manifest: String(decoding: manifest.encoded(), as: UTF8.self), fingerprint: fingerprint)
    }

    func prepareRevisionRollback(_ id: UUID, scope: CustomMCPScope) throws -> CustomMCPRevisionPreview {
        guard scope == .workspace else { throw CustomMCPRevisionIssue.workspaceRequired }
        guard !busy, !runbookActive, !storageIssue, let current = currentRevision(id) else { throw CustomMCPRevisionIssue.stale }
        guard let previous = previousRevisions.first(where: { $0.id == id }) else { throw CustomMCPRevisionIssue.noPrevious }
        return try prepareRevision(kind: .rollback, current: current, replacement: previous, manifest: nil, fingerprint: previous.definition.manifestDigest)
    }

    func prepareRevisionForget(_ id: UUID, scope: CustomMCPScope) throws -> CustomMCPRevisionPreview {
        guard scope == .workspace else { throw CustomMCPRevisionIssue.workspaceRequired }
        guard !busy, !runbookActive, !storageIssue, let current = currentRevision(id) else { throw CustomMCPRevisionIssue.stale }
        guard previousRevisions.contains(where: { $0.id == id }) else { throw CustomMCPRevisionIssue.noPrevious }
        return try prepareRevision(kind: .forget, current: current, replacement: nil, manifest: nil, fingerprint: nil)
    }

    private func prepareRevision(kind: CustomMCPRevisionPreview.Kind, current: CustomMCPRevisionSnapshot,
                                 replacement: CustomMCPRevisionSnapshot?, manifest: String?, fingerprint: String?) throws -> CustomMCPRevisionPreview {
        let previous = previousRevisions.first(where: { $0.id == current.id })
        let preview = CustomMCPRevisionPreview(kind: kind, current: current.summary, replacement: replacement?.summary,
                                              previous: previous?.summary, incomingManifest: manifest, manifestFingerprint: fingerprint)
        let claim = CustomMCPRevisionClaim(preview: preview, current: current, replacement: replacement, previous: previous)
        _ = try proposedRevisionArchive(claim)
        revisionClaim = claim; revisionPreview = preview
        return preview
    }

    private func proposedRevisionArchive(_ claim: CustomMCPRevisionClaim) throws -> Archive {
        let id = claim.current.id
        var nextDefinitions = definitions, nextProfiles = profiles
        var nextRevisions = previousRevisions.filter { $0.id != id }
        if let replacement = claim.replacement {
            guard replacement.id == id, replacement.valid else { throw CustomMCPRevisionIssue.stale }
            nextDefinitions = definitions.map { $0.id == id ? replacement.definition : $0 }
            nextProfiles = profiles.filter { $0.definitionID != id } + replacement.profiles
            nextRevisions.append(claim.current)
        } else if claim.preview.kind != .forget { throw CustomMCPRevisionIssue.stale }
        let archived = nextRevisions.flatMap(\.profiles)
        let next = Archive(definitions: nextDefinitions, profiles: nextProfiles, runbooks: runbooks, previousRevisions: nextRevisions)
        guard nextProfiles.count <= Self.maxProfiles, archived.count <= Self.maxProfiles, nextRevisions.count <= 24,
              Set((nextProfiles + archived).map(\.id)).count == nextProfiles.count + archived.count,
              (try JSONEncoder().encode(next)).count <= file.limit else { throw CustomMCPRevisionIssue.capacity }
        return next
    }

    func discardRevision(_ id: UUID) {
        if revisionPreview?.id == id { revisionPreview = nil; revisionClaim = nil }
    }

    /// No networking, rediscovery, runbook start or grants occur here. The
    /// active definition and rollback slot change atomically under the same
    /// durable workspace writer; stale claims are consumed, never replayed.
    @discardableResult
    func confirmRevision(_ id: UUID, authorized: (CustomMCPScope) -> Bool = { $0 == .workspace }) throws -> UUID {
        guard let claim = revisionClaim, claim.preview.id == id, revisionPreview?.id == id else { throw CustomMCPRevisionIssue.stale }
        defer { discardRevision(id) }
        guard !busy, !runbookActive, !storageIssue, claim.preview.expires > Date(), authorized(.workspace),
              let current = currentRevision(claim.current.id), current.exactlyMatches(claim.current)
        else { throw CustomMCPRevisionIssue.stale }
        let previous = previousRevisions.first(where: { $0.id == current.id })
        switch (previous, claim.previous) {
        case (nil, nil): break
        case (let a?, let b?) where a.exactlyMatches(b): break
        default: throw CustomMCPRevisionIssue.stale
        }
        let next = try proposedRevisionArchive(claim)
        try save(next.definitions, profiles: next.profiles ?? [], previousRevisions: next.previousRevisions ?? [])
        if claim.preview.kind != .forget {
            let oldIDs = Set(claim.current.profiles.map(\.id))
            let incomingIDs = Set(claim.replacement?.profiles.map(\.id) ?? [])
            enabledProfiles.subtract(oldIDs.union(incomingIDs))
            invalidateResourceState(definitionID: current.id)
            invalidatePromptState(definitionID: current.id)
            discoveries[current.id] = nil
            if preview?.definition.id == current.id { preview = nil }
            if let pending = resultDraftPreview, receipts.first(where: { $0.id == pending.callID })?.definitionID == current.id {
                resultDraftPreview = nil
            }
        }
        return current.id
    }

    /// Explicitly forget the cached advertised list and session enablements.
    /// Saved definitions/templates are unchanged and no network call occurs.
    func forgetDiscovery(_ id: UUID) throws {
        guard !busy else { throw CustomMCPProblem.stale }
        invalidateResourceState(definitionID: id)
        invalidatePromptState(definitionID: id)
        discoveries[id] = nil
        for profile in profiles where profile.definitionID == id { disableProfile(profile.id) }
        if preview?.definition.id == id { preview = nil }
        if let pending = resultDraftPreview, receipts.first(where: { $0.id == pending.callID })?.definitionID == id { resultDraftPreview = nil }
    }

    func revokeProfiles(in scope: CustomMCPScope) {
        for profile in profiles where profile.scope == scope { disableProfile(profile.id) }
        invalidateResourceState(scope: scope)
        invalidatePromptState(scope: scope)
    }

    func profileMatches(_ profile: CustomMCPProfile, scope: CustomMCPScope) -> Bool {
        guard let definition = definitions.first(where: { $0.id == profile.definitionID }),
              let discovery = discoveries[definition.id], let tool = discovery.tools.first(where: { $0.name == profile.tool }),
              tool.hints.directCallSupported else { return false }
        return profile.matches(definition, tool: tool, server: discovery.server, scope: scope)
    }

    func enableProfile(_ id: UUID, scope: CustomMCPScope) throws {
        guard invocationsAllowed else { throw CustomMCPProblem.persistenceRequired }
        guard !busy, !storageIssue, !auditIssue, let profile = profiles.first(where: { $0.id == id }),
              profileMatches(profile, scope: scope) else { throw CustomMCPProblem.stale }
        enabledProfiles.insert(id)
    }
    func disableProfile(_ id: UUID) {
        enabledProfiles.remove(id)
        if let run = runbookRun, !run.phase.terminal, run.profiles.contains(where: { $0.id == id }) { stopRunbook(run.id) }
        if preview?.profileID == id { preview = nil }
        if let pending = resultDraftPreview, receipts.first(where: { $0.id == pending.callID })?.profileID == id { resultDraftPreview = nil }
        if activePreview?.profileID == id, let activeID { cancel(activeID) }
    }
    func removeProfile(_ id: UUID, scope: CustomMCPScope) throws {
        guard profiles.contains(where: { $0.id == id && $0.scope == scope }) else { throw CustomMCPProblem.stale }
        disableProfile(id)
        try save(definitions, profiles: profiles.filter { $0.id != id })
    }

    // MARK: - Owned, scoped resource metadata and read grants

    func resources(owner: UUID, definitionID: UUID, scope: CustomMCPScope, origin: CustomMCPResultOrigin?) -> CustomMCPResourceCatalog? {
        guard !storageIssue, let catalog = resourceCatalog, catalog.owner == owner, catalog.definition.id == definitionID,
              catalog.scope == scope, catalog.origin == origin, definitions.contains(catalog.definition) else { return nil }
        return catalog
    }

    func resourceDiscoveryActive(owner: UUID) -> Bool { resourceDiscoveryOwner == owner }

    func discoverResources(_ id: UUID, owner: UUID, scope: CustomMCPScope, origin: CustomMCPResultOrigin?,
                           templatesOnly: Bool = false, authorized: @escaping @MainActor () -> Bool = { true }) async throws {
        guard authorized() else { throw CustomMCPProblem.policy }
        guard !busy, !runbookActive, !storageIssue, let definition = definitions.first(where: { $0.id == id }) else { throw CustomMCPProblem.stale }
        invalidateResourceState()
        resourceDiscoveryOwner = owner; resourceDiscoveryDefinition = id; resourceDiscoveryScope = scope
        let task = Task { [http, operationTimeout] in
            guard authorized() else { throw CustomMCPProblem.policy }
            return try await CustomMCPTransport.discoverResources(definition, owner: owner, scope: scope, origin: origin,
                                                                  http: http, templatesOnly: templatesOnly, timeout: operationTimeout)
        }
        resourceDiscoveryTask = task
        defer { resourceDiscoveryOwner = nil; resourceDiscoveryDefinition = nil; resourceDiscoveryScope = nil; resourceDiscoveryTask = nil }
        let catalog = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        try Task.checkCancellation()
        guard authorized(), definitions.contains(definition), resourceDiscoveryOwner == owner else { throw CustomMCPProblem.stale }
        resourceCatalog = catalog
    }

    /// Closing an owning view, revocation, revision or rediscovery abandons
    /// metadata and exact session grants; cancels an active owned read.
    func forgetResources(owner: UUID) { invalidateResourceState(owner: owner) }

    private func invalidateResourceState(owner: UUID? = nil, definitionID: UUID? = nil, scope: CustomMCPScope? = nil) {
        if let discoveringOwner = resourceDiscoveryOwner,
           owner.map({ $0 == discoveringOwner }) ?? true,
           definitionID.map({ $0 == resourceDiscoveryDefinition }) ?? true,
           scope.map({ $0 == resourceDiscoveryScope }) ?? true {
            resourceDiscoveryTask?.cancel()
        }
        guard let catalog = resourceCatalog,
              owner.map({ $0 == catalog.owner }) ?? true,
              definitionID.map({ $0 == catalog.definition.id }) ?? true,
              scope.map({ $0 == catalog.scope }) ?? true else { return }
        resourceCatalog = nil
        resourceGrants.removeAll { $0.catalogID == catalog.id }
        if preview?.resource != nil, preview?.discovery == catalog.id { preview = nil }
        if activePreview?.resource != nil, activePreview?.discovery == catalog.id, let activeID { cancel(activeID) }
        if let pending = resultDraftPreview,
           receipts.first(where: { $0.id == pending.callID })?.resourceOwner == catalog.owner {
            resultDraftPreview = nil
        }
    }

    func resourceGrantCount(in scope: CustomMCPScope) -> Int { resourceGrants.filter { $0.scope == scope }.count }

    func grantForResource(_ resource: CustomMCPResourceDescriptor, catalog: CustomMCPResourceCatalog) -> UUID? {
        guard resourceCatalog?.id == catalog.id, !catalog.isTemplateCatalog, catalog.resources.contains(resource) else { return nil }
        return resourceGrants.first(where: { $0.catalogID == catalog.id && $0.scope == catalog.scope && $0.fingerprint == resource.fingerprint })?.id
    }

    @discardableResult
    func enableResource(_ resourceID: String, owner: UUID, definitionID: UUID, scope: CustomMCPScope,
                        origin: CustomMCPResultOrigin?) throws -> UUID {
        guard invocationsAllowed else { throw CustomMCPProblem.persistenceRequired }
        guard scope != .workspace, !busy, !runbookActive, !auditIssue,
              let catalog = resources(owner: owner, definitionID: definitionID, scope: scope, origin: origin),
              !catalog.isTemplateCatalog, let resource = catalog.resources.first(where: { $0.id == resourceID }) else { throw CustomMCPResourceIssue.catalog }
        if let existing = grantForResource(resource, catalog: catalog) { return existing }
        let grant = CustomMCPResourceGrant(catalogID: catalog.id, fingerprint: resource.fingerprint, scope: scope)
        resourceGrants.append(grant)
        return grant.id
    }

    func disableResourceGrant(_ id: UUID, owner: UUID, scope: CustomMCPScope) {
        guard resourceCatalog?.owner == owner, resourceGrants.contains(where: { $0.id == id && $0.scope == scope }) else { return }
        resourceGrants.removeAll { $0.id == id }
        if preview?.resourceGrantID == id { preview = nil }
        if activePreview?.resourceGrantID == id, let activeID { cancel(activeID) }
        if let pending = resultDraftPreview, receipts.first(where: { $0.id == pending.callID })?.resourceGrantID == id {
            resultDraftPreview = nil
        }
    }

    private func permittedResource(_ grant: UUID?, resource: CustomMCPResourceDescriptor, catalog: CustomMCPResourceCatalog) -> Bool {
        if catalog.scope == .workspace { return grant == nil }
        guard let grant else { return false }
        return grantForResource(resource, catalog: catalog) == grant
    }

    func reviewResource(_ resourceID: String, owner: UUID, definitionID: UUID, scope: CustomMCPScope,
                        origin: CustomMCPResultOrigin?) throws -> CustomMCPPreview {
        guard invocationsAllowed else { throw CustomMCPProblem.persistenceRequired }
        guard !busy, !runbookActive, !storageIssue, !auditIssue,
              let catalog = resources(owner: owner, definitionID: definitionID, scope: scope, origin: origin),
              !catalog.isTemplateCatalog, let resource = catalog.resources.first(where: { $0.id == resourceID }) else { throw CustomMCPResourceIssue.catalog }
        let grant = scope == .workspace ? nil : grantForResource(resource, catalog: catalog)
        guard permittedResource(grant, resource: resource, catalog: catalog) else { throw CustomMCPResourceIssue.grant }
        let arguments = try CustomMCPTransport.arguments(CustomMCPSchema.fragment(["uri": resource.uri]))
        let reviewed = CustomMCPPreview(definition: catalog.definition, discovery: catalog.id, server: catalog.server,
            tool: resource.auditTool, arguments: arguments, scope: scope, origin: origin,
            resource: resource, resourceGrantID: grant, resourceOwner: owner)
        preview = reviewed
        return reviewed
    }

    func grantForResourceTemplate(_ template: CustomMCPResourceTemplateDescriptor, catalog: CustomMCPResourceCatalog) -> UUID? {
        guard resourceCatalog?.id == catalog.id, catalog.isTemplateCatalog, catalog.templates.contains(template) else { return nil }
        return resourceGrants.first(where: { $0.catalogID == catalog.id && $0.scope == catalog.scope && $0.fingerprint == template.fingerprint })?.id
    }

    @discardableResult
    func enableResourceTemplate(_ templateID: String, owner: UUID, definitionID: UUID, scope: CustomMCPScope,
                                origin: CustomMCPResultOrigin?) throws -> UUID {
        guard invocationsAllowed else { throw CustomMCPProblem.persistenceRequired }
        guard scope != .workspace, !busy, !runbookActive, !auditIssue,
              let catalog = resources(owner: owner, definitionID: definitionID, scope: scope, origin: origin),
              catalog.isTemplateCatalog, let template = catalog.templates.first(where: { $0.id == templateID }) else { throw CustomMCPResourceIssue.catalog }
        if let existing = grantForResourceTemplate(template, catalog: catalog) { return existing }
        let grant = CustomMCPResourceGrant(catalogID: catalog.id, fingerprint: template.fingerprint, scope: scope)
        resourceGrants.append(grant)
        return grant.id
    }

    private func permittedResourceTemplate(_ grant: UUID?, template: CustomMCPResourceTemplateDescriptor, catalog: CustomMCPResourceCatalog) -> Bool {
        if catalog.scope == .workspace { return grant == nil }
        guard let grant else { return false }
        return grantForResourceTemplate(template, catalog: catalog) == grant
    }

    func reviewResourceTemplate(_ templateID: String, values: [String: String], owner: UUID, definitionID: UUID,
                                scope: CustomMCPScope, origin: CustomMCPResultOrigin?) throws -> CustomMCPPreview {
        guard invocationsAllowed else { throw CustomMCPProblem.persistenceRequired }
        guard !busy, !runbookActive, !storageIssue, !auditIssue,
              let catalog = resources(owner: owner, definitionID: definitionID, scope: scope, origin: origin),
              catalog.isTemplateCatalog, let template = catalog.templates.first(where: { $0.id == templateID }) else { throw CustomMCPResourceIssue.catalog }
        let grant = scope == .workspace ? nil : grantForResourceTemplate(template, catalog: catalog)
        guard permittedResourceTemplate(grant, template: template, catalog: catalog) else { throw CustomMCPResourceIssue.grant }
        let resource = try template.expanded(values)
        let arguments = try CustomMCPTransport.arguments(CustomMCPSchema.fragment(["uri": resource.uri]))
        let reviewed = CustomMCPPreview(definition: catalog.definition, discovery: catalog.id, server: catalog.server,
            tool: resource.auditTool, arguments: arguments, scope: scope, origin: origin,
            resource: resource, resourceTemplate: template, resourceTemplateValues: values,
            resourceGrantID: grant, resourceOwner: owner)
        preview = reviewed
        return reviewed
    }

    // MARK: - Owned, scoped prompt metadata and get grants

    func prompts(owner: UUID, definitionID: UUID, scope: CustomMCPScope, origin: CustomMCPResultOrigin?) -> CustomMCPPromptCatalog? {
        guard !storageIssue, let catalog = promptCatalog, catalog.owner == owner, catalog.definition.id == definitionID,
              catalog.scope == scope, catalog.origin == origin, definitions.contains(catalog.definition) else { return nil }
        return catalog
    }

    func promptDiscoveryActive(owner: UUID) -> Bool { promptDiscoveryOwner == owner }

    func discoverPrompts(_ id: UUID, owner: UUID, scope: CustomMCPScope, origin: CustomMCPResultOrigin?,
                         authorized: @escaping @MainActor () -> Bool = { true }) async throws {
        guard authorized() else { throw CustomMCPProblem.policy }
        guard !busy, !runbookActive, !storageIssue, let definition = definitions.first(where: { $0.id == id }) else { throw CustomMCPProblem.stale }
        invalidatePromptState()
        promptDiscoveryOwner = owner; promptDiscoveryDefinition = id; promptDiscoveryScope = scope
        let task = Task { [http, operationTimeout] in
            guard authorized() else { throw CustomMCPProblem.policy }
            return try await CustomMCPTransport.discoverPrompts(definition, owner: owner, scope: scope, origin: origin,
                                                                http: http, timeout: operationTimeout)
        }
        promptDiscoveryTask = task
        defer { promptDiscoveryOwner = nil; promptDiscoveryDefinition = nil; promptDiscoveryScope = nil; promptDiscoveryTask = nil }
        let catalog = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        try Task.checkCancellation()
        guard authorized(), definitions.contains(definition), promptDiscoveryOwner == owner else { throw CustomMCPProblem.stale }
        promptCatalog = catalog
    }

    func forgetPrompts(owner: UUID) { invalidatePromptState(owner: owner) }

    private func invalidatePromptState(owner: UUID? = nil, definitionID: UUID? = nil, scope: CustomMCPScope? = nil) {
        if let discoveringOwner = promptDiscoveryOwner,
           owner.map({ $0 == discoveringOwner }) ?? true,
           definitionID.map({ $0 == promptDiscoveryDefinition }) ?? true,
           scope.map({ $0 == promptDiscoveryScope }) ?? true {
            promptDiscoveryTask?.cancel()
        }
        guard let catalog = promptCatalog,
              owner.map({ $0 == catalog.owner }) ?? true,
              definitionID.map({ $0 == catalog.definition.id }) ?? true,
              scope.map({ $0 == catalog.scope }) ?? true else { return }
        promptCatalog = nil
        promptGrants.removeAll { $0.catalogID == catalog.id }
        if preview?.prompt != nil, preview?.discovery == catalog.id { preview = nil }
        if activePreview?.prompt != nil, activePreview?.discovery == catalog.id, let activeID { cancel(activeID) }
        if let pending = resultDraftPreview, receipts.first(where: { $0.id == pending.callID })?.promptOwner == catalog.owner {
            resultDraftPreview = nil
        }
    }

    func promptGrantCount(in scope: CustomMCPScope) -> Int { promptGrants.filter { $0.scope == scope }.count }

    func grantForPrompt(_ prompt: CustomMCPPromptDescriptor, catalog: CustomMCPPromptCatalog) -> UUID? {
        guard promptCatalog?.id == catalog.id, catalog.prompts.contains(prompt) else { return nil }
        return promptGrants.first(where: { $0.catalogID == catalog.id && $0.scope == catalog.scope && $0.fingerprint == prompt.fingerprint })?.id
    }

    @discardableResult
    func enablePrompt(_ promptID: String, owner: UUID, definitionID: UUID, scope: CustomMCPScope,
                      origin: CustomMCPResultOrigin?) throws -> UUID {
        guard invocationsAllowed else { throw CustomMCPProblem.persistenceRequired }
        guard scope != .workspace, !busy, !runbookActive, !auditIssue,
              let catalog = prompts(owner: owner, definitionID: definitionID, scope: scope, origin: origin),
              let prompt = catalog.prompts.first(where: { $0.id == promptID }) else { throw CustomMCPPromptIssue.catalog }
        if let existing = grantForPrompt(prompt, catalog: catalog) { return existing }
        let grant = CustomMCPPromptGrant(catalogID: catalog.id, fingerprint: prompt.fingerprint, scope: scope)
        promptGrants.append(grant)
        return grant.id
    }

    func disablePromptGrant(_ id: UUID, owner: UUID, scope: CustomMCPScope) {
        guard promptCatalog?.owner == owner, promptGrants.contains(where: { $0.id == id && $0.scope == scope }) else { return }
        promptGrants.removeAll { $0.id == id }
        if preview?.promptGrantID == id { preview = nil }
        if activePreview?.promptGrantID == id, let activeID { cancel(activeID) }
        if let pending = resultDraftPreview, receipts.first(where: { $0.id == pending.callID })?.promptGrantID == id {
            resultDraftPreview = nil
        }
    }

    private func permittedPrompt(_ grant: UUID?, prompt: CustomMCPPromptDescriptor, catalog: CustomMCPPromptCatalog) -> Bool {
        if catalog.scope == .workspace { return grant == nil }
        guard let grant else { return false }
        return grantForPrompt(prompt, catalog: catalog) == grant
    }

    func reviewPrompt(_ promptID: String, values: [String: String], owner: UUID, definitionID: UUID,
                      scope: CustomMCPScope, origin: CustomMCPResultOrigin?) throws -> CustomMCPPreview {
        guard invocationsAllowed else { throw CustomMCPProblem.persistenceRequired }
        guard !busy, !runbookActive, !storageIssue, !auditIssue,
              let catalog = prompts(owner: owner, definitionID: definitionID, scope: scope, origin: origin),
              let prompt = catalog.prompts.first(where: { $0.id == promptID }) else { throw CustomMCPPromptIssue.catalog }
        let grant = scope == .workspace ? nil : grantForPrompt(prompt, catalog: catalog)
        guard permittedPrompt(grant, prompt: prompt, catalog: catalog) else { throw CustomMCPPromptIssue.grant }
        let arguments = try prompt.checkedArguments(values)
        let reviewed = CustomMCPPreview(definition: catalog.definition, discovery: catalog.id, server: catalog.server,
            tool: prompt.auditTool, arguments: arguments, scope: scope, origin: origin,
            prompt: prompt, promptGrantID: grant, promptOwner: owner)
        preview = reviewed
        return reviewed
    }

    private func permittedProfile(_ id: UUID?, definition: CustomMCPDefinition, tool: CustomMCPTool, scope: CustomMCPScope) -> Bool {
        guard let id else { return scope == .workspace }
        guard let discovery = discoveries[definition.id] else { return false }
        return enabledProfiles.contains(id) && profiles.contains { $0.id == id && $0.matches(definition, tool: tool, server: discovery.server, scope: scope) }
    }

    func review(definition id: UUID, tool name: String, arguments text: String,
                scope: CustomMCPScope = .workspace, profileID: UUID? = nil, origin: CustomMCPResultOrigin? = nil) throws -> CustomMCPPreview {
        guard !runbookActive else { throw CustomMCPProblem.stale }
        let reviewed = try makeReview(definition: id, tool: name, arguments: text, scope: scope, profileID: profileID, origin: origin)
        preview = reviewed
        return reviewed
    }

    private func makeReview(definition id: UUID, tool name: String, arguments text: String, scope: CustomMCPScope,
                            profileID: UUID?, origin: CustomMCPResultOrigin?, link: CustomMCPRunbookLink? = nil) throws -> CustomMCPPreview {
        guard invocationsAllowed else { throw CustomMCPProblem.persistenceRequired }
        guard !busy, !storageIssue, !auditIssue, let definition = definitions.first(where: { $0.id == id }),
              let discovery = discoveries[id], let tool = discovery.tools.first(where: { $0.name == name })
        else { throw auditIssue ? CustomMCPProblem.audit : CustomMCPProblem.stale }
        guard tool.hints.directCallSupported else { throw CustomMCPProblem.unsupportedTask }
        guard permittedProfile(profileID, definition: definition, tool: tool, scope: scope) else { throw CustomMCPProblem.policy }
        let arguments = try CustomMCPSchema.checked(text, for: tool)
        var mirrored: [CustomMCPMirroredHeader] = []
        if definition.mode == .stateless2026 {
            guard let object = try? JSONSerialization.jsonObject(with: Data(arguments.utf8)) as? CustomMCPTransport.Object else { throw CustomMCPProblem.invalidArguments }
            let templates = try CustomMCPModernHeaders.templates(schema: CustomMCPSchema.schema(tool))
            mirrored = try CustomMCPModernHeaders.mirrored(templates, arguments: object)
        }
        return CustomMCPPreview(definition: definition, discovery: discovery.id, server: discovery.server, tool: tool,
                                arguments: arguments, scope: scope, profileID: profileID,
                                origin: origin, runbookLink: link, mirroredHeaders: mirrored)
    }
    func discard(_ id: UUID) {
        guard preview?.id == id else { return }
        preview = nil
        if var run = runbookRun, run.phase == .reviewing(id) {
            run.phase = .ready
            runbookRun = run
        }
    }
    private func current(_ reviewed: CustomMCPPreview) -> Bool {
        guard invocationsAllowed, !storageIssue, !auditIssue, definitions.contains(reviewed.definition), reviewed.expires > Date() else { return false }
        if let prompt = reviewed.prompt, let owner = reviewed.promptOwner {
            guard !runbookActive, reviewed.profileID == nil, reviewed.runbookLink == nil,
                  reviewed.resource == nil, reviewed.resourceOwner == nil, reviewed.resourceGrantID == nil,
                  reviewed.resourceTemplate == nil, reviewed.resourceTemplateValues == nil,
                  let catalog = prompts(owner: owner, definitionID: reviewed.definition.id, scope: reviewed.scope, origin: reviewed.origin),
                  catalog.id == reviewed.discovery, catalog.server == reviewed.server,
                  catalog.prompts.contains(prompt), reviewed.tool == prompt.auditTool
            else { return false }
            return permittedPrompt(reviewed.promptGrantID, prompt: prompt, catalog: catalog)
        }
        guard reviewed.prompt == nil, reviewed.promptGrantID == nil, reviewed.promptOwner == nil else { return false }
        if let resource = reviewed.resource, let owner = reviewed.resourceOwner {
            guard !runbookActive, reviewed.profileID == nil, reviewed.runbookLink == nil,
                  let catalog = resources(owner: owner, definitionID: reviewed.definition.id, scope: reviewed.scope, origin: reviewed.origin),
                  catalog.id == reviewed.discovery, catalog.server == reviewed.server,
                  reviewed.tool == resource.auditTool
            else { return false }
            if let template = reviewed.resourceTemplate {
                guard catalog.isTemplateCatalog, catalog.templates.contains(template), let values = reviewed.resourceTemplateValues,
                      (try? template.expanded(values)) == resource else { return false }
                return permittedResourceTemplate(reviewed.resourceGrantID, template: template, catalog: catalog)
            }
            guard !catalog.isTemplateCatalog, reviewed.resourceTemplateValues == nil,
                  resource.templateFingerprint == nil, catalog.resources.contains(resource) else { return false }
            return permittedResource(reviewed.resourceGrantID, resource: resource, catalog: catalog)
        }
        return reviewed.resource == nil && reviewed.resourceGrantID == nil && reviewed.resourceOwner == nil
            && reviewed.resourceTemplate == nil && reviewed.resourceTemplateValues == nil
            && discoveries[reviewed.definition.id]?.id == reviewed.discovery
            && discoveries[reviewed.definition.id]?.server == reviewed.server
            && discoveries[reviewed.definition.id]?.tools.contains(reviewed.tool) == true
            && permittedProfile(reviewed.profileID, definition: reviewed.definition, tool: reviewed.tool, scope: reviewed.scope)
            && (reviewed.runbookLink == nil ? !runbookActive : runbookRun.map { runbookCurrent($0) && $0.matches(reviewed) } == true)
    }

    private func auditDiskMatches() throws -> Bool {
        guard journal.directory != nil else { return true }
        return try CustomMCPRevisionSnapshot.exactBytes(readJournal()) == CustomMCPRevisionSnapshot.exactBytes(auditRecords)
    }

    private func syncAuditDirectory() throws {
        guard let directory = journal.directory else { return }
        let fd = Darwin.open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw CustomMCPProblem.audit }
        defer { _ = Darwin.close(fd) }
        guard Darwin.fsync(fd) == 0 else { throw CustomMCPProblem.audit }
    }

    private func writeAuditSnapshot(_ records: [CustomMCPAuditRecord]) throws {
        guard records.count <= Self.maxAudit, Set(records.map(\.id)).count == records.count,
              records.allSatisfy(\.valid), records.filter({ !$0.state.terminal }).count <= 1,
              validRunbookAudit(records) else { throw CustomMCPProblem.audit }
        try beforeAuditSave(records)
        try journal.save(AuditArchive(records: records))
        try beforeAuditSync(records)
        // File publication alone is not a durable dispatch claim. Sync its
        // containing directory before exposing the new receipt state.
        try syncAuditDirectory()
        if journal.directory != nil {
            // A different valid archive is still a failed receipt commit.
            // Verify canonical target rows after publication and sync before
            // exposing a durable approval, dispatch or terminal result.
            guard try CustomMCPRevisionSnapshot.exactBytes(readJournal()) == CustomMCPRevisionSnapshot.exactBytes(records) else { throw CustomMCPProblem.audit }
        }
        auditRecords = records
    }

    /// Only under the same writer lease as an actual call or explicit reload.
    /// Recovery consumes an abandoned approval/dispatch without any MCP I/O.
    private func recoverAuditLocked() throws {
        let latest = try readJournal()
        guard latest.contains(where: { !$0.state.terminal }) else { auditRecords = latest; return }
        let recovered = latest.map { record -> CustomMCPAuditRecord in
            var entry = record
            if entry.state == .approved { entry.finish(.notSent) }
            else if entry.state == .dispatching { entry.finish(.uncertain) }
            return entry
        }
        try writeAuditSnapshot(recovered)
    }

    private func persistAudit(_ records: [CustomMCPAuditRecord]) throws {
        guard !auditIssue else { throw CustomMCPProblem.audit }
        do {
            guard try auditDiskMatches() else { throw CustomMCPProblem.audit }
            try writeAuditSnapshot(records)
        } catch { auditIssue = true; throw CustomMCPProblem.audit }
    }

    /// Non-destructive recovery action for an unavailable receipt store. It
    /// cannot recover another live owner's in-progress call and never retries
    /// or restores earlier grants, discoveries or result text.
    func reloadAudit() throws {
        guard !busy, !runbookActive else { throw CustomMCPProblem.stale }
        do {
            let writer = try file.acquireWriter()
            defer { WorkspaceArchiveStamp.releaseWriter(writer) }
            try diskUnchanged()
            try recoverAuditLocked()
            preview = nil; resultDraftPreview = nil; receipts = []; runbookRun = nil
            enabledProfiles = []; discoveries = [:]
            invalidateResourceState(); invalidatePromptState()
            auditIssue = false
        } catch { auditIssue = true; throw CustomMCPProblem.audit }
    }

    func auditEntries(in scope: CustomMCPScope) -> [CustomMCPAuditRecord] {
        auditRecords.filter { $0.scope == scope }
    }

    func exportReceipts(in scope: CustomMCPScope, selected: Set<UUID>) throws -> CustomMCPReceiptExport {
        guard !busy, !runbookActive, !auditIssue, !selected.isEmpty else { throw CustomMCPProblem.audit }
        let available = auditEntries(in: scope)
        guard selected.isSubset(of: Set(available.map(\.id))) else { throw CustomMCPProblem.stale }
        let records = available.filter { selected.contains($0.id) }
        // Compare durable audit before showing a snapshot that could otherwise
        // omit a call recorded by another process. No file writes here.
        guard try auditDiskMatches() else { throw CustomMCPProblem.audit }
        return try CustomMCPReceiptExport(scope: scope, records: records)
    }

    /// Keep the exact scope and terminal selection under the audit writer
    /// while publishing a separately reviewed new private destination.
    func publishReceiptExport(_ expected: CustomMCPReceiptExport, scope: CustomMCPScope, selected: Set<UUID>,
                              destination: ReviewedPrivateExportDestination) throws {
        guard !busy, !runbookActive, !auditIssue else { throw CustomMCPProblem.audit }
        let writer = try file.acquireWriter()
        defer { WorkspaceArchiveStamp.releaseWriter(writer) }
        let current = try exportReceipts(in: scope, selected: selected)
        let bytes = try expected.encoded()
        guard current == expected, try current.encoded() == bytes else { throw CustomMCPProblem.stale }
        try destination.requireOutside(journal.directory)
        try destination.publish(bytes, beforePublish: {
            let latest = try exportReceipts(in: scope, selected: selected)
            guard latest == expected, try latest.encoded() == bytes else { throw CustomMCPProblem.stale }
            try destination.requireOutside(journal.directory)
        })
    }

    func clearAudit(scope: CustomMCPScope) throws {
        guard !busy, !runbookActive, !auditIssue else { throw CustomMCPProblem.audit }
        let writer = try file.acquireWriter()
        defer { WorkspaceArchiveStamp.releaseWriter(writer) }
        try persistAudit(auditRecords.filter { $0.scope != scope })
    }

    @discardableResult
    func confirm(_ id: UUID, resourceOwner: UUID? = nil, promptOwner: UUID? = nil,
                 authorized: @escaping @MainActor (CustomMCPScope) -> Bool = { $0 == .workspace }) -> Bool {
        guard invocationsAllowed, !busy, let reviewed = preview, reviewed.id == id,
              reviewed.resourceOwner == resourceOwner, reviewed.promptOwner == promptOwner else { return false }
        guard current(reviewed), authorized(reviewed.scope) else {
            if let link = reviewed.runbookLink { stopRunbook(link.runID) }
            return false
        }
        do {
            operationWriter = try file.acquireWriter()
            try diskUnchanged()
            let pending = CustomMCPAuditRecord(reviewed)
            guard !auditRecords.contains(where: { !$0.state.terminal || $0.id == id }) else { throw CustomMCPProblem.audit }
            try persistAudit([pending] + Array(auditRecords.prefix(Self.maxAudit - 1)))
        } catch {
            WorkspaceArchiveStamp.releaseWriter(operationWriter); operationWriter = nil
            auditIssue = true; preview = nil
            if let link = reviewed.runbookLink { stopRunbook(link.runID) }
            return false
        }
        if var run = runbookRun, reviewed.runbookLink?.runID == run.id {
            run.callIDs.append(id); run.phase = .running(id); runbookRun = run
        }
        preview = nil; activeID = id; activePreview = reviewed; dispatched = false
        callTask = Task { [weak self, http, operationTimeout] in
            guard let self else { return }
            defer {
                // The terminal receipt has already been persisted. Release
                // the advisory lease before announcing this call is idle.
                WorkspaceArchiveStamp.releaseWriter(self.operationWriter); self.operationWriter = nil
                self.activeID = nil; self.activePreview = nil; self.callTask = nil; self.dispatched = false
            }
            do {
                guard !Task.isCancelled, authorized(reviewed.scope), self.current(reviewed) else { throw CustomMCPProblem.policy }
                let outcome = try await CustomMCPTransport.call(reviewed, http: http, timeout: operationTimeout) {
                    guard !Task.isCancelled, self.activeID == id, self.current(reviewed), authorized(reviewed.scope),
                          let index = self.auditRecords.firstIndex(where: { $0.id == id && $0.state == .approved }) else { return false }
                    var records = self.auditRecords
                    records[index].begin()
                    do { try self.persistAudit(records) }
                    catch { return false }
                    self.dispatched = true
                    return true
                }
                guard !Task.isCancelled else { throw CancellationError() }
                if let link = reviewed.runbookLink, !authorized(reviewed.scope) {
                    self.stopRunbook(link.runID)
                }
                self.record(outcome, for: id)
            } catch {
                if !self.dispatched, let problem = error as? CustomMCPProblem, case .stale = problem {
                    if reviewed.prompt != nil { self.invalidatePromptState(definitionID: reviewed.definition.id) }
                    else if reviewed.resource != nil { self.invalidateResourceState(definitionID: reviewed.definition.id) }
                    else {
                        self.discoveries[reviewed.definition.id] = nil
                        self.enabledProfiles.subtract(self.profiles.filter { $0.definitionID == reviewed.definition.id }.map(\.id))
                    }
                }
                self.record(self.dispatched ? .uncertain : .notSent(error.localizedDescription), for: id)
            }
        }
        return true
    }
    func cancel(_ id: UUID) {
        if activeID == id { callTask?.cancel() }
    }
    private func record(_ outcome: CustomMCPOutcome, for id: UUID) {
        let source = activePreview?.id == id ? activePreview : nil
        var visible = outcome
        let status: CustomMCPAuditState
        switch outcome {
        case .completed(_, let isError): status = isError ? .toolError : .completed
        case .notSent: status = .notSent
        case .uncertain: status = .uncertain
        }
        var durable = false
        if let index = auditRecords.firstIndex(where: { $0.id == id }),
           (auditRecords[index].state == .approved && status == .notSent && !dispatched)
             || (auditRecords[index].state == .dispatching && status != .notSent && dispatched) {
            var records = auditRecords
            records[index].finish(status)
            do { try persistAudit(records); durable = true }
            catch { auditIssue = true }
        } else { auditIssue = true }
        if !durable {
            // A remote action may already have occurred. Do not show a
            // completed result or retain its text if the terminal receipt
            // was not durably recorded. A known pre-dispatch denial is still
            // not sent; recovery of on-disk pending rows is conservative.
            visible = dispatched ? .uncertain : .notSent("The receipt could not be safely recorded; no MCP invocation was sent.")
            resultDraftPreview = nil
        }
        receipts = [Receipt(id: id, outcome: visible, definitionID: source?.definition.id, discoveryID: source?.discovery,
                            tool: source?.tool.name, descriptorDigest: source.map { CustomMCPProfile.digest($0.tool.descriptor) },
                            scope: source?.scope, profileID: source?.profileID, origin: source?.origin,
                            resource: source?.resource, resourceTemplate: source?.resourceTemplate, resourceGrantID: source?.resourceGrantID, resourceOwner: source?.resourceOwner,
                            prompt: source?.prompt, promptGrantID: source?.promptGrantID, promptOwner: source?.promptOwner)]
            + Array(receipts.filter { $0.id != id }.prefix(7))
        if var run = runbookRun, run.phase == .running(id) {
            if durable && !auditIssue && status == .completed && runbookCurrent(run) {
                run.phase = .reviewResult(id)
                runbookRun = run
            } else { stopRunbook(run.id) }
        }
    }
    func outcome(_ id: UUID) -> CustomMCPOutcome? { receipts.first(where: { $0.id == id })?.outcome }

    @discardableResult
    func saveRunbook(name: String, scope: CustomMCPScope, profileIDs: [UUID]) throws -> CustomMCPRunbook {
        let recipe = CustomMCPRunbook(id: UUID(), name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                                      scope: scope, profileIDs: profileIDs)
        guard !busy, !runbookActive, !storageIssue, recipe.valid, runbooks.count < CustomMCPRunbook.maxSaved,
              !runbooks.contains(where: { $0.scope == scope && $0.name.caseInsensitiveCompare(recipe.name) == .orderedSame }),
              profileIDs.allSatisfy({ id in profiles.contains(where: { $0.id == id && $0.scope == scope }) })
        else { throw CustomMCPProblem.invalidRunbook }
        try save(definitions, profiles: profiles, runbooks: runbooks + [recipe])
        return recipe
    }

    func removeRunbook(_ id: UUID, scope: CustomMCPScope) throws {
        guard !busy, !runbookActive, runbooks.contains(where: { $0.id == id && $0.scope == scope }) else { throw CustomMCPProblem.stale }
        try save(definitions, profiles: profiles, runbooks: runbooks.filter { $0.id != id })
    }

    /// All step profiles must be deliberately enabled against current exact
    /// discoveries. No discovery, enablement, review or invocation occurs here.
    func runbookAvailable(_ recipe: CustomMCPRunbook, scope: CustomMCPScope) -> Bool {
        invocationsAllowed && recipe.valid && recipe.scope == scope && runbooks.contains(recipe) && !storageIssue && !auditIssue
        && recipe.profileIDs.allSatisfy { id in
            enabledProfiles.contains(id) && profiles.contains { $0.id == id && profileMatches($0, scope: scope) }
        }
    }

    @discardableResult
    func beginRunbook(_ id: UUID, scope: CustomMCPScope, origin: CustomMCPResultOrigin?) throws -> CustomMCPRunbookRun {
        guard !busy, preview == nil, runbookRun == nil,
              let recipe = runbooks.first(where: { $0.id == id }), runbookAvailable(recipe, scope: scope)
        else { throw CustomMCPProblem.stale }
        let steps = recipe.profileIDs.compactMap { id in profiles.first(where: { $0.id == id }) }
        let discovered = steps.compactMap { discoveries[$0.definitionID]?.id }
        guard steps.count == recipe.profileIDs.count, discovered.count == steps.count else { throw CustomMCPProblem.stale }
        let run = CustomMCPRunbookRun(runbook: recipe, origin: origin, profiles: steps, discoveryIDs: discovered)
        runbookRun = run
        return run
    }

    private func runbookCurrent(_ run: CustomMCPRunbookRun) -> Bool {
        runbookAvailable(run.runbook, scope: run.runbook.scope)
        && run.profiles.count == run.discoveryIDs.count
        && run.profiles.map(\.id) == run.runbook.profileIDs
        && zip(run.profiles, run.discoveryIDs).allSatisfy { profile, discovery in
            profiles.contains(profile) && discoveries[profile.definitionID]?.id == discovery
        }
    }

    func reviewRunbookStep(_ id: UUID, arguments: String, scope: CustomMCPScope,
                           origin: CustomMCPResultOrigin?) throws -> CustomMCPPreview {
        guard !busy, var run = runbookRun, run.id == id, run.phase == .ready else { throw CustomMCPProblem.stale }
        guard run.runbook.scope == scope, run.origin == origin, runbookCurrent(run),
              let profile = run.nextProfile, let link = run.nextLink else {
            stopRunbook(id); throw CustomMCPProblem.stale
        }
        let reviewed = try makeReview(definition: profile.definitionID, tool: profile.tool, arguments: arguments,
                                      scope: scope, profileID: profile.id, origin: origin, link: link)
        preview = reviewed
        run.phase = .reviewing(reviewed.id)
        runbookRun = run
        return reviewed
    }

    /// Human acknowledgment after a successful, durably recorded step. This
    /// does not prepare or dispatch the next call. New exact review required.
    func continueRunbook(_ id: UUID, scope: CustomMCPScope, origin: CustomMCPResultOrigin?) throws {
        guard !busy, var run = runbookRun, run.id == id,
              case .reviewResult(let callID) = run.phase else { throw CustomMCPProblem.stale }
        guard run.runbook.scope == scope, run.origin == origin, runbookCurrent(run),
              let record = auditRecords.first(where: { $0.id == callID && $0.state == .completed }),
              record.runbookLink?.runID == id, record.runbookLink?.step == run.nextIndex,
              case .completed(_, false) = outcome(callID) else {
            stopRunbook(id); throw CustomMCPProblem.stale
        }
        run.phase = run.nextProfile == nil ? .completed : .ready
        runbookRun = run
    }

    /// Cancellation or revocation never advances the run. An already sent
    /// action is not undone, and restarting does not recover a run or step.
    func stopRunbook(_ id: UUID) {
        guard var run = runbookRun, run.id == id, !run.phase.terminal else { return }
        if let callID = run.phase.callID {
            if preview?.id == callID { preview = nil }
            if activeID == callID { cancel(callID) }
        }
        run.phase = .stopped
        runbookRun = run
    }

    func dismissRunbook(_ id: UUID) {
        guard !busy, let run = runbookRun, run.id == id, run.phase.terminal else { return }
        runbookRun = nil
    }

    private func draftReceipt(_ id: UUID, origin: CustomMCPResultOrigin, scope: CustomMCPScope) -> Receipt? {
        guard invocationsAllowed, !storageIssue, !auditIssue, let received = receipts.first(where: { $0.id == id }),
              received.origin == origin, received.scope == scope,
              auditRecords.contains(where: { $0.id == id && $0.state == .completed }),
              let definitionID = received.definitionID, let definition = definitions.first(where: { $0.id == definitionID }),
              case .completed(_, false) = received.outcome else { return nil }
        if let prompt = received.prompt, let owner = received.promptOwner {
            guard let catalog = prompts(owner: owner, definitionID: definitionID, scope: scope, origin: origin),
                  catalog.id == received.discoveryID, catalog.prompts.contains(prompt),
                  prompt.fingerprint == received.descriptorDigest,
                  permittedPrompt(received.promptGrantID, prompt: prompt, catalog: catalog) else { return nil }
            return received
        }
        guard received.prompt == nil, received.promptGrantID == nil, received.promptOwner == nil else { return nil }
        if let resource = received.resource, let owner = received.resourceOwner {
            guard let catalog = resources(owner: owner, definitionID: definitionID, scope: scope, origin: origin),
                  catalog.id == received.discoveryID, resource.fingerprint == received.descriptorDigest else { return nil }
            if let template = received.resourceTemplate {
                guard catalog.isTemplateCatalog, catalog.templates.contains(template), resource.templateFingerprint == template.fingerprint,
                      permittedResourceTemplate(received.resourceGrantID, template: template, catalog: catalog) else { return nil }
            } else {
                guard !catalog.isTemplateCatalog, catalog.resources.contains(resource),
                      permittedResource(received.resourceGrantID, resource: resource, catalog: catalog) else { return nil }
            }
            return received
        }
        guard received.resource == nil, received.resourceGrantID == nil, received.resourceOwner == nil, received.resourceTemplate == nil,
              let discovery = discoveries[definitionID], discovery.id == received.discoveryID,
              let tool = discovery.tools.first(where: { $0.name == received.tool }),
              CustomMCPProfile.digest(tool.descriptor) == received.descriptorDigest,
              permittedProfile(received.profileID, definition: definition, tool: tool, scope: scope)
        else { return nil }
        return received
    }

    func resultTextBlocks(_ id: UUID, origin: CustomMCPResultOrigin, scope: CustomMCPScope) -> [CustomMCPTextBlock] {
        guard let received = draftReceipt(id, origin: origin, scope: scope), case .completed(let result, false) = received.outcome else { return [] }
        return (try? CustomMCPResultDraftPlan.blocks(result)) ?? []
    }

    func reviewResultDraft(_ id: UUID, selected: Set<Int>, origin: CustomMCPResultOrigin, scope: CustomMCPScope,
                           draft: String) throws -> CustomMCPResultDraftPlan {
        guard !busy, draft.utf8.count <= 512 * 1024, let received = draftReceipt(id, origin: origin, scope: scope),
              let tool = received.tool, case .completed(let result, false) = received.outcome else { throw CustomMCPProblem.stale }
        let addition = try CustomMCPResultDraftPlan.quoted(CustomMCPResultDraftPlan.blocks(result), selected: selected, tool: tool)
        let plan = CustomMCPResultDraftPlan(callID: id, origin: origin, scope: scope, selected: selected, originalDraft: draft,
                                            addition: (draft.isEmpty ? "" : "\n\n") + addition + "\n\n")
        resultDraftPreview = plan
        return plan
    }

    func discardResultDraft(_ id: UUID) { if resultDraftPreview?.id == id { resultDraftPreview = nil } }

    func confirmResultDraft(_ id: UUID, origin: CustomMCPResultOrigin, scope: CustomMCPScope, draft: String) throws -> String {
        guard !busy, let plan = resultDraftPreview, plan.id == id,
              plan.expires > Date(), plan.origin == origin, plan.scope == scope, plan.originalDraft == draft,
              let received = draftReceipt(plan.callID, origin: origin, scope: scope),
              let tool = received.tool, case .completed(let result, false) = received.outcome
        else { throw CustomMCPProblem.stale }
        let quoted = try CustomMCPResultDraftPlan.quoted(CustomMCPResultDraftPlan.blocks(result), selected: plan.selected, tool: tool)
        let exact = (draft.isEmpty ? "" : "\n\n") + quoted + "\n\n"
        guard exact == plan.addition else { throw CustomMCPProblem.stale }
        resultDraftPreview = nil
        return draft + exact
    }
}
