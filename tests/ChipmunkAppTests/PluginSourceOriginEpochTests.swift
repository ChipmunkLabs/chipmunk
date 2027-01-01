import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

@MainActor
struct PluginSourceOriginEpochTests {
    @Test func sameProjectChatSwitchAndPrivacyRoundTripInvalidateExactOriginWithoutUI() async throws {
        let fixture = await WorkspaceModelFixture(persistWorkspace: true)
        defer { fixture.cleanup() }
        let model = fixture.model
        let first = Session(), second = Session()
        let createdProject = model.projects.create("Synthetic project")
        let project = try #require(createdProject)
        let createdUnrelated = model.projects.create("Unrelated synthetic")
        let unrelated = try #require(createdUnrelated)
        model.projects.move(first.id, to: project); model.projects.move(second.id, to: project)
        model.current = first
        let reviewed = model.pluginReviewEpoch
        model.projects.rename(unrelated, to: "Other project")
        #expect(model.pluginReviewEpoch == reviewed)
        model.current = second
        model.current = first
        #expect(model.current?.id == first.id && model.plugins.projectID == project)
        #expect(model.pluginReviewEpoch == reviewed + 2)
        let privacyReviewed = model.pluginReviewEpoch
        model.projects.toggleLocalOnly(project)
        model.projects.toggleLocalOnly(project)
        #expect(model.projects.project(for: first.id)?.localOnly != true)
        #expect(model.pluginReviewEpoch == privacyReviewed + 2)
        let streamReviewed = model.pluginReviewEpoch
        model.isStreaming = true; model.isStreaming = false
        #expect(!model.isStreaming && model.pluginReviewEpoch == streamReviewed + 1)
        let noChange = model.pluginReviewEpoch
        var update = first; update.title = "Same chat changed text"
        model.current = update
        #expect(model.pluginReviewEpoch == noChange)
    }
}
