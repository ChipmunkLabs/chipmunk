import Foundation
import SwiftUI

/// A compiled capability catalogue. No provider discovery, model text or
/// generic HTTP tool can invent an action, endpoint or payload.
enum PluginWriteKind: String, CaseIterable, Identifiable, Sendable {
    case githubComment, gmailSend, slackPost, linearIssue, sentryComment
    var id: Self { self }
    var plugin: WorkspacePlugin {
        switch self {
        case .githubComment: return .github
        case .gmailSend: return .gmail
        case .slackPost: return .slack
        case .linearIssue: return .linear
        case .sentryComment: return .sentry
        }
    }
    var title: String {
        switch self {
        case .githubComment: return "Post issue / PR comment"
        case .gmailSend: return "Send email"
        case .slackPost: return "Post channel message"
        case .linearIssue: return "Create Linear issue"
        case .sentryComment: return "Add Sentry issue comment"
        }
    }
    var targetLabel: String {
        switch self {
        case .githubComment: return "owner/repository#number"
        case .gmailSend: return "Recipient email address"
        case .slackPost: return "Channel ID, e.g. C0123456789"
        case .linearIssue: return "Team UUID"
        case .sentryComment: return "Numeric issue ID in connected organization"
        }
    }
    var service: String {
        switch self {
        case .githubComment: return "api.github.com · selected GitHub CLI account"
        case .gmailSend: return "gmail.googleapis.com"
        case .slackPost: return "slack.com"
        case .linearIssue: return "api.linear.app"
        case .sentryComment: return "sentry.io"
        }
    }
    var permission: String {
        switch self {
        case .githubComment: return "GitHub CLI access to the issue or pull request. Chipmunk temporarily requests that exact account credential without refreshing it, verifies its numeric user ID, and uses the same credential for the reviewed request and readback; it is not saved or shown."
        case .gmailSend: return "Existing Gmail send and read permissions, including mailbox profile"
        case .slackPost: return "Existing Slack user chat:write plus channels:history (public) or groups:history (private) for exact message readback, and channel read permission. Nonshared channel membership required. No new scopes requested."
        case .linearIssue: return "Existing Linear API key with team read, issue-create and exact created-issue readback access"
        case .sentryComment: return "Existing Sentry identifiable user or service-account token with event:write/admin. Chipmunk verifies the token actor and scopes, then checks the posted note in one newest-first page of this exact issue’s comments; no additional scopes, pagination or other issue reads."
        }
    }
    func supports(_ account: PluginAccount) -> Bool {
        account.plugin == plugin && (self == .githubComment ? account.boundGitHubWriteActor != nil : account.method == .token)
    }
}

struct PluginExpandedWriteDraft: Equatable, Sendable {
    let kind: PluginWriteKind
    let target: String
    let mailbox: String
    let title: String
    let body: String

    var gmail: PluginGmailDraft { .init(mailbox: mailbox, to: target, subject: title, body: body) }
    /// Slack reserves &, < and > for special link/mention syntax. Encode
    /// literal user text once; never interpret a user-supplied mention token.
    var slackWireText: String {
        body.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    static func simpleID(_ value: String, prefixes: String = "") -> Bool {
        (1...128).contains(value.utf8.count) && value.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
            && (prefixes.isEmpty || value.first.map(prefixes.contains) == true)
    }

    func validate() throws {
        guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              body.utf8.count <= (kind == .slackPost ? 3000 : 16 * 1024),
              !body.utf8.contains(0) else { throw PluginIssue("Enter nonempty text within the displayed limit.") }
        switch kind {
        case .githubComment:
            guard let parsed = GitHubPullRequest(target), parsed.label == target else { throw PluginIssue("Enter owner/repository#number.") }
        case .gmailSend: try gmail.validate()
        case .slackPost:
            // DMs, multi-party DMs and external shared channels are not this action.
            guard Self.simpleID(target, prefixes: "CG") else { throw PluginIssue("Enter a public or private channel ID, not a user or DM ID.") }
            guard slackWireText.utf8.count <= 3000 else { throw PluginIssue("Slack literal-text encoding exceeds 3000 bytes. Shorten this message so it remains one standalone post.") }
        case .linearIssue:
            guard UUID(uuidString: target) != nil,
                  !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  title.utf8.count <= 256, title.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil else {
                throw PluginIssue("Enter a team UUID and a single-line issue title.")
            }
        case .sentryComment:
            guard (1...32).contains(target.count), target.allSatisfy({ $0.isASCII && $0.isNumber }) else {
                throw PluginIssue("Enter the numeric issue ID.")
            }
        }
    }
}

struct PluginWriteTarget: Equatable, Sendable {
    let account: String
    let destination: String
    let identity: String
    let targetID: String
    /// Read-back metadata only, not executable URLs or provider instructions.
    let audience: String
}

struct PluginExpandedWriteReceipt: Equatable, Sendable {
    let kind: PluginWriteKind
    let targetID: String
    let remoteID: String
    let title: String
    let link: URL?

