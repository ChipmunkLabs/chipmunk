import Foundation

/// Synchronous one-generation-at-a-time claim.
///
/// `send` and `retry` claim before their first `await`, so two rapid
/// taps in the same run-loop turn cannot both start a generation from
/// the same session snapshot (which would share draft/stream state).
/// The claim is released when the generation ends — including when
/// setup fails before streaming starts — so a failed or stopped
/// reply can be retried without restarting the app.
public struct GenerationClaim: Sendable {
    private var inFlight = false

    public init() {}

    /// Takes the claim. Returns `false` while a generation is in
    /// flight, so a second rapid send or retry is rejected.
    public mutating func claim() -> Bool {
        guard !inFlight else { return false }
        inFlight = true
        return true
    }

    public mutating func release() {
        inFlight = false
    }
}
