import Foundation

/// Optional, app-owned accounting without coupling the model client to a
/// particular storage or interface. One reservation per real inference,
/// including multi-turn tools and scheduled jobs; discovery doesn't count.
public struct ModelUsageHooks: Sendable {
    public enum Outcome: Sendable { case completed, failed, cancelled, interrupted }
    public let begin: @Sendable (_ model: String, _ apple: Bool) async throws -> UUID
    public let finish: @Sendable (_ id: UUID, _ outcome: Outcome, _ input: Int?, _ output: Int?) async -> Void
    public let localBudget: @Sendable () async -> LocalInferenceBudget
    public let firstVisibleDelta: @Sendable (UUID) async -> Void

    public init(begin: @escaping @Sendable (String, Bool) async throws -> UUID,
                finish: @escaping @Sendable (UUID, Outcome, Int?, Int?) async -> Void,
                localBudget: @escaping @Sendable () async -> LocalInferenceBudget = { .unrestricted },
                firstVisibleDelta: @escaping @Sendable (UUID) async -> Void = { _ in }) {
        self.begin = begin
        self.finish = finish
        self.localBudget = localBudget
        self.firstVisibleDelta = firstVisibleDelta
    }
}

/// A request was not dispatched because the local accounting policy refused
/// it. The message is produced by Chipmunk's ledger, not a provider response.
public struct ModelUsagePolicyError: LocalizedError, Sendable {
    public let reason: String
    public init(_ reason: String) { self.reason = reason }
    public var errorDescription: String? { reason }
}

/// Per-request marker used by local and cloud streams. It retains only a
/// Boolean, never the actual delta text, and claims first *non-whitespace*
/// visible text once even if a transport calls concurrently.
public final class FirstVisibleTextProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false
    public init() {}
    public func claim(_ delta: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !claimed, !delta.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        claimed = true
        return true
    }
}
