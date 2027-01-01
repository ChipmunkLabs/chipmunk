import Foundation

/// The stable authenticated account selected at connection. A login alone
/// is not an immutable identity; the numeric GitHub user ID must also match.
struct GitHubWriteActor: Decodable, Equatable, Sendable {
    let login: String
    let id: Int64

    var valid: Bool {
        id > 0 && (1...100).contains(login.utf8.count) && login.first != "-" && login.last != "-"
            && login.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95 }
    }
    var binding: String { "\(id):\(login)" }

    static func decode(_ data: Data) throws -> Self {
        guard let actor = try? JSONDecoder().decode(Self.self, from: data), actor.valid else { throw PluginIssue.invalidResponse }
        return actor
    }

    static func decode(_ value: Any?) -> Self? {
        guard let value, JSONSerialization.isValidJSONObject(value), let data = try? JSONSerialization.data(withJSONObject: value),
              let actor = try? decode(data) else { return nil }
        return actor
    }
}

/// One immutable, transient account-bound credential for a fixed typed
/// GitHub read or reviewed write verification/dispatch/readback. Never retain it in the
/// PluginAccount, Keychain, preferences, receipts, command arguments, URLs,
/// model context or logs. Do not issue a generic gh API write after checking
/// a different process's active account, and never search or read a diff using an unbound active account.
struct GitHubBoundWriteSession: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    enum Purpose: Sendable { case read, write }
    typealias CLI = @Sendable ([String]) async throws -> String
    typealias HTTP = @Sendable (URLRequest) async throws -> Data
    let actor: GitHubWriteActor
    private let token: String
    private let http: HTTP
    var description: String { "GitHub account-bound authorization (redacted)" }
    var debugDescription: String { description }

    static func bind(_ account: PluginAccount,
                     purpose: Purpose = .write,
                     execute: CLI = { try await GitHubPullRequest.execute($0) },
                     http: @escaping HTTP = { try await PluginHTTP.send($0).data }) async throws -> Self {
        let failureSuffix = purpose == .write ? " No write was sent." : " No search or diff was requested."
        guard let expected = account.boundGitHubWriteActor else {
            throw PluginIssue("Reconnect the exact GitHub CLI account before using it." + failureSuffix)
        }
        try Task.checkCancellation()
        let output: String
        do {
            // Explicit selected account and no refreshing (which may rotate
            // credentials). Older gh versions lacking either flag fail closed.
            // No secret is passed in argv, inherited env or stderr.
            output = try await execute(["auth", "token", "--hostname", "github.com", "--user", expected.login, "--no-refresh"])
        } catch {
            try Task.checkCancellation()
            throw PluginIssue("GitHub CLI could not provide the selected account's non-refreshing credential. Update gh or reconnect that account." + failureSuffix)
        }
        let token = output.trimmingCharacters(in: .newlines)
        guard output.utf8.count <= 8194, output == token || output == token + "\n" || output == token + "\r\n",
              token.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 46, 95].contains($0) }),
              (try? LocalCredentials.validate(token)) != nil else {
            throw PluginIssue("The selected GitHub CLI credential could not be validated." + failureSuffix)
        }
        let session = Self(actor: expected, token: token, http: http)
        // Identity and subsequent requests all use exactly this Bearer token,
        // independent of any active-account switch in another gh process.
        let verified = try GitHubWriteActor.decode(await session.request(path: "/user"))
        guard verified == expected else { throw PluginIssue("The selected GitHub credential belongs to a different account." + failureSuffix) }
        try Task.checkCancellation()
        return session
    }

    private func request(path: String, query: [String: String] = [:], acceptDiff: Bool = false,
                         post: [String: String]? = nil, beforeMutation: PluginMutationGate? = nil) async throws -> Data {
        try Task.checkCancellation()
        guard (post == nil) == (beforeMutation == nil), post == nil || (query.isEmpty && !acceptDiff) else { throw PluginIssue.invalidResponse }
        var components = URLComponents(); components.scheme = "https"; components.host = "api.github.com"; components.path = path
        if !query.isEmpty { components.percentEncodedQuery = PluginHTTP.encode(query) }
        guard let url = components.url, components.percentEncodedPath == path else { throw PluginIssue.invalidResponse }
        var request = try PluginHTTP.request(url, bearer: token)
        request.setValue(acceptDiff ? "application/vnd.github.diff" : "application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        if let post {
            request.httpMethod = "POST"; request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: post)
        } else { request.httpMethod = "GET" }
        if let beforeMutation { try await beforeMutation() }
        try Task.checkCancellation()
        // The default HTTP transport is ephemeral, bounded, has redirects,
        // credentials/cookies and disk caches disabled, and sanitizes errors.
        return try await http(request)
    }

    /// The sole authenticated search request after /user verification.
    /// Query and page size are fixed typed parameters, never raw URL input.
    func search(_ input: PluginInput) async throws -> PluginResult {
        let query = input.query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.includePrivate, (1...PluginManifest.queryBytes).contains(query.utf8.count),
              query.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil else {
            throw PluginIssue("Enter a single search query of at most \(PluginManifest.queryBytes) UTF-8 bytes.")
        }
        let kind = input.kind == .pulls ? "is:pr" : "is:issue"
        let data = try await request(path: "/search/issues", query: ["q": "\(kind) \(query)", "per_page": "8"])
        guard let json = try? JSONSerialization.jsonObject(with: data) else { throw PluginIssue.invalidResponse }
        return try PluginResults.github(json)
    }

    func pullRequestDiff(_ pull: GitHubPullRequest) async throws -> String {
        let bytes = try await request(path: pull.apiPath, acceptDiff: true)
        guard !bytes.isEmpty else { throw ReviewIssue("GitHub returned no changes for this pull request.") }
        guard bytes.count <= ReviewPatch.maxBytes else { throw ReviewIssue.tooLarge }
        guard let raw = String(data: bytes, encoding: .utf8), raw.hasPrefix("diff --git ") else {
            throw ReviewIssue("GitHub returned no supported unified diff for this pull request.")
        }
        return raw
    }

    func readIssue(_ issue: GitHubPullRequest) async throws -> Data {
        try await request(path: "/repos/\(issue.repository)/issues/\(issue.number)")
    }

    func createIssue(_ draft: PluginIssueDraft, beforeMutation: @escaping PluginMutationGate) async throws -> Data {
        try draft.validate()
        guard let repo = GitHubPullRequest(draft.repository + "#1"), repo.repository == draft.repository else { throw PluginIssue.invalidResponse }
        return try await request(path: "/repos/\(repo.repository)/issues", post: ["title": draft.title, "body": draft.body], beforeMutation: beforeMutation)
    }

    func postComment(_ issue: GitHubPullRequest, body: String, beforeMutation: @escaping PluginMutationGate) async throws -> Data {
        let draft = PluginExpandedWriteDraft(kind: .githubComment, target: issue.label, mailbox: "", title: "", body: body)
        try draft.validate()
        return try await request(path: "/repos/\(issue.repository)/issues/\(issue.number)/comments", post: ["body": body], beforeMutation: beforeMutation)
    }

    func readComment(_ issue: GitHubPullRequest, id: Int64) async throws -> Data {
        guard id > 0 else { throw PluginIssue.invalidResponse }
        return try await request(path: "/repos/\(issue.repository)/issues/comments/\(id)")
    }
}
