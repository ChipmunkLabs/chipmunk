import Foundation

/// A single read-only Streamable HTTP exchange. The server's tool list is
/// used to check availability, never to construct executable actions.
struct PluginMCP {
    typealias Object = [String: Any]

    private let endpoint: URL
    private let account: PluginAccount
    private static let versions = ["2025-11-25", "2025-06-18", "2025-03-26"]

    init?(_ account: PluginAccount) {
        guard account.method != .cli else { return nil }
        self.account = account
        switch account.plugin {
        case .gmail: endpoint = URL(string: "https://gmailmcp.googleapis.com/mcp/v1self")!
        case .slack: endpoint = URL(string: "https://mcp.slack.com/mcp")!
        case .github: endpoint = URL(string: "https://api.githubcopilot.com/mcp/readonly")!
        case .linear: endpoint = URL(string: "https://mcp.linear.app/mcp/readonly")!
        case .sentry, .context7, .brave: return nil
        }
    }

    private func tool(_ input: PluginInput) throws -> (name: String, arguments: Object) {
        var arguments: Object = ["query": input.query]
        let name: String
        switch account.plugin {
        case .gmail:
            name = "search_threads"
            arguments["pageSize"] = 8
            arguments["view"] = "THREAD_VIEW_SUMMARY"
        case .slack:
            if input.includePrivate && !account.allowsPrivateSlack {
                throw PluginIssue("Reconnect Slack with private search access to use this option.")
            }
            name = input.includePrivate ? "slack_search_public_and_private" : "slack_search_public"
            arguments["content_types"] = "messages"
            arguments["include_context"] = false
            arguments["limit"] = 8
        case .github:
            name = input.kind == .pulls ? "search_pull_requests" : "search_issues"
            arguments["perPage"] = 8
        case .linear:
            name = "list_issues"
            arguments["limit"] = 8
        case .context7, .sentry, .brave: throw PluginIssue.invalidResponse
        }
        return (name, arguments)
    }

    static func validateTools(_ tools: [Object], seen: inout Set<String>) throws {
        guard tools.count <= 1024 else { throw PluginIssue.oversized }
        for entry in tools {
            guard let name = entry["name"] as? String, !name.isEmpty, name.utf8.count <= 128,
                  seen.insert(name).inserted else { throw PluginIssue.invalidResponse }
        }
    }

    func checkTools() async throws {
        let contract = PluginManifest(account.plugin, method: account.method, privateSlack: account.allowsPrivateSlack)
        var required = Set(contract.tools.map(\.id))
        try await withSession { request in
            var params: Object = [:]
            var seen: Set<String> = []
            for page in 0..<6 {
                let list = try await rpc(request, "tools/list", params, id: 2 + page)
                guard let tools = list["tools"] as? [Object] else { throw PluginIssue.invalidResponse }
                try Self.validateTools(tools, seen: &seen)
                required.subtract(seen)
                if required.isEmpty { return }
                guard let cursor = list["nextCursor"] as? String, !cursor.isEmpty else { break }
                params["cursor"] = cursor
            }
            if account.plugin == .github, required.contains("pull_request_read") {
                throw PluginIssue("GitHub didn’t offer pull request access. Check read permissions or connect with GitHub CLI.")
            }
            throw PluginIssue("\(account.plugin.name) didn’t offer the requested search tools. Check your app permissions.")
        }
    }

    func search(_ input: PluginInput) async throws -> PluginResult {
        let action = try tool(input)
        return try await withSession { request in
            let result = try await rpc(request, "tools/call", [
                "name": action.name, "arguments": action.arguments
            ], id: 2)
            guard result["isError"] as? Bool != true else {
                throw PluginIssue("\(account.plugin.name) couldn’t run this search. Check the query and read permissions.")
            }
            return try PluginResults.mcp(result, plugin: account.plugin)
        }
    }