    func matches(_ draft: PluginExpandedWriteDraft, target: PluginWriteTarget) -> Bool {
        kind == draft.kind && targetID == target.targetID
            && !remoteID.isEmpty && remoteID.utf8.count <= 128
    }
}

struct PluginExpandedWritePreview: Identifiable, Equatable {
    let id = UUID()
    let project: UUID
    let ticket: PluginLibrary.Ticket
    let grant: UUID
    let draft: PluginExpandedWriteDraft
    let target: PluginWriteTarget
    let source: PluginSearchWriteSeed?
    let expires = Date().addingTimeInterval(300)
}

enum PluginExpandedWriteOutcome: Equatable {
    case sent(PluginExpandedWriteReceipt), uncertain, notSent
}

enum PluginExpandedTransport {
    typealias Object = [String: Any]
    typealias HTTP = @Sendable (URLRequest) async throws -> PluginHTTP.Response
    typealias CLI = @Sendable ([String]) async throws -> String

    private static func object(_ bytes: Data) throws -> Object {
        guard let value = try JSONSerialization.jsonObject(with: bytes) as? Object else { throw PluginIssue.invalidResponse }
        return value
    }

    private static func gmailObject(_ bytes:Data) throws -> Object {
        try PluginGmailDraftReceipt.validateJSON(bytes)
        return try object(bytes)
    }

    static func request(_ account: PluginAccount, url: URL, method: String = "GET", body: Object? = nil) throws -> URLRequest {
        var request = try PluginHTTP.request(url, bearer: account.token)
        request.httpMethod = method
        if account.plugin == .linear { request.setValue(account.token, forHTTPHeaderField: "Authorization") }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        return request
    }

    static func gmailURL(_ draft: PluginGmailDraft, path: String, raw: Bool = false) throws -> URL {
        try draft.validate()
        var components = URLComponents()
        components.scheme = "https"; components.host = "gmail.googleapis.com"
        components.path = "/gmail/v1/users/" + draft.mailbox + "/" + path
        if raw { components.queryItems = [.init(name: "format", value: "raw")] }
        guard let url = components.url else { throw PluginIssue.invalidResponse }
        return url
    }

    private static func slack(_ account: PluginAccount, action: String, body: Object? = nil,
                              http: HTTP, beforeMutation: PluginMutationGate? = nil) async throws -> (body: Object, scopes: Set<String>?) {
        // Only fixed call sites below can select a Slack method.
        guard (action == "chat.postMessage") == (beforeMutation != nil) else { throw PluginIssue.invalidResponse }
        let prepared = try request(account, url: URL(string: "https://slack.com/api/" + action)!, method: "POST", body: body)
        if let beforeMutation { try await beforeMutation() }
        try Task.checkCancellation()
        let response = try await http(prepared)
        let reply = try object(response.data)
        guard reply["ok"] as? Bool == true else { throw PluginIssue("Slack did not authorize this action or channel.") }
        return (reply, response.slackOAuthScopes)
    }
    private static func slackRequiredScopes(privateChannel: Bool) -> Set<String> {
        ["chat:write", privateChannel ? "groups:history" : "channels:history"]
    }

    private static func slackTimestamp(_ value: String) -> Bool {
        let fields = value.split(separator: ".", omittingEmptySubsequences: false)
        return fields.count == 2 && (1...20).contains(fields[0].utf8.count) && (1...9).contains(fields[1].utf8.count)
            && fields.allSatisfy { $0.utf8.allSatisfy { (48...57).contains($0) } }
    }

    private static func linear(_ account: PluginAccount, query: String, variables: Object, http: HTTP, beforeMutation: PluginMutationGate? = nil) async throws -> Object {
        guard query.hasPrefix("mutation") == (beforeMutation != nil) else { throw PluginIssue.invalidResponse }
        let prepared = try request(account, url: URL(string: "https://api.linear.app/graphql")!, method: "POST", body: ["query": query, "variables": variables])
        if let beforeMutation { try await beforeMutation() }
        try Task.checkCancellation()
        let reply = try object(await http(prepared).data)
        guard reply["errors"] == nil, let data = reply["data"] as? Object else {
            throw PluginIssue("Linear did not authorize this action or team.")
        }
        return data
    }

