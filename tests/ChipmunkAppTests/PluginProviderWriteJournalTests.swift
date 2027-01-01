import Foundation
import Testing
@testable import ChipmunkApp

private actor ProviderJournalWitness {
    let root: URL
    let project: UUID
    var actions: [PluginProviderWriteAction] = []
    var held: CheckedContinuation<Void, Never>?
    var blockIssue = false
    var blocked: Bool { held != nil }
    init(root: URL, project: UUID, blockIssue: Bool = false) {
        self.root = root; self.project = project; self.blockIssue = blockIssue
    }

    func observe(_ action: PluginProviderWriteAction) async throws {
        let bytes = try Data(contentsOf: root.appendingPathComponent("provider-write-audit.json"))
        let object = try #require(try JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        let rows = try #require(object["records"] as? [[String: Any]])
        let row = try #require(rows.first)
        #expect(row["action"] as? String == action.rawValue)
        #expect(row["state"] as? String == PluginProviderWriteState.dispatching.rawValue)
        #expect((row["project"] as? String).flatMap(UUID.init(uuidString:)) == project)
        #expect(row["approvedAt"] != nil && row["dispatchAt"] != nil && row["finishedAt"] == nil)
        let raw = String(decoding: bytes, as: UTF8.self)
        #expect(!raw.contains("sensitive-sentinel") && !raw.contains("example.test") && !raw.contains("provider-remote-sentinel"))
        actions.append(action)
        if action == .githubIssue, blockIssue {
            blockIssue = false
            await withCheckedContinuation { held = $0 }
        }
    }

    func release() { held?.resume(); held = nil }
}

@MainActor
struct PluginProviderWriteJournalTests {
    private var issueDraft: PluginIssueDraft {
        .init(repository: "demo/sensitive-sentinel", title: "sensitive-sentinel issue", body: "sensitive-sentinel body")
    }
    private var gmailDraft: PluginGmailDraft {
        .init(mailbox: "sender@example.test", to: "recipient@example.test", subject: "sensitive-sentinel subject", body: "sensitive-sentinel body")
    }
    private func expanded(_ kind: PluginWriteKind) -> PluginExpandedWriteDraft {
        switch kind {
        case .githubComment: return .init(kind: kind, target: "demo/sensitive-sentinel#7", mailbox: "", title: "", body: "sensitive-sentinel comment")
        case .gmailSend: return .init(kind: kind, target: "recipient@example.test", mailbox: "sender@example.test", title: "sensitive-sentinel", body: "sensitive-sentinel")
        case .slackPost: return .init(kind: kind, target: "C123", mailbox: "", title: "", body: "sensitive-sentinel")
        case .linearIssue: return .init(kind: kind, target: "11111111-1111-1111-1111-111111111111", mailbox: "", title: "sensitive-sentinel", body: "sensitive-sentinel")
        case .sentryComment: return .init(kind: kind, target: "123", mailbox: "", title: "", body: "sensitive-sentinel")
        }
    }

    private func library(_ witness: ProviderJournalWitness, root: URL, project: UUID,
                         journal: PluginProviderWriteJournal? = nil, allowProviderWrites: Bool = true) async throws -> PluginLibrary {
        let library = PluginLibrary(customDirectory: root, providerJournal: journal, allowProviderWrites: allowProviderWrites,
            connector: { input in
                var account = input; account.cliLogin = "sensitive-sentinel"; account.cliUserID = 1234; account.token = "sensitive-sentinel"
                return account
            },
            issueWriter: { account, draft in
                try await witness.observe(.githubIssue)
                return .init(number: 42, html_url: URL(string: "https://github.com/\(draft.repository)/issues/42")!,
                             user: .init(login: account.cliLogin, id: account.cliUserID), title: draft.title, body: draft.body)
            },
            gmailDraftWriter: { _, draft in
                try await witness.observe(.gmailDraft)
                return .init(id: "provider-remote-sentinel", message: .init(id: "draft_message", labelIds: ["DRAFT"], raw: PluginGmailDraft.base64URL(draft.mime)))
            },
            expandedPreflight: { _, draft in
                .init(account: "sensitive-sentinel", destination: draft.target, identity: "sensitive-sentinel", targetID: draft.target, audience: "sensitive-sentinel")
            },
            expandedWriter: { _, draft, target in
                try await witness.observe(.init(draft.kind))
                return .init(kind: draft.kind, targetID: target.targetID, remoteID: "provider-remote-sentinel", title: "sensitive-sentinel", link: nil)
            })
        library.activateProject(project)
        for plugin in [WorkspacePlugin.github, .gmail, .slack, .linear, .sentry] {
            var account = PluginAccount(plugin)
            account.method = plugin == .github ? .cli : .token
            account.token = "sensitive-sentinel"; account.cliLogin = "sensitive-sentinel"; account.cliUserID = 1234; account.organization = "demo"
            try await library.connect(account, remember: false)
            library.setAllowed(true, plugin: plugin, project: project)
        }
        library.setIssueAllowed(true, project: project)
        library.setGmailDraftAllowed(true, project: project)
        for kind in PluginWriteKind.allCases { library.setExpandedWriteAllowed(true, kind: kind, project: project) }
        return library
    }

