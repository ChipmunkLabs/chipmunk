import Foundation

/// Token counts actually supplied by the runtime. Nil means it did not
/// report that dimension; zero remains a known provider-reported value.
public struct ReportedModelUsage: Equatable, Sendable {
    public let input: Int?
    public let output: Int?
    public init(input: Int? = nil, output: Int? = nil) {
        self.input = input.flatMap { (0...1_000_000_000_000).contains($0) ? $0 : nil }
        self.output = output.flatMap { (0...1_000_000_000_000).contains($0) ? $0 : nil }
    }
}

/// One witness per actual request, not global/model-wide accounting.
public final class ReportedModelUsageWitness: @unchecked Sendable {
    private let lock = NSLock()
    private var value = ReportedModelUsage()
    public init() {}
    public func record(input: Int?, output: Int?) -> ReportedModelUsage? {
        lock.lock(); defer { lock.unlock() }
        let next = ReportedModelUsage(input: ReportedModelUsage(input: input).input ?? value.input,
                                      output: ReportedModelUsage(output: output).output ?? value.output)
        guard next != value else { return nil }
        value = next; return next
    }
    public var current: ReportedModelUsage {
        lock.lock(); defer { lock.unlock() }; return value
    }
}
