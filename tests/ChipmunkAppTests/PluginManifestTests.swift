import Foundation
import Testing
@testable import ChipmunkApp

@MainActor
struct PluginManifestTests {
    @Test func allBuiltInActionsHaveStableBoundedReadContracts() {
        let manifests = WorkspacePlugin.allCases.map { PluginManifest($0) }
        #expect(Set(manifests.map(\.id)).count == manifests.count)
        for contract in manifests {
            #expect(contract.revision > 0 && contract.minimumHostVersion == 1)
            #expect(!contract.tools.isEmpty)
            #expect(Set(contract.tools.map(\.id)).count == contract.tools.count)
            #expect(contract.accepts(.init(query: "read this")))
            #expect(!contract.accepts(.init(query: String(repeating: "é", count: 257))))
            #expect(!contract.accepts(.init(query: "line\nbreak")))
            #expect(!contract.accepts(.init(query: "private", includePrivate: true)))
        }
        let slack = PluginManifest(.slack, privateSlack: true)
        #expect(slack.accepts(.init(query: "private", includePrivate: true)))
        #expect(slack.tools.count == 2)
        #expect(PluginManifest(.github, method: .cli).destination == "api.github.com")
        #expect(PluginManifest(.github, method: .cli).transport == "Account-bound HTTPS · GitHub CLI credential")
        #expect(PluginManifest(.github, method: .cli).revision == 2)
        #expect(Set(PluginManifest(.github, method: .cli).tools.map(\.id)) == ["rest_search_pull_requests","rest_search_issues","rest_pull_request_diff"])
        #expect(PluginManifest(.github).tools.contains { $0.id == "pull_request_read" })
    }

    @Test func accessListSupportsRevokingOneOtherProject() async throws {
        let library = PluginLibrary(connector: { $0 })
        try await library.connect(PluginAccount(.gmail), remember: false)
        let first = UUID(), second = UUID()
        for project in [first, second] {
            library.activateProject(project)
            library.setAllowed(true, plugin: .gmail, project: project)
        }
        let ticket = try #require(library.ticket(for: .gmail))
        #expect(library.allowedProjects(for: .gmail) == [first, second])
        library.revoke(.gmail, project: first)
        #expect(library.allowedProjects(for: .gmail) == [second])
        #expect(library.ticket(for: .gmail) == ticket)
        library.activateProject(first)
        #expect(library.ticket(for: .gmail) == nil)
        library.setPaused(true, for: .gmail)
        #expect(library.allowedProjects(for: .gmail).isEmpty)
    }

    @Test func timeoutDiscardsLateResultsAndLeavesNextRequestIndependent() async throws {
        let library = PluginLibrary(searchDeadline: .milliseconds(70), connector: { $0 }, runner: { _, request in
            if request.query == "slow" { try? await Task.sleep(for: .seconds(3)) }
            return .init(items: [.init(title: request.query)])
        })
        try await library.connect(PluginAccount(.linear), remember: false)
        let panel = UUID()
        library.run(.linear, input: .init(query: "slow"), panel: panel)
        for _ in 0..<150 {
            if case .failed = library.calls[panel]?.state { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        guard case .failed(let issue) = library.calls[panel]?.state else {
            Issue.record("Expected a timeout")
            return
        }
        #expect(issue.contains("timed out"))
        #expect(library.insertion(for: panel, selection: [0]) == nil)
        library.run(.linear, input: .init(query: "fresh"), panel: panel)
        for _ in 0..<100 where library.insertion(for: panel, selection: [0]) == nil {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(library.insertion(for: panel, selection: [0])?.contains("fresh") == true)
        #expect(!library.activity.contains { $0.event.contains("slow") || $0.event.contains("fresh") })
    }
}