    private static func githubPreflight(_ account: PluginAccount, draft: PluginExpandedWriteDraft,
                                        session: GitHubBoundWriteSession) async throws -> PluginWriteTarget {
        guard let parsed = GitHubPullRequest(draft.target), parsed.label == draft.target,
              account.boundGitHubWriteActor == session.actor else { throw PluginIssue.invalidResponse }
        let issue = try object(await session.readIssue(parsed))
        guard issue["number"] as? Int == parsed.number, let title = issue["title"] as? String,
              let repository = issue["repository_url"] as? String,
              repository.caseInsensitiveCompare("https://api.github.com/repos/" + parsed.repository) == .orderedSame else {
            throw PluginIssue.invalidResponse
        }
        return .init(account: account.label + " · user ID \(session.actor.id)", destination: title,
                     identity: session.actor.binding, targetID: parsed.label, audience: "Repository readers; public repositories may be visible to anyone")
    }

    private struct GitHubCommentReply: Decodable {
        let id: Int64
        let body: String
        let user: GitHubWriteActor
        let html_url: String
        let issue_url: String

        func receipt(_ draft: PluginExpandedWriteDraft, issue: GitHubPullRequest, actor: GitHubWriteActor) -> PluginExpandedWriteReceipt? {
            guard id > 0, body.utf8.elementsEqual(draft.body.utf8), user == actor, user.valid,
                  issue_url.caseInsensitiveCompare("https://api.github.com/repos/\(issue.repository)/issues/\(issue.number)") == .orderedSame,
                  let components = URLComponents(string: html_url), components.scheme == "https", components.host == "github.com",
                  components.user == nil, components.password == nil, components.port == nil, components.query == nil,
                  !components.percentEncodedPath.contains("%"), components.percentEncodedFragment == "issuecomment-\(id)",
                  ["/\(issue.repository)/issues/\(issue.number)", "/\(issue.repository)/pull/\(issue.number)"].contains(where: { $0.caseInsensitiveCompare(components.path) == .orderedSame }) else { return nil }
            return .init(kind: draft.kind, targetID: issue.label, remoteID: String(id), title: "Comment posted and verified", link: components.url)
        }
    }

    /// Sentry's own current-credentials endpoint identifies the actor and
    /// scopes without requiring an organization-wide member/user query.
    private struct SentryActor: Decodable, Equatable {
        let id: String
        let kind: String
        var valid: Bool { PluginGmailDraftReceipt.validID(id) && (kind == "user" || kind == "service_account") }
        var binding: String { kind + ":" + id }
    }
    private struct SentryCredentials: Decodable {
        struct Auth: Decodable { let scopes: [String] }
        struct User: Decodable {
            let id: String; let kind: String; let name: String; let isActive: Bool; let isSuspended: Bool
            var actor: SentryActor { .init(id: id, kind: kind) }
        }
        let auth: Auth?
        let user: User?
    }
    private struct SentryNote: Decodable {
        struct NoteData: Decodable { let text: String; let comment_id: Int64 }
        let commentId: String
        let type: String
        let user: SentryActor
        let data: NoteData
        func matches(body: String, target: PluginWriteTarget) -> Bool {
            data.comment_id > 0 && String(data.comment_id) == commentId && type == "note" && user.valid
                && user.binding == target.identity && data.text.utf8.elementsEqual(body.utf8)
        }
    }

    private static func sentryActor(_ account: PluginAccount, http: HTTP) async throws -> (SentryActor, String) {
        let bytes = try await http(request(account, url: URL(string: "https://sentry.io/api/0/")!)).data
        guard let credentials = try? JSONDecoder().decode(SentryCredentials.self, from: bytes),
              let auth = credentials.auth, auth.scopes.count <= 128,
              auth.scopes.contains("event:write") || auth.scopes.contains("event:admin"),
              let user = credentials.user, user.isActive, !user.isSuspended, user.actor.valid else {
            throw PluginIssue("Sentry note creation requires an identifiable active user or service-account token with existing event:write/admin permission.")
        }
        // Keep only the displayed name and actor ID/kind. The rest of the
        // credential/account response is neither retained nor shown.
        let display = String(String.UnicodeScalarView(user.name.unicodeScalars.prefix(120).filter {
            !$0.properties.isBidiControl && !CharacterSet.controlCharacters.contains($0)
        }))
        let kindLabel = user.kind == "service_account" ? "Service account" : "User"
        return (user.actor, kindLabel + " · " + display + " (" + user.id + ")")
    }

