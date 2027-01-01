import Foundation
import Testing
@testable import ChipmunkApp

struct WebSearchTests {
    private var account: PluginAccount {
        var result = PluginAccount(.brave)
        result.token = "fictional-test-value"
        return result
    }

    @Test func searchQueryUsesReviewedBodyAndPreviewOnly() throws {
        #expect(WorkspaceCommand.typed(in: "/search What changed?") == .search)
        let input = PluginInput(query: "What changed? & age=1")
        let request = try PluginTools.webRequest(account, input: input)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.absoluteString == "https://api.search.brave.com/res/v1/web/search")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(request.value(forHTTPHeaderField: "X-Subscription-Token") == account.token)
        let data = try #require(request.httpBody)
        let body = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(body["q"] as? String == input.query)
        #expect(body["text_decorations"] as? Bool == false)
        #expect(body["count"] as? Int == 8)
        let output = try PluginResults.web(["web": ["results": [
            ["title": "Release", "url": "https://swift.org/release", "description": "Notes", "age": "yesterday"],
            ["title": "Bad URL", "url": "file:///etc/hosts"],
            ["url": "https://login@host.example/path"], ["url": "https://127.0.0.1/"]
        ]]])
        #expect(output.items.count == 1)
        #expect(output.items[0].detail == "yesterday · Notes")
        #expect(output.quotedText(plugin: .brave, selection: [0]) == nil)
        #expect(throws: PluginIssue.self) { try PluginResults.web(["other": ["results": []]]) }
    }

    @Test func duplicateToolsAreInvalidEvenAcrossPages() throws {
        var seen = Set<String>()
        try PluginMCP.validateTools([["name": "search"]], seen: &seen)
        #expect(throws: PluginIssue.self) { try PluginMCP.validateTools([["name": "search"]], seen: &seen) }
        #expect(throws: PluginIssue.self) { try PluginMCP.validateTools([["name": 2]], seen: &seen) }
    }

    @Test @MainActor func pauseCancelsRunningSearchAndKeepsOnlyRedactedHistory() async throws {
        let library = PluginLibrary(runner: { _, _ in
            try? await Task.sleep(nanoseconds: 35_000_000)
            return PluginResult(items: [.init(title: "Sensitive preview")])
        })
        let panel = UUID()
        try await library.connect(account, remember: false)
        library.run(.brave, input: .init(query: "Sensitive query"), panel: panel)
        await Task.yield()
        library.setPaused(true, for: .brave)
        library.run(.brave, input: .init(query: "sensitive"), panel: panel)
        #expect(library.enabled.isEmpty)
        #expect(library.calls.isEmpty)
        library.setPaused(false, for: .brave)
        try await Task.sleep(nanoseconds: 60_000_000)
        #expect(library.calls.isEmpty)
        #expect(library.enabled.contains(.brave))
        let events = library.activity.map(\.event)
        #expect(events.contains("Search stopped"))
        #expect(!events.contains { $0.localizedStandardContains("Sensitive") || $0.contains(account.token) })
        try await library.reset()
        #expect(library.activity.isEmpty)
    }
}
