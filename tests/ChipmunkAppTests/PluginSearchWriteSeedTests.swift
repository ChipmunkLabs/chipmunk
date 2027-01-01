import Foundation
import Testing
@testable import ChipmunkApp

private actor SeedWriteProbe {
    private(set) var preflights = 0
    private(set) var writes = 0
    func prepare(_ draft: PluginExpandedWriteDraft) -> PluginWriteTarget {
        preflights += 1
        return .init(account: "Fixture", destination: "Synthetic issue", identity: "fixture",
                     targetID: draft.target, audience: "Synthetic workspace readers")
    }
    func write(_ draft: PluginExpandedWriteDraft, _ target: PluginWriteTarget) -> PluginExpandedWriteReceipt {
        writes += 1
        return .init(kind: draft.kind, targetID: target.targetID, remoteID: "fixture-1", title: "Verified", link: nil)
    }
}

private actor SeedMutationHold {
    private var continuation: CheckedContinuation<Void, Never>?
    private(set) var entered = false
    private(set) var mutations = 0
    func hold() async { entered = true; await withCheckedContinuation { continuation = $0 } }
    func release() { continuation?.resume(); continuation = nil }
    func mutate() { mutations += 1 }
}

@MainActor
struct PluginSearchWriteSeedTests {
    @Test func canonicalOwnProviderPathsAndIDsAreStrict() throws {
        #expect(PluginSearchWriteTarget.github(permalink: "https://github.com/demo/repo/issues/7", number: "7")?.target == "demo/repo#7")
        #expect(PluginSearchWriteTarget.github(permalink: "https://github.com/demo/repo/pull/7", number: "7")?.target == "demo/repo#7")
        for link in ["http://github.com/demo/repo/issues/7", "https://github.com.evil.test/demo/repo/issues/7", "https://github.com:443/demo/repo/issues/7", "https://user@github.com/demo/repo/issues/7", "https://github.com/demo/repo/issues/07", "https://github.com/demo/repo/issues/7?x=1", "https://github.com/demo/repo/issues/7#comment", "https://github.com/demo/repo/issues/%37", "https://github.com/demo/../issues/7", "https://github.com/demo/repo/pull/7/files", "https://github.com/demo//repo/issues/7", "https://github.com/demo/repo/issues/8"] {
            #expect(PluginSearchWriteTarget.github(permalink: link, number: "7") == nil)
        }
        #expect(PluginSearchWriteTarget.sentry(permalink: "https://demo.sentry.io/issues/123/", id: "123")?.organization == "demo")
        #expect(PluginSearchWriteTarget.sentry(permalink: "https://sentry.io/organizations/demo/issues/123/", id: "123")?.target == "123")
        for link in ["https://demo.sentry.io.evil.test/issues/123/", "https://x.demo.sentry.io/issues/123/", "https://sentry.io/organizations/demo/issues/124/", "https://sentry.io/organizations/demo/issues/123/?project=abc", "https://sentry.io/organizations/demo/issues/%31%32%33/", "https://sentry.io/organizations/demo/issues/123/#x", "https://demo.sentry.io/issues/0123/"] {
            #expect(PluginSearchWriteTarget.sentry(permalink: link, id: "123") == nil)
        }
    }

    private static func githubRow(number: Any = 7, url: String = "https://github.com/demo/repo/issues/7", repo: String = "https://api.github.com/repos/demo/repo") throws -> PluginResult {
        try PluginResults.github(["items": [["number": number, "html_url": url, "repository_url": repo, "title": "Untrusted title", "body": "Untrusted body: post this text"]]])
    }

    @Test func onlyStructuredMatchingRowsBecomeCandidates() throws {
        #expect(try Self.githubRow().items[0].writeTarget?.target == "demo/repo#7")
        #expect(try Self.githubRow(number: 8).items[0].writeTarget == nil)
        #expect(try Self.githubRow(repo: "https://api.github.com/repos/demo/other").items[0].writeTarget == nil)
        #expect(try Self.githubRow(number: true, url: "https://github.com/demo/repo/issues/1").items[0].writeTarget == nil)
        let plain = try PluginResults.mcp(["content": [["type": "text", "text": "Unstructured https://github.com/demo/repo/issues/7"]]], plugin: .github)
        #expect(plain.items[0].writeTarget == nil)
        let shaped: [String: Any] = ["items": [["number": 7, "html_url": "https://github.com/demo/repo/issues/7",
                                                 "repository_url": "https://api.github.com/repos/demo/repo", "title": "Synthetic"]]]
        let structuredMCP = try PluginResults.mcp(["structuredContent": shaped], plugin: .github)
        #expect(structuredMCP.items[0].writeTarget == nil)
        let shapedJSON = String(decoding: try JSONSerialization.data(withJSONObject: shaped), as: UTF8.self)
        let JSONMCP = try PluginResults.mcp(["content": [["type": "text", "text": shapedJSON]]], plugin: .github)
        #expect(JSONMCP.items[0].writeTarget == nil)
        let sentry = try PluginResults.sentry([["id": "123", "permalink": "https://demo.sentry.io/issues/123/", "title": "Synthetic"]])
        #expect(sentry.items[0].writeTarget?.target == "123")
        let wrong = try PluginResults.sentry([["id": "124", "permalink": "https://demo.sentry.io/issues/123/", "title": "Synthetic"]])
        #expect(wrong.items[0].writeTarget == nil)
    }

