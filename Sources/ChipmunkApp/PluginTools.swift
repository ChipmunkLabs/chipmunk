import Foundation

enum PluginTools {
    static func run(_ account: PluginAccount, input: PluginInput) async throws -> PluginResult {
        try Task.checkCancellation()
        if let server = PluginMCP(account) { return try await server.search(input) }
        switch account.plugin {
        case .github where account.method == .cli:
            return try await githubSearch(account, input: input)
        case .brave:
            let response = try await PluginHTTP.send(try webRequest(account, input: input))
            guard let json = try? JSONSerialization.jsonObject(with: response.data) else { throw PluginIssue.invalidResponse }
            return try PluginResults.web(json)
        case .sentry:
            try account.validate()
            let path = "https://sentry.io/api/0/organizations/\(account.organization)/issues/"
            let json = try await read(path, token: account.token, params: ["query": input.query, "limit": "8"])
            return try PluginResults.sentry(json)
        case .context7:
            let json = try await read("https://context7.com/api/v3/search", token: account.token,
                                      params: ["query": input.query, "type": "json"])
            return try PluginResults.documentation(json)
        default: throw PluginIssue("Reconnect this plugin to search.")
        }
    }

    static func webRequest(_ account: PluginAccount, input: PluginInput) throws -> URLRequest {
        guard account.plugin == .brave else { throw PluginIssue.expired }
        try account.validate()
        // Keep the query out of URLs, including diagnostics and proxy logs.
        var request = URLRequest(url: URL(string: "https://api.search.brave.com/res/v1/web/search")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(account.token, forHTTPHeaderField: "X-Subscription-Token")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "q": input.query, "count": 8, "text_decorations": false,
            "safesearch": "moderate", "result_filter": "web"
        ])
        return request
    }

    private static func read(_ endpoint: String, token: String, params: [String: String]) async throws -> Any {
        guard let url = URL(string: endpoint + "?" + PluginHTTP.encode(params)) else { throw PluginIssue.invalidResponse }
        let request = try PluginHTTP.request(url, bearer: token)
        let response = try await PluginHTTP.send(request)
        guard let json = try? JSONSerialization.jsonObject(with: response.data) else { throw PluginIssue.invalidResponse }
        return json
    }

    private static let githubGET = ["api", "--hostname", "github.com", "--method", "GET"]

    static func githubDiff(_ account: PluginAccount, _ pr: GitHubPullRequest,
                           execute: GitHubBoundWriteSession.CLI = { try await GitHubPullRequest.execute($0) },
                           http: @escaping GitHubBoundWriteSession.HTTP = { try await PluginHTTP.send($0).data }) async throws -> String {
        guard account.plugin == .github else { throw PluginIssue.expired }
        if let server = PluginMCP(account) { return try await server.pullRequestDiff(pr) }
        guard account.method == .cli else { throw PluginIssue.expired }
        let session = try await GitHubBoundWriteSession.bind(account, purpose: .read, execute: execute, http: http)
        return try await session.pullRequestDiff(pr)
    }

    /// Capture both stable user ID and login at CLI connection, without
    /// asking for a token or reading any additional profile properties.
    static func githubActor() async throws -> GitHubWriteActor {
        do {
            let output = try await GitHubPullRequest.execute(githubGET + ["user", "--jq", "{login: .login, id: .id}"])
            return try GitHubWriteActor.decode(Data(output.utf8))
        } catch {
            try Task.checkCancellation()
            throw PluginIssue("Install GitHub CLI and sign in to github.com with gh auth login, then reconnect.")
        }
    }

    static func githubSearch(_ account: PluginAccount, input: PluginInput,
                             execute: GitHubBoundWriteSession.CLI = { try await GitHubPullRequest.execute($0) },
                             http: @escaping GitHubBoundWriteSession.HTTP = { try await PluginHTTP.send($0).data }) async throws -> PluginResult {
        guard account.plugin == .github, account.method == .cli else { throw PluginIssue.expired }
        let session = try await GitHubBoundWriteSession.bind(account, purpose: .read, execute: execute, http: http)
        return try await session.search(input)
    }
}
