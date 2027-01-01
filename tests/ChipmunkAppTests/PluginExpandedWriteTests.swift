import Foundation
import Testing
@testable import ChipmunkApp

private actor ExpandedFixture {
    let draft: PluginExpandedWriteDraft
    nonisolated let mutationWitness = TestProviderMutationWitness()
    var writes = 0
    var requests: [String] = []
    var readbackMismatch = false
    var sentryUnidentified = false
    var sentryReadOnly = false
    enum GmailDuplicateFault:Equatable,Sendable {case profile,creation,readback}
    var gmailDuplicate:GmailDuplicateFault?
    func setGmailDuplicate(_ fault:GmailDuplicateFault){gmailDuplicate=fault}
    var gmailSentDraftLabel = false
    var gmailSentWrongText = false
    func setGmailSentFault(draftLabel: Bool) {
        gmailSentDraftLabel = draftLabel
        gmailSentWrongText = !draftLabel
    }
    var slackScopes: Set<String>? = ["chat:write", "channels:history"]
    var slackShared = false
    func setSlackScopes(_ scopes: Set<String>?) { slackScopes = scopes }
    func makeSlackShared() { slackShared = true }
    func makeReadbackMismatch() { readbackMismatch = true }
    func disableSentryActor() { sentryUnidentified = true }
    func removeSentryWriteScope() { sentryReadOnly = true }
    init(_ draft: PluginExpandedWriteDraft) { self.draft = draft }

    func cli(_ args: [String]) throws -> String {
        requests.append(args.joined(separator: " "))
        guard args == ["auth", "token", "--hostname", "github.com", "--user", "fixture-user", "--no-refresh"] else {
            throw PluginIssue.invalidResponse
        }
        return "fixture-bound-token\n"
    }

    func http(_ request: URLRequest) throws -> PluginHTTP.Response {
        guard let url = request.url, url.scheme == "https",
              request.value(forHTTPHeaderField: "Authorization") != nil else { throw PluginIssue.invalidResponse }
        requests.append((request.httpMethod ?? "") + " " + url.absoluteString)
        let body = (request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
        let response: Any
        switch (url.host, url.path) {
        case ("api.github.com", "/user"):
            guard request.httpMethod == "GET", request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-bound-token" else { throw PluginIssue.invalidResponse }
            response = ["login":"fixture-user", "id": 1234]
        case ("api.github.com", "/repos/demo/sample/issues/7"):
            guard request.httpMethod == "GET", request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-bound-token" else { throw PluginIssue.invalidResponse }
            response = ["number":7,"title":"Sample issue","repository_url":"https://api.github.com/repos/demo/sample"]
        case ("api.github.com", "/repos/demo/sample/issues/7/comments"), ("api.github.com", "/repos/demo/sample/issues/comments/42"):
            guard request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-bound-token" else { throw PluginIssue.invalidResponse }
            if request.httpMethod == "POST" {
                try mutationWitness.consume()
                writes += 1
                guard url.path == "/repos/demo/sample/issues/7/comments", body["body"] as? String == draft.body else { throw PluginIssue.invalidResponse }
            } else { guard request.httpMethod == "GET", url.path == "/repos/demo/sample/issues/comments/42" else { throw PluginIssue.invalidResponse } }
            response = ["id": 42, "body": draft.body, "user": ["login":"fixture-user", "id": 1234],
                        "html_url":"https://github.com/demo/sample/issues/7#issuecomment-42", "issue_url":"https://api.github.com/repos/demo/sample/issues/7"]
        case ("gmail.googleapis.com", "/gmail/v1/users/sender@example.com/profile"):
            if gmailDuplicate == .profile {
                return .init(data:Data(#"{"emailAddress":"different@example.com","email\u0041ddress":"sender@example.com"}"#.utf8))
            }
            response = ["emailAddress":"sender@example.com"]
        case ("gmail.googleapis.com", "/gmail/v1/users/sender@example.com/messages/send"):
            try mutationWitness.consume()
            writes += 1
            guard request.httpMethod == "POST", body["raw"] as? String == PluginGmailDraft.base64URL(draft.gmail.mime) else { throw PluginIssue.invalidResponse }
            if gmailDuplicate == .creation {return .init(data:Data(#"{"id":"other","\u0069d":"msg123"}"#.utf8))}
            response = ["id":"msg123"]
        case ("gmail.googleapis.com", "/gmail/v1/users/sender@example.com/messages/msg123"):
            if gmailDuplicate == .readback {
                let raw=PluginGmailDraft.base64URL(draft.gmail.mime)
                return .init(data:Data((#"{"id":"msg123","labelIds":["SENT"],"raw":"bad","r\u0061w":""#+raw+#""}"#).utf8))
            }
            let returned = gmailSentWrongText ? PluginGmailDraft(mailbox:draft.gmail.mailbox,to:draft.gmail.to,
                subject:draft.gmail.subject,body:draft.gmail.body + " changed") : draft.gmail
            response = ["id":"msg123", "labelIds":gmailSentDraftLabel ? ["SENT","DRAFT"] : ["SENT"], "raw":PluginGmailDraft.base64URL(returned.mime)]
        case ("slack.com", "/api/auth.test"):
            response = ["ok":true,"user_id":"U123","team_id":"T123","team":"Fixture","user":"fixture-user"]
        case ("slack.com", "/api/conversations.info"):
            guard url.query == "channel=C123" else { throw PluginIssue.invalidResponse }
            response = ["ok":true, "channel":["id":"C123","name":"project","is_member":true,"is_archived":false,"is_private":false,"is_channel":true,"is_group":false,"is_im":false,"is_mpim":false,"is_shared":slackShared,"is_ext_shared":false,"is_org_shared":false,"is_pending_ext_shared":false]]
        case ("slack.com", "/api/chat.postMessage"):
            try mutationWitness.consume()
            writes += 1
            guard body["channel"] as? String == "C123", body["text"] as? String == draft.slackWireText,
                  body["unfurl_links"] as? Bool == false, body["unfurl_media"] as? Bool == false,
                  body["link_names"] as? Bool == false, body["parse"] as? String == "none",
                  body["mrkdwn"] as? Bool == false, body["thread_ts"] == nil else { throw PluginIssue.invalidResponse }
            response = ["ok":true,"channel":"C123","ts":"123456.0001","message":["user":"U123","text":draft.slackWireText]]
        case ("slack.com", "/api/conversations.history"):
            guard let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
                  Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") }) == ["channel":"C123","oldest":"123456.0001","latest":"123456.0001","inclusive":"true","limit":"1"] else { throw PluginIssue.invalidResponse }
            response = ["ok":true, "messages":[["type":"message", "ts":readbackMismatch ? "123456.0002" : "123456.0001", "user":"U123", "text":draft.slackWireText]]]
        case ("api.linear.app", "/graphql"):
            guard request.value(forHTTPHeaderField: "Authorization") == "fixture-token",
                  let query = body["query"] as? String, let variables = body["variables"] as? [String: Any] else { throw PluginIssue.invalidResponse }
            if query.hasPrefix("mutation") {
                try mutationWitness.consume()
                writes += 1
                guard let input = variables["input"] as? [String:String],
                      input == ["teamId":draft.target,"title":draft.title,"description":draft.body] else { throw PluginIssue.invalidResponse }
                response = ["data":["issueCreate":["success":true,"issue":[
                    "id":"12345678-1234-1234-1234-123456789abc","title":draft.title,"description":draft.body,
                    "url":"https://linear.app/fixture/issue/T-1/sample","team":["id":draft.target],"creator":["id":"actor123"]
                ]]]]
            } else if query.contains("issue(id: $id)") {
                guard variables["id"] as? String == "12345678-1234-1234-1234-123456789abc" else { throw PluginIssue.invalidResponse }
                response = ["data":["issue":[
                    "id":"12345678-1234-1234-1234-123456789abc", "title":draft.title, "description":draft.body,
                    "url":"https://linear.app/fixture/issue/T-1/sample", "team":["id":draft.target],
                    "creator":["id":readbackMismatch ? "different-actor" : "actor123"]
                ]]]
            } else {
                response = ["data":["viewer":["id":"actor123","name":"Fixture User"],"team":["id":draft.target,"name":"Team","key":"T"]]]
            }
        case ("sentry.io", "/api/0/"), ("sentry.io", "/api/0"):
            guard request.httpMethod == "GET" else { throw PluginIssue.invalidResponse }
            let user: Any = sentryUnidentified ? NSNull() : ["id":"9001","kind":"user","name":"Fixture User","isActive":true,"isSuspended":false] as [String: Any]
            response = ["auth":["scopes":sentryReadOnly ? ["event:read"] : ["event:write"]], "user":user]
        case ("sentry.io", "/api/0/organizations/demo/issues/123/"), ("sentry.io", "/api/0/organizations/demo/issues/123"):
            response = ["id":"123","shortId":"DEMO-12","title":"Fixture issue","project":["slug":"fixture"]]
        case ("sentry.io", "/api/0/organizations/demo/issues/123/notes/"), ("sentry.io", "/api/0/organizations/demo/issues/123/notes"):
            if request.httpMethod == "POST" {
                try mutationWitness.consume()
                writes += 1
                guard body["text"] as? String == draft.body, body["mentions"] as? [String] == [] else { throw PluginIssue.invalidResponse }
                response = ["id":"42","commentId":"42","type":"note","user":["id":"9001","kind":"user"],"data":["text":draft.body,"comment_id":42]]
            } else {
                guard request.httpMethod == "GET", url.query == nil else { throw PluginIssue.invalidResponse }
                let unrelated: [String: Any] = ["id":"41","commentId":"41","type":"note","user":NSNull(),"data":["text":"Unrelated existing note","comment_id":41]]
                let exact: [String: Any] = ["id":"42","commentId":"42","type":"note","user":["id":readbackMismatch ? "9002" : "9001","kind":"user"],"data":["text":draft.body,"comment_id":42]]
                response = [unrelated, exact]
            }
        default: throw PluginIssue.invalidResponse
        }
        return .init(data: try JSONSerialization.data(withJSONObject: response), slackOAuthScopes: url.host == "slack.com" ? slackScopes : nil)
    }
}

@MainActor
struct PluginExpandedWriteTests {
    private func draft(_ kind: PluginWriteKind) -> PluginExpandedWriteDraft {
        switch kind {
        case .githubComment: return .init(kind: kind, target: "demo/sample#7", mailbox: "", title: "", body: "Reviewed GitHub comment")
        case .gmailSend: return .init(kind: kind, target: "receiver@example.com", mailbox: "sender@example.com", title: "Subject", body: "Exact mail text")
        case .slackPost: return .init(kind: kind, target: "C123", mailbox: "", title: "", body: "Exact channel text")
        case .linearIssue: return .init(kind: kind, target: "11111111-1111-1111-1111-111111111111", mailbox: "", title: "Real issue", body: "Exact description")
        case .sentryComment: return .init(kind: kind, target: "123", mailbox: "", title: "", body: "Reviewed Sentry note")
        }
    }

    private func account(_ kind: PluginWriteKind) -> PluginAccount {
        var account = PluginAccount(kind.plugin)
        account.method = kind == .githubComment ? .cli : .token
        account.cliLogin = "fixture-user"
        account.cliUserID = 1234
        account.token = "fixture-token"
        account.organization = "demo"
        return account
    }

    @Test func everyAdapterVerifiesDestinationThenWritesOnceAndReturnsReceipt() async throws {
        for kind in PluginWriteKind.allCases {
            let draft = draft(kind), account = account(kind), fixture = ExpandedFixture(draft)
            do {
                let target = try await PluginExpandedTransport.preflight(account, draft: draft,
                    http: { try await fixture.http($0) }, execute: { try await fixture.cli($0) })
                #expect(await fixture.writes == 0)
                let receipt = try await PluginExpandedTransport.write(account, draft: draft, target: target,
                    http: { try await fixture.http($0) }, execute: { try await fixture.cli($0) },
                    beforeMutation: { fixture.mutationWitness.open() })
                #expect(await fixture.writes == 1)
                #expect(fixture.mutationWitness.openCount == 1 && fixture.mutationWitness.mutationCount == 1)
                #expect(receipt.matches(draft, target: target))
            } catch {
                Issue.record("\(kind.rawValue): \(error.localizedDescription). Synthetic requests: \(await fixture.requests)")
            }
        }
    }

    @Test func gmailSentReadbackRequiresExactSingleMessageNotDraftOrDifferentText() async throws {
        for draftLabel in [true,false] {
            let request = draft(.gmailSend), connection = account(.gmailSend), fixture = ExpandedFixture(request)
            let reviewed = try await PluginExpandedTransport.preflight(connection,draft:request,http:{try await fixture.http($0)})
            await fixture.setGmailSentFault(draftLabel:draftLabel)
            await #expect(throws: PluginIssue.self) {
                try await PluginExpandedTransport.write(connection,draft:request,target:reviewed,http:{try await fixture.http($0)},beforeMutation:{fixture.mutationWitness.open()})
            }
            #expect(await fixture.writes == 1)
            #expect(fixture.mutationWitness.mutationCount == 1)
        }
    }

    @Test func slackRequiresExistingHistoryScopeAndNonsharedChannelBeforeMutation() async throws {
        for scopes: Set<String>? in [nil, ["chat:write"], ["channels:history"], ["chat:write", "groups:history"]] {
            let draft = draft(.slackPost), account = account(.slackPost), fixture = ExpandedFixture(draft)
            await fixture.setSlackScopes(scopes)
            await #expect(throws: PluginIssue.self) {
                try await PluginExpandedTransport.preflight(account, draft: draft, http: { try await fixture.http($0) })
            }
            #expect(await fixture.writes == 0)
        }
        let draft = draft(.slackPost), account = account(.slackPost), shared = ExpandedFixture(draft)
        await shared.makeSlackShared()
        await #expect(throws: PluginIssue.self) {
            try await PluginExpandedTransport.preflight(account, draft: draft, http: { try await shared.http($0) })
        }
        #expect(await shared.writes == 0)
        #expect(PluginHTTP.slackScopes("chat:write,channels:history") == ["chat:write","channels:history"])
        #expect(PluginHTTP.slackScopes("chat:write,,channels:history") == nil)
        #expect(PluginHTTP.slackScopes("chat:write,channels:history\nmalicious") == nil)
    }

    @Test func slackEscapesLiteralMentionAndReadsOnlyExactTimestamp() async throws {
        let draft = PluginExpandedWriteDraft(kind: .slackPost, target: "C123", mailbox: "", title: "", body: "Literal <@U123> & <https://example.test> not a mention")
        #expect(draft.slackWireText == "Literal &lt;@U123&gt; &amp; &lt;https://example.test&gt; not a mention")
        let oversized = PluginExpandedWriteDraft(kind: .slackPost, target: "C123", mailbox: "", title: "", body: String(repeating: "&", count: 1000))
        #expect(throws: PluginIssue.self) { try oversized.validate() }
        let account = account(.slackPost), fixture = ExpandedFixture(draft)
        let target = try await PluginExpandedTransport.preflight(account, draft: draft, http: { try await fixture.http($0) })
        let receipt = try await PluginExpandedTransport.write(account, draft: draft, target: target, http: { try await fixture.http($0) }, beforeMutation: { fixture.mutationWitness.open() })
        #expect(receipt.remoteID == "123456.0001")
        #expect(await fixture.writes == 1)
        #expect(await fixture.requests.filter { $0.contains("conversations.history") }.count == 1)
        let bad = ExpandedFixture(draft)
        let original = try await PluginExpandedTransport.preflight(account, draft: draft, http: { try await bad.http($0) })
        await bad.makeReadbackMismatch()
        await #expect(throws: PluginIssue.self) {
            try await PluginExpandedTransport.write(account, draft: draft, target: original, http: { try await bad.http($0) }, beforeMutation: { bad.mutationWitness.open() })
        }
        #expect(await bad.writes == 1)
        #expect(await bad.requests.filter { $0.contains("conversations.history") }.count == 1)
    }

    @Test func linearAndSentryReadbackRejectDifferentActorAndNeverRetry() async throws {
        for kind in [PluginWriteKind.linearIssue, .sentryComment] {
            let draft = draft(kind), account = account(kind), fixture = ExpandedFixture(draft)
            let target = try await PluginExpandedTransport.preflight(account, draft: draft, http: { try await fixture.http($0) })
            await fixture.makeReadbackMismatch()
            await #expect(throws: PluginIssue.self) {
                try await PluginExpandedTransport.write(account, draft: draft, target: target, http: { try await fixture.http($0) }, beforeMutation: { fixture.mutationWitness.open() })
            }
            #expect(await fixture.writes == 1)
            #expect(fixture.mutationWitness.mutationCount == 1)
        }
    }

    @Test func unidentifiedOrReadOnlySentryTokenFailsBeforeAnyMutation() async throws {
        for unidentified in [true, false] {
            let draft = draft(.sentryComment), account = account(.sentryComment), fixture = ExpandedFixture(draft)
            if unidentified { await fixture.disableSentryActor() } else { await fixture.removeSentryWriteScope() }
            await #expect(throws: PluginIssue.self) {
                try await PluginExpandedTransport.preflight(account, draft: draft, http: { try await fixture.http($0) })
            }
            #expect(await fixture.writes == 0)
            #expect(fixture.mutationWitness.openCount == 0)
        }
    }

    @Test func deniedMutationGateStopsAllFiveActualAdaptersAfterPreflight() async throws {
        for kind in PluginWriteKind.allCases {
            let draft = draft(kind), account = account(kind), fixture = ExpandedFixture(draft)
            let current = try await PluginExpandedTransport.preflight(account, draft: draft,
                http: { try await fixture.http($0) }, execute: { try await fixture.cli($0) })
            await #expect(throws: PluginIssue.self) {
                try await PluginExpandedTransport.write(account, draft: draft, target: current,
                    http: { try await fixture.http($0) }, execute: { try await fixture.cli($0) }, beforeMutation: { throw PluginIssue.expired })
            }
            #expect(await fixture.writes == 0)
            #expect(fixture.mutationWitness.mutationCount == 0)
        }
    }

    @Test func changedDestinationNeverDispatchesAndTargetsAreStrict() async throws {
        let draft = draft(.slackPost), account = account(.slackPost), fixture = ExpandedFixture(draft)
        let target = try await PluginExpandedTransport.preflight(account, draft: draft, http: { try await fixture.http($0) })
        let altered = PluginWriteTarget(account: target.account, destination: "Other channel", identity: target.identity,
                                        targetID: target.targetID, audience: target.audience)
        await #expect(throws: PluginIssue.self) {
            try await PluginExpandedTransport.write(account, draft: draft, target: altered, http: { try await fixture.http($0) }, beforeMutation: { fixture.mutationWitness.open() })
        }
        #expect(await fixture.writes == 0)
        #expect(fixture.mutationWitness.openCount == 0)
        #expect(throws: PluginIssue.self) {
            try PluginExpandedWriteDraft(kind: .slackPost, target: "D123", mailbox: "", title: "", body: "No DM").validate()
        }
        #expect(throws: PluginIssue.self) {
            try PluginExpandedWriteDraft(kind: .githubComment, target: "demo/sample#7/../x", mailbox: "", title: "", body: "No path").validate()
        }
        #expect(throws: PluginIssue.self) {
            try PluginExpandedWriteDraft(kind: .gmailSend, target: "a@example.com\nBcc:b@example.com", mailbox: "sender@example.com", title: "Subject", body: "No hidden recipient").validate()
        }
    }

    @Test func ambiguousGmailSendIdentityOrReceiptCannotProduceSuccessOrRetry() async throws {
        for fault:ExpandedFixture.GmailDuplicateFault in [.profile,.creation,.readback] {
            let draft=draft(.gmailSend), account=account(.gmailSend), fixture=ExpandedFixture(draft)
            await fixture.setGmailDuplicate(fault)
            let library=PluginLibrary(connector:{$0},expandedPreflight:{ account,draft in
                try await PluginExpandedTransport.preflight(account,draft:draft,http:{try await fixture.http($0)})
            },gatedExpandedWriter:{ account,draft,target,gate in
                try await PluginExpandedTransport.write(account,draft:draft,target:target,http:{try await fixture.http($0)},
                    beforeMutation:{try gate();fixture.mutationWitness.open()})
            })
            try await library.connect(account,remember:false)
            let project=UUID();library.activateProject(project)
            library.setAllowed(true,plugin:.gmail,project:project);library.setExpandedWriteAllowed(true,kind:.gmailSend,project:project)
            if fault == .profile {
                await #expect(throws:PluginIssue.self){try await library.prepareExpandedWrite(draft)}
                #expect(library.providerWriteJournal.records.isEmpty)
                #expect(await fixture.writes==0)
            } else {
                let preview=try await library.prepareExpandedWrite(draft)
                #expect(library.confirmExpandedWrite(preview.id))
                for _ in 0..<100 where library.isExpandedSending(preview.id) {try await Task.sleep(for:.milliseconds(10))}
                try #require(!library.expandedSending)
                #expect(library.expandedOutcome(for:preview.id) == .uncertain)
                #expect(library.providerWriteJournal.records.first?.state == .uncertain)
                #expect(await fixture.writes==1)
                #expect(!library.confirmExpandedWrite(preview.id))
            }
            #expect(fixture.mutationWitness.mutationCount==(fault == .profile ? 0 : 1))
        }
    }

    @Test func overlappingSheetsKeepOnlyTheirOwnReviewAndReceipt() async throws {
        let first = draft(.gmailSend)
        let next = PluginExpandedWriteDraft(kind: .gmailSend, target: "second@example.com", mailbox: first.mailbox,
                                            title: "Second", body: "Independent second sheet")
        let library = PluginLibrary(connector: { $0 }, expandedPreflight: { _, draft in
            PluginWriteTarget(account: draft.mailbox, destination: draft.target, identity: draft.mailbox,
                              targetID: draft.target, audience: "One recipient")
        }, expandedWriter: { _, draft, target in
            PluginExpandedWriteReceipt(kind: draft.kind, targetID: target.targetID, remoteID: draft.target,
                                       title: "Verified", link: nil)
        })
        try await library.connect(account(.gmailSend), remember: false)
        let project = UUID()
        library.activateProject(project)
        library.setAllowed(true, plugin: .gmail, project: project)
        library.setExpandedWriteAllowed(true, kind: .gmailSend, project: project)
        let stale = try await library.prepareExpandedWrite(first)
        let secondPreview = try await library.prepareExpandedWrite(next)
        library.discardExpandedWritePreview(stale.id)
        #expect(library.expandedPreview?.id == secondPreview.id)
        #expect(!library.confirmExpandedWrite(stale.id))
        #expect(library.confirmExpandedWrite(secondPreview.id))
        #expect(library.isExpandedSending(secondPreview.id))
        #expect(!library.isExpandedSending(stale.id))
        for _ in 0..<100 where library.isExpandedSending(secondPreview.id) { try await Task.sleep(for: .milliseconds(10)) }
        guard case .sent(let secondReceipt) = library.expandedOutcome(for: secondPreview.id) else {
            Issue.record("Expected second sheet receipt"); return
        }
        #expect(secondReceipt.targetID == next.target)
        #expect(library.expandedOutcome(for: stale.id) == nil)
        let firstPreview = try await library.prepareExpandedWrite(first)
        #expect(library.expandedOutcome(for: secondPreview.id) == .sent(secondReceipt))
        #expect(library.confirmExpandedWrite(firstPreview.id))
        #expect(library.isExpandedSending(firstPreview.id))
        #expect(!library.isExpandedSending(secondPreview.id))
        for _ in 0..<100 where library.isExpandedSending(firstPreview.id) { try await Task.sleep(for: .milliseconds(10)) }
        guard case .sent(let firstReceipt) = library.expandedOutcome(for: firstPreview.id) else {
            Issue.record("Expected first sheet receipt"); return
        }
        #expect(firstReceipt.targetID == first.target)
        #expect(library.expandedOutcome(for: secondPreview.id) == .sent(secondReceipt))
        #expect(library.expandedOutcome(for: stale.id) == nil)
        // Eviction never substitutes a different action’s receipt for an
        // older one, even with a long-lived review sheet still open.
        var mostRecent = firstPreview.id
        for _ in 0..<32 {
            let preview = try await library.prepareExpandedWrite(first)
            #expect(library.confirmExpandedWrite(preview.id))
            for _ in 0..<100 where library.isExpandedSending(preview.id) { try await Task.sleep(for: .milliseconds(1)) }
            mostRecent = preview.id
        }
        #expect(library.expandedOutcome(for: secondPreview.id) == nil)
        #expect(library.expandedOutcome(for: firstPreview.id) == nil)
        #expect(library.expandedOutcome(for: mostRecent) == .sent(firstReceipt))
        library.activateProject(UUID())
        #expect(library.expandedOutcome(for:mostRecent) == nil)
        library.activateProject(project)
        #expect(library.expandedOutcome(for:mostRecent) == nil)
    }

    @Test func separateGrantPreviewAndOneShotDispatchAcrossKinds() async throws {
        let draft = draft(.gmailSend), account = account(.gmailSend), fixture = ExpandedFixture(draft)
        let library = PluginLibrary(connector: { $0 },
            expandedPreflight: { try await PluginExpandedTransport.preflight($0, draft: $1, http: { try await fixture.http($0) }) },
            gatedExpandedWriter: { account, draft, target, gate in
                try await PluginExpandedTransport.write(account, draft: draft, target: target, http: { try await fixture.http($0) }, beforeMutation: { try gate(); fixture.mutationWitness.open() })
            })
        try await library.connect(account, remember: false)
        let project = UUID()
        library.activateProject(project)
        library.setAllowed(true, plugin: .gmail, project: project)
        library.setGmailDraftAllowed(true, project: project)
        // Draft permission is not send permission.
        await #expect(throws: PluginIssue.self) { try await library.prepareExpandedWrite(draft) }
        library.setExpandedWriteAllowed(true, kind: .gmailSend, project: project)
        let stale = try await library.prepareExpandedWrite(draft)
        library.activateProject(UUID())
        library.activateProject(project)
        #expect(!library.confirmExpandedWrite(stale.id))
        let before = try await library.prepareExpandedWrite(draft)
        library.setExpandedWriteAllowed(false, kind: .gmailSend, project: project)
        library.setExpandedWriteAllowed(true, kind: .gmailSend, project: project)
        #expect(!library.confirmExpandedWrite(before.id))
        #expect(await fixture.writes == 0)
        let preview = try await library.prepareExpandedWrite(draft)
        #expect(library.confirmExpandedWrite(preview.id))
        #expect(!library.confirmExpandedWrite(preview.id))
        for _ in 0..<100 where library.expandedSending { try await Task.sleep(for: .milliseconds(10)) }
        guard case .sent = library.expandedOutcome(for: preview.id) else { Issue.record("Expected verified send receipt"); return }
        #expect(await fixture.writes == 1)
        #expect(!library.confirmExpandedWrite(preview.id))
        library.revoke(.gmail, project: project)
        library.setAllowed(true, plugin: .gmail, project: project)
        #expect(!library.canExpandedWrite(.gmailSend))
    }
}
