import Foundation
import Testing
@testable import ChipmunkApp

private actor BoundGitHubFixture {
    enum Credential { case selected, otherLogin, sameLoginDifferentID, unavailable }
    nonisolated let mutationWitness = TestProviderMutationWitness()
    private var choice: Credential = .selected
    private var activeLogin = "selected-user"
    private var returnedWrongReceipt = false
    private(set) var credentialReads = 0
    private(set) var forbiddenCLI = 0
    private(set) var posts: [String] = []
    private(set) var readbacks = 0
    private(set) var wrongActorRequests = 0
    private(set) var searches: [String] = []
    private(set) var diffs: [String] = []
    private var invalidDiff = false
    func changeDiff() { invalidDiff = true }

    func replaceCredential(_ value: Credential) { choice = value }
    func replaceReceiptActor() { returnedWrongReceipt = true }
    func active() -> String { activeLogin }

    func token(_ args: [String]) throws -> String {
        guard args == ["auth", "token", "--hostname", "github.com", "--user", "selected-user", "--no-refresh"] else {
            forbiddenCLI += 1
            throw PluginIssue.invalidResponse
        }
        credentialReads += 1
        switch choice {
        case .selected: return "synthetic-selected-token\n"
        case .otherLogin: return "synthetic-other-token\n"
        case .sameLoginDifferentID: return "synthetic-recycled-login-token\n"
        case .unavailable: throw PluginIssue.invalidResponse
        }
    }

    func http(_ request: URLRequest) throws -> Data {
        guard let url = request.url, url.scheme == "https", url.host == "api.github.com", url.port == nil,
              url.user == nil, url.password == nil, url.fragment == nil,
              (url.path == "/search/issues" || url.query == nil),
              request.value(forHTTPHeaderField: "X-GitHub-Api-Version") == "2022-11-28",
              request.value(forHTTPHeaderField: "Accept") == (url.path == "/repos/demo/sample/pulls/7" ? "application/vnd.github.diff" : "application/vnd.github+json"),
              let header = request.value(forHTTPHeaderField: "Authorization") else { throw PluginIssue.invalidResponse }
        let actor: [String: Any]
        switch header {
        case "Bearer synthetic-selected-token": actor = ["login": "selected-user", "id": 1001]
        case "Bearer synthetic-other-token": actor = ["login": "other-user", "id": 2002]
        case "Bearer synthetic-recycled-login-token": actor = ["login": "selected-user", "id": 2002]
        default: throw PluginIssue.invalidResponse
        }
        if url.path == "/user" {
            guard request.httpMethod == "GET" else { throw PluginIssue.invalidResponse }
            // Simulate changing the active CLI account immediately after
            // actor verification. HTTP must continue using the same token.
            activeLogin = "other-user"
            return try JSONSerialization.data(withJSONObject: actor)
        }
        guard header == "Bearer synthetic-selected-token" else { wrongActorRequests += 1; throw PluginIssue.invalidResponse }
        let method = request.httpMethod ?? ""
        let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: String] } ?? [:]
        let response: [String: Any]
        switch (method, url.path) {
        case ("GET", "/search/issues"):
            guard URLComponents(url:url,resolvingAgainstBaseURL:false)?.percentEncodedQuery == "per_page=8&q=is%3Apr%20C%2B%2B%20repo%3Ademo%2Fsample%20%26%20x" else { throw PluginIssue.invalidResponse }
            searches.append(URLComponents(url:url,resolvingAgainstBaseURL:false)?.percentEncodedQuery ?? "")
            response = ["items":[["id":7,"number":7,"title":"Selected-only issue", "html_url":"https://github.com/demo/sample/pull/7","repository_url":"https://api.github.com/repos/demo/sample","body":"selected-only text"]]]
        case ("GET", "/repos/demo/sample/pulls/7"):
            diffs.append(url.path)
            if invalidDiff { return Data("<html>unexpected response</html>".utf8) }
            return Data("diff --git a/file.txt b/file.txt\n--- a/file.txt\n+++ b/file.txt\n@@ -1 +1 @@\n-old\n+new".utf8)
        case ("GET", "/repos/demo/sample/issues/7"):
            response = ["number": 7, "title": "Exact issue", "repository_url": "https://api.github.com/repos/demo/sample"]
        case ("POST", "/repos/demo/sample/issues"):
            guard body == ["title":"Synthetic issue", "body":"Exact issue body"] else { throw PluginIssue.invalidResponse }
            try mutationWitness.consume()
            posts.append(url.path)
            response = ["number": 42, "title": "Synthetic issue", "body": "Exact issue body", "html_url": "https://github.com/demo/sample/issues/42", "user": actor]
        case ("GET", "/repos/demo/sample/issues/42"):
            readbacks += 1
            response = ["number": 42, "title": "Synthetic issue", "body": "Exact issue body", "html_url": "https://github.com/demo/sample/issues/42", "user": returnedWrongReceipt ? ["login":"selected-user","id":2002] : actor]
        case ("POST", "/repos/demo/sample/issues/7/comments"):
            guard body == ["body":"Exact comment body"] else { throw PluginIssue.invalidResponse }
            try mutationWitness.consume()
            posts.append(url.path)
            response = ["id": 55, "body": "Exact comment body", "user": actor,
                        "html_url": "https://github.com/demo/sample/issues/7#issuecomment-55", "issue_url": "https://api.github.com/repos/demo/sample/issues/7"]
        case ("GET", "/repos/demo/sample/issues/comments/55"):
            readbacks += 1
            response = ["id": 55, "body": "Exact comment body", "user": returnedWrongReceipt ? ["login":"selected-user","id":2002] : actor,
                        "html_url": "https://github.com/demo/sample/issues/7#issuecomment-55", "issue_url": "https://api.github.com/repos/demo/sample/issues/7"]
        default: throw PluginIssue.invalidResponse
        }
        return try JSONSerialization.data(withJSONObject: response)
    }
}