    private func settle(_ library: PluginLibrary) async throws {
        for _ in 0..<300 where library.issueSending || library.gmailDraftSending || library.expandedSending {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!library.issueSending && !library.gmailDraftSending && !library.expandedSending && !library.providerWriteJournal.busy)
    }

    @Test func everyCompiledProviderActionClaimsDurableDispatchAndVerifiedReceiptWithoutSensitiveContent() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let project = UUID(), witness = ProviderJournalWitness(root: root, project: project)
        let library = try await library(witness, root: root, project: project)
        let issue = try library.prepareIssue(issueDraft)
        #expect(library.providerWriteJournal.records.isEmpty && library.confirmIssue(issue.id))
        try await settle(library)
        guard case .created = library.issueOutcome(for:issue.id) else { Issue.record("Issue receipt not verified"); return }
        let draft = try library.prepareGmailDraft(gmailDraft)
        #expect(library.confirmGmailDraft(draft.id))
        try await settle(library)
        guard case .created = library.gmailDraftOutcome(for:draft.id) else { Issue.record("Draft receipt not verified"); return }
        for kind in PluginWriteKind.allCases {
            let preview = try await library.prepareExpandedWrite(expanded(kind))
            #expect(library.confirmExpandedWrite(preview.id))
            try await settle(library)
            guard case .sent = library.expandedOutcome(for: preview.id) else { Issue.record("Expanded write not verified: \(kind)"); return }
        }
        let actions = await witness.actions
        #expect(actions.count == 7 && Set(actions.map(\.rawValue)) == Set(PluginProviderWriteAction.allCases.map(\.rawValue)))
        #expect(library.providerWriteJournal.entries(project: project).count == 7)
        #expect(library.providerWriteJournal.records.allSatisfy { $0.state == .verified && $0.dispatchAt != nil && $0.finishedAt != nil })
        #expect(library.providerWriteJournal.entries(project: UUID()).isEmpty)
        let reopened = PluginProviderWriteJournal(directory: root)
        #expect(reopened.records == library.providerWriteJournal.records && reopened.issue == nil)
        let raw = String(decoding: try Data(contentsOf: root.appendingPathComponent("provider-write-audit.json")), as: UTF8.self)
        for sentinel in ["sensitive-sentinel", "example.test", "provider-remote-sentinel", "https://github.com", "body", "recipient", "token"] {
            #expect(!raw.contains(sentinel))
        }
        #expect(!library.confirmIssue(issue.id) && !library.confirmGmailDraft(draft.id))
        #expect((await witness.actions).count == 7)
    }

    @Test func inFlightProviderWriteSerializesOtherActionsAndRevocationKeepsUncertainEvidence() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let project = UUID(), witness = ProviderJournalWitness(root: root, project: project, blockIssue: true)
        let library = try await library(witness, root: root, project: project)
        let issue = try library.prepareIssue(issueDraft)
        #expect(library.confirmIssue(issue.id))
        for _ in 0..<300 where !(await witness.blocked) { try await Task.sleep(for: .milliseconds(10)) }
        try #require(await witness.blocked)
        let gmail = try library.prepareGmailDraft(gmailDraft)
        #expect(!library.confirmGmailDraft(gmail.id))
        #expect(library.providerWriteJournal.busy && library.providerWriteJournal.records.count == 1)
        #expect((await witness.actions) == [.githubIssue])
        library.revoke(.github, project: project)
        await witness.release()
        try await settle(library)
        #expect(library.issueOutcome(for:issue.id) == nil && library.providerWriteJournal.records.first?.state == .uncertain)
        #expect(!library.confirmIssue(issue.id))
        #expect(library.confirmGmailDraft(gmail.id)) // separate deliberate confirmation, never auto-replayed
        try await settle(library)
        #expect(library.providerWriteJournal.records.map(\.state) == [.verified, .uncertain])
        #expect((await witness.actions) == [.githubIssue, .gmailDraft])
    }

    @Test func cancellationBeforeDispatchLeavesNotSentAndNoProviderRequest() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let project = UUID(), witness = ProviderJournalWitness(root: root, project: project)
        let library = try await library(witness, root: root, project: project)
        let issue = try library.prepareIssue(issueDraft)
        #expect(library.confirmIssue(issue.id))
        #expect(library.providerWriteJournal.records.first?.state == .approved)
        library.revoke(.github, project: project) // MainActor, before the task can dispatch
        try await settle(library)
        #expect(library.issueOutcome(for:issue.id) == nil)
        #expect(library.providerWriteJournal.records.first?.state == .notSent && library.providerWriteJournal.records.first?.dispatchAt == nil)
        #expect((await witness.actions).isEmpty)
    }

    @Test func damagedJournalBlocksWritesAndTerminalSaveFailureRecoversAsUncertainWithoutRetry() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("provider-write-audit.json")
        try Data("corrupt synthetic journal".utf8).write(to: file)
        let project = UUID(), witness = ProviderJournalWitness(root: root, project: project)
        let blocked = try await library(witness, root: root, project: project)
        let blockedPreview = try blocked.prepareIssue(issueDraft)
        #expect(blocked.providerWriteJournal.issue != nil && !blocked.confirmIssue(blockedPreview.id))
        #expect((await witness.actions).isEmpty)
        #expect(try String(contentsOf: file, encoding: .utf8) == "corrupt synthetic journal")
        try FileManager.default.removeItem(at: file)
        let failing = PluginProviderWriteJournal(directory: root, beforeSave: { rows in
            if rows.first?.state == .verified { throw CocoaError(.fileWriteUnknown) }
        })
        let library = try await library(witness, root: root, project: project, journal: failing)
        let preview = try library.prepareIssue(issueDraft)
        #expect(library.confirmIssue(preview.id))
        try await settle(library)
        #expect(library.issueOutcome(for:preview.id) == .uncertain && library.providerWriteJournal.issue != nil)
        #expect((await witness.actions) == [.githubIssue])
        let reopened = PluginProviderWriteJournal(directory: root)
        #expect(reopened.records.first?.state == .uncertain && reopened.records.first?.id == preview.id)
        #expect(reopened.records.first?.dispatchAt != nil && reopened.issue == nil)
        #expect(!library.confirmIssue(preview.id))
        #expect((await witness.actions).count == 1)
    }

    @Test func preDispatchStorageFailureNeverInvokesProvider() async throws {
        for failingState in [PluginProviderWriteState.approved, .dispatching] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let project = UUID(), witness = ProviderJournalWitness(root: root, project: project)
            let journal = PluginProviderWriteJournal(directory: root, beforeSave: { rows in
                if rows.first?.state == failingState { throw CocoaError(.fileWriteUnknown) }
            })
            let library = try await library(witness, root: root, project: project, journal: journal)
            let preview = try library.prepareIssue(issueDraft)
            if failingState == .approved {
                #expect(!library.confirmIssue(preview.id))
                #expect(library.providerWriteJournal.records.isEmpty)
            } else {
                #expect(library.confirmIssue(preview.id))
                try await settle(library)
                #expect(library.issueOutcome(for:preview.id) == .notSent)
                #expect(library.providerWriteJournal.records.first?.state == .notSent)
            }
            #expect((await witness.actions).isEmpty)
        }
    }

    @Test func restartAndConcurrentOwnerPreservePendingClaimAndRecoverConservatively() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let a = UUID(), b = UUID(), approved = UUID(), dispatched = UUID()
        var journal: PluginProviderWriteJournal? = .init(directory: root)
        try journal!.claim(id: approved, project: a, action: .gmailSend)
        let liveOther = PluginProviderWriteJournal(directory: root)
        #expect(liveOther.issue != nil && liveOther.records.first?.state == .approved)
        #expect(throws: PluginProviderWriteJournal.Issue.self) { try liveOther.claim(id: UUID(), project: b, action: .slackPost) }
        journal = nil
        let recovered = PluginProviderWriteJournal(directory: root)
        #expect(recovered.records.first?.state == .notSent && recovered.issue == nil)
        var dispatchOwner: PluginProviderWriteJournal? = .init(directory: root)
        try dispatchOwner!.claim(id: dispatched, project: b, action: .slackPost)
        #expect(dispatchOwner!.beginDispatch(dispatched))
        dispatchOwner = nil
        let afterCrash = PluginProviderWriteJournal(directory: root)
        #expect(afterCrash.records.first?.state == .uncertain && afterCrash.records.count == 2)
        #expect(throws: PluginProviderWriteJournal.Issue.duplicate) { try afterCrash.claim(id: dispatched, project: b, action: .slackPost) }
        try afterCrash.clear(project: a)
        #expect(afterCrash.records.count == 1 && afterCrash.records.first?.project == b)
        let attributes = try FileManager.default.attributesOfItem(atPath: root.appendingPathComponent("provider-write-audit.json").path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    }
}


@MainActor
extension PluginProviderWriteJournalTests {
    @Test func temporaryLibraryPolicyAllowsReadsButNoExternalProviderWrites() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let project = UUID(), witness = ProviderJournalWitness(root: root, project: project)
        let library = try await library(witness, root: root, project: project, allowProviderWrites: false)
        #expect(library.canUse(.github) && library.canUse(.gmail) && library.canUse(.slack))
        #expect(!library.supportsIssueCreation && !library.supportsGmailDraftCreation)
        #expect(PluginWriteKind.allCases.allSatisfy { !library.supportsExpandedWrite($0) })
        #expect(library.providerWriteBlockedMessage?.contains("persistent local library") == true)
        #expect(throws: PluginIssue.self) { _ = try library.prepareIssue(issueDraft) }
        #expect(throws: PluginIssue.self) { _ = try library.prepareGmailDraft(gmailDraft) }
        await #expect(throws: PluginIssue.self) { _ = try await library.prepareExpandedWrite(expanded(.gmailSend)) }
        #expect(library.providerWriteJournal.records.isEmpty)
        #expect((await witness.actions).isEmpty)
    }
}
