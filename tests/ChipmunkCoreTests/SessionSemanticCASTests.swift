import Foundation
import Darwin
import Testing
@testable import ChipmunkCore

struct SessionSemanticCASTests {
    private struct Fixture {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ChipSessionCAS-" + UUID().uuidString)
        var store: SessionStore { SessionStore(directory: directory) }
        func cleanup() { try? FileManager.default.removeItem(at: directory) }
    }
    private struct ProbeTimeout: Error {}
    private final class ReaderProbe: @unchecked Sendable {
        private let lock = NSLock()
        private var blocked: Bool?
        func record(_ value: Bool) { lock.lock(); blocked = value; lock.unlock() }
        func value() -> Bool? { lock.lock(); defer { lock.unlock() }; return blocked }
    }
    private static let permissions: @Sendable (String, Int) throws -> Void = { path, mode in
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: path)
    }

    @Test func staleSameIDContentReceiptOrStateCannotBeOverwrittenByAppendOrRename() async throws {
        let f = Fixture(); defer { f.cleanup() }
        let original = try await f.store.create(title: "Original", model: "Test")
        var saved = try await f.store.appendUserMessage(to: original, content: "caf\u{00E9}")
        saved = try await f.store.appendAssistantMessage(to: saved, content: "answer", state: .complete)
        let stale = saved
        var new = saved
        new.messages[0].content = "cafe\u{0301}"
        new.messages[1].state = .interrupted
        new.messages[1].receipt = InferenceReceipt(provider: "Local", model: "Test", remote: false, inputTokens: 3)
        try await f.store.save(new)
        await #expect(throws: SessionStoreError.self) { try await f.store.appendUserMessage(to: stale, content: "later") }
        await #expect(throws: SessionStoreError.self) { try await f.store.rename(stale, title: "Changed title") }
        let loaded = try await f.store.load(id: original.id)
        #expect(Data(loaded.messages[0].content.utf8) == Data(new.messages[0].content.utf8))
        #expect(loaded.messages[1].state == .interrupted)
        #expect(loaded.messages[1].receipt == new.messages[1].receipt)
        #expect(loaded.title == "Original")
        let appended = try await f.store.appendUserMessage(to: loaded, content: "fresh")
        #expect(appended.messages.count == 3)
    }

    @Test(arguments: [false, true])
    func explicitModelTransitionIsAtomicWithoutWeakeningSnapshotCAS(useProtocol: Bool) async throws {
        let f = Fixture(); defer { f.cleanup() }
        let concrete = f.store
        let store: any SessionStoring = concrete
        let original = try await store.create(title: "Original", model: "model-one")
        var forged = original; forged.model = "model-two"
        let first = ChatMessage(position: 1, role: .user, content: "first", state: .complete)
        await #expect(throws: SessionStoreError.self) { try await store.appendMessage(first, to: forged, lease: nil) }
        let changed: Session
        if useProtocol { changed = try await store.appendMessage(first, to: original, selectingModel: "model-two", lease: nil) }
        else { changed = try await concrete.appendMessage(first, to: original, selectingModel: "model-two", lease: nil) }
        #expect(changed.model == "model-two")
        let second = ChatMessage(position: 2, role: .user, content: "second", state: .complete)
        await #expect(throws: SessionStoreError.self) { try await store.appendMessage(second, to: original, selectingModel: "model-three", lease: nil) }
        let replaced = try await store.appendMessage(second, to: changed, selectingModel: "model-three", lease: nil)
        #expect(replaced.model == "model-three")
        // A retry of the exact existing message never rolls back the newer
        // independently selected model or adds a duplicate message.
        #expect(try await store.appendMessage(first, to: original, selectingModel: "model-two", lease: nil).model == "model-three")
        #expect(try await store.load(id: original.id).messages.count == 2)
    }

    @Test func timestampOnlyEditIsStaleButCanonicalStorageRoundingRemainsUsable() async throws {
        let f = Fixture(); defer { f.cleanup() }
        let store = f.store
        let createdAt = Date(timeIntervalSince1970: 1_700_000_000.123456)
        let initial = Session(id: "rounding", title: "Rounding", createdAt: createdAt, updatedAt: createdAt)
        try await store.save(initial)
        let loaded = try await store.load(id: initial.id)
        let fresh = try await store.appendMessage(ChatMessage(position: 1, role: .user, content: "one", state: .complete, at: createdAt), to: loaded)
        // A caller still holding the unrounded result remains usable.
        let second = try await store.appendAssistantMessage(to: fresh, content: "two", state: .complete)
        var revised = second
        revised.messages[0].at = createdAt.addingTimeInterval(120)
        try await store.save(revised)
        await #expect(throws: SessionStoreError.self) { try await store.appendUserMessage(to: second, content: "stale") }
        await #expect(throws: SessionStoreError.self) { try await store.rename(second, title: "Stale rename") }
        let current = try await store.load(id: initial.id)
        #expect(abs(current.messages[0].at.timeIntervalSince(revised.messages[0].at)) < 0.001)
        #expect(try await store.appendUserMessage(to: current, content: "fresh").messages.count == 3)
    }

    @Test func repeatedCanonicalMillisecondsDoNotRejectUnroundedReturnedSnapshot() async throws {
        let f = Fixture(); defer { f.cleanup() }
        let store = f.store
        var session = try await store.create(title: "Canonical milliseconds", model: nil)
        let offsets = [0.0000001, 0.0004999, 0.0005001, 0.0009999, 0.0010001, 0.123456, 0.1234999, 0.1235001, 0.9994999, 0.9995001, 0.9999999]
        for dateOrigin in [-1.0, 0.0, 946_684_800.0, 1_700_000_000.0] {
            for offset in offsets {
                let at = Date(timeIntervalSince1970: dateOrigin + offset)
                let message = ChatMessage(position: session.nextEvent, role: .user, content: "timestamp", state: .complete, at: at)
                session = try await store.appendMessage(message, to: session)
            }
        }
        let loaded = try await store.load(id: session.id)
        #expect(loaded.messages.count == offsets.count * 4)
    }

    @Test func sameIDRetryComparesExactUnicodeAndReviewedReceiptRatherThanCanonicalStringEquality() async throws {
        let f = Fixture(); defer { f.cleanup() }
        let original = try await f.store.create(title: "Original", model: nil)
        let message = ChatMessage(position: 1, role: .assistant, content: "caf\u{00E9}", state: .complete,
                                  receipt: InferenceReceipt(provider: "Local", model: "Test", remote: false, outputTokens: 2))
        let saved = try await f.store.appendMessage(message, to: original)
        #expect(try await f.store.appendMessage(message, to: original).messages.count == 1)
        var alias = message
        alias.content = "cafe\u{0301}"
        await #expect(throws: SessionStoreError.self) { try await f.store.appendMessage(alias, to: original) }
        alias = message
        alias.receipt?.outputTokens = 999
        await #expect(throws: SessionStoreError.self) { try await f.store.appendMessage(alias, to: original) }
        #expect(try await f.store.load(id: original.id).messages[0].receipt == saved.messages[0].receipt)
    }

    @Test func externalChangedBytesAfterReadCannotBeOverwrittenByAppendPublication() async throws {
        let f = Fixture(); defer { f.cleanup() }
        let original = try await f.store.create(title: "Original", model: nil)
        let path = f.directory.appendingPathComponent(original.id + ".json")
        let unknown = Data("external replacement".utf8)
        let moved = f.directory.appendingPathComponent("old")
        let guarded = SessionStore(directory: f.directory, recordCheckpoint: { phase in
            if phase == .beforePublish {
                try FileManager.default.moveItem(at: path, to: moved)
                try unknown.write(to: path)
            }
        }, permissionSetter: Self.permissions)
        await #expect(throws: SessionStoreError.self) { try await guarded.appendUserMessage(to: original, content: "new") }
        #expect(try Data(contentsOf: path) == unknown)
        #expect(FileManager.default.fileExists(atPath: moved.path))
    }

    @Test func branchSourceChangesBeforePublicationWithholdNewBranch() async throws {
        let f = Fixture(); defer { f.cleanup() }
        let origin = try await f.store.create(title: "Origin", model: nil)
        let source = try await f.store.appendUserMessage(to: origin, content: "reviewed")
        let message = try #require(source.messages.first)
        let path = f.directory.appendingPathComponent(origin.id + ".json")
        let unknown = Data("source replaced".utf8)
        let moved = f.directory.appendingPathComponent("old")
        let guarded = SessionStore(directory: f.directory, recordCheckpoint: { phase in
            if phase == .beforePublish {
                try FileManager.default.moveItem(at: path, to: moved)
                try unknown.write(to: path)
            }
        }, permissionSetter: Self.permissions)
        await #expect(throws: SessionStoreError.self) { try await guarded.createBranch(id: "branch", source: source, through: message.id, mode: .throughMessage, title: "Branch") }
        #expect(!FileManager.default.fileExists(atPath: f.directory.appendingPathComponent("branch.json").path))
        #expect(try Data(contentsOf: path) == unknown)
    }

    @Test func independentReaderCannotObserveUnverifiedExchangeButReadsCommittedVersionAfter() async throws {
        let f = Fixture(); defer { f.cleanup() }
        let original = try await f.store.create(title: "Original", model: nil)
        let reader: any SessionStoring = f.store
        let fd = open(f.directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        #expect(fd >= 0); guard fd >= 0 else { return }
        defer { close(fd) }
        #expect(flock(fd, LOCK_EX | LOCK_NB) == 0)
        await #expect(throws: SessionStoreError.self) { try await reader.load(id: original.id) }
        #expect(flock(fd, LOCK_UN) == 0)
        #expect(try await reader.load(id: original.id).title == "Original")
        // Freeze the actual writer after its swap and ask a different
        // SessionStore actor to load. The test waits only for this bounded
        // synchronous checkpoint probe, never changes a user directory.
        let probe = ReaderProbe(), finished = DispatchSemaphore(value: 0)
        let independent = f.store
        let guarded = SessionStore(directory: f.directory, recordCheckpoint: { phase in
            if phase == .afterPublish {
                Task.detached {
                    do { _ = try await independent.load(id: original.id); probe.record(false) }
                    catch SessionStoreError.conflict(let id) { probe.record(id == original.id) }
                    catch { probe.record(false) }
                    finished.signal()
                }
                guard finished.wait(timeout: .now() + 2) == .success else { throw ProbeTimeout() }
                #expect(probe.value() == true)
            }
        }, permissionSetter: Self.permissions)
        var updated = original; updated.title = "Committed"
        try await guarded.save(updated)
        #expect(try await reader.load(id: original.id).title == "Committed")
    }

    @Test func openedSessionDirectoryCannotBeSilentlyRecreatedOrReplacedUntilExactRootReturns() async throws {
        let f = Fixture(); defer { f.cleanup() }
        let store = f.store
        let original = try await store.create(title: "Original", model: nil)
        let leaf = f.directory.appendingPathComponent(original.id + ".json")
        let originalBytes = try Data(contentsOf: leaf)
        let moved = f.directory.deletingLastPathComponent().appendingPathComponent("ChipSessionMoved-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: moved) }
        try FileManager.default.moveItem(at: f.directory, to: moved)
        await #expect(throws: SessionStoreError.self) { try await store.listSessions() }
        await #expect(throws: SessionStoreError.self) { try await store.load(id: original.id) }
        await #expect(throws: SessionStoreError.self) { try await store.save(original) }
        await #expect(throws: SessionStoreError.self) { try await store.delete(id: original.id) }
        await #expect(throws: SessionStoreError.self) { try await store.removeAllSessions() }
        #expect(!FileManager.default.fileExists(atPath: f.directory.path))
        try FileManager.default.createDirectory(at: f.directory, withIntermediateDirectories: false)
        let unrelated = f.directory.appendingPathComponent("unrelated.txt")
        try Data("preserve".utf8).write(to: unrelated)
        await #expect(throws: SessionStoreError.self) { try await store.listSessions() }
        await #expect(throws: SessionStoreError.self) { try await store.save(original) }
        await #expect(throws: SessionStoreError.self) { try await store.removeAllSessions() }
        #expect(try Data(contentsOf: unrelated) == Data("preserve".utf8))
        #expect(try Data(contentsOf: moved.appendingPathComponent(original.id + ".json")) == originalBytes)
        try FileManager.default.removeItem(at: f.directory)
        try FileManager.default.moveItem(at: moved, to: f.directory)
        #expect(try await store.load(id: original.id).title == "Original")
    }

    @Test func deletingNeverOpenedAbsentSessionDoesNotCreateDirectory() async throws {
        let f = Fixture(); defer { f.cleanup() }
        let store = f.store
        do { try await store.delete(id: "missing"); Issue.record("expected notFound") }
        catch let error as SessionStoreError { guard case .notFound("missing") = error else { Issue.record("wrong error: \(error)"); return } }
        #expect(!FileManager.default.fileExists(atPath: f.directory.path))
        try await store.removeAllSessions()
        #expect(!FileManager.default.fileExists(atPath: f.directory.path))
        #expect(try await store.listSessions().isEmpty)
        #expect(FileManager.default.fileExists(atPath: f.directory.path))
    }

    @Test(arguments: [false, true])
    func leaseInvalidatedAtFinalPublicationBoundaryCannotCommitNewChatOrMessage(useProtocolWitness: Bool) async throws {
        let f = Fixture(); defer { f.cleanup() }
        let original = try await f.store.create(title: "Original", model: nil)
        let lease = SessionWriteLease()
        let guarded = SessionStore(directory: f.directory, recordCheckpoint: { phase in
            if phase == .beforePublish { lease.invalidate() }
        }, permissionSetter: Self.permissions)
        if useProtocolWitness {
            let actorWitness: any SessionStoring = guarded
            await #expect(throws: CancellationError.self) { try await actorWitness.appendUserMessage(to: original, content: "stopped", lease: lease) }
        } else {
            await #expect(throws: CancellationError.self) { try await guarded.appendUserMessage(to: original, content: "stopped", lease: lease) }
        }
        #expect(try await f.store.load(id: original.id).messages.isEmpty)
        let secondLease = SessionWriteLease()
        let guardedCreate = SessionStore(directory: f.directory, recordCheckpoint: { phase in
            if phase == .beforePublish { secondLease.invalidate() }
        }, permissionSetter: Self.permissions)
        if useProtocolWitness {
            let createWitness: any SessionStoring = guardedCreate
            await #expect(throws: CancellationError.self) { try await createWitness.create(title: "Stopped", model: nil, lease: secondLease) }
        } else {
            await #expect(throws: CancellationError.self) { try await guardedCreate.create(title: "Stopped", model: nil, lease: secondLease) }
        }
        #expect(try await f.store.listSessions().count == 1)
    }
}
