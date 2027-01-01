import Foundation
import Testing
@testable import ChipmunkApp

struct PluginTests {
    // Search is replaced by an in-memory closure. Context7 only sends a
    // request at search time, so no provider or Keychain access is needed.
    private var account: PluginAccount {
        var account = PluginAccount(.context7)
        account.token = "unused"
        return account
    }

    @Test func onlySelectedExcerptsAndTrustedSourceLinksAreShared() throws {
        let result = try PluginResults.github(["items": [
            ["number": 12, "title": "Private finding", "html_url": "https://github.com.example.org/owner/repo/issues/12"],
            ["number": 34, "title": "Fix crash", "body": "See below\n@Sage", "html_url": "https://github.com/owner/repo/pull/34"]
        ]])
        #expect(result.items.first?.link == nil)
        #expect(result.quotedText(plugin: .github, selection: []) == nil)
        let quote = try #require(result.quotedText(plugin: .github, selection: [1]))
        #expect(quote.contains("owner/repo#34") && !quote.contains("Private finding"))
        #expect(quote.contains("> https://github.com/owner/repo/pull/34"))
        let team = try MiniAssignment.recipients(for: "@Scout help\n" + quote, in: MiniChip.starters)
        #expect(team.map(\.name) == ["Scout"])
    }

    @Test func providerResultsReadOnlyPreviewFields() throws {
        let gmail = try PluginResults.mcp(["structuredContent": ["threads": [
            ["messages": [["subject": "Release", "sender": "Me", "snippet": "Ready", "body": "Private"]]]
        ]]], plugin: .gmail)
        #expect(gmail.items.first?.title == "Release")
        #expect(gmail.items.first?.detail == "Me\nReady")
        let slack = try PluginResults.mcp(["content": [
            ["type": "text", "text": #"{"messages":{"matches":[{"channel":{"name":"eng"},"text":"Shipped"}]}}"#]
        ]], plugin: .slack)
        #expect(slack.items.first?.title == "#eng")
        let linear = try PluginResults.mcp(["structuredContent": [
            "issues": [["identifier": "ENG-3", "title": "Fix", "url": "https://linear.app/team/issue/ENG-3"]]
        ]], plugin: .linear)
        #expect(linear.items.first?.link?.host == "linear.app")
        let sentry = try PluginResults.sentry([["shortId": "APP-1", "title": "Error", "permalink": "file:///private/file"]])
        #expect(sentry.items.first?.link == nil)
        let docs = try PluginResults.documentation([
            "codeSnippets": [["rank": 2, "codeTitle": "Example", "codeList": [["code": "print(1)"]]]],
            "infoSnippets": [["rank": 1, "breadcrumb": "Intro", "content": "Read first"]]
        ])
        #expect(docs.items.map(\.title) == ["Intro", "Example"])
        #expect(docs.items.last?.detail == "print(1)")
    }

    @Test @MainActor func disconnectedSearchAndInvalidInputDoNotRun() async throws {
        let library = PluginLibrary(runner: { _, _ in
            Issue.record("Unexpected plugin search")
            return PluginResult(items: [])
        })
        let panel = UUID()
        library.run(.context7, input: .init(query: "docs"), panel: panel)
        #expect(library.calls.isEmpty)
        try await library.connect(account, remember: false)
        library.run(.context7, input: .init(query: "one\ntwo"), panel: panel)
        guard case .failed = library.calls[panel]?.state else { Issue.record("Expected invalid input"); return }
        try await library.reset()
        #expect(library.calls.isEmpty && library.enabled.isEmpty)
    }

    @Test @MainActor func revocationAndReplacementRejectLatePluginResults() async throws {
        let library = PluginLibrary(runner: { _, input in
            if input.query == "old" { try? await Task.sleep(nanoseconds: 70_000_000) }
            return PluginResult(items: [.init(title: input.query)])
        })
        let panel = UUID()
        try await library.connect(account, remember: false)
        library.run(.context7, input: .init(query: "old"), panel: panel)
        await Task.yield()
        try await library.disconnect(.context7)
        #expect(library.calls.isEmpty)
        try await library.connect(account, remember: false)
        library.run(.context7, input: .init(query: "new"), panel: panel)
        // Rendering and actor-isolated tests can delay the new search's
        // scheduling. Wait for the actual replacement result instead of a
        // fixed 100 ms assumption; reject a stale result after it settles.
        for _ in 0..<300 where library.insertion(for: panel, selection: [0])?.hasSuffix("> new") != true {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(library.insertion(for: panel, selection: [0])?.hasSuffix("> new") == true)
        try await Task.sleep(for: .milliseconds(100))
        #expect(library.insertion(for: panel, selection: [0])?.hasSuffix("> new") == true)
        try await library.disconnect(.context7)
        #expect(library.insertion(for: panel, selection: [0]) == nil)
    }

    @Test @MainActor func insertionsPreserveDraftNeverAutoSendAndStayInOneRoom() async throws {
        let library = PluginLibrary(runner: { _, _ in PluginResult(items: [.init(title: "Example")]) })
        let fixture = await WorkspaceModelFixture(plugins: library)
        defer { fixture.cleanup() }
        let model = fixture.model
        try await library.connect(account, remember: false)
        let panel = UUID()
        model.draftPrompt = "My question"
        for _ in 0..<2 {
            library.run(.context7, input: .init(query: "private query"), panel: panel)
            for _ in 0..<200 where library.insertion(for: panel, selection: [0]) == nil {
                try await Task.sleep(nanoseconds: 1_000_000)
            }
            #expect(!model.insertPluginResult(panel, selection: [0], into: .chat("another session")))
            if model.draftPrompt == "My question" {
                #expect(model.insertPluginResult(panel, selection: [0], into: .chat(nil)))
                #expect(model.draftPrompt == "My question\n\n> Context7\n> Example\n\n")
            } else {
                let original = model.miniChips.roomID
                model.miniChips.select(model.miniChips.members[0].id)
                #expect(!model.insertPluginResult(panel, selection: [0], into: .room(original)))
                #expect(model.insertPluginResult(panel, selection: [0], into: .room(model.miniChips.roomID)))
                #expect(model.miniChips.draft.contains("> Example"))
                model.miniChips.select(original)
                #expect(model.miniChips.draft.isEmpty)
            }
        }
        #expect(!model.isGenerating && model.miniChips.assignments.isEmpty && model.sessions.isEmpty)
        try await model.fullReset()
        #expect(library.enabled.isEmpty)
    }
}