    func pullRequestDiff(_ pull: GitHubPullRequest) async throws -> String {
        guard account.plugin == .github else { throw PluginIssue.expired }
        let parts = pull.repository.split(separator: "/")
        let arguments: Object = ["method": "get_diff", "owner": String(parts[0]),
                                 "repo": String(parts[1]), "pullNumber": pull.number]
        return try await withSession { request in
            let response = try await rpc(request, "tools/call", [
                "name": "pull_request_read", "arguments": arguments
            ], id: 2)
            return try Self.diffText(response)
        }
    }

    static func diffText(_ result: Object) throws -> String {
        guard result["isError"] as? Bool != true else {
            throw ReviewIssue("GitHub couldn’t read this PR. Check the number and the connection’s pull request permissions.")
        }
        let data = result["structuredContent"] as? Object
        let nested = data?["diff"] as? Object
        let blocks = (result["content"] as? [Object] ?? []).filter { $0["type"] as? String == "text" }
        let plain = blocks.compactMap { $0["text"] as? String }.joined(separator: "\n")
        let raw = nested?["diff"] as? String ?? data?["diff"] as? String ?? plain
        guard !raw.isEmpty else { throw ReviewIssue("GitHub returned no changes for this PR.") }
        guard raw.utf8.count <= ReviewPatch.maxBytes else { throw ReviewIssue.tooLarge }
        return raw
    }

    private func withSession<T>(_ use: (URLRequest) async throws -> T) async throws -> T {
        var request = try PluginHTTP.request(endpoint, bearer: account.token)
        request.httpMethod = "POST"
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        var start = request
        start.httpBody = try body("initialize", [
            "protocolVersion": Self.versions[0],
            "capabilities": Object(),
            "clientInfo": ["name": "Chipmunk", "version": "1.0"]
        ], id: 1)
        let response = try await PluginHTTP.send(start, rpcID: 1)
        let info = try result(response.data, id: 1)
        guard let version = info["protocolVersion"] as? String, Self.versions.contains(version) else {
            throw PluginIssue("This service requires a different version of MCP.")
        }
        request.setValue(version, forHTTPHeaderField: "MCP-Protocol-Version")
        if let id = response.sessionID {
            guard !id.isEmpty, id.utf8.count <= 1024, id.utf8.allSatisfy({ (33...126).contains($0) })
            else { throw PluginIssue.invalidResponse }
            request.setValue(id, forHTTPHeaderField: "Mcp-Session-Id")
        }
        do {
            var notification = request
            notification.httpBody = try body("notifications/initialized", [:], id: nil)
            _ = try await PluginHTTP.send(notification, notification: true)
            let value = try await use(request)
            await endSession(request)
            return value
        } catch {
            await endSession(request)
            throw error
        }
    }

    private func endSession(_ request: URLRequest) async {
        // This only terminates the temporary MCP session. No application
        // resources or provider data can be selected by this request.
        guard request.value(forHTTPHeaderField: "Mcp-Session-Id") != nil else { return }
        var close = request
        close.httpMethod = "DELETE"
        close.timeoutInterval = 3
        _ = try? await PluginHTTP.send(close, notification: true)
    }

    private func body(_ method: String, _ params: Object, id: Int?) throws -> Data {
        var payload: Object = ["jsonrpc": "2.0", "method": method, "params": params]
        if let id { payload["id"] = id }
        return try JSONSerialization.data(withJSONObject: payload)
    }

    private func rpc(_ request: URLRequest, _ method: String, _ params: Object, id: Int) async throws -> Object {
        var call = request
        call.httpBody = try body(method, params, id: id)
        let response = try await PluginHTTP.send(call, rpcID: id)
        return try result(response.data, id: id)
    }

    private func result(_ data: Data, id: Int) throws -> Object {
        guard let value = try? JSONSerialization.jsonObject(with: data) as? Object,
              value["jsonrpc"] as? String == "2.0", value["id"] as? Int == id,
              value["method"] == nil else { throw PluginIssue.invalidResponse }
        guard value["error"] == nil, let result = value["result"] as? Object else {
            throw PluginIssue("\(account.plugin.name) declined this request. Check the app setup and search permissions.")
        }
        return result
    }
}
