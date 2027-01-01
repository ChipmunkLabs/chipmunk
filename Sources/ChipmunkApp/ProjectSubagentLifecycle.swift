import Foundation

/// Local observation times, not provider execution or billing facts. A
/// claimed request may have reached the provider; it is never auto-replayed.
struct ProjectSubagentLifecycle: Codable, Equatable {
    let queuedAt: Date
    var claimedAt: Date?
    var firstOutputAt: Date?
    var terminalAt: Date?

    mutating func claim(at date: Date = Date()) {
        guard claimedAt == nil, terminalAt == nil else { return }
        claimedAt = max(queuedAt, date)
    }

    mutating func observeOutput(at date: Date = Date()) {
        guard let claimedAt, firstOutputAt == nil, terminalAt == nil else { return }
        firstOutputAt = max(claimedAt, date)
    }

    mutating func finish(at date: Date = Date()) {
        guard terminalAt == nil else { return }
        terminalAt = max(date, firstOutputAt ?? claimedAt ?? queuedAt)
    }

    mutating func revokeUnsentClaim() {
        claimedAt = nil
        firstOutputAt = nil
    }

    var latest: Date { terminalAt ?? firstOutputAt ?? claimedAt ?? queuedAt }

    func valid(for state: ProjectSubagentResult.State, hasOutput: Bool) -> Bool {
        let dates = Date.distantPast...Date.distantFuture
        guard dates.contains(queuedAt),
              claimedAt.map({ dates.contains($0) && $0 >= queuedAt }) ?? true,
              firstOutputAt.map({ first in claimedAt.map { dates.contains(first) && first >= $0 } ?? false }) ?? true,
              terminalAt.map({ terminal in dates.contains(terminal) && terminal >= (firstOutputAt ?? claimedAt ?? queuedAt) }) ?? true,
              !hasOutput || firstOutputAt != nil else { return false }
        switch state {
        case .queued:
            return claimedAt == nil && firstOutputAt == nil && terminalAt == nil
        case .running:
            return claimedAt != nil && terminalAt == nil
        case .complete, .failed:
            return claimedAt != nil && terminalAt != nil
        case .interrupted, .stopped:
            return terminalAt != nil
        case .skipped:
            return claimedAt == nil && terminalAt != nil
        }
    }

    func follows(_ prior: Self) -> Bool {
        queuedAt == prior.queuedAt &&
            (prior.claimedAt.map { claimedAt == $0 } ?? true) &&
            (prior.firstOutputAt.map { firstOutputAt == $0 } ?? true) &&
            (prior.terminalAt.map { terminalAt == $0 } ?? true)
    }

    var label: String {
        let format = Date.FormatStyle(date: .abbreviated, time: .standard)
        if let claimedAt {
            if let terminalAt {
                let seconds = terminalAt.timeIntervalSince(claimedAt)
                return "Claimed \(claimedAt.formatted(format)) · terminal observation after \(Self.duration(seconds))"
            }
            return "Request claimed \(claimedAt.formatted(format)) · may have run"
        }
        if let terminalAt { return "No recorded dispatch · closed \(terminalAt.formatted(format))" }
        return "Queued \(queuedAt.formatted(format))"
    }

    var firstOutputLabel: String? {
        guard let claimedAt, let firstOutputAt else { return nil }
        return "First visible output after " + Self.duration(firstOutputAt.timeIntervalSince(claimedAt))
    }

    private static func duration(_ value: TimeInterval) -> String {
        let seconds = Int(min(max(0, value), Double(Int32.max)))
        if seconds >= 60 { return "\(seconds / 60)m \(seconds % 60)s" }
        return "\(seconds)s"
    }
}