struct GitHubBoundWriteSessionTests {
    private var account: PluginAccount {
        var account = PluginAccount(.github); account.method = .cli; account.cliLogin = "selected-user"; account.cliUserID = 1001
        return account
    }
    private var issue: PluginIssueDraft { .init(repository: "demo/sample", title: "Synthetic issue", body: "Exact issue body") }
    private var comment: PluginExpandedWriteDraft { .init(kind: .githubComment, target: "demo/sample#7", mailbox: "", title: "", body: "Exact comment body") }

    @Test func activeAccountSwitchCannotExposeOtherReadAccountAndNoGenericCLISearch() async throws {
        let fixture = BoundGitHubFixture()
        let input = PluginInput(query:"C++ repo:demo/sample & x")
        let pr = try #require(GitHubPullRequest("demo/sample#7"))
        let result = try await PluginTools.githubSearch(account, input:input, execute:{ try await fixture.token($0) }, http:{ try await fixture.http($0) })
        #expect(result.items.first?.title.contains("Selected-only issue") == true)
        #expect(await fixture.active() == "other-user")
        let diff = try await PluginTools.githubDiff(account,pr,execute:{ try await fixture.token($0) },http:{ try await fixture.http($0) })
        #expect(diff.hasPrefix("diff --git "))
        #expect(await fixture.searches.count == 1)
        #expect(await fixture.diffs.count == 1)
        #expect(await fixture.credentialReads == 2)
        #expect(await fixture.forbiddenCLI == 0)
        #expect(await fixture.wrongActorRequests == 0)
        #expect(await fixture.posts.isEmpty && fixture.mutationWitness.openCount == 0)
    }

