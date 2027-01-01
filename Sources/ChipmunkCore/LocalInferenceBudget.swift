import Foundation

/// User-controlled, local-client response boundaries, not a provider quota or
/// a token estimate. A disabled boundary preserves the provider's defaults.
public struct LocalInferenceBudget: Codable, Equatable, Sendable {
    public enum TimeLimit: Int, Codable, CaseIterable, Sendable, Identifiable {
        case off = 0, thirtySeconds = 30, oneMinute = 60, twoMinutes = 120, fiveMinutes = 300
        public var id: Self { self }
        public var seconds: Int? { self == .off ? nil : rawValue }
        public var label: String {
            switch self {
            case .off: return "Provider default"
            case .thirtySeconds: return "30 seconds"
            case .oneMinute: return "1 minute"
            case .twoMinutes: return "2 minutes"
            case .fiveMinutes: return "5 minutes"
            }
        }
    }
    public enum OutputLimit: Int, Codable, CaseIterable, Sendable, Identifiable {
        case off = 0, eightKiB = 8, sixteenKiB = 16, thirtyTwoKiB = 32, sixtyFourKiB = 64, oneTwentyEightKiB = 128
        public var id: Self { self }
        public var bytes: Int? { self == .off ? nil : rawValue * 1024 }
        public var label: String { self == .off ? "Provider default" : "\(rawValue) KiB" }
    }
    public let time: TimeLimit
    public let output: OutputLimit
    public init(time: TimeLimit = .off, output: OutputLimit = .off) {
        self.time = time; self.output = output
    }
    /// A task may narrow the owner's configured limits, never widen them.
    public func tightened(by other: Self) -> Self {
        func narrower<T: RawRepresentable>(_ a: T, _ b: T) -> T where T.RawValue == Int {
            if a.rawValue == 0 { return b }
            if b.rawValue == 0 { return a }
            return a.rawValue <= b.rawValue ? a : b
        }
        return .init(time: narrower(time, other.time), output: narrower(output, other.output))
    }
    public static let unrestricted = Self()
    public var enabled: Bool { time != .off || output != .off }
}

public enum LocalInferenceStop: String, Codable, LocalizedError, Sendable {
    case deadline, visibleOutput
    public var errorDescription: String? {
        switch self {
        case .deadline: return "Chipmunk stopped the local reply at your selected time limit. Partial text was retained."
        case .visibleOutput: return "Chipmunk stopped the local reply at your selected visible-text limit. Partial text was retained."
        }
    }
}

/// Exact accepted visible text from one bounded request. It never stores
/// credentials or prompts. A structured cancellation race waits for the
/// original stream to unwind rather than leaving a detached model request.
actor LocalInferenceCapture {
    private let limit: Int?
    private let emit: @Sendable (String) async -> Void
    private let signals: AsyncStream<LocalInferenceStop>.Continuation
    private var accepted = ""
    private var byteCount = 0
    private var stopped: LocalInferenceStop?
    private var closed = false

    init(limit: Int?, signal: AsyncStream<LocalInferenceStop>.Continuation,
         emit: @escaping @Sendable (String) async -> Void) {
        self.limit = limit; self.signals = signal; self.emit = emit
    }

    func receive(_ chunk: String) async {
        guard !closed, stopped == nil, !chunk.isEmpty else { return }
        let size = chunk.utf8.count
        let remaining = limit.map { max(0, $0 - byteCount) }
        let overflow = remaining.map { size > $0 } ?? false
        let visible: String
        if overflow, let remaining {
            // Prefix on a UTF-8 boundary, never introduce a replacement
            // character from a split scalar. At most three bytes are dropped.
            var bytes = Array(chunk.utf8.prefix(remaining))
            while !bytes.isEmpty && String(bytes: bytes, encoding: .utf8) == nil { bytes.removeLast() }
            visible = String(bytes: bytes, encoding: .utf8) ?? ""
        } else { visible = chunk }
        if overflow { stopped = .visibleOutput }
        byteCount += visible.utf8.count
        accepted += visible
        if !visible.isEmpty { await emit(visible) }
        if overflow { signals.yield(.visibleOutput) }
    }

    /// Close the capture before cancellation. If the byte guard already
    /// fired, keep that exact reason even when a time boundary races it.
    func stop(_ reason: LocalInferenceStop) -> (String, LocalInferenceStop) {
        if stopped == nil { stopped = reason }
        closed = true
        signals.finish()
        return (accepted, stopped ?? reason)
    }

    func pendingStop() -> LocalInferenceStop? { stopped }

    func finish() -> (String, LocalInferenceStop?) {
        closed = true
        signals.finish()
        return (accepted, stopped)
    }
}

/// Internal generic runner makes the real race independently testable with
/// deterministic short durations and a cooperative disposable stream.
/// No detached task is launched and no future request inherits the capture.
enum LocalInferenceRace {
    private enum Event: Sendable {
        case provider(OMLXStreamResult), stopped(LocalInferenceStop)
    }
    static func run(
        visibleBytes: Int?, timeout: Duration?,
        receive: @escaping @Sendable (String) async -> Void,
        operation: @escaping @Sendable (@escaping @Sendable (String) async -> Void) async throws -> OMLXStreamResult
    ) async throws -> OMLXStreamResult {
        let signal = AsyncStream<LocalInferenceStop>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let capture = LocalInferenceCapture(limit: visibleBytes, signal: signal.continuation, emit: receive)
        return try await withThrowingTaskGroup(of: Event.self) { group in
            group.addTask {
                do {
                    let result = try await operation { delta in
                        guard !Task.isCancelled else { return }
                        await capture.receive(delta)
                    }
                    return .provider(result)
                } catch {
                    try Task.checkCancellation()
                    if let reason = await capture.pendingStop() { return .stopped(reason) }
                    throw error
                }
            }
            group.addTask {
                for await reason in signal.stream {
                    try Task.checkCancellation()
                    return .stopped(reason)
                }
                throw CancellationError()
            }
            if let timeout {
                group.addTask {
                    try await Task.sleep(for: timeout)
                    try Task.checkCancellation()
                    return .stopped(.deadline)
                }
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw CancellationError() }
            try Task.checkCancellation()
            switch first {
            case .provider(let result):
                let (text, stop) = await capture.finish()
                if let stop { return OMLXStreamResult(fullText: text, completed: false, localStop: stop) }
                return result
            case .stopped(let reason):
                let (text, exactReason) = await capture.stop(reason)
                group.cancelAll()
                return OMLXStreamResult(fullText: text, completed: false, localStop: exactReason)
            }
        }
    }
}
