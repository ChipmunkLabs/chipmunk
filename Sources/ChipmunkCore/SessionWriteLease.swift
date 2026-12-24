import Foundation

/// A one-way cancellation lease for writes started by a chat generation.
///
/// `stop()` during setup invalidates the lease synchronously, before the
/// generation claim is released for a newer action. Store operations check
/// the lease immediately before touching disk, so a setup write that was
/// suspended (for example on a slow actor call or in a gated test store)
/// cannot land after it was cancelled. A write that already reached the
/// store before invalidation is allowed to finish and is reconciled by the
/// view model instead of being reverted.
public final class SessionWriteLease: @unchecked Sendable {
    private let lock = NSLock()
    private var valid = true

    public init() {}

    public var isValid: Bool {
        lock.lock()
        defer { lock.unlock() }
        return valid
    }

    public func invalidate() {
        lock.lock()
        valid = false
        lock.unlock()
    }
}