    @Test func wrongOrRecycledReadIdentityAndUnavailableCredentialStopBeforePrivateDataRead() async throws {
        for choice: BoundGitHubFixture.Credential in [.otherLogin,.sameLoginDifferentID,.unavailable] {
            let fixture = BoundGitHubFixture()
            await fixture.replaceCredential(choice)
            let input = PluginInput(query:"C++ repo:demo/sample & x")
            let pr = try #require(GitHubPullRequest("demo/sample#7"))
            await #expect(throws: PluginIssue.self) {
                try await PluginTools.githubSearch(account,input:input,execute:{ try await fixture.token($0) },http:{ try await fixture.http($0) })
            }
            await #expect(throws: PluginIssue.self) {
                try await PluginTools.githubDiff(account,pr,execute:{ try await fixture.token($0) },http:{ try await fixture.http($0) })
            }
            #expect(await fixture.searches.isEmpty)
            #expect(await fixture.diffs.isEmpty)
            #expect(await fixture.posts.isEmpty)
            #expect(await fixture.forbiddenCLI == 0)
        }
        var missing = account; missing.cliUserID = nil
        let fixture = BoundGitHubFixture()
        await #expect(throws: PluginIssue.self) {
            try await PluginTools.githubSearch(missing,input:PluginInput(query:"private"),execute:{ try await fixture.token($0) },http:{ try await fixture.http($0) })
        }
        #expect(await fixture.credentialReads == 0)
        let pr = try #require(GitHubPullRequest("demo/sample#7"))
        await fixture.changeDiff()
        await #expect(throws: ReviewIssue.self) {
            try await PluginTools.githubDiff(account,pr,execute:{ try await fixture.token($0) },http:{ try await fixture.http($0) })
        }
        #expect(await fixture.diffs.count == 1)
    }

    @Test func actualCLIAllowlistRejectsGenericReadsWritesAndOptionInjection() async {
        #expect(GitHubPullRequest.permittedCLI(["api","--hostname","github.com","--method","GET","user","--jq","{login: .login, id: .id}"]))
        #expect(GitHubPullRequest.permittedCLI(["auth","token","--hostname","github.com","--user","selected-user","--no-refresh"]))
        for args in [["api","--hostname","github.com","--method","GET","search/issues"],["api","--method","POST","repos/private/issues"],["auth","token","--hostname","github.com","--user","--help","--no-refresh"],["auth","token","--hostname","example.invalid","--user","selected-user","--no-refresh"]] {
            #expect(!GitHubPullRequest.permittedCLI(args))
            await #expect(throws: ReviewIssue.self) { try await GitHubPullRequest.execute(args) }
        }
    }

    @Test func activeAccountSwitchCannotChangeBoundIssueOrCommentActor() async throws {
        let fixture = BoundGitHubFixture()
        let receipt = try await PluginTools.createIssue(account, draft: issue, execute: { try await fixture.token($0) }, http: { try await fixture.http($0) }, beforeMutation: { fixture.mutationWitness.open() })
        #expect(receipt.user.id == 1001 && receipt.user.login == "selected-user")
        #expect(await fixture.active() == "other-user")
        #expect(await fixture.credentialReads == 1)
        let target = try await PluginExpandedTransport.preflight(account, draft: comment, http: { .init(data: try await fixture.http($0)) }, execute: { try await fixture.token($0) })
        #expect(target.identity == "1001:selected-user")
        #expect(await fixture.posts.count == 1)
        let result = try await PluginExpandedTransport.write(account, draft: comment, target: target, http: { .init(data: try await fixture.http($0)) }, execute: { try await fixture.token($0) }, beforeMutation: { fixture.mutationWitness.open() })
        #expect(result.remoteID == "55")
        #expect(await fixture.posts == ["/repos/demo/sample/issues", "/repos/demo/sample/issues/7/comments"])
        #expect(await fixture.readbacks == 2)
        #expect(fixture.mutationWitness.openCount == 2 && fixture.mutationWitness.mutationCount == 2)
        #expect(await fixture.credentialReads == 3)
        #expect(await fixture.forbiddenCLI == 0)
        #expect(await fixture.wrongActorRequests == 0)
    }

    @Test func differentOrRecycledIdentityNeverPostsOrUsesGenericCLI() async throws {
        for value: BoundGitHubFixture.Credential in [.otherLogin, .sameLoginDifferentID, .unavailable] {
            let fixture = BoundGitHubFixture()
            let target = try await PluginExpandedTransport.preflight(account, draft: comment, http: { .init(data: try await fixture.http($0)) }, execute: { try await fixture.token($0) })
            await fixture.replaceCredential(value)
            await #expect(throws: PluginIssue.self) {
                try await PluginTools.createIssue(account, draft: issue, execute: { try await fixture.token($0) }, http: { try await fixture.http($0) }, beforeMutation: { fixture.mutationWitness.open() })
            }
            await #expect(throws: PluginIssue.self) {
                try await PluginExpandedTransport.write(account, draft: comment, target: target, http: { .init(data: try await fixture.http($0)) }, execute: { try await fixture.token($0) }, beforeMutation: { fixture.mutationWitness.open() })
            }
            #expect(await fixture.posts.isEmpty)
            #expect(fixture.mutationWitness.openCount == 0)
            #expect(await fixture.forbiddenCLI == 0)
            #expect(await fixture.wrongActorRequests == 0)
        }
    }

    @Test func deniedGateAfterBoundIdentityPreflightNeverPosts() async throws {
        let fixture = BoundGitHubFixture()
        await #expect(throws: PluginIssue.self) {
            try await PluginTools.createIssue(account, draft: issue, execute: { try await fixture.token($0) }, http: { try await fixture.http($0) }, beforeMutation: { throw PluginIssue.expired })
        }
        #expect(await fixture.posts.isEmpty)
        #expect(fixture.mutationWitness.mutationCount == 0)
    }

    @Test func missingImmutableActorFailsBeforeCredentialReadAndWrongReadbackNeverVerifies() async throws {
        let fixture = BoundGitHubFixture()
        var invalid = account; invalid.cliUserID = nil
        #expect(!PluginWriteKind.githubComment.supports(invalid))
        await #expect(throws: PluginIssue.self) {
            try await PluginTools.createIssue(invalid, draft: issue, execute: { try await fixture.token($0) }, http: { try await fixture.http($0) }, beforeMutation: { fixture.mutationWitness.open() })
        }
        #expect(await fixture.credentialReads == 0)
        await fixture.replaceReceiptActor()
        await #expect(throws: PluginIssue.self) {
            try await PluginTools.createIssue(account, draft: issue, execute: { try await fixture.token($0) }, http: { try await fixture.http($0) }, beforeMutation: { fixture.mutationWitness.open() })
        }
        let target = try await PluginExpandedTransport.preflight(account, draft: comment, http: { .init(data: try await fixture.http($0)) }, execute: { try await fixture.token($0) })
        await #expect(throws: PluginIssue.self) {
            try await PluginExpandedTransport.write(account, draft: comment, target: target, http: { .init(data: try await fixture.http($0)) }, execute: { try await fixture.token($0) }, beforeMutation: { fixture.mutationWitness.open() })
        }
        #expect(await fixture.posts.count == 2)
        #expect(await fixture.readbacks == 2)
        #expect(await fixture.forbiddenCLI == 0)
    }
}
