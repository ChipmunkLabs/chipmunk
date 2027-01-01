import Foundation

/// Only observed *completed* inference attempts contribute to these metrics.
/// Interrupted work is counted in the ordinary usage totals, not silently
/// treated as a comparable successful latency/rate sample.
struct UsagePerformance: Equatable, Sendable {
    let completedCount: Int
    let elapsedSamples: Int
    let medianElapsed: TimeInterval?
    let p95Elapsed: TimeInterval?
    let firstVisibleSamples: Int
    let medianFirstVisible: TimeInterval?
    let outputRateSamples: Int
    /// Weighted end-to-end reported output tokens divided by known positive
    /// elapsed time. Not decoding speed, estimated tokens, or account spend.
    let reportedOutputPerSecond: Double?

    init(_ records: [UsageRecord]) {
        let completed = records.filter { $0.outcome == .completed }
        completedCount = completed.count
        let elapsed = completed.compactMap(\.elapsed).filter { $0.isFinite && $0 >= 0 }.sorted()
        elapsedSamples = elapsed.count
        medianElapsed = Self.median(elapsed)
        // Don't present an extreme percentile from a tiny sample as a
        // trustworthy distribution estimate.
        if elapsed.count >= 10 {
            let rank = max(0, Int(ceil(0.95 * Double(elapsed.count))) - 1)
            p95Elapsed = elapsed[rank]
        } else { p95Elapsed = nil }
        let first = completed.compactMap { record -> Double? in
            guard let value = record.firstVisibleElapsed, value.isFinite, value >= 0,
                  record.elapsed.map({ value <= $0 }) ?? false else { return nil }
            return value
        }.sorted()
        firstVisibleSamples = first.count
        medianFirstVisible = Self.median(first)
        let measured = completed.compactMap { record -> (tokens: Double, time: Double)? in
            guard let tokens = record.outputTokens, tokens >= 0,
                  let time = record.elapsed, time.isFinite, time > 0 else { return nil }
            return (Double(tokens), time)
        }
        outputRateSamples = measured.count
        let totalTime = measured.reduce(0) { $0 + $1.time }
        let totalTokens = measured.reduce(0) { $0 + $1.tokens }
        let rate = totalTime > 0 ? totalTokens / totalTime : .nan
        reportedOutputPerSecond = rate.isFinite ? rate : nil
    }

    private static func median(_ sorted: [Double]) -> Double? {
        guard !sorted.isEmpty else { return nil }
        let middle = sorted.count / 2
        if sorted.count % 2 == 1 { return sorted[middle] }
        return sorted[middle - 1] / 2 + sorted[middle] / 2
    }
}

/// Privacy-limited summary suitable for explicit user review/copy. No raw
/// record IDs, dates of individual requests, model names, API endpoints,
/// account identifiers, prompts, or responses are included.
enum UsageSummaryReport {
    static func make(snapshot: UsageSnapshot, week: Bool) -> String {
        let total = week ? snapshot.week : snapshot.day
        var lines = ["# Chipmunk usage summary — \(week ? "rolling 7 days" : "rolling 24 hours")",
                     "", "Observed local ledger metadata only. Unknown values are not estimated.",
                     "No account billing, provider quotas, model names, request text, IDs or individual timestamps.",
                     "", "## All routes"]
        lines += rows(total)
        for route in snapshot.routes {
            let value = week ? route.week : route.day
            guard value.requests > 0 else { continue }
            lines += ["", "## \(route.route.rawValue)"] + rows(value)
        }
        return lines.joined(separator: "\n")
    }
    private static func rows(_ value: UsageTotals) -> [String] {
        let perf = value.performance
        func numeric(_ value: Double?, suffix: String) -> String {
            guard let value else { return "Unreported" }
            return String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), value) + suffix
        }
        return ["Requests: \(value.requests) | Completed: \(value.completed) | Failed: \(value.failed) | Interrupted: \(value.interrupted) | Cancelled: \(value.cancelled) | Running: \(value.inFlight)",
                "Provider-reported input tokens: \(value.knownInputTokens.map { String($0) } ?? "Unreported") (\(value.unknownInputRequests) attempts unreported)",
                "Provider-reported output tokens: \(value.knownOutputTokens.map { String($0) } ?? "Unreported") (\(value.unknownOutputRequests) attempts unreported)",
                "Median completed duration: \(numeric(perf.medianElapsed, suffix: " s")) (\(perf.elapsedSamples) completed samples)",
                "95th percentile completed duration: \(numeric(perf.p95Elapsed, suffix: " s")) (shown only with ≥10 measured completions)",
                "Median first visible text: \(numeric(perf.medianFirstVisible, suffix: " s")) (\(perf.firstVisibleSamples) completed samples)",
                "Reported output / end-to-end time: \(numeric(perf.reportedOutputPerSecond, suffix: " tokens/s")) (\(perf.outputRateSamples) completed samples; not decode rate)"]
    }
}