    private static func decodeSentryNote(_ value: Object) throws -> SentryNote {
        let data = try JSONSerialization.data(withJSONObject: value)
        guard let note = try? JSONDecoder().decode(SentryNote.self, from: data) else { throw PluginIssue.invalidResponse }
        return note
    }

    private static func linearReceipt(_ issue: Object, draft: PluginExpandedWriteDraft,
                                      target: PluginWriteTarget, expectedID: String? = nil) throws -> PluginExpandedWriteReceipt {
        guard let id = issue["id"] as? String, UUID(uuidString: id) != nil,
              expectedID.map({ $0.caseInsensitiveCompare(id) == .orderedSame }) != false,
              let title = issue["title"] as? String, title.utf8.elementsEqual(draft.title.utf8),
              let body = issue["description"] as? String, body.utf8.elementsEqual(draft.body.utf8),
              let team = issue["team"] as? Object, team["id"] as? String == target.targetID,
              let actor = issue["creator"] as? Object, actor["id"] as? String == target.identity,
              let raw = issue["url"] as? String, let url = URL(string: raw), url.scheme == "https", url.host == "linear.app",
              url.user == nil, url.password == nil, url.port == nil, url.query == nil, url.fragment == nil else { throw PluginIssue.invalidResponse }
        return .init(kind: draft.kind, targetID: target.targetID, remoteID: id, title: "Linear issue created and verified", link: url)
    }

    static func preflight(_ account: PluginAccount, draft: PluginExpandedWriteDraft,
                          http: @escaping HTTP = { try await PluginHTTP.send($0) },
                          execute: CLI = { try await GitHubPullRequest.execute($0) }) async throws -> PluginWriteTarget {
        try draft.validate()
        guard draft.kind.supports(account) else { throw PluginIssue.expired }
        try Task.checkCancellation()
        switch draft.kind {
        case .githubComment:
            let session = try await GitHubBoundWriteSession.bind(account, execute: execute, http: { try await http($0).data })
            return try await githubPreflight(account, draft: draft, session: session)
        case .gmailSend:
            let profile = try gmailObject(await http(request(account, url: gmailURL(draft.gmail, path: "profile"))).data)
            guard let email = profile["emailAddress"] as? String, email.caseInsensitiveCompare(draft.mailbox) == .orderedSame else {
                throw PluginIssue("The Gmail token could not verify the exact sender mailbox.")
            }
            return .init(account: email, destination: draft.target, identity: email, targetID: draft.target, audience: "One external email recipient")
        case .slackPost:
            let authenticated = try await slack(account, action: "auth.test", http: http)
            let auth = authenticated.body
            guard auth["bot_id"] == nil, let user = auth["user_id"] as? String,
                  let team = auth["team_id"] as? String, let workspace = auth["team"] as? String,
                  let name = auth["user"] as? String, PluginExpandedWriteDraft.simpleID(user), PluginExpandedWriteDraft.simpleID(team) else {
                throw PluginIssue("A verified Slack user token and workspace are required.")
            }
            // conversations.info accepts form query parameters (not arbitrary JSON).
            var components = URLComponents(string: "https://slack.com/api/conversations.info")!
            components.queryItems = [.init(name: "channel", value: draft.target)]
            let info = try await http(request(account, url: components.url!))
            let details = try object(info.data)
            guard details["ok"] as? Bool == true, let channel = details["channel"] as? Object,
                  channel["id"] as? String == draft.target, let channelName = channel["name"] as? String,
                  channel["is_member"] as? Bool == true, channel["is_archived"] as? Bool == false,
                  channel["is_im"] as? Bool == false, channel["is_mpim"] as? Bool == false,
                  channel["is_channel"] as? Bool == true || channel["is_group"] as? Bool == true,
                  channel["is_shared"] as? Bool == false, channel["is_ext_shared"] as? Bool == false, channel["is_org_shared"] as? Bool == false,
                  (channel["is_pending_ext_shared"] == nil || channel["is_pending_ext_shared"] as? Bool == false),
                  let privateChannel = channel["is_private"] as? Bool,
                  !privateChannel || account.allowsPrivateSlack else {
                throw PluginIssue("Slack channel membership and a non-shared channel are required; private channels require existing private access.")
            }
            let required = slackRequiredScopes(privateChannel: privateChannel)
            guard authenticated.scopes.map({ required.isSubset(of: $0) }) == true,
                  info.slackOAuthScopes.map({ required.isSubset(of: $0) }) == true else {
                throw PluginIssue("Slack token has no verified existing chat:write and matching channel-history scope for exact receipt readback. No write was sent.")
            }
            return .init(account: name + " · " + workspace + " (" + team + ")", destination: "#" + channelName,
                         identity: user + ":" + team, targetID: draft.target, audience: privateChannel ? "Private channel members" : "Public workspace channel")
        case .linearIssue:
            let data = try await linear(account, query: "query($id: String!) { viewer { id name } team(id: $id) { id name key } }",
                                        variables: ["id": draft.target], http: http)
            guard let viewer = data["viewer"] as? Object, let actor = viewer["id"] as? String, let name = viewer["name"] as? String,
                  let team = data["team"] as? Object, let id = team["id"] as? String,
                  id.caseInsensitiveCompare(draft.target) == .orderedSame,
                  let teamName = team["name"] as? String, let key = team["key"] as? String else { throw PluginIssue.invalidResponse }
            return .init(account: name, destination: teamName + " (" + key + ")", identity: actor, targetID: id, audience: "Workspace members who can read this Linear team")
        case .sentryComment:
            try account.validate()
            let (actor, display) = try await sentryActor(account, http: http)
            let base = "https://sentry.io/api/0/organizations/\(account.organization)/issues/\(draft.target)/"
            let issue = try object(await http(request(account, url: URL(string: base)!)).data)
            guard let id = issue["id"] as? String, id == draft.target,
                  let short = issue["shortId"] as? String, let title = issue["title"] as? String,
                  let project = issue["project"] as? Object, let slug = project["slug"] as? String else { throw PluginIssue.invalidResponse }
            return .init(account: display + " · " + account.organization, destination: slug + " · " + short + " · " + title,
                         identity: actor.binding, targetID: id, audience: "Organization issue participants")
        }
    }

