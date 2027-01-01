import Foundation
import Network

/// Bridges a single Network.framework callback to structured concurrency.
/// A cancellation/deadline actively settles the continuation even if the
/// transport never invokes its callback. Late or duplicate callbacks are
/// ignored; no suspension retains a terminal continuation or response body.
private final class DeviceLinkOneShot<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Error>?
    private var settled = false
    private var earlyResult: Result<Value, Error>?

    func install(_ value: CheckedContinuation<Value, Error>) -> Bool {
        lock.lock()
        if settled {
            let result = earlyResult
            earlyResult = nil
            lock.unlock()
            if let result { value.resume(with: result) }
            else { value.resume(throwing: CancellationError()) }
            return false
        }
        continuation = value
        lock.unlock()
        return true
    }

    func finish(_ result: Result<Value, Error>) {
        lock.lock()
        guard !settled else { lock.unlock(); return }
        settled = true
        let waiter = continuation
        continuation = nil
        if waiter == nil { earlyResult = result }
        lock.unlock()
        waiter?.resume(with: result)
    }
}

/// One exact connection owns one bridge and one replaceable monotonic
/// deadline. Its terminal state is independent of Network callback queues.
/// It never cancels a host's authenticated durable operation handler; only
/// the transport and its own pending frame callbacks are completed here.
final class DeviceLinkCallbackBridge: @unchecked Sendable {
    enum End: Equatable { case offline, cancelled }
    private let lock = NSLock()
    private var terminal: End?
    private var pending: [UUID: (End) -> Void] = [:]
    private var deadlineToken: UUID?
    private let cancelTransport: @Sendable () -> Void
    private let onClose: (@Sendable (End) -> Void)?

    init(cancelTransport: @escaping @Sendable () -> Void, onClose: (@Sendable (End) -> Void)? = nil) {
        self.cancelTransport = cancelTransport; self.onClose = onClose
    }
    var isOpen: Bool { lock.lock(); defer { lock.unlock() }; return terminal == nil }
    var pendingCount: Int { lock.lock(); defer { lock.unlock() }; return pending.count }
    static func error(_ end: End) -> Error { end == .cancelled ? CancellationError() : DeviceLinkError.offline }

    private func add(_ id: UUID, failed: @escaping (End) -> Void) -> End? {
        lock.lock(); defer { lock.unlock() }
        if let terminal { return terminal }
        pending[id] = failed
        return nil
    }
    private func complete(_ id: UUID) -> End? {
        lock.lock(); defer { lock.unlock() }
        pending[id] = nil
        return terminal
    }

    func wait<Value>(_ register: (@escaping @Sendable (Result<Value, Error>) -> Void) -> Void) async throws -> Value {
        let gate = DeviceLinkOneShot<Value>(), id = UUID()
        let value: Value = try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { continuation in
                guard gate.install(continuation) else { return }
                if let ended = add(id, failed: { gate.finish(.failure(Self.error($0))) }) {
                    gate.finish(.failure(Self.error(ended))); return
                }
                guard !Task.isCancelled else { close(.cancelled); return }
                // A close racing registration cancels the transport and
                // settles this gate. Network's later callback cannot resume
                // the task a second time or retain the returned body.
                register { [weak self, gate] result in
                    if let ended = self?.complete(id) { gate.finish(.failure(Self.error(ended))) }
                    else { gate.finish(result) }
                }
            }
        }, onCancel: {
            self.close(.cancelled)
            gate.finish(.failure(CancellationError()))
        })
        try Task.checkCancellation()
        return value
    }

    func close(_ end: End = .offline) { close(end, matchingDeadline: nil) }
    private func close(_ end: End, matchingDeadline: UUID?) {
        lock.lock()
        guard terminal == nil, matchingDeadline == nil || matchingDeadline == deadlineToken else { lock.unlock(); return }
        terminal = end; deadlineToken = nil
        let waiting = Array(pending.values); pending.removeAll()
        lock.unlock()
        // Resume waiters first, without depending on transport cancellation
        // or a callback from a potentially blocked Network.framework queue.
        waiting.forEach { $0(end) }
        onClose?(end)
        cancelTransport()
    }

    final class Deadline: @unchecked Sendable {
        private weak var bridge: DeviceLinkCallbackBridge?
        private let token: UUID
        private var task: Task<Void, Never>?
        private let lock = NSLock()
        init(bridge: DeviceLinkCallbackBridge, token: UUID, duration: Duration) {
            self.bridge = bridge; self.token = token
            task = Task.detached { [weak bridge] in
                do {
                    try await Task.sleep(for: duration)
                    try Task.checkCancellation()
                    bridge?.close(.offline, matchingDeadline: token)
                } catch { }
            }
        }
        func cancel() {
            // Invalidate this exact deadline before cancelling its sleeper,
            // so a late old deadline cannot close a newly approved phase.
            bridge?.cancelDeadline(token)
            lock.lock(); let current = task; task = nil; lock.unlock()
            current?.cancel()
        }
        deinit { cancel() }
    }
    private func cancelDeadline(_ id: UUID) {
        lock.lock(); if deadlineToken == id { deadlineToken = nil }; lock.unlock()
    }
    func deadline(after duration: Duration) -> Deadline {
        let token = UUID()
        lock.lock(); if terminal == nil { deadlineToken = token }; lock.unlock()
        return Deadline(bridge: self, token: token, duration: duration)
    }
}

/// Bounded serial callback queues per role, not the main run loop or a
/// separate queue per socket. The authorization owner remains MainActor.
final class DeviceLinkConnection: @unchecked Sendable {
    enum Role { case host, client }
    private static let hostQueue = DispatchQueue(label: "Chipmunk.DeviceLink.HostFrames", qos: .userInitiated)
    private static let clientQueue = DispatchQueue(label: "Chipmunk.DeviceLink.ClientFrames", qos: .userInitiated)
    let raw: NWConnection
    let bridge: DeviceLinkCallbackBridge
    var token: ObjectIdentifier { ObjectIdentifier(raw) }
    var isOpen: Bool { bridge.isOpen }

    init(_ raw: NWConnection, role: Role, onClose: (@Sendable (DeviceLinkCallbackBridge.End) -> Void)? = nil) {
        self.raw = raw
        let callbacks = DeviceLinkCallbackBridge(cancelTransport: { raw.cancel() }, onClose: onClose)
        bridge = callbacks
        raw.stateUpdateHandler = { [weak callbacks] state in
            switch state {
            case .failed, .cancelled: callbacks?.close(.offline)
            default: break // waiting remains bounded by original deadline
            }
        }
        raw.start(queue: role == .host ? Self.hostQueue : Self.clientQueue)
    }
    func cancel(_ end: DeviceLinkCallbackBridge.End = .offline) { bridge.close(end) }
    deinit { bridge.close(.offline) }
}
