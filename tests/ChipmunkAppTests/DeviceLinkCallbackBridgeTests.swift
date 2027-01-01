import Foundation
import Testing
@testable import ChipmunkApp

private final class WireBridgeFixture: @unchecked Sendable {
    private let lock = NSLock()
    private var callback: (@Sendable (Result<Int, Error>) -> Void)?
    private var cancellations = 0
    func capture(_ value: @escaping @Sendable (Result<Int, Error>) -> Void) { lock.lock(); callback = value; lock.unlock() }
    func complete(_ value: Result<Int, Error>) { lock.lock(); let action = callback; lock.unlock(); action?(value) }
    func cancel() { lock.lock(); cancellations += 1; lock.unlock() }
    var started: Bool { lock.lock(); defer { lock.unlock() }; return callback != nil }
    var count: Int { lock.lock(); defer { lock.unlock() }; return cancellations }
}

struct DeviceLinkCallbackBridgeTests {
    private func waiting(_ fixture: WireBridgeFixture) async throws {
        for _ in 0..<300 where !fixture.started { try await Task.sleep(for: .milliseconds(2)) }
        try #require(fixture.started)
    }

    private func released(_ fixture: WireBridgeFixture) async throws {
        for _ in 0..<300 where fixture.count == 0 { try await Task.sleep(for: .milliseconds(2)) }
        try #require(fixture.count == 1)
    }

    @Test func missingCallbackFinishesOnActiveDeadlineAndLateCallbackCannotResumeAgain() async throws {
        let fixture = WireBridgeFixture()
        let bridge = DeviceLinkCallbackBridge(cancelTransport: { fixture.cancel() })
        defer { bridge.close() }
        let task = Task<Int, Error> { try await bridge.wait { fixture.capture($0) } }
        try await waiting(fixture)
        #expect(bridge.pendingCount == 1)
        let deadline = bridge.deadline(after: .milliseconds(20))
        defer { deadline.cancel(); task.cancel() }
        await #expect(throws: DeviceLinkError.offline) { try await task.value }
        try await released(fixture)
        #expect(!bridge.isOpen && bridge.pendingCount == 0 && fixture.count == 1)
        fixture.complete(.success(99)); fixture.complete(.failure(DeviceLinkError.invalid))
        let next = Task<Int, Error> { try await bridge.wait { _ in Issue.record("A terminal bridge registered a new callback") } }
        await #expect(throws: DeviceLinkError.offline) { try await next.value }
        bridge.close(.cancelled)
        #expect(fixture.count == 1 && bridge.pendingCount == 0)
    }

    @Test func explicitTaskCancellationDoesNotDependOnTransportCallback() async throws {
        let fixture = WireBridgeFixture()
        let bridge = DeviceLinkCallbackBridge(cancelTransport: { fixture.cancel() })
        defer { bridge.close() }
        let task = Task<Int, Error> { try await bridge.wait { fixture.capture($0) } }
        try await waiting(fixture)
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        try await released(fixture)
        fixture.complete(.success(123))
        #expect(!bridge.isOpen && bridge.pendingCount == 0 && fixture.count == 1)
    }

    @Test func oldDeadlineCannotCloseReplacementPhaseAndDuplicateCallbacksAreIgnored() async throws {
        let fixture = WireBridgeFixture()
        let bridge = DeviceLinkCallbackBridge(cancelTransport: { fixture.cancel() })
        defer { bridge.close() }
        let old = bridge.deadline(after: .milliseconds(20))
        old.cancel()
        let current = bridge.deadline(after: .seconds(2))
        defer { current.cancel() }
        let task = Task<Int, Error> { try await bridge.wait { fixture.capture($0) } }
        try await waiting(fixture)
        try await Task.sleep(for: .milliseconds(45))
        #expect(bridge.isOpen && fixture.count == 0)
        fixture.complete(.success(7)); fixture.complete(.success(8))
        #expect(try await task.value == 7)
        #expect(bridge.isOpen && bridge.pendingCount == 0)
        current.cancel()
        bridge.close()
        #expect(fixture.count == 1)
    }

    @Test func closedBeforeRegistrationSettlesWithoutAFrameworkCall() async throws {
        let fixture = WireBridgeFixture()
        let bridge = DeviceLinkCallbackBridge(cancelTransport: { fixture.cancel() })
        bridge.close(.cancelled)
        let task = Task<Int, Error> { try await bridge.wait { fixture.capture($0) } }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!fixture.started && fixture.count == 1 && bridge.pendingCount == 0)
    }
}