    static func write(_ account: PluginAccount, draft: PluginExpandedWriteDraft, target: PluginWriteTarget,
                      http: @escaping HTTP = { try await PluginHTTP.send($0) },
                      execute: CLI = { try await GitHubPullRequest.execute($0) },
                      beforeMutation: @escaping PluginMutationGate) async throws -> PluginExpandedWriteReceipt {
        // Verify actor, channel visibility and target again immediately before
        // dispatch. A changed account/project/audience never silently proceeds.
        let github: GitHubBoundWriteSession?
        let current: PluginWriteTarget
        if draft.kind == .githubComment {
            try draft.validate()
            let session = try await GitHubBoundWriteSession.bind(account, execute: execute, http: { try await http($0).data })
            github = session
            current = try await githubPreflight(account, draft: draft, session: session)
        } else {
            github = nil
            current = try await preflight(account, draft: draft, http: http, execute: execute)
        }
        guard current == target else { throw PluginIssue("Account or destination changed; review a new preview.") }
        try Task.checkCancellation()
        switch draft.kind {
        case .githubComment:
            guard let github, let parsed = GitHubPullRequest(draft.target), github.actor.binding == target.identity else { throw PluginIssue.invalidResponse }
            let response = try await github.postComment(parsed, body: draft.body, beforeMutation: beforeMutation)
            guard let posted = try? JSONDecoder().decode(GitHubCommentReply.self, from: response),
                  posted.receipt(draft, issue: parsed, actor: github.actor) != nil else { throw PluginIssue.invalidResponse }
            // Read back using the same immutable credential, never another
            // active gh account. A failed readback is uncertain, not success.
            let readback = try await github.readComment(parsed, id: posted.id)
            guard let verified = try? JSONDecoder().decode(GitHubCommentReply.self, from: readback), verified.id == posted.id,
                  let receipt = verified.receipt(draft, issue: parsed, actor: github.actor) else { throw PluginIssue.invalidResponse }
            return receipt
        case .gmailSend:
            let mutation = try request(account, url: gmailURL(draft.gmail, path: "messages/send"),
                                       method: "POST", body: ["raw": PluginGmailDraft.base64URL(draft.gmail.mime)])
            try await beforeMutation()
            try Task.checkCancellation()
            let message = try gmailObject(await http(mutation).data)
            guard let id = message["id"] as? String, PluginGmailDraftReceipt.validID(id) else { throw PluginIssue.invalidResponse }
            try Task.checkCancellation()
            let verified = try gmailObject(await http(request(account, url: gmailURL(draft.gmail, path: "messages/" + id, raw: true))).data)
            guard verified["id"] as? String == id, let labels = verified["labelIds"] as? [String], labels.contains("SENT"), !labels.contains("DRAFT"),
                  let raw = verified["raw"] as? String, draft.gmail.matches(raw: raw) else { throw PluginIssue.invalidResponse }
            return .init(kind: draft.kind, targetID: target.targetID, remoteID: id, title: "Email accepted by Gmail and verified in Sent", link: nil)
        case .slackPost:
            let response = try await slack(account, action: "chat.postMessage", body: [
                "channel": target.targetID, "text": draft.slackWireText, "mrkdwn": false, "parse": "none",
                "unfurl_links": false, "unfurl_media": false, "link_names": false
            ], http: http, beforeMutation: beforeMutation)
            let reply = response.body
            let required = slackRequiredScopes(privateChannel: target.audience == "Private channel members")
            let identity = target.identity.split(separator: ":", omittingEmptySubsequences: false)
            guard identity.count == 2, response.scopes.map({ required.isSubset(of: $0) }) == true,
                  reply["split_message_timestamps"] == nil,
                  reply["channel"] as? String == target.targetID, let ts = reply["ts"] as? String, slackTimestamp(ts),
                  let message = reply["message"] as? Object, let text = message["text"] as? String,
                  text.utf8.elementsEqual(draft.slackWireText.utf8), message["user"] as? String == String(identity[0]) else { throw PluginIssue.invalidResponse }
            // Read only the exact newly posted timestamp. No general channel
            // history, pagination, thread retrieval or permission escalation.
            var components = URLComponents(string: "https://slack.com/api/conversations.history")!
            components.queryItems = [.init(name: "channel", value: target.targetID), .init(name: "oldest", value: ts),
                                     .init(name: "latest", value: ts), .init(name: "inclusive", value: "true"), .init(name: "limit", value: "1")]
            guard let url = components.url else { throw PluginIssue.invalidResponse }
            try Task.checkCancellation()
            let readback = try await http(request(account, url: url))
            let verified = try object(readback.data)
            guard readback.slackOAuthScopes.map({ required.isSubset(of: $0) }) == true,
                  verified["ok"] as? Bool == true, let messages = verified["messages"] as? [Object], messages.count == 1,
                  let exact = messages.first, exact["type"] as? String == "message", exact["ts"] as? String == ts,
                  exact["user"] as? String == String(identity[0]), exact["bot_id"] == nil, exact["subtype"] == nil,
                  (exact["thread_ts"] == nil || exact["thread_ts"] as? String == ts),
                  let verifiedText = exact["text"] as? String, verifiedText.utf8.elementsEqual(draft.slackWireText.utf8) else { throw PluginIssue.invalidResponse }
            let team = String(identity[1])
            let link = URL(string: "https://app.slack.com/client/\(team)/\(target.targetID)/p" + ts.replacingOccurrences(of: ".", with: ""))
            return .init(kind: draft.kind, targetID: target.targetID, remoteID: ts, title: "Channel message posted and verified", link: link)
        case .linearIssue:
            let data = try await linear(account, query: "mutation($input: IssueCreateInput!) { issueCreate(input: $input) { success issue { id identifier title description url team { id } creator { id } } } }",
                                        variables: ["input": ["teamId": target.targetID, "title": draft.title, "description": draft.body]], http: http, beforeMutation: beforeMutation)
            guard let created = data["issueCreate"] as? Object, created["success"] as? Bool == true,
                  let issue = created["issue"] as? Object else { throw PluginIssue.invalidResponse }
            let posted = try linearReceipt(issue, draft: draft, target: target)
            try Task.checkCancellation()
            let readback = try await linear(account, query: "query($id: String!) { issue(id: $id) { id identifier title description url team { id } creator { id } } }",
                                            variables: ["id": posted.remoteID], http: http)
            guard let verified = readback["issue"] as? Object else { throw PluginIssue.invalidResponse }
            let receipt = try linearReceipt(verified, draft: draft, target: target, expectedID: posted.remoteID)
            guard receipt.link == posted.link else { throw PluginIssue.invalidResponse }
            return receipt
        case .sentryComment:
            let base = "https://sentry.io/api/0/organizations/\(account.organization)/issues/\(target.targetID)/notes/"
            let mutation = try request(account, url: URL(string: base)!, method: "POST", body: ["text": draft.body, "mentions": [String]()])
            try await beforeMutation()
            try Task.checkCancellation()
            let reply = try object(await http(mutation).data)
            let posted = try decodeSentryNote(reply)
            guard posted.matches(body: draft.body, target: target) else { throw PluginIssue.invalidResponse }
            try Task.checkCancellation()
            // Sentry exposes a newest-first comment page, not a documented
            // GET by comment ID. Read only this issue's first bounded page;
            // discard all unrelated rows, never follow a cursor.
            let bytes = try await http(request(account, url: URL(string: base)!)).data
            guard let notes = try JSONSerialization.jsonObject(with: bytes) as? [Object], notes.count <= 100 else { throw PluginIssue.invalidResponse }
            let exact = notes.filter { $0["commentId"] as? String == posted.commentId }
            guard exact.count == 1, let note = try? decodeSentryNote(exact[0]), note.matches(body: draft.body, target: target) else { throw PluginIssue.invalidResponse }
            return .init(kind: draft.kind, targetID: target.targetID, remoteID: posted.commentId, title: "Sentry issue comment added and verified", link: nil)

        }
    }
}


struct PluginExpandedWriteView: View {
    @ObservedObject var library: PluginLibrary
    let project: UUID
    let projectName: String
    let kind: PluginWriteKind
    let source: PluginSearchWriteSeed?
    let originIsCurrent: @MainActor @Sendable () -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var target: String
    @State private var mailbox = ""
    @State private var title = ""
    @State private var text = ""
    @State private var error: String?
    @State private var previewID: UUID?
    @State private var confirmedID: UUID?
    @State private var preflightTask: Task<Void, Never>?