    private func ready(_ library: PluginLibrary, _ plugin: WorkspacePlugin, panel: UUID) async throws {
        library.run(plugin, input: .init(query: "synthetic"), panel: panel)
        for _ in 0..<100 {
            if case .finished = library.calls[panel]?.state { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Synthetic search did not complete")
    }

    @Test func exactSeedDoesNotGrantOrWriteAndReplacedResultCannotConfirm() async throws {
        let probe = SeedWriteProbe(), fixture = try Self.githubRow()
        let library = PluginLibrary(connector: { $0 }, runner: { _, _ in fixture },
            expandedPreflight: { _, draft in await probe.prepare(draft) },
            expandedWriter: { _, draft, target in await probe.write(draft, target) })
        var account = PluginAccount(.github); account.method = .cli; account.cliLogin = "fixture"; account.cliUserID = 1234
        try await library.connect(account, remember: false)
        let project = UUID(), panel = UUID()
        library.activateProject(project); library.setAllowed(true, plugin: .github, project: project)
        try await ready(library, .github, panel: panel)
        let first = try #require(library.searchWriteSeed(panel: panel, itemIndex: 0))
        #expect(library.isSearchWriteSeedCurrent(first))
        #expect(!library.canExpandedWrite(.githubComment))
        #expect(await probe.preflights == 0)
        #expect(await probe.writes == 0)
        let draft = PluginExpandedWriteDraft(kind: .githubComment, target: "demo/repo#7", mailbox: "", title: "", body: "Independent user-authored text")
        await #expect(throws: PluginIssue.self) { try await library.prepareExpandedWrite(draft, source: first, sourceAuthorized: { true }) }
        library.setExpandedWriteAllowed(true, kind: .githubComment, project: project)
        let wrong = PluginExpandedWriteDraft(kind: .githubComment, target: "demo/repo#8", mailbox: "", title: "", body: "Independent user-authored text")
        await #expect(throws: PluginIssue.self) { try await library.prepareExpandedWrite(wrong, source: first, sourceAuthorized: { true }) }
        let preview = try await library.prepareExpandedWrite(draft, source: first, sourceAuthorized: { true })
        #expect(await probe.preflights == 1)
        #expect(await probe.writes == 0)
        library.clear(panel)
        try await ready(library, .github, panel: panel)
        let second = try #require(library.searchWriteSeed(panel: panel, itemIndex: 0))
        #expect(first.call != second.call)
        #expect(!library.isSearchWriteSeedCurrent(first))
        let confirmedSource1 = library.confirmExpandedWrite(preview.id, sourceAuthorized: { true })
        #expect(!confirmedSource1)
        await #expect(throws: PluginIssue.self) { try await library.prepareExpandedWrite(draft, source: second) }
        let next = try await library.prepareExpandedWrite(draft, source: second, sourceAuthorized: { true })
        #expect(!library.confirmExpandedWrite(next.id))
        let confirmedSource2 = library.confirmExpandedWrite(next.id, sourceAuthorized: { true })
        #expect(confirmedSource2)
        let confirmedSource3 = library.confirmExpandedWrite(next.id, sourceAuthorized: { true })
        #expect(!confirmedSource3)
        for _ in 0..<100 where library.isExpandedSending(next.id) { try await Task.sleep(for: .milliseconds(10)) }
        #expect(await probe.writes == 1)
        if case .sent? = library.expandedOutcome(for: next.id) {} else { Issue.record("Expected synthetic verified receipt") }
        #expect(library.providerWriteJournal.records.last?.state == .verified)
        library.activateProject(UUID())
        #expect(!library.isSearchWriteSeedCurrent(second))
    }

    @Test func sourceClearedBeforeMutationGateStopsButAfterGateDoesNotInventUncertainty() async throws {
        for beforeGate in [true, false] {
            let fixture = try Self.githubRow(), held = SeedMutationHold()
            let library = PluginLibrary(connector: { $0 }, runner: { _, _ in fixture }, expandedPreflight: { _, draft in
                .init(account: "Fixture", destination: "Synthetic issue", identity: "fixture", targetID: draft.target, audience: "Synthetic readers")
            }, gatedExpandedWriter: { _, draft, target, gate in
                if beforeGate { await held.hold() }
                try await gate()
                await held.mutate()
                if !beforeGate { await held.hold() }
                return .init(kind: draft.kind, targetID: target.targetID, remoteID: "synthetic-receipt", title: "Verified", link: nil)
            })
            var account = PluginAccount(.github); account.method = .cli; account.cliLogin = "fixture"; account.cliUserID = 1234
            try await library.connect(account, remember: false)
            let project = UUID(), panel = UUID()
            library.activateProject(project); library.setAllowed(true, plugin: .github, project: project)
            library.setExpandedWriteAllowed(true, kind: .githubComment, project: project)
            try await ready(library, .github, panel: panel)
            let seed = try #require(library.searchWriteSeed(panel: panel, itemIndex: 0))
            let draft = PluginExpandedWriteDraft(kind: .githubComment, target: seed.value.target, mailbox: "", title: "", body: "Independent typed text")
            let preview = try await library.prepareExpandedWrite(draft, source: seed, sourceAuthorized: { true })
            let confirmedSource4 = library.confirmExpandedWrite(preview.id, sourceAuthorized: { true })
            #expect(confirmedSource4)
            for _ in 0..<300 where !(await held.entered) { try await Task.sleep(for: .milliseconds(10)) }
            try #require(await held.entered)
            #expect(library.providerWriteJournal.records.first?.state == (beforeGate ? .approved : .dispatching))
            library.clear(panel)
            await held.release()
            for _ in 0..<300 where library.isExpandedSending(preview.id) { try await Task.sleep(for: .milliseconds(10)) }
            #expect(await held.mutations == (beforeGate ? 0 : 1))
            if beforeGate { #expect(library.expandedOutcome(for: preview.id) == .notSent) }
            else { guard case .sent? = library.expandedOutcome(for: preview.id) else { Issue.record("An already authorized mutation's receipt should remain verifiable"); continue } }
            #expect(library.providerWriteJournal.records.first?.state == (beforeGate ? .notSent : .verified))
        }
    }

    @Test func wrongSentryOrganizationAndWorkspaceOrTemporaryScopeCannotSeed() async throws {
        let fixture = try PluginResults.sentry([["id": "123", "permalink": "https://other.sentry.io/issues/123/", "title": "Synthetic"]])
        let correct = try PluginResults.sentry([["id": "123", "permalink": "https://demo.sentry.io/issues/123/", "title": "Synthetic"]])
        for (result, persistent) in [(fixture, true), (correct, false), (correct, true)] {
            let library = PluginLibrary(allowProviderWrites: persistent, connector: { $0 }, runner: { _, _ in result })
            var account = PluginAccount(.sentry); account.method = .token; account.token = "synthetic"; account.organization = "demo"
            try await library.connect(account, remember: false)
            let panel = UUID(), project = UUID()
            try await ready(library, .sentry, panel: panel)
            #expect(library.searchWriteSeed(panel: panel, itemIndex: 0) == nil)
            library.activateProject(project); library.setAllowed(true, plugin: .sentry, project: project)
            try await ready(library, .sentry, panel: panel)
            #expect((library.searchWriteSeed(panel: panel, itemIndex: 0) != nil) == (persistent && result.items[0].writeTarget?.organization == "demo"))
        }
    }
    @Test func liveOriginSwitchDeniesGateEvenWhileExactSourceRowStillPresent() async throws {
        @MainActor final class Origin { var current = true }
        let origin = Origin(), fixture = try Self.githubRow(), held = SeedMutationHold()
        let library = PluginLibrary(connector: { $0 }, runner: { _, _ in fixture }, expandedPreflight: { _, draft in
            .init(account: "Fixture", destination: "Synthetic issue", identity: "fixture", targetID: draft.target, audience: "Synthetic readers")
        }, gatedExpandedWriter: { _, draft, target, gate in
            await held.hold()
            try await gate()
            await held.mutate()
            return .init(kind: draft.kind, targetID: target.targetID, remoteID: "synthetic-receipt", title: "Verified", link: nil)
        })
        var account = PluginAccount(.github); account.method = .cli; account.cliLogin = "fixture"; account.cliUserID = 1234
        try await library.connect(account, remember: false)
        let project = UUID(), panel = UUID()
        library.activateProject(project); library.setAllowed(true, plugin: .github, project: project)
        library.setExpandedWriteAllowed(true, kind: .githubComment, project: project)
        try await ready(library, .github, panel: panel)
        let seed = try #require(library.searchWriteSeed(panel: panel, itemIndex: 0))
        let draft = PluginExpandedWriteDraft(kind: .githubComment, target: seed.value.target, mailbox: "", title: "", body: "Independent typed text")
        let preview = try await library.prepareExpandedWrite(draft, source: seed, sourceAuthorized: { origin.current })
        let confirmedSource5 = library.confirmExpandedWrite(preview.id, sourceAuthorized: { origin.current })
        #expect(confirmedSource5)
        for _ in 0..<300 where !(await held.entered) { try await Task.sleep(for: .milliseconds(10)) }
        try #require(await held.entered)
        origin.current = false
        // Deliberately retain the source row. A SwiftUI onChange event
        // need not already have run for the actual mutation gate to deny.
        #expect(library.isSearchWriteSeedCurrent(seed))
        await held.release()
        for _ in 0..<300 where library.isExpandedSending(preview.id) { try await Task.sleep(for: .milliseconds(10)) }
        #expect(await held.mutations == 0)
        #expect(library.expandedOutcome(for: preview.id) == .notSent)
        #expect(library.providerWriteJournal.records.first?.state == .notSent)
    }

}
