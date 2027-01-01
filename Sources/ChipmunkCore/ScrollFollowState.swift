import Foundation

/// Decides whether the transcript should follow new streaming output.
///
/// The view feeds this state its measured transcript layout. The state keeps
/// following while the reader is at the bottom, stops following when the
/// reader scrolls upward into earlier messages, and resumes only when the
/// reader returns to the bottom. Content growth alone (new tokens arriving)
/// never turns following off and never turns it back on: that lets streaming
/// keep up when the reader is already at the bottom while leaving a reader
/// who scrolled up undisturbed.
public struct ScrollFollowState: Equatable, Sendable {
    /// Distance from the true bottom (in points) still counted as being at
    /// the bottom. Covers rounding and small layout differences.
    public let tolerance: Double
    public private(set) var isFollowing: Bool
    private var lastOffset: Double?
    /// Smallest decrease treated as an upward movement; filters floating
    /// point noise without swallowing sub-point trackpad deltas.
    private static let offsetEpsilon = 0.000_001

    public init(tolerance: Double = 8) {
        self.tolerance = tolerance
        self.isFollowing = true
        self.lastOffset = nil
    }

    /// Records the current scroll geometry. `offset` is the distance from
    /// the top of the scroll view to the top of its content (0 at the top),
    /// `contentHeight` includes any bottom padding, and `viewportHeight` is
    /// the visible scroll-view height.
    public mutating func update(contentHeight: Double, viewportHeight: Double, offset: Double) {
        let maxOffset = max(0, contentHeight - viewportHeight)
        let clampedOffset = min(max(offset, 0), maxOffset)
        let distanceFromBottom = maxOffset - clampedOffset

        if distanceFromBottom <= tolerance {
            isFollowing = true
        } else if let lastOffset, clampedOffset < lastOffset - Self.offsetEpsilon {
            // The reader moved upward, away from the bottom. Even sub-point
            // deltas accumulate across events because each event is compared
            // with the previous offset, so gradual trackpad movement stops
            // following once it passes the bottom tolerance. New output
            // grows the content without changing the offset, so growth is
            // never mistaken for scrolling away.
            isFollowing = false
        }
        lastOffset = clampedOffset
    }

    /// Explicit navigation must stop following before its new geometry is
    /// measured, otherwise the next streaming delta can undo the jump.
    public mutating func pause() {
        isFollowing = false
        lastOffset = nil
    }

    /// Starts over for a newly opened session: follow the bottom until the
    /// reader scrolls away.
    public mutating func reset() {
        isFollowing = true
        lastOffset = nil
    }
}
