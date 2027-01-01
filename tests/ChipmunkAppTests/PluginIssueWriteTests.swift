import Foundation
import Testing
@testable import ChipmunkApp

private actor IssueRecorder {
    var drafts: [PluginIssueDraft] = []
    private var delay: Bool
    private var blocked: CheckedContinuation<Void, Never>?
    var isBlocked: Bool { blocked != nil }
    func release() { blocked?.resume(); blocked = nil }
    init(delay: Bool = false) { self.delay = delay }
    func write(_ account: PluginAccount, _ draft: PluginIssueDraft) async throws -> PluginIssueReceipt {
        drafts.append(draft)
        if delay {
            delay = false
            await withCheckedContinuation { blocked = $0 }
        }
        return .init(number: 42, html_url: URL(string: "https://github.com/\(draft.repository)/issues/42")!,
                     user: .init(login: account.cliLogin, id: account.cliUserID), title: draft.title, body: draft.body)
    }
}

@MainActor
struct PluginIssueWriteTests {
    let draft = PluginIssueDraft(repository: "demo/sample", title: "A test issue", body: "@someone\nLiteral = value")

    private func library(_ recorder: IssueRecorder) async throws -> PluginLibrary {
        let plugins = PluginLibrary(connector: { input in
            var connected = input
            connected.cliLogin = "test-user"
            connected.cliUserID = 1234
            return connected
        }, issueWriter: { account, draft in try await recorder.write(account, draft) })
        try await plugins.connect(PluginAccount(.github), remember: false)
        return plugins
    }

    private func finish(_ plugins: PluginLibrary) async throws {
        for _ in 0..<100 where plugins.issueSending { try await Task.sleep(for: .milliseconds(10)) }
        try #require(!plugins.issueSending)
    }

    @Test func previewIsExactSeparateAndOneShot() async throws {
        let recorder = IssueRecorder()
        let plugins = try await library(recorder)
        let project = UUID()
        #expect(throws: PluginIssue.self) { try plugins.prepareIssue(draft) }
        plugins.activateProject(project)
        plugins.setAllowed(true, plugin: .github, project: project)
        #expect(throws: PluginIssue.self) { try plugins.prepareIssue(draft) }
        plugins.setIssueAllowed(true, project: project)
        let preview = try plugins.prepareIssue(draft)
        #expect(preview.draft == draft && preview.account.contains("test-user"))
        #expect(await recorder.drafts.isEmpty)
        #expect(!plugins.confirmIssue(UUID()))
        #expect(plugins.confirmIssue(preview.id))
        #expect(!plugins.confirmIssue(preview.id))
        try await finish(plugins)
        #expect(await recorder.drafts == [draft])
        guard case .created(let receipt) = plugins.issueOutcome(for:preview.id) else { Issue.record("No verified receipt"); return }
        #expect(receipt.number == 42)
        #expect(!plugins.confirmIssue(preview.id))
    }

    @Test func stalePreviewsNeverDispatchAndRevocationNeverAutoRetries() async throws {
        let recorder = IssueRecorder(delay: true)
        let plugins = try await library(recorder)
        let project = UUID()
        plugins.activateProject(project)
        plugins.setAllowed(true, plugin: .github, project: project)
        plugins.setIssueAllowed(true, project: project)
        let beforeSwitch = try plugins.prepareIssue(draft)
        plugins.activateProject(UUID())
        plugins.activateProject(project)
        #expect(!plugins.confirmIssue(beforeSwitch.id))
        let beforeRevoke = try plugins.prepareIssue(draft)
        plugins.setIssueAllowed(false, project: project)
        plugins.setIssueAllowed(true, project: project)
        #expect(!plugins.confirmIssue(beforeRevoke.id))
        #expect(await recorder.drafts.isEmpty)
        let preview = try plugins.prepareIssue(draft)
        #expect(plugins.confirmIssue(preview.id))
        for _ in 0..<300 where !(await recorder.isBlocked) { try await Task.sleep(for: .milliseconds(5)) }
        try #require(await recorder.isBlocked)
        plugins.revoke(.github, project: project)
        await recorder.release()
        try await finish(plugins)
        #expect(plugins.issueOutcome(for:preview.id) == nil)
        #expect(plugins.providerWriteJournal.records.first?.state == .uncertain)
        #expect(!plugins.canCreateIssue)
        #expect(await recorder.drafts.count == 1)
        #expect(!plugins.confirmIssue(preview.id))
        plugins.setAllowed(true, plugin: .github, project: project)
        #expect(!plugins.canCreateIssue)
    }

    @Test func pauseDisconnectAndTokenConnectionDoNotRetainWriteAccess() async throws {
        let recorder = IssueRecorder()
        let plugins = try await library(recorder)
        let project = UUID()
        plugins.activateProject(project)
        plugins.setAllowed(true, plugin: .github, project: project)
        plugins.setIssueAllowed(true, project: project)
        let beforePause = try plugins.prepareIssue(draft)
        plugins.setPaused(true, for: .github)
        plugins.setPaused(false, for: .github)
        plugins.setAllowed(true, plugin: .github, project: project)
        #expect(!plugins.canCreateIssue)
        plugins.setIssueAllowed(true, project: project)
        #expect(!plugins.confirmIssue(beforePause.id))
        let beforeDisconnect = try plugins.prepareIssue(draft)
        try await plugins.disconnect(.github)
        var token = PluginAccount(.github)
        token.method = .token
        try await plugins.connect(token, remember: false)
        plugins.setAllowed(true, plugin: .github, project: project)
        plugins.setIssueAllowed(true, project: project)
        #expect(!plugins.canCreateIssue)
        #expect(!plugins.confirmIssue(beforeDisconnect.id))
        #expect(await recorder.drafts.isEmpty)
    }

    @Test func providerFailureIsNotSuccessAndIsNeverRetried() async throws {
        let plugins = PluginLibrary(connector: { input in
            var account = input
            account.cliLogin = "test-user"
            account.cliUserID = 1234
            return account
        }, issueWriter: { _, _ in throw PluginIssue.invalidResponse })
        try await plugins.connect(PluginAccount(.github), remember: false)
        let project = UUID()
        plugins.activateProject(project)
        plugins.setAllowed(true, plugin: .github, project: project)
        plugins.setIssueAllowed(true, project: project)
        let preview = try plugins.prepareIssue(draft)
        #expect(plugins.confirmIssue(preview.id))
        try await finish(plugins)
        #expect(plugins.issueOutcome(for:preview.id) == .uncertain)
        #expect(!plugins.confirmIssue(preview.id))
    }

    @Test func eachIssueSheetOwnsOnlyItsExactReceiptAndScope() async throws {
        let recorder=IssueRecorder()
        let plugins=try await library(recorder)
        let project=UUID()
        plugins.activateProject(project)
        plugins.setAllowed(true,plugin:.github,project:project)
        plugins.setIssueAllowed(true,project:project)
        let old=try plugins.prepareIssue(draft)
        let current=try plugins.prepareIssue(draft)
        plugins.discardIssuePreview(old.id)
        #expect(plugins.issuePreview?.id == current.id)
        #expect(!plugins.confirmIssue(old.id))
        #expect(plugins.confirmIssue(current.id))
        #expect(plugins.isIssueSending(current.id))
        #expect(!plugins.isIssueSending(old.id))
        try await finish(plugins)
        #expect(plugins.issueOutcome(for:old.id) == nil)
        guard case .created(let receipt)=plugins.issueOutcome(for:current.id) else { Issue.record("Missing receipt"); return }
        #expect(receipt.number == 42)
        let second=try plugins.prepareIssue(draft)
        #expect(plugins.issueOutcome(for:current.id) == .created(receipt))
        #expect(plugins.confirmIssue(second.id))
        try await finish(plugins)
        #expect(plugins.issueOutcome(for:second.id) != nil)
        plugins.revoke(.github,project:project)
        plugins.setAllowed(true,plugin:.github,project:project)
        plugins.setIssueAllowed(true,project:project)
        #expect(plugins.issueOutcome(for:current.id) == nil && plugins.issueOutcome(for:second.id) == nil)
        let afterGrant=try plugins.prepareIssue(draft)
        #expect(plugins.confirmIssue(afterGrant.id))
        try await finish(plugins)
        #expect(plugins.issueOutcome(for:afterGrant.id) != nil)
        plugins.activateProject(UUID())
        #expect(plugins.issueOutcome(for:afterGrant.id) == nil)
        plugins.activateProject(project)
        #expect(plugins.issueOutcome(for:afterGrant.id) == nil)
        #expect(await recorder.drafts == [draft,draft,draft])
    }

    @Test func fixedDestinationAndLiteralFields() throws {
        try draft.validate()
        // The bound direct REST fixture verifies the fixed endpoint and exact
        // JSON message body; there is no CLI POST argument builder anymore.
        for bad in ["../repo", "demo/repo/..", "https://example.com/demo/sample", "demo/repo?x=1", "demo/repo#2"] {
            #expect(throws: PluginIssue.self) { try PluginIssueDraft(repository: bad, title: "valid", body: "").validate() }
        }
        #expect(throws: PluginIssue.self) { try PluginIssueDraft(repository: "demo/sample", title: "bad\nline", body: "").validate() }
        let spoof = PluginIssueReceipt(number: 42, html_url: URL(string: "https://github.com.evil.test/demo/sample/issues/42")!, user: .init(login: "test-user"), title: draft.title, body: draft.body)
        #expect(!spoof.matches(draft, login: "test-user"))
        let wrongActor = PluginIssueReceipt(number: 42, html_url: URL(string: "https://github.com/demo/sample/issues/42")!, user: .init(login: "different"), title: draft.title, body: draft.body)
        #expect(!wrongActor.matches(draft, login: "test-user"))
        let wrongContent = PluginIssueReceipt(number: 42, html_url: URL(string: "https://github.com/demo/sample/issues/42")!, user: .init(login: "test-user"), title: "Other title", body: "")
        #expect(!wrongContent.matches(draft, login: "test-user"))
    }
}
