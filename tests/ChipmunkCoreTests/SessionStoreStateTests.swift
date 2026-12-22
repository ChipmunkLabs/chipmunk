import Foundation
import Testing
@testable import ChipmunkCore

// Checkpoint 2 (part 2): the persistence half of the completion rule. The
// client and parser decide *whether* a stream completed; this verifies the
// store then *preserves* whatever state it is handed — an interrupted or
// failed reply round-trips with its state and partial content intact, and is
// never silently promoted to complete.
//
// Note on scope: the decision of which state to save (complete vs interrupted
// vs failed) lives in ChatViewModel.streamReply, which has no test target in
// this package (only ChipmunkCoreTests exists). These tests therefore verify
// the store's persistence contract, not the ViewModel's mapping.

struct SessionStoreStateTests {
    private func makeStore() -> (SessionStore, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("chipmunk-state-tests-\(UUID().uuidString)", isDirectory: true)
        return (SessionStore(directory: dir), dir)
    }
    private func cleanup(_ dir: URL) {
        try? FileManager.default.removeItem(at: dir)
    }

    /// An interrupted reply — the state a truncated or cancelled stream leaves
    /// behind — persists with its partial content and state intact, and a fresh
    /// store instance reads it back exactly the same. It is never complete.
    @Test func interruptedReplyPersistsWithStateIntact() async throws {
        let (store, dir) = makeStore()
        defer { cleanup(dir) }
        let session = try await store.create(title: "Interrupted", model: "Haiku 9.9")
        let partial = "Hello wor" // a reply cut off mid-word
        var updated = try await store.appendUserMessage(to: session, content: "hi")
        updated = try await store.appendAssistantMessage(to: updated, content: partial, state: .interrupted)

        // The in-memory copy reports interrupted, never complete.
        #expect(updated.messages.last?.state == .interrupted)
        #expect(updated.messages.last?.content == partial)

        // A fresh store instance (simulating an app relaunch) reads it back the
        // same way: interrupted with the partial text preserved.
        let reopened = SessionStore(directory: dir)
        let loaded = try await reopened.load(id: session.id)
        let assistant = loaded.messages.last
        #expect(assistant?.role == .assistant)
        #expect(assistant?.state == .interrupted)
        #expect(assistant?.content == partial)
    }

    /// A failed reply (e.g. a transport error after partial output) persists the
    /// same way: state and content intact across a reload.
    @Test func failedReplyPersistsWithStateIntact() async throws {
        let (store, dir) = makeStore()
        defer { cleanup(dir) }
        let session = try await store.create(title: "Failed", model: "Haiku 9.9")
        var updated = try await store.appendUserMessage(to: session, content: "hi")
        updated = try await store.appendAssistantMessage(to: updated, content: "partial", state: .failed)

        let reopened = SessionStore(directory: dir)
        let loaded = try await reopened.load(id: session.id)
        #expect(loaded.messages.last?.state == .failed)
        #expect(loaded.messages.last?.content == "partial")
    }

    /// A complete reply persists as complete. Included so the three states are
    /// verified side by side and a future regression that conflates them is
    /// caught.
    @Test func completeReplyPersistsAsComplete() async throws {
        let (store, dir) = makeStore()
        defer { cleanup(dir) }
        let session = try await store.create(title: "Complete", model: "Haiku 9.9")
        var updated = try await store.appendUserMessage(to: session, content: "hi")
        updated = try await store.appendAssistantMessage(to: updated, content: "hello world", state: .complete)

        let reopened = SessionStore(directory: dir)
        let loaded = try await reopened.load(id: session.id)
        #expect(loaded.messages.last?.state == .complete)
        #expect(loaded.messages.last?.content == "hello world")
    }

    /// Every message state survives a JSON round-trip through the store's
    /// encoder/decoder. Guards against a state being dropped or mistranslated
    /// during serialization.
    @Test func allMessageStatesRoundTrip() async throws {
        let (store, dir) = makeStore()
        defer { cleanup(dir) }
        let session = try await store.create(title: "States", model: "Haiku 9.9")
        let states: [MessageState] = [.complete, .interrupted, .failed, .canceled, .streaming]
        var updated = session
        for (i, state) in states.enumerated() {
            updated = try await store.appendAssistantMessage(
                to: updated, content: "msg \(i)", state: state
            )
        }
        let reopened = SessionStore(directory: dir)
        let loaded = try await reopened.load(id: session.id)
        // Positions are monotonic and each state survives in order.
        #expect(loaded.messages.map(\.state) == states)
        #expect(loaded.messages.map(\.position) == [1, 2, 3, 4, 5])
    }
}