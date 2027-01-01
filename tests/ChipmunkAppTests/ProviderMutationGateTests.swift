import Foundation
import Testing
@testable import ChipmunkApp

private actor HeldProviderPreflight {
    private var parked: CheckedContinuation<Void, Never>?
    private(set) var entered = false
    private(set) var mutations = 0
    func hold() async {
        entered = true
        await withCheckedContinuation { parked = $0 }
    }
    func release() { parked?.resume(); parked = nil }
    func mutated() { mutations += 1 }
}

@MainActor
struct ProviderMutationGateTests {
    private var draft: PluginIssueDraft { .init(repository: "demo/sample", title: "Synthetic", body: "Exact text") }
    private func receipt(_ account: PluginAccount, _ draft: PluginIssueDraft) -> PluginIssueReceipt {
        .init(number: 7, html_url: URL(string: "https://github.com/demo/sample/issues/7")!,
              user: .init(login: account.cliLogin, id: account.cliUserID), title: draft.title, body: draft.body)
    }

    private func library(root: URL, journal: PluginProviderWriteJournal? = nil,
                         writer: @escaping PluginLibrary.GatedIssueWriter) async throws -> (PluginLibrary, UUID) {
        let library = PluginLibrary(customDirectory: root, providerJournal: journal, connector: { $0 }, gatedIssueWriter: writer)
        var account = PluginAccount(.github); account.method = .cli; account.cliLogin = "fixture-user"; account.cliUserID = 1001
        try await library.connect(account, remember: false)
        let project = UUID(); library.activateProject(project); library.setAllowed(true, plugin: .github, project: project)
        library.setIssueAllowed(true, project: project)
        return (library, project)
    }

    private func settle(_ library: PluginLibrary) async throws {
        for _ in 0..<500 where library.issueSending { try await Task.sleep(for: .milliseconds(10)) }
        try #require(!library.issueSending && !library.providerWriteJournal.busy)
    }

    @Test func identityPreflightFailureAndBypassedGateCannotReportSuccess() async throws {
        for spoof in [false, true] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let (library, _) = try await library(root: root) { account, draft, _ in
                if !spoof { throw PluginIssue("Synthetic account mismatch before mutation") }
                // Even an injected adapter claiming a valid-looking receipt
                // cannot manufacture success without the durable gate.
                return .init(number: 7, html_url: URL(string: "https://github.com/demo/sample/issues/7")!, user: .init(login: account.cliLogin, id: account.cliUserID), title: draft.title, body: draft.body)
            }
            let preview = try library.prepareIssue(draft)
            #expect(library.confirmIssue(preview.id))
            try await settle(library)
            #expect(library.issueOutcome(for:preview.id) == .notSent)
            #expect(library.providerWriteJournal.records.first?.state == .notSent)
            #expect(library.providerWriteJournal.records.first?.dispatchAt == nil)
            #expect(!library.confirmIssue(preview.id))
        }
    }

    @Test func durableApprovedPreflightScopeRevocationDeniesMutation() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let held = HeldProviderPreflight()
        let (library, project) = try await library(root: root) { account, draft, gate in
            await held.hold()
            try await gate()
            await held.mutated()
            return .init(number: 7, html_url: URL(string: "https://github.com/demo/sample/issues/7")!, user: .init(login: account.cliLogin, id: account.cliUserID), title: draft.title, body: draft.body)
        }
        let preview = try library.prepareIssue(draft)
        #expect(library.confirmIssue(preview.id))
        for _ in 0..<500 where !(await held.entered) { try await Task.sleep(for: .milliseconds(10)) }
        try #require(await held.entered)
        #expect(library.providerWriteJournal.records.first?.state == .approved)
        // Verify the on-disk row, not merely the published UI state.
        let raw = try Data(contentsOf: root.appendingPathComponent("provider-write-audit.json"))
        let document = try #require(JSONSerialization.jsonObject(with: raw) as? [String: Any])
        let rows = try #require(document["records"] as? [[String: Any]])
        #expect(rows.first?["state"] as? String == "approved")
        #expect(rows.first?["dispatchAt"] == nil)
        library.revoke(.github, project: project)
        await held.release()
        try await settle(library)
        #expect(await held.mutations == 0)
        #expect(library.issueOutcome(for:preview.id) == nil)
        #expect(library.providerWriteJournal.records.first?.state == .notSent)
        #expect(library.providerWriteJournal.records.first?.dispatchAt == nil)
    }

    @Test func substitutedValidProviderJournalAfterPublicationNeverOpensGateOrShowsSuccess() async throws {
        for failing: PluginProviderWriteState in [.approved, .dispatching, .verified] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let journal = PluginProviderWriteJournal(directory: root, beforeSync: { rows in
                if rows.first?.state == failing {
                    try Data(#"{"version":1,"records":[]}"#.utf8).write(to: root.appendingPathComponent("provider-write-audit.json"), options: .atomic)
                }
            })
            let held = HeldProviderPreflight()
            let (library, _) = try await library(root: root, journal: journal) { account, draft, gate in
                try await gate(); await held.mutated()
                return .init(number: 7, html_url: URL(string: "https://github.com/demo/sample/issues/7")!, user: .init(login: account.cliLogin, id: account.cliUserID), title: draft.title, body: draft.body)
            }
            let preview = try library.prepareIssue(draft)
            #expect(library.confirmIssue(preview.id) == (failing != .approved))
            try await settle(library)
            #expect(journal.issue != nil)
            #expect(await held.mutations == (failing == .verified ? 1 : 0))
            if failing == .dispatching { #expect(library.issueOutcome(for:preview.id) == .notSent) }
            if failing == .verified { #expect(library.issueOutcome(for:preview.id) == .uncertain) }
            #expect(!library.confirmIssue(preview.id))
        }
    }

    @Test func storageFaultAtMutationGateNoPostAndSecondGateAlwaysFails() async throws {
        for storageFault in [true, false] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let journal = PluginProviderWriteJournal(directory: root, beforeSave: { rows in
                if storageFault && rows.first?.state == .dispatching { throw PluginIssue.invalidResponse }
            })
            let held = HeldProviderPreflight()
            let (library, _) = try await library(root: root, journal: journal) { account, draft, gate in
                try await gate()
                await held.mutated()
                // Deliberately attempt to invoke the same authorization gate
                // again; no second write can occur.
                try await gate()
                await held.mutated()
                return .init(number: 7, html_url: URL(string: "https://github.com/demo/sample/issues/7")!, user: .init(login: account.cliLogin, id: account.cliUserID), title: draft.title, body: draft.body)
            }
            let preview = try library.prepareIssue(draft)
            #expect(library.confirmIssue(preview.id))
            try await settle(library)
            #expect(await held.mutations == (storageFault ? 0 : 1))
            #expect(library.issueOutcome(for:preview.id) == (storageFault ? .notSent : .uncertain))
            #expect(journal.records.first?.state == (storageFault ? .notSent : .uncertain))
            #expect((journal.records.first?.dispatchAt != nil) == !storageFault)
            #expect(!library.confirmIssue(preview.id))
        }
    }
}
