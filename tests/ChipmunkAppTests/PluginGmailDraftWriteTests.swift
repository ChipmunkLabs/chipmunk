import Foundation
import Testing
@testable import ChipmunkApp

private actor DraftRecorder {
    var requests: [URLRequest] = []
    nonisolated let mutationWitness = TestProviderMutationWitness()
    enum DuplicateFault:Equatable,Sendable {case profile,creation,readback}
    private var duplicate:DuplicateFault?
    func setDuplicate(_ fault:DuplicateFault){duplicate=fault}
    private var profileEmail: String?
    func setProfileEmail(_ email: String) { profileEmail = email }
    var writes: [PluginGmailDraft] = []
    private var delay: Bool
    private var blocked: CheckedContinuation<Void, Never>?
    var isBlocked: Bool { blocked != nil }
    func release() { blocked?.resume(); blocked = nil }
    let draft: PluginGmailDraft
    init(_ draft: PluginGmailDraft, delay: Bool = false) { self.draft = draft; self.delay = delay }

    func send(_ request: URLRequest) async throws -> Data {
        requests.append(request)
        let json: [String: Any]
        guard request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-token" else { throw PluginIssue.invalidResponse }
        if request.httpMethod == "POST" {
            try mutationWitness.consume()
            if duplicate == .creation {
                return Data(#"{"id":"draft_123","message":{"id":"other","\u0069d":"message_456"}}"#.utf8)
            }
            json = ["id": "draft_123", "message": ["id": "message_456"]]
        } else if request.url?.path.hasSuffix("/profile") == true {
            if duplicate == .profile {
                return Data((#"{"emailAddress":"different@example.test","email\u0041ddress":""#+draft.mailbox+#""}"#).utf8)
            }
            json = ["emailAddress": profileEmail ?? draft.mailbox]
        } else {
            if duplicate == .readback {
                let raw=PluginGmailDraft.base64URL(draft.mime)
                return Data((#"{"id":"draft_123","message":{"id":"message_456","labelIds":["DRAFT"],"raw":"bad","r\u0061w":""#+raw+#""}}"#).utf8)
            }
            json = ["id": "draft_123", "message": ["id": "message_456", "labelIds": ["DRAFT"],
                                                   "raw": PluginGmailDraft.base64URL(draft.mime)]]
        }
        return try JSONSerialization.data(withJSONObject: json)
    }

    func write(_ account: PluginAccount, _ draft: PluginGmailDraft) async throws -> PluginGmailDraftReceipt {
        writes.append(draft)
        if delay {
            delay = false
            await withCheckedContinuation { blocked = $0 }
        }
        return .init(id: "draft_123", message: .init(id: "message_456", labelIds: ["DRAFT"], raw: PluginGmailDraft.base64URL(draft.mime)))
    }
}

@MainActor
struct PluginGmailDraftWriteTests {
    let draft = PluginGmailDraft(mailbox: "person@example.test", to: "other@example.test",
                                 subject: "안녕하세요. Test", body: "Hi\nRegards\n")

    private func account(_ method: PluginMethod = .token) -> PluginAccount {
        var a = PluginAccount(.gmail)
        a.method = method
        a.token = "fixture-token"
        return a
    }

    private func library(_ recorder: DraftRecorder, method: PluginMethod = .token) async throws -> PluginLibrary {
        let lib = PluginLibrary(connector: { $0 }, gmailDraftWriter: { account, draft in try await recorder.write(account, draft) })
        try await lib.connect(account(method), remember: false)
        return lib
    }

    private func finish(_ lib: PluginLibrary) async throws {
        for _ in 0..<100 where lib.gmailDraftSending { try await Task.sleep(for: .milliseconds(10)) }
        try #require(!lib.gmailDraftSending)
    }

    @Test func fixedRESTDraftEndpointsAndExactMimeAreVerified() async throws {
        let recorder = DraftRecorder(draft)
        let receipt = try await PluginTools.createGmailDraft(account(), draft: draft, transport: { try await recorder.send($0) }, beforeMutation: { recorder.mutationWitness.open() })
        #expect(receipt.matches(draft))
        let calls = await recorder.requests
        #expect(calls.map(\.httpMethod) == ["GET", "POST", "GET"])
        #expect(recorder.mutationWitness.openCount == 1 && recorder.mutationWitness.mutationCount == 1)
        #expect(calls.first?.url?.host == "gmail.googleapis.com")
        #expect(calls.first?.url?.path == "/gmail/v1/users/person@example.test/profile")
        #expect(calls[1].url?.path == "/gmail/v1/users/person@example.test/drafts")
        #expect(calls.last?.url?.path == "/gmail/v1/users/person@example.test/drafts/draft_123")
        #expect(calls.last?.url?.query == "format=raw")
        let bytes = try #require(calls[1].httpBody)
        let json = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        let message = try #require(json["message"] as? [String: Any])
        let raw = try #require(message["raw"] as? String)
        #expect(draft.matches(raw: raw))
        #expect(calls.allSatisfy { $0.url?.path.contains("/send") == false })
        let changed = PluginGmailDraft(mailbox: draft.mailbox, to: "different@example.test", subject: draft.subject, body: draft.body)
        #expect(!receipt.matches(changed))
        let sent = PluginGmailDraftReceipt(id: receipt.id, message: .init(id: receipt.message.id, labelIds: ["SENT"], raw: receipt.message.raw))
        #expect(!sent.matches(draft))
        #expect(throws: PluginIssue.self) { try draft.request(account(), id: "../send") }
        #expect(throws: PluginIssue.self) { try draft.request(account(.browser)) }
        let injection = PluginGmailDraft(mailbox: draft.mailbox, to: draft.to + "\r\nBcc: attack@example.test", subject: "Okay", body: "")
        #expect(throws: PluginIssue.self) { try injection.request(account()) }
        let subjectInjection = PluginGmailDraft(mailbox: draft.mailbox, to: draft.to, subject: "Okay\nBcc: attack@example.test", body: "")
        #expect(throws: PluginIssue.self) { try subjectInjection.request(account()) }
    }

    @Test func gmailReadbackRejectsCanonicalEquivalentButDifferentTextAndAlternateMimeOrResentRecipient() throws {
        let reviewed = PluginGmailDraft(mailbox: "sender@example.test", to: "reader@example.test", subject: "Café", body: "é\nExact")
        let changedSubject = PluginGmailDraft(mailbox: reviewed.mailbox, to: reviewed.to, subject: "Cafe\u{301}", body: reviewed.body)
        let changedBody = PluginGmailDraft(mailbox: reviewed.mailbox, to: reviewed.to, subject: reviewed.subject, body: "e\u{301}\nExact")
        #expect(reviewed.subject == changedSubject.subject && reviewed.body == changedBody.body)
        #expect(!reviewed.matches(raw: PluginGmailDraft.base64URL(changedSubject.mime)))
        #expect(!reviewed.matches(raw: PluginGmailDraft.base64URL(changedBody.mime)))
        let source = String(decoding: reviewed.mime, as: UTF8.self)
        func raw(_ text: String) -> String { PluginGmailDraft.base64URL(Data(text.utf8)) }
        #expect(reviewed.matches(raw: raw(source.replacingOccurrences(of: "charset=UTF-8", with: "charset=\"UTF-8\""))))
        #expect(!reviewed.matches(raw: raw(source.replacingOccurrences(of: "To: "+reviewed.to, with:"To: "+reviewed.to+"\u{2003}"))))
        #expect(!reviewed.matches(raw: raw(source.replacingOccurrences(of: "text/plain; charset", with:"text/plain;\u{2003}charset"))))
        #expect(!reviewed.matches(raw: raw(source.replacingOccurrences(of: "text/plain;", with: "text/plain-extra;"))))
        #expect(!reviewed.matches(raw: raw(source.replacingOccurrences(of: "charset=UTF-8", with: "charset=ISO-8859-1"))))
        #expect(!reviewed.matches(raw: raw("Resent-To: other@example.test\r\n" + source)))
        #expect(!reviewed.matches(raw: raw("Sender: other@example.test\r\n" + source)))
        #expect(!reviewed.matches(raw: raw("Disposition-Notification-To: other@example.test\r\n" + source)))
        #expect(!reviewed.matches(raw: raw("Mail-Followup-To: other@example.test\r\n" + source)))
        #expect(!reviewed.matches(raw: raw("Content-Disposition: attachment\r\n" + source)))
        #expect(!reviewed.matches(raw: raw("X-Foo: value\rother\r\n" + source)))
        #expect(!reviewed.matches(raw: raw("X-Unreviewed: innocent-looking\r\n" + source)))
        #expect(!reviewed.matches(raw: raw("In-Reply-To: <prior@example.test>\r\n" + source)))
        #expect(!reviewed.matches(raw: raw("X-Confirm-Reading-To: other@example.test\r\n" + source)))
        #expect(reviewed.matches(raw: raw("Message-ID: <synthetic@example.test>\r\nDate: Thu, 31 Dec 2026 00:00:00 +0000\r\n" + source)))
        #expect(!reviewed.matches(raw: raw(source.replacingOccurrences(of: "MIME-Version: 1.0", with: "MIME-Version: 2.0"))))
        #expect(!reviewed.matches(raw: raw(source + "\u{2003}")))
        let ambiguous = PluginGmailDraft(mailbox: reviewed.mailbox, to: reviewed.to, subject: "plain =?UTF-8?B?eA==?=", body: reviewed.body)
        let mixed = source.replacingOccurrences(of: #"Subject: =?UTF-8?B?Q2Fmw6k=?="#, with: "Subject: " + ambiguous.subject)
        #expect(!ambiguous.matches(raw: raw(mixed)))
        #expect(!reviewed.matches(raw: PluginGmailDraft.base64URL(reviewed.mime) + "===="))
    }

    @Test func naturalJoinedUnicodeSubjectSurvivesExactReviewedMime() throws {
        let natural="می‌روم 👨‍👩‍👧"
        let reviewed=PluginGmailDraft(mailbox:draft.mailbox,to:draft.to,subject:natural,body:draft.body)
        try reviewed.validate()
        #expect(reviewed.matches(raw:PluginGmailDraft.base64URL(reviewed.mime)))
        var lines=String(decoding:reviewed.mime,as:UTF8.self).components(separatedBy:"\r\n")
        let index=try #require(lines.firstIndex(where:{$0.hasPrefix("Subject:")}))
        #expect(natural.utf8.count<=39)
        lines[index]="Subject: "+natural
        #expect(reviewed.matches(raw:PluginGmailDraft.base64URL(Data(lines.joined(separator:"\r\n").utf8))))
        for hidden in ["bad\u{202E}","bad\u{200B}","bad\u{FEFF}"] {
            let rejected=PluginGmailDraft(mailbox:draft.mailbox,to:draft.to,subject:hidden,body:draft.body)
            #expect(throws:PluginIssue.self){try rejected.validate()}
        }
    }

    @Test func loneCRInReviewedBodyNeverRewritesBeforeMutation() throws {
        let malformed=PluginGmailDraft(mailbox:draft.mailbox,to:draft.to,subject:draft.subject,body:"first\rsecond")
        #expect(throws:PluginIssue.self){try malformed.validate()}
        #expect(!malformed.matches(raw:PluginGmailDraft.base64URL(malformed.mime)))
        let crlf=PluginGmailDraft(mailbox:draft.mailbox,to:draft.to,subject:draft.subject,body:"first\r\nsecond")
        try crlf.validate()
        #expect(crlf.matches(raw:PluginGmailDraft.base64URL(crlf.mime)))
    }

    @Test func standardMimeReencodingMustDecodeToExactReviewedUTF8WithoutAmbiguity() throws {
        let reviewed=PluginGmailDraft(mailbox:"sender@example.test",to:"reader@example.test",subject:"Café",body:"é\nExact")
        func reencoded(_ draft:PluginGmailDraft,transfer:String,subject:String,body:String) throws -> String {
            let original=String(decoding:draft.mime,as:UTF8.self)
            let divider=try #require(original.range(of:"\r\n\r\n"))
            var fields=String(original[..<divider.lowerBound]).components(separatedBy:"\r\n")
            let index=try #require(fields.firstIndex(where:{$0.hasPrefix("Subject:")}))
            fields[index]="Subject: "+subject
            fields=fields.map{$0=="Content-Transfer-Encoding: base64" ? "Content-Transfer-Encoding: "+transfer : $0}
            return PluginGmailDraft.base64URL(Data((fields.joined(separator:"\r\n")+"\r\n\r\n"+body).utf8))
        }
        let q="=?UTF-8?Q?Caf=C3=A9?="
        #expect(reviewed.matches(raw:try reencoded(reviewed,transfer:"quoted-printable",subject:q,body:"=C3=A9\r\nEx=\r\nact")))
        #expect(!reviewed.matches(raw:try reencoded(reviewed,transfer:"quoted-printable",subject:q,body:"e=CC=81\r\nExact")))
        #expect(!reviewed.matches(raw:try reencoded(reviewed,transfer:"quoted-printable",subject:q,body:"=ZZ\r\nExact")))
        #expect(!reviewed.matches(raw:try reencoded(reviewed,transfer:"quoted-printable",subject:q,body:"=C3=A9\r\nExact=")))
        #expect(!reviewed.matches(raw:try reencoded(reviewed,transfer:"quoted-printable",subject:q,body:"=C3=A9 \r\nExact")))
        #expect(!reviewed.matches(raw:try reencoded(reviewed,transfer:"quoted-printable",subject:"=?UTF-8?Q?Caf=ZZ?=",body:"=C3=A9\r\nExact")))
        #expect(!reviewed.matches(raw:try reencoded(reviewed,transfer:"quoted-printable",subject:"=?UTF-8?Q?Caf=C3?= =?UTF-8?Q?=A9?=",body:"=C3=A9\r\nExact")))
        #expect(reviewed.matches(raw:try reencoded(reviewed,transfer:"quoted-printable",subject:"=?UTF-8?Q?Caf?= =?UTF-8?Q?=C3=A9?=",body:"=C3=A9\r\nExact")))
        #expect(!reviewed.matches(raw:try reencoded(reviewed,transfer:"quoted-printable",subject:"=?UTF-8?Q?Caf?=\u{2003}=?UTF-8?Q?=C3=A9?=",body:"=C3=A9\r\nExact")))
        #expect(!reviewed.matches(raw:try reencoded(reviewed,transfer:"quoted-printable",subject:q,body:"=C3=A9=0DExact")))
        #expect(!reviewed.matches(raw:try reencoded(reviewed,transfer:"7bit",subject:q,body:"é\r\nExact")))
        let ascii=PluginGmailDraft(mailbox:reviewed.mailbox,to:reviewed.to,subject:"Hello World",body:"Ascii\nline")
        #expect(ascii.matches(raw:try reencoded(ascii,transfer:"7bit",subject:"=?UTF-8?Q?Hello_World?=",body:"Ascii\r\nline")))
        #expect(!ascii.matches(raw:try reencoded(ascii,transfer:"8bit",subject:"Hello World",body:"Ascii\r\nline")))
        #expect(!ascii.matches(raw:try reencoded(ascii,transfer:"7bit",subject:"Hello World",body:"Ascii\r\nline\r\n")))
    }

    @Test func mismatchedDraftMailboxAndDeniedGateNeverPost() async throws {
        let wrong = DraftRecorder(draft)
        await wrong.setProfileEmail("different@example.test")
        await #expect(throws: PluginIssue.self) {
            try await PluginTools.createGmailDraft(account(), draft: draft, transport: { try await wrong.send($0) }, beforeMutation: { wrong.mutationWitness.open() })
        }
        #expect(await wrong.requests.map(\.httpMethod) == ["GET"])
        #expect(wrong.mutationWitness.openCount == 0)
        let denied = DraftRecorder(draft)
        await #expect(throws: PluginIssue.self) {
            try await PluginTools.createGmailDraft(account(), draft: draft, transport: { try await denied.send($0) }, beforeMutation: { throw PluginIssue.expired })
        }
        #expect(await denied.requests.map(\.httpMethod) == ["GET"])
        #expect(denied.mutationWitness.mutationCount == 0)
    }

    @Test func duplicateGmailIdentityOrReceiptNeverClaimsVerifiedSuccess() async throws {
        for fault:DraftRecorder.DuplicateFault in [.profile,.creation,.readback] {
            let recorder=DraftRecorder(draft)
            await recorder.setDuplicate(fault)
            let library=PluginLibrary(connector:{ $0 },gatedGmailDraftWriter:{ account,draft,gate in
                try await PluginTools.createGmailDraft(account,draft:draft,transport:{try await recorder.send($0)},
                    beforeMutation:{try gate();recorder.mutationWitness.open()})
            })
            try await library.connect(account(),remember:false)
            let project=UUID();library.activateProject(project)
            library.setAllowed(true,plugin:.gmail,project:project);library.setGmailDraftAllowed(true,project:project)
            let preview=try library.prepareGmailDraft(draft)
            #expect(library.confirmGmailDraft(preview.id))
            try await finish(library)
            let before=fault == .profile
            #expect(recorder.mutationWitness.mutationCount==(before ? 0 : 1))
            #expect(library.gmailDraftOutcome(for:preview.id)==(before ? .notSent : .uncertain))
            #expect(library.providerWriteJournal.records.first?.state==(before ? .notSent : .uncertain))
            #expect(!library.confirmGmailDraft(preview.id))
            let methods=await recorder.requests.map(\.httpMethod)
            #expect(methods==(fault == .profile ? ["GET"] : fault == .creation ? ["GET","POST"] : ["GET","POST","GET"]))
        }
    }

    @Test func separateOptInOneShotAndRevocation() async throws {
        let recorder = DraftRecorder(draft, delay: true)
        let lib = try await library(recorder)
        let project = UUID()
        #expect(throws: PluginIssue.self) { try lib.prepareGmailDraft(draft) }
        lib.activateProject(project)
        lib.setAllowed(true, plugin: .gmail, project: project)
        #expect(throws: PluginIssue.self) { try lib.prepareGmailDraft(draft) }
        lib.setGmailDraftAllowed(true, project: project)
        let stale = try lib.prepareGmailDraft(draft)
        lib.activateProject(UUID())
        lib.activateProject(project)
        #expect(!lib.confirmGmailDraft(stale.id))
        let revoked = try lib.prepareGmailDraft(draft)
        lib.setGmailDraftAllowed(false, project: project)
        lib.setGmailDraftAllowed(true, project: project)
        #expect(!lib.confirmGmailDraft(revoked.id))
        #expect(await recorder.writes.isEmpty)
        let preview = try lib.prepareGmailDraft(draft)
        #expect(preview.draft == draft)
        #expect(!lib.confirmGmailDraft(UUID()))
        #expect(lib.confirmGmailDraft(preview.id))
        #expect(!lib.confirmGmailDraft(preview.id))
        for _ in 0..<300 where !(await recorder.isBlocked) { try await Task.sleep(for: .milliseconds(5)) }
        try #require(await recorder.isBlocked)
        lib.revoke(.gmail, project: project)
        await recorder.release()
        try await finish(lib)
        #expect(lib.gmailDraftOutcome(for:preview.id) == nil)
        #expect(lib.providerWriteJournal.records.first?.state == .uncertain)
        #expect(await recorder.writes == [draft])
        #expect(!lib.confirmGmailDraft(preview.id))
        lib.setAllowed(true, plugin: .gmail, project: project)
        #expect(!lib.canCreateGmailDraft)
        lib.setGmailDraftAllowed(true, project: project)
        let next = try lib.prepareGmailDraft(draft)
        #expect(lib.confirmGmailDraft(next.id))
        try await finish(lib)
        guard case .created(let receipt) = lib.gmailDraftOutcome(for:next.id) else { Issue.record("Missing verified draft"); return }
        #expect(receipt.id == "draft_123")
        #expect(await recorder.writes == [draft, draft])
    }

    @Test func eachDraftSheetOwnsOnlyItsExactReceiptAndScope() async throws {
        let recorder=DraftRecorder(draft)
        let lib=try await library(recorder)
        let project=UUID()
        lib.activateProject(project)
        lib.setAllowed(true,plugin:.gmail,project:project)
        lib.setGmailDraftAllowed(true,project:project)
        let old=try lib.prepareGmailDraft(draft)
        let current=try lib.prepareGmailDraft(draft)
        lib.discardGmailDraftPreview(old.id)
        #expect(lib.gmailDraftPreview?.id == current.id)
        #expect(!lib.confirmGmailDraft(old.id))
        #expect(lib.confirmGmailDraft(current.id))
        #expect(lib.isGmailDraftSending(current.id))
        #expect(!lib.isGmailDraftSending(old.id))
        try await finish(lib)
        #expect(lib.gmailDraftOutcome(for:old.id) == nil)
        #expect(lib.gmailDraftOutcome(for:current.id) == .created(.init(id:"draft_123")))
        let second=try lib.prepareGmailDraft(draft)
        #expect(lib.gmailDraftOutcome(for:current.id) != nil)
        #expect(lib.confirmGmailDraft(second.id))
        try await finish(lib)
        #expect(lib.gmailDraftOutcome(for:second.id) != nil)
        lib.revoke(.gmail,project:project)
        lib.setAllowed(true,plugin:.gmail,project:project)
        lib.setGmailDraftAllowed(true,project:project)
        #expect(lib.gmailDraftOutcome(for:current.id) == nil && lib.gmailDraftOutcome(for:second.id) == nil)
        let afterGrant=try lib.prepareGmailDraft(draft)
        #expect(lib.confirmGmailDraft(afterGrant.id))
        try await finish(lib)
        #expect(lib.gmailDraftOutcome(for:afterGrant.id) != nil)
        lib.activateProject(UUID())
        #expect(lib.gmailDraftOutcome(for:afterGrant.id) == nil)
        lib.activateProject(project)
        #expect(lib.gmailDraftOutcome(for:afterGrant.id) == nil)
        #expect(await recorder.writes == [draft,draft,draft])
    }

    @Test func browserReadOnlyAndUnconfirmedWriteIsNotRetried() async throws {
        let recorder = DraftRecorder(draft)
        let lib = try await library(recorder, method: .browser)
        let project = UUID()
        lib.activateProject(project)
        lib.setAllowed(true, plugin: .gmail, project: project)
        lib.setGmailDraftAllowed(true, project: project)
        #expect(!lib.supportsGmailDraftCreation && !lib.canCreateGmailDraft)
        #expect(throws: PluginIssue.self) { try lib.prepareGmailDraft(draft) }
        #expect(await recorder.writes.isEmpty)

        let failed = PluginLibrary(connector: { $0 }, gmailDraftWriter: { _, _ in throw PluginIssue.invalidResponse })
        try await failed.connect(account(), remember: false)
        failed.activateProject(project)
        failed.setAllowed(true, plugin: .gmail, project: project)
        failed.setGmailDraftAllowed(true, project: project)
        let preview = try failed.prepareGmailDraft(draft)
        #expect(failed.confirmGmailDraft(preview.id))
        try await finish(failed)
        #expect(failed.gmailDraftOutcome(for:preview.id) == .uncertain)
        #expect(!failed.confirmGmailDraft(preview.id))
    }
}
