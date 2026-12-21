import Testing
import Foundation
@testable import ChipmunkCore

struct SessionStoreTests {
    private func makeStore() -> (SessionStore, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("chipmunk-tests-\(UUID().uuidString)", isDirectory: true)
        return (SessionStore(directory: dir), dir)
    }
    private func cleanup(_ dir: URL) {
        try? FileManager.default.removeItem(at: dir)
    }

    @Test func createListLoadRoundTrip() async throws {
        let (store, dir) = makeStore()
        defer { cleanup(dir) }
        let session = try await store.create(title: "Alpha", model: "Haiku:latest")
        let summaries = try await store.listSessions()
        #expect(summaries.count == 1)
        #expect(summaries.first?.id == session.id)
        #expect(summaries.first?.title == "Alpha")
        let loaded = try await store.load(id: session.id)
        #expect(loaded.title == "Alpha")
        #expect(loaded.model == "Haiku:latest")
        #expect(loaded.messages.isEmpty)
    }

    @Test func appendMessagesAssignMonotonicPositions() async throws {
        let (store, dir) = makeStore()
        defer { cleanup(dir) }
        let session = try await store.create()
        var updated = try await store.appendUserMessage(to: session, content: "hi")
        updated = try await store.appendAssistantMessage(to: updated, content: "hello", state: .complete)
        #expect(updated.messages.map(\.position) == [1, 2])
        #expect(updated.messages.map(\.role) == [.user, .assistant])
        let reloaded = try await store.load(id: session.id)
        #expect(reloaded.messages.count == 2)
        #expect(reloaded.messages[1].state == .complete)
    }

    @Test func persistenceAcrossStoreInstances() async throws {
        let (store, dir) = makeStore()
        defer { cleanup(dir) }
        let session = try await store.create(title: "Survives restart")
        _ = try await store.appendUserMessage(to: session, content: "still here?")
        let reopened = SessionStore(directory: dir)
        let loaded = try await reopened.load(id: session.id)
        #expect(loaded.messages.count == 1)
        #expect(loaded.messages.first?.content == "still here?")
    }

    @Test func renameAndDelete() async throws {
        let (store, dir) = makeStore()
        defer { cleanup(dir) }
        let session = try await store.create(title: "Before")
        _ = try await store.rename(session, title: "After")
        #expect(try await store.load(id: session.id).title == "After")
        try await store.delete(id: session.id)
        do {
            _ = try await store.load(id: session.id)
            Issue.record("expected load of deleted session to throw")
        } catch { /* expected */ }
        #expect(try await store.listSessions().isEmpty)
    }

    @Test func newerSchemaRefusedUnchanged() async throws {
        let (store, dir) = makeStore()
        defer { cleanup(dir) }
        let session = try await store.create(title: "Future")
        var future = session
        future.schemaVersion = SessionStore.supportedSchemaVersion + 1
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        let url = dir.appendingPathComponent("\(session.id).json")
        try enc.encode(future).write(to: url)
        let before = try Data(contentsOf: url)

        do {
            _ = try await store.load(id: session.id)
            Issue.record("expected load of newer schema to throw")
        } catch let error as SessionStoreError {
            guard case .unsupportedSchema(_, let version) = error else {
                Issue.record("wrong error: \(error)")
                return
            }
            #expect(version == future.schemaVersion)
        }
        // Refusing must not rewrite or delete the file.
        #expect(try Data(contentsOf: url) == before)
        #expect(try await store.listSessions().isEmpty)
    }

    @Test func invalidIDRejected() async throws {
        let (store, dir) = makeStore()
        defer { cleanup(dir) }
        for badID in ["../escape", ""] {
            do {
                _ = try await store.load(id: badID)
                Issue.record("expected load of '\(badID)' to throw")
            } catch { /* expected */ }
        }
    }
}
