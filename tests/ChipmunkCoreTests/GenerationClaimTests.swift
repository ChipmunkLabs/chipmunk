import Foundation
import Testing
@testable import ChipmunkCore

/// The one-generation-at-a-time claim used by send and retry:
/// a second rapid attempt while a generation is in flight must be
/// rejected, and the claim must free up when the generation ends
/// (including when setup fails before streaming starts).
struct GenerationClaimTests {
    @Test func firstClaimSucceeds() {
        var claim = GenerationClaim()
        let first = claim.claim()
        #expect(first)
    }

    @Test func secondClaimWhileInFlightIsRejected() {
        var claim = GenerationClaim()
        let first = claim.claim()
        #expect(first)
        let second = claim.claim()
        #expect(!second)
        let third = claim.claim()
        #expect(!third)
    }

    @Test func claimSucceedsAgainAfterRelease() {
        var claim = GenerationClaim()
        let first = claim.claim()
        #expect(first)
        claim.release()
        let second = claim.claim()
        #expect(second)
    }

    @Test func releaseWithoutClaimIsHarmless() {
        var claim = GenerationClaim()
        claim.release()
        let first = claim.claim()
        #expect(first)
    }
}
