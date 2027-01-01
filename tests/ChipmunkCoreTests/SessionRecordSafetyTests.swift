import Darwin
import Foundation
import Testing
@testable import ChipmunkCore

struct SessionRecordSafetyTests {
    private struct Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ChipSessionFixture-" + UUID().uuidString)
        var active: URL { root.appendingPathComponent("sessions") }
        var outside: URL { root.appendingPathComponent("outside") }
        var leaf: URL { active.appendingPathComponent("session.json") }
        var store: SessionStore { SessionStore(directory: active) }
        func clean() { try? FileManager.default.removeItem(at: root) }
        func prepare() throws { try FileManager.default.createDirectory(at: active, withIntermediateDirectories: true) }
        func siblings() throws -> [URL] { try FileManager.default.contentsOfDirectory(at: active, includingPropertiesForKeys: nil).filter { $0.lastPathComponent.contains(".rollback-") } }
        func saved(_ title: String = "Original") -> Session { Session(id: "session", title: title, model: "Fixture") }
    }
    private struct Failure: Error {}
    private static let permissions: @Sendable (String, Int) throws -> Void = { path, mode in
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: path)
    }

    @Test func canceledGenerationCanDeleteOrphanAndReconcileSessionList() async throws {
        let f = Fixture(); defer { f.clean() }
        let store: any SessionStoring = f.store
        let orphan = try await store.create(title: "Abandoned", model: nil)
        let fresh = try await store.create(title: "Fresh", model: nil)
        let cleanup = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            #expect(Task.isCancelled)
            try await store.delete(id: orphan.id)
            return try await store.listSessions()
        }
        let summaries = try await cleanup.value
        #expect(summaries.map(\.id) == [fresh.id])
        #expect(try await store.load(id: fresh.id).title == "Fresh")
    }

    @Test func canceledStreamCanPersistInterruptedReplyAndReconcileSidebarWithValidLease() async throws {
        let f = Fixture(); defer { f.clean() }
        let store: any SessionStoring = f.store
        let session = try await store.create(title: "Stopped reply", model: nil)
        let prompt = try await store.appendUserMessage(to: session, content: "Question")
        let lease = SessionWriteLease()
        let finalize = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            #expect(Task.isCancelled && lease.isValid)
            let saved = try await store.appendAssistantMessage(to: prompt, content: "Partial", state: .interrupted, lease: lease)
            let summaries = try await store.listSessions()
            return (saved, summaries)
        }
        let (saved, summaries) = try await finalize.value
        #expect(saved.messages.last?.content == "Partial" && saved.messages.last?.state == .interrupted)
        #expect(summaries.first?.messageCount == 2)
        #expect(try await store.load(id: session.id).messages.last?.state == .interrupted)
    }

    @Test func ancestorSymlinkRefusedBeforeReadWriteOrPermissionChange() async throws {
        let f = Fixture(); defer { f.clean() }
        let external = SessionStore(directory: f.outside)
        try await external.save(f.saved())
        let outsideLeaf = f.outside.appendingPathComponent("session.json")
        let original = try Data(contentsOf: outsideLeaf)
        try Self.permissions(outsideLeaf.path, 0o644)
        try FileManager.default.createSymbolicLink(at: f.active, withDestinationURL: f.outside)
        await #expect(throws: SessionStoreError.self) { try await f.store.load(id: "session") }
        await #expect(throws: SessionStoreError.self) { try await f.store.save(f.saved("Changed")) }
        await #expect(throws: SessionStoreError.self) { try await f.store.delete(id: "session") }
        #expect(try Data(contentsOf: outsideLeaf) == original)
        #expect(try FileManager.default.attributesOfItem(atPath: outsideLeaf.path)[.posixPermissions] as? Int == 0o644)
    }

    @Test func leafSymlinkHardlinkAndDirectoryCannotBeOpenedOrRemoved() async throws {
        let f = Fixture(); defer { f.clean() }
        try f.prepare()
        let external = SessionStore(directory: f.outside)
        try await external.save(f.saved())
        let target = f.outside.appendingPathComponent("session.json")
        let original = try Data(contentsOf: target)
        try Self.permissions(target.path, 0o644)
        try FileManager.default.createSymbolicLink(at: f.leaf, withDestinationURL: target)
        await #expect(throws: SessionStoreError.self) { try await f.store.load(id: "session") }
        await #expect(throws: SessionStoreError.self) { try await f.store.save(f.saved("Changed")) }
        await #expect(throws: SessionStoreError.self) { try await f.store.delete(id: "session") }
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: f.leaf.path) == target.path)
        try FileManager.default.removeItem(at: f.leaf)
        #expect(link(target.path, f.leaf.path) == 0)
        await #expect(throws: SessionStoreError.self) { try await f.store.load(id: "session") }
        await #expect(throws: SessionStoreError.self) { try await f.store.save(f.saved("Changed")) }
        await #expect(throws: SessionStoreError.self) { try await f.store.delete(id: "session") }
        #expect(try Data(contentsOf: target) == original)
        #expect(try FileManager.default.attributesOfItem(atPath: target.path)[.posixPermissions] as? Int == 0o644)
        try FileManager.default.removeItem(at: f.leaf)
        try FileManager.default.createDirectory(at: f.leaf, withIntermediateDirectories: false)
        let child = f.leaf.appendingPathComponent("do-not-delete")
        try Data("preserve".utf8).write(to: child)
        await #expect(throws: SessionStoreError.self) { try await f.store.load(id: "session") }
        await #expect(throws: SessionStoreError.self) { try await f.store.save(f.saved("Changed")) }
        await #expect(throws: SessionStoreError.self) { try await f.store.delete(id: "session") }
        #expect(try Data(contentsOf: child) == Data("preserve".utf8))
    }

    @Test func oversizedSparseRecordRefusedWithoutReadingButCanBeExplicitlyDeleted() async throws {
        let f = Fixture(); defer { f.clean() }
        try f.prepare()
        let fd = open(f.leaf.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        #expect(fd >= 0)
        guard fd >= 0 else { return }
        #expect(ftruncate(fd, off_t(SessionRecordFilesystem.limit + 1)) == 0)
        close(fd)
        await #expect(throws: SessionStoreError.self) { try await f.store.load(id: "session") }
        await #expect(throws: SessionStoreError.self) { try await f.store.save(f.saved()) }
        try await f.store.delete(id: "session")
        #expect(!FileManager.default.fileExists(atPath: f.leaf.path))
        #expect(try f.siblings().isEmpty)
    }

    @Test func substitutionBeforeExchangePreservesReviewedOriginalAndUnknownReplacement() async throws {
        let f = Fixture(); defer { f.clean() }
        try await f.store.save(f.saved())
        let old = try Data(contentsOf: f.leaf)
        let moved = f.root.appendingPathComponent("original")
        let other = Data("unrelated".utf8)
        let guarded = SessionStore(directory: f.active, recordCheckpoint: { phase in
            if phase == .beforePublish {
                try FileManager.default.moveItem(at: f.leaf, to: moved)
                try other.write(to: f.leaf)
            }
        }, permissionSetter: Self.permissions)
        await #expect(throws: SessionStoreError.self) { try await guarded.save(f.saved("New")) }
        #expect(try Data(contentsOf: moved) == old)
        #expect(try Data(contentsOf: f.leaf) == other)
        #expect(try f.siblings().isEmpty)
    }

    @Test func unknownSameInodePrivateStageIsNotDeletedOnRejectedWrite() async throws {
        let f = Fixture(); defer { f.clean() }
        try await f.store.save(f.saved())
        let original = try Data(contentsOf: f.leaf)
        let unknown = Data("external stage bytes".utf8)
        let guarded = SessionStore(directory: f.active, recordCheckpoint: { phase in
            if phase == .beforePublish {
                let stage = try #require(try f.siblings().first)
                let handle = try FileHandle(forWritingTo: stage)
                defer { try? handle.close() }
                try handle.truncate(atOffset: 0); try handle.write(contentsOf: unknown); try handle.synchronize()
            }
        }, permissionSetter: Self.permissions)
        await #expect(throws: SessionStoreError.self) { try await guarded.save(f.saved("New")) }
        #expect(try Data(contentsOf: f.leaf) == original)
        let stage = try #require(try f.siblings().first)
        #expect(try Data(contentsOf: stage) == unknown)
    }

    @Test func unknownLeafAfterExchangeIsNeverOverwrittenByRollback() async throws {
        let f = Fixture(); defer { f.clean() }
        try await f.store.save(f.saved())
        let old = try Data(contentsOf: f.leaf)
        let published = f.root.appendingPathComponent("published")
        let other = Data("unknown replacement".utf8)
        let guarded = SessionStore(directory: f.active, recordCheckpoint: { phase in
            if phase == .afterPublish {
                try FileManager.default.moveItem(at: f.leaf, to: published)
                try other.write(to: f.leaf)
            }
        }, permissionSetter: Self.permissions)
        do { try await guarded.save(f.saved("New")); Issue.record("expected uncertain outcome") }
        catch let error as SessionStoreError {
            guard case .writeOutcomeUncertain = error else { Issue.record("wrong error: \(error)"); return }
        }
        #expect(try Data(contentsOf: f.leaf) == other)
        #expect(try Data(contentsOf: published) != old)
        let sibling = try #require(try f.siblings().first)
        #expect(try Data(contentsOf: sibling) == old)
    }

    @Test func legacyMigrationCannotReplaceAConcurrentNewRecord() async throws {
        let f = Fixture(); defer { f.clean() }
        try f.prepare()
        let legacy = Data(#"{"id":"session","title":"Legacy","createdAt":"2026-12-20T03:28:40.889Z","updatedAt":"2026-12-20T03:40:14.225Z","nextEvent":2,"messages":[{"position":1,"role":"user","content":"hi","state":"complete","at":"2026-12-20T03:28:40.889Z"}]}"#.utf8)
        try legacy.write(to: f.leaf)
        let replacement = Data("replacement while decoding".utf8)
        let original = f.root.appendingPathComponent("legacy")
        let guarded = SessionStore(directory: f.active, recordCheckpoint: { phase in
            if phase == .beforePublish {
                try FileManager.default.moveItem(at: f.leaf, to: original)
                try replacement.write(to: f.leaf)
            }
        }, permissionSetter: Self.permissions)
        await #expect(throws: SessionStoreError.self) { try await guarded.load(id: "session") }
        #expect(try Data(contentsOf: original) == legacy)
        #expect(try Data(contentsOf: f.leaf) == replacement)
        #expect(try f.siblings().isEmpty)
    }

    @Test func loadRejectsIdenticalReplacementDuringPermissionTightening() async throws {
        let f = Fixture(); defer { f.clean() }
        try await f.store.save(f.saved())
        let bytes = try Data(contentsOf: f.leaf)
        let original = f.root.appendingPathComponent("original")
        let guarded = SessionStore(directory: f.active, permissionSetter: { path, mode in
            if path == f.leaf.path {
                try FileManager.default.moveItem(at: f.leaf, to: original)
                try bytes.write(to: f.leaf)
            } else { try Self.permissions(path, mode) }
        })
        await #expect(throws: SessionStoreError.self) { try await guarded.load(id: "session") }
        #expect(try Data(contentsOf: original) == bytes)
        #expect(try Data(contentsOf: f.leaf) == bytes)
    }

    @Test func explicitDeleteFailureRollsBackOnlyExactQuarantine() async throws {
        let f = Fixture(); defer { f.clean() }
        try await f.store.save(f.saved())
        let original = try Data(contentsOf: f.leaf)
        let guarded = SessionStore(directory: f.active, recordCheckpoint: { phase in
            if phase == .afterRemove { throw Failure() }
        }, permissionSetter: Self.permissions)
        await #expect(throws: Failure.self) { try await guarded.delete(id: "session") }
        #expect(try Data(contentsOf: f.leaf) == original)
        #expect(try f.siblings().isEmpty)
    }

    @Test(arguments: ["session", String(repeating: "a", count: 240)])
    func fullResetRecognizesPrivateRecoverySiblingsWithoutRemovingUnrelatedFiles(id: String) async throws {
        let f = Fixture(); defer { f.clean() }
        try await f.store.save(Session(id: id, title: "Original", model: "Fixture"))
        let target = f.active.appendingPathComponent(id + ".json")
        let old = try Data(contentsOf: target)
        let guarded = SessionStore(directory: f.active, recordCheckpoint: { phase in
            if phase == .afterPublish || phase == .beforeRollback { throw Failure() }
        }, permissionSetter: Self.permissions)
        do { try await guarded.save(Session(id: id, title: "New", model: "Fixture")); Issue.record("expected uncertain recovery") }
        catch let error as SessionStoreError { guard case .writeOutcomeUncertain = error else { Issue.record("wrong error: \(error)"); return } }
        let names = try FileManager.default.contentsOfDirectory(at: f.active, includingPropertiesForKeys: nil)
        let recovery = try #require(names.first { $0.lastPathComponent.contains(".rollback-") || $0.lastPathComponent.hasPrefix(".session-record-") })
        #expect(try Data(contentsOf: recovery) == old)
        let unrelated = f.active.appendingPathComponent("unrelated.json")
        try Data("{\"not\":\"a session\"}".utf8).write(to: unrelated)
        try await f.store.removeAllSessions()
        #expect(!FileManager.default.fileExists(atPath: target.path))
        #expect(!FileManager.default.fileExists(atPath: recovery.path))
        #expect(try Data(contentsOf: unrelated) == Data("{\"not\":\"a session\"}".utf8))
    }

    @Test func exactDirectoryAdvisoryLockRefusesSecondActorWithoutTouchingRecord() async throws {
        let f = Fixture(); defer { f.clean() }
        try await f.store.save(f.saved())
        let original = try Data(contentsOf: f.leaf)
        let fd = open(f.active.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        #expect(fd >= 0); guard fd >= 0 else { return }
        defer { close(fd) }
        #expect(flock(fd, LOCK_EX | LOCK_NB) == 0)
        await #expect(throws: (any Error).self) { try await f.store.save(f.saved("New")) }
        #expect(try Data(contentsOf: f.leaf) == original)
        #expect(flock(fd, LOCK_UN) == 0)
        try await f.store.save(f.saved("New"))
        #expect(try await f.store.load(id: "session").title == "New")
    }
}
