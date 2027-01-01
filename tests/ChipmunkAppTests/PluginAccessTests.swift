import Foundation
import Testing
@testable import ChipmunkApp

@MainActor
struct PluginAccessTests {
    @Test func permissionIsBoundToProjectPluginAndLiveConnection() async throws {
        let plugins = PluginLibrary(connector: { $0 }, runner: { _, _ in
            PluginResult(items: [.init(title: "read")])
        })
        let fixture = await WorkspaceModelFixture(plugins: plugins)
        defer { fixture.cleanup() }
        let model = fixture.model
        try await plugins.connect(PluginAccount(.gmail), remember: false)
        try await plugins.connect(PluginAccount(.slack), remember: false)
        let project = model.projects.create("first")
        let id = try #require(project)
        let other = model.projects.create("second")
        await model.newSession(in: id)
        let session = try #require(model.current?.id)
        #expect(plugins.projectID == id && !plugins.canUse(.gmail))
        let panel = UUID()
        plugins.run(.gmail, input: .init(query: "draft"), panel: panel)
        #expect(plugins.calls.isEmpty)
        plugins.setAllowed(true, plugin: .gmail, project: id)
        #expect(plugins.canUse(.gmail) && !plugins.canUse(.slack))
        plugins.run(.gmail, input: .init(query: "authorized"), panel: panel)
        for _ in 0..<50 where plugins.insertion(for: panel, selection: [0]) == nil {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(plugins.insertion(for: panel, selection: [0])?.contains("read") == true)
        model.projects.move(session, to: other)
        plugins.setAllowed(true, plugin: .gmail, project: id)
        #expect(!plugins.canUse(.gmail) && plugins.calls.isEmpty)
        model.projects.move(session, to: id)
        #expect(plugins.canUse(.gmail))
        plugins.setPaused(true, for: .gmail)
        plugins.setPaused(false, for: .gmail)
        #expect(!plugins.canUse(.gmail))
        plugins.setAllowed(true, plugin: .gmail, project: id)
        try await plugins.disconnect(.gmail)
        try await plugins.connect(PluginAccount(.gmail), remember: false)
        #expect(!plugins.canUse(.gmail))
        model.projects.move(session, to: nil)
        #expect(plugins.projectID == nil && plugins.canUse(.gmail))
    }

    @Test func reviewPermissionCannotSurviveScopeSwitchOrRegrant() async throws {
        let plugins = PluginLibrary(connector: { $0 }, pullReader: { _, _ in
            try? await Task.sleep(nanoseconds: 50_000_000)
            return "sample diff"
        })
        try await plugins.connect(PluginAccount(.github), remember: false)
        let pr = try #require(GitHubPullRequest("demo/sample#4"))
        let id = UUID()
        let personal = plugins.ticket(for: .github)
        plugins.activateProject(id)
        await #expect(throws: ReviewIssue.self) { try await plugins.githubDiff(pr) }
        plugins.setAllowed(true, plugin: .github, project: id)
        await #expect(throws: ReviewIssue.self) { try await plugins.githubDiff(pr, approved: personal) }
        let approved = plugins.ticket(for: .github)
        let read = Task { try await plugins.githubDiff(pr, approved: approved) }
        for _ in 0..<50 where plugins.activity.first?.event != "Requested PR diff" {
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        plugins.setAllowed(false, plugin: .github, project: id)
        plugins.setAllowed(true, plugin: .github, project: id)
        await #expect(throws: (any Error).self) { try await read.value }
        await #expect(throws: ReviewIssue.self) { try await plugins.githubDiff(pr, approved: approved) }
        #expect(try await plugins.githubDiff(pr) == "sample diff")
    }
}