    init(library: PluginLibrary, project: UUID, projectName: String, kind: PluginWriteKind,
         source: PluginSearchWriteSeed? = nil, originIsCurrent: (@MainActor @Sendable () -> Bool)? = nil) {
        self.library = library; self.project = project; self.projectName = projectName; self.kind = kind
        self.source = source; self.originIsCurrent = originIsCurrent ?? { source == nil }
        _target = State(initialValue: source?.value.target ?? "")
    }

    private var inScope: Bool {
        library.projectID == project && library.supportsExpandedWrite(kind) && library.canUse(kind.plugin)
            && originIsCurrent() && source.map { library.isSearchWriteSeedCurrent($0) } != false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(kind.title).font(.title2.bold())
            Text(verbatim: projectName).foregroundStyle(Color.readableSecondary)
            Text("Destination: " + kind.service).font(.callout.monospaced())
            if let source {
                Label("Prefilled target from selected result · message is blank", systemImage: "arrow.turn.down.right")
                    .font(.callout).foregroundStyle(Color.readableSecondary)
                Text(verbatim: source.value.permalink).font(.caption.monospaced()).textSelection(.enabled)
            }
            if kind == .githubComment { Text(kind.permission).font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true) }
            if let confirmedID {
                if library.isExpandedSending(confirmedID) {
                    HStack { ProgressView().controlSize(.small); Text("Waiting for provider confirmation…") }
                } else if let outcome = library.expandedOutcome(for: confirmedID) {
                    switch outcome {
                        case .sent(let receipt):
                            Label(receipt.title, systemImage: "checkmark.circle.fill")
                            Text("Receipt: " + receipt.remoteID).font(.caption.monospaced()).textSelection(.enabled)
                            if let link = receipt.link { Link("Open verified item", destination: link) }
                        case .uncertain:
                            Text("The provider did not confirm the outcome. Check the destination before retrying; the write may already have occurred. Chipmunk never retries automatically.").foregroundStyle(.orange)
                        case .notSent:
                            Text("No mutation request was dispatched. Verify account, destination, permissions or receipt storage before reviewing again.")
                    }
                } else {
                    Text("This action’s receipt is no longer retained. Check the provider before retrying; no other action’s receipt is shown here.").foregroundStyle(.orange)
                }
            } else if !inScope {
                Text("The active project or connection changed. Close and restart the review.")
            } else if !library.canExpandedWrite(kind) {
                Text("Allow this action in this project? Every exact write still requires separate confirmation. No permissions are requested from the provider.")
                Text(kind.permission).foregroundStyle(Color.readableSecondary)
                Button("Allow reviewed action in project") { library.setExpandedWriteAllowed(true, kind: kind, project: project) }
                    .buttonStyle(ActionStyle(.primary))
            } else if let preview = library.expandedPreview, preview.id == previewID, preview.draft.kind == kind, preview.project == project {
                Text("Review the exact write").font(.headline)
                Text(verbatim: preview.target.account).textSelection(.enabled)
                Text(verbatim: preview.target.destination).font(.headline)
                Text(verbatim: preview.target.targetID).font(.caption.monospaced()).textSelection(.enabled)
                Text(preview.target.audience).foregroundStyle(Color.readableSecondary)
                if !preview.draft.title.isEmpty { Text(verbatim: preview.draft.title).fontWeight(.semibold) }
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(verbatim: preview.draft.body).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                        if kind == .slackPost && preview.draft.slackWireText != preview.draft.body {
                            Text("Slack literal-text wire value (special characters encoded)").font(.caption).foregroundStyle(Color.readableSecondary)
                            Text(verbatim: preview.draft.slackWireText).font(.caption.monospaced()).textSelection(.enabled)
                        }
                    }
                }.frame(minHeight: 100, maxHeight: 240)
                Text("This makes an external change and may notify other people. Confirm once within five minutes.")
                    .foregroundStyle(Color.readableSecondary)
                HStack {
                    Button("Edit") { discardOwnPreview() }.buttonStyle(ActionStyle())
                    Spacer()
                    Button(kind.title + " now") {
                        if inScope, library.confirmExpandedWrite(preview.id, sourceAuthorized: { @MainActor @Sendable in originIsCurrent() }) {
                            confirmedID = preview.id
                            previewID = nil
                        } else {
                            error = library.providerWriteBlockedMessage ?? "Review expired or access changed."
                            discardOwnPreview()
                        }
                    }.buttonStyle(ActionStyle(.primary))
                }
            } else {
                if kind == .gmailSend { TextField("Exact sender mailbox", text: $mailbox).workspaceField() }
                if source != nil {
                    Text(verbatim: target).font(.callout.monospaced()).textSelection(.enabled)
                } else {
                    TextField(kind.targetLabel, text: $target).workspaceField()
                }
                if kind == .gmailSend || kind == .linearIssue { TextField(kind == .gmailSend ? "Subject" : "Issue title", text: $title).workspaceField() }
                Text((kind == .gmailSend || kind == .slackPost ? "Plain text" : "Reviewed text · provider may render Markdown") + " · up to " + (kind == .slackPost ? "3000 bytes" : "16 KiB")).font(.caption)
                TextEditor(text: $text).frame(height: 135).border(Color.secondary.opacity(0.3))
                HStack {
                    if preflightTask != nil { ProgressView().controlSize(.small); Text("Verifying account and destination…") }
                    Spacer()
                    Button("Verify destination and review…") {
                        guard preflightTask == nil, inScope else { return }
                        error = nil
                        let draft = PluginExpandedWriteDraft(kind: kind, target: target, mailbox: mailbox, title: title, body: text)
                        preflightTask = Task {
                            defer { preflightTask = nil }
                            do {
                                let prepared = try await library.prepareExpandedWrite(draft, source: source, sourceAuthorized: { @MainActor @Sendable in originIsCurrent() })
                                if Task.isCancelled || !inScope { library.discardExpandedWritePreview(prepared.id) }
                                else { previewID = prepared.id }
                            }
                            catch { if !Task.isCancelled { self.error = error.localizedDescription } }
                        }
                    }.buttonStyle(ActionStyle(.primary)).disabled(preflightTask != nil || library.expandedPreparing || library.expandedSending)
                }
            }
            if let error { Text(error).foregroundStyle(.orange) }
            Divider()
            HStack {
                if inScope && library.canExpandedWrite(kind) && !library.expandedSending {
                    Button("Revoke this action") { library.setExpandedWriteAllowed(false, kind: kind, project: project) }
                        .buttonStyle(ActionStyle(.quiet))
                }
                Spacer()
                Button(confirmedID != nil ? "Done" : "Cancel") { preflightTask?.cancel(); discardOwnPreview(); dismiss() }.buttonStyle(ActionStyle())
            }
        }.padding(24).frame(width: 540)
            .onDisappear { preflightTask?.cancel(); discardOwnPreview() }
    }

    private func discardOwnPreview() {
        if let previewID { library.discardExpandedWritePreview(previewID) }
        previewID = nil
    }
}
