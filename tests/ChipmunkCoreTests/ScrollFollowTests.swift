import Foundation
import Testing
@testable import ChipmunkCore

/// Transcript auto-follow rules: follow new output while the reader is at
/// the bottom (short or long transcripts), stop when they scroll up into
/// earlier messages, never resume from content growth alone, and reset for
/// a newly opened session.
struct ScrollFollowTests {
    private let viewport = 500.0

    @Test func shortTranscriptCountsAsAtBottom() {
        var state = ScrollFollowState()
        state.update(contentHeight: 200, viewportHeight: viewport, offset: 0)
        #expect(state.isFollowing)
    }

    @Test func shortTranscriptGrowingPastViewportKeepsFollowing() {
        // A short transcript becomes scrollable while streaming. Content
        // growth leaves the scroll offset unchanged and must not turn
        // following off, or the first tokens would stop auto-scroll.
        var state = ScrollFollowState()
        state.update(contentHeight: 200, viewportHeight: viewport, offset: 0)
        state.update(contentHeight: 700, viewportHeight: viewport, offset: 0)
        #expect(state.isFollowing)
        // After the view scrolls to the new bottom, it is still at bottom.
        state.update(contentHeight: 700, viewportHeight: viewport, offset: 200)
        #expect(state.isFollowing)
    }

    @Test func longTranscriptAtBottomFollows() {
        var state = ScrollFollowState()
        state.update(contentHeight: 1200, viewportHeight: viewport, offset: 700)
        #expect(state.isFollowing)
    }

    @Test func scrollingUpStopsFollowing() {
        var state = ScrollFollowState()
        state.update(contentHeight: 1200, viewportHeight: viewport, offset: 700)
        // 9pt from bottom is beyond the 8pt tolerance and is a decrease.
        state.update(contentHeight: 1200, viewportHeight: viewport, offset: 691)
        #expect(!state.isFollowing)
    }

    @Test func withinBottomToleranceStillCountsAsBottom() {
        var state = ScrollFollowState()
        state.update(contentHeight: 1200, viewportHeight: viewport, offset: 700)
        // 8pt from bottom is within tolerance (e.g. rounding/padding).
        state.update(contentHeight: 1200, viewportHeight: viewport, offset: 692)
        #expect(state.isFollowing)
    }

    @Test func gradualSubPointScrollUpStopsFollowingPastTolerance() {
        var state = ScrollFollowState()
        state.update(contentHeight: 1200, viewportHeight: viewport, offset: 700)
        var offset = 700.0
        // Trackpad scrolling can arrive in sub-point deltas. Moving up in
        // 0.25pt steps must still accumulate movement: following stays on
        // while within the 8pt tolerance...
        for _ in 0..<32 {
            offset -= 0.25
            state.update(contentHeight: 1200, viewportHeight: viewport, offset: offset)
            #expect(state.isFollowing)
        }
        // ...and stops once cumulative upward movement passes tolerance.
        offset -= 0.25
        state.update(contentHeight: 1200, viewportHeight: viewport, offset: offset)
        #expect(!state.isFollowing)
    }

    @Test func bottomPaddingIsIncludedInBottomDetection() {
        // 1200pt of transcript plus 16pt bottom padding: true max offset is
        // 716. Stopping 16pt above that is not the bottom.
        var state = ScrollFollowState()
        state.update(contentHeight: 1216, viewportHeight: viewport, offset: 716)
        #expect(state.isFollowing)
        state.update(contentHeight: 1216, viewportHeight: viewport, offset: 700)
        #expect(!state.isFollowing)
    }

    @Test func newOutputWhileFollowingKeepsFollowing() {
        var state = ScrollFollowState()
        state.update(contentHeight: 1200, viewportHeight: viewport, offset: 700)
        // Streaming token grows the content while the offset is unchanged.
        state.update(contentHeight: 1400, viewportHeight: viewport, offset: 700)
        #expect(state.isFollowing)
        // The view then scrolls to the new bottom.
        state.update(contentHeight: 1400, viewportHeight: viewport, offset: 900)
        #expect(state.isFollowing)
    }

    @Test func newOutputWhileReadingEarlierMessagesDoesNotPullReader() {
        var state = ScrollFollowState()
        state.update(contentHeight: 1200, viewportHeight: viewport, offset: 700)
        state.update(contentHeight: 1200, viewportHeight: viewport, offset: 200)
        #expect(!state.isFollowing)
        // More tokens arrive while the reader stays at the same offset.
        state.update(contentHeight: 1600, viewportHeight: viewport, offset: 200)
        #expect(!state.isFollowing)
        // The reader scrolls further up, then a little down but not to the
        // bottom: still not following.
        state.update(contentHeight: 1600, viewportHeight: viewport, offset: 100)
        #expect(!state.isFollowing)
        state.update(contentHeight: 1600, viewportHeight: viewport, offset: 150)
        #expect(!state.isFollowing)
    }

    @Test func scrollingBackToBottomResumesFollowing() {
        var state = ScrollFollowState()
        state.update(contentHeight: 1200, viewportHeight: viewport, offset: 700)
        state.update(contentHeight: 1200, viewportHeight: viewport, offset: 200)
        #expect(!state.isFollowing)
        state.update(contentHeight: 1200, viewportHeight: viewport, offset: 700)
        #expect(state.isFollowing)
        // And the next streamed growth keeps following.
        state.update(contentHeight: 1300, viewportHeight: viewport, offset: 700)
        #expect(state.isFollowing)
    }

    @Test func switchingSessionResetsToFollowing() {
        var state = ScrollFollowState()
        state.update(contentHeight: 1200, viewportHeight: viewport, offset: 700)
        state.update(contentHeight: 1200, viewportHeight: viewport, offset: 100)
        #expect(!state.isFollowing)
        // Opening another session resets state; its layout starts at the
        // top until the view jumps to the bottom, and following stays on.
        state.reset()
        #expect(state.isFollowing)
        state.update(contentHeight: 900, viewportHeight: viewport, offset: 0)
        #expect(state.isFollowing)
        state.update(contentHeight: 900, viewportHeight: viewport, offset: 400)
        #expect(state.isFollowing)
    }

    @Test func overscrollClampsToContentBounds() {
        var state = ScrollFollowState()
        // Rubber-band below the bottom (offset past max) still counts as
        // bottom, and does not corrupt the next upward-scroll check.
        state.update(contentHeight: 1200, viewportHeight: viewport, offset: 750)
        #expect(state.isFollowing)
        state.update(contentHeight: 1200, viewportHeight: viewport, offset: 691)
        #expect(!state.isFollowing)
    }

    @Test func viewportResizeKeepsReaderAtBottom() {
        var state = ScrollFollowState()
        state.update(contentHeight: 1200, viewportHeight: 500, offset: 700)
        // Window gets taller: max offset shrinks to 500; the clamped offset
        // is at bottom and following stays on.
        state.update(contentHeight: 1200, viewportHeight: 700, offset: 700)
        #expect(state.isFollowing)
    }
}
