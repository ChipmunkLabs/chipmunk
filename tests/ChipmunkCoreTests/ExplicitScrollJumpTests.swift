import Testing
@testable import ChipmunkCore

struct ExplicitScrollJumpTests {
    @Test func explicitNavigationPausesBeforeNewGeometryAndResumesAtBottom() {
        var state = ScrollFollowState()
        state.update(contentHeight: 1200, viewportHeight: 500, offset: 700)
        #expect(state.isFollowing)
        state.pause()
        #expect(!state.isFollowing)
        state.update(contentHeight: 1200, viewportHeight: 500, offset: 300)
        #expect(!state.isFollowing)
        state.update(contentHeight: 1500, viewportHeight: 500, offset: 300)
        #expect(!state.isFollowing)
        state.update(contentHeight: 1500, viewportHeight: 500, offset: 1000)
        #expect(state.isFollowing)
    }
}
