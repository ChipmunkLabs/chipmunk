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

    @Test func staleSnapshotAppendRejected() async throws {
        let (store, dir) = makeStore()
        defer { cleanup(dir) }
        let session = try await store.create(title: "Conflict")
        _ = try await store.appendUserMessage(to: session, content: "first")
        do {
            _ = try await store.appendUserMessage(to: session, content: "stale")
            Issue.record("expected stale append to conflict")
        } catch let error as SessionStoreError {
            guard case .conflict = error else {
                Issue.record("wrong error: \(error)")
                return
            }
        }
        let loaded = try await store.load(id: session.id)
        #expect(loaded.messages.map(\.content) == ["first"])

        // A stale rename snapshot must not overwrite a newer append either.
        do {
            _ = try await store.rename(session, title: "Stale title")
            Issue.record("expected stale rename to conflict")
        } catch let error as SessionStoreError {
            guard case .conflict = error else {
                Issue.record("wrong error: \(error)")
                return
            }
        }
        let afterRenameAttempt = try await store.load(id: session.id)
        #expect(afterRenameAttempt.title == "Conflict")
        #expect(afterRenameAttempt.messages.map(\.content) == ["first"])
    }

    @Test func invalidatedLeaseRejectsWrites() async throws {
        let (store, dir) = makeStore()
        defer { cleanup(dir) }
        let lease = SessionWriteLease()
        let session = try await store.create(title: "Leased", model: nil, lease: lease)
        let updated = try await store.appendUserMessage(
            to: session, content: "kept", lease: lease
        )
        lease.invalidate()
        do {
            _ = try await store.appendUserMessage(
                to: updated, content: "rejected", lease: lease
            )
            Issue.record("expected cancelled append to throw")
        } catch is CancellationError {
            // expected
        }
        do {
            _ = try await store.create(title: "Orphan", model: nil, lease: lease)
            Issue.record("expected cancelled create to throw")
        } catch is CancellationError {
            // expected
        }
        let loaded = try await store.load(id: session.id)
        #expect(loaded.messages.map(\.content) == ["kept"])
        #expect(try await store.listSessions().count == 1)
    }

    @Test func storeUsesPrivateDefaultPermissions() async throws {
        let (store, dir) = makeStore()
        defer { cleanup(dir) }
        let session = try await store.create(title: "Private", model: "Test")
        _ = try await store.appendUserMessage(to: session, content: "secret")

        let dirPerms = try FileManager.default.attributesOfItem(atPath: dir.path)[.posixPermissions] as? NSNumber
        let filePerms = try FileManager.default.attributesOfItem(
            atPath: dir.appendingPathComponent("\(session.id).json").path
        )[.posixPermissions] as? NSNumber
        #expect(dirPerms?.intValue == 0o700)
        #expect(filePerms?.intValue == 0o600)
    }

    @Test func existingCurrentSchemaFileAndDirectoryAreTightenedOnLoad() async throws {
        let (store, dir) = makeStore()
        defer { cleanup(dir) }
        let fm = FileManager.default
        let session = try await store.create(title: "Existing", model: "Test")
        let fileURL = dir.appendingPathComponent("\(session.id).json")
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: fileURL.path)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)

        let reopened = SessionStore(directory: dir)
        let loaded = try await reopened.load(id: session.id)
        #expect(loaded.title == "Existing")

        let dirPerms = try fm.attributesOfItem(atPath: dir.path)[.posixPermissions] as? NSNumber
        let filePerms = try fm.attributesOfItem(atPath: fileURL.path)[.posixPermissions] as? NSNumber
        #expect(dirPerms?.intValue == 0o700)
        #expect(filePerms?.intValue == 0o600)
    }

    @Test func permissionFailureIsReportedAndDoesNotCommitWrite() async throws {
        let (_, dir) = makeStore()
        defer { cleanup(dir) }
        let store = SessionStore(directory: dir) { path, permissions in
            if path.hasSuffix(".tmp") || path.hasSuffix(".json") {
                throw CocoaError(.fileWriteNoPermission)
            }
            try FileManager.default.setAttributes(
                [.posixPermissions: permissions], ofItemAtPath: path
            )
        }
        do {
            _ = try await store.create(title: "Denied", model: "Test")
            Issue.record("expected permission failure")
        } catch let error as SessionStoreError {
            guard case .permissionFailed(let path, _) = error,
                  path.hasSuffix(".tmp")
            else {
                Issue.record("wrong error: \(error)")
                return
            }
        }
        #expect(try await store.listSessions().isEmpty)
    }

    @Test func permissionFailureOnExistingFileIsReported() async throws {
        let (store, dir) = makeStore()
        defer { cleanup(dir) }
        let session = try await store.create(title: "Existing", model: "Test")
        let fileURL = dir.appendingPathComponent("\(session.id).json")
        let failingStore = SessionStore(directory: dir) { path, _ in
            if path.hasSuffix(".json") {
                throw CocoaError(.fileWriteNoPermission)
            }
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o700], ofItemAtPath: path
            )
        }
        do {
            _ = try await failingStore.load(id: session.id)
            Issue.record("expected permission failure on load")
        } catch let error as SessionStoreError {
            guard case .permissionFailed(let path, _) = error,
                  path == fileURL.path
            else {
                Issue.record("wrong error: \(error)")
                return
            }
        }
        do {
            _ = try await failingStore.listSessions()
            Issue.record("expected listSessions to surface permission failure")
        } catch let error as SessionStoreError {
            guard case .permissionFailed(let path, _) = error,
                  path == fileURL.path
            else {
                Issue.record("wrong list error: \(error)")
                return
            }
        }
    }

    @Test func listSessionsPropagatesDirectoryEnumerationFailure() async throws {
        let (_, dir) = makeStore()
        defer { cleanup(dir) }
        let store = SessionStore(
            directory: dir,
            directoryLister: { _ in throw InjectedEnumerationError() },
            permissionSetter: { path, permissions in
                try FileManager.default.setAttributes(
                    [.posixPermissions: permissions], ofItemAtPath: path
                )
            }
        )
        do {
            _ = try await store.listSessions()
            Issue.record("expected listSessions to propagate directory enumeration failure")
        } catch is InjectedEnumerationError {
            // expected
        } catch {
            Issue.record("wrong error: \(error)")
        }
    }

    @Test func corruptFileIsPreservedAndSkippedByList() async throws {
        let (store, dir) = makeStore()
        defer { cleanup(dir) }
        let good = try await store.create(title: "Good", model: "Test")
        let badID = "corrupt-session"
        let badURL = dir.appendingPathComponent("\(badID).json")
        let badBytes = Data("{not valid json".utf8)
        try badBytes.write(to: badURL)

        let summaries = try await store.listSessions()
        #expect(summaries.map(\.id) == [good.id])
        do {
            _ = try await store.load(id: badID)
            Issue.record("expected corrupt load to throw")
        } catch let error as SessionStoreError {
            guard case .corrupt(let id) = error, id == badID else {
                Issue.record("wrong error: \(error)")
                return
            }
        }
        #expect(try Data(contentsOf: badURL) == badBytes)
    }

    @Test func mismatchedFileIdentityIsCorruptAndUntouched() async throws {
        let (store, dir) = makeStore()
        defer { cleanup(dir) }
        let session = try await store.create(title: "Identity", model: "Test")
        let source = dir.appendingPathComponent("\(session.id).json")
        let wrongURL = dir.appendingPathComponent("other-id.json")
        let bytes = try Data(contentsOf: source)
        try bytes.write(to: wrongURL)
        try FileManager.default.removeItem(at: source)

        do {
            _ = try await store.load(id: "other-id")
            Issue.record("expected mismatched identity to be corrupt")
        } catch let error as SessionStoreError {
            guard case .corrupt = error else {
                Issue.record("wrong error: \(error)")
                return
            }
        }
        #expect(try Data(contentsOf: wrongURL) == bytes)
        #expect(try await store.listSessions().isEmpty)
    }

    @Test func interruptedAndFailedWritesPreservePreviousVersion() async throws {
        let (store, dir) = makeStore()
        defer { cleanup(dir) }
        let fm = FileManager.default
        let session = try await store.create(title: "Atomic", model: "Test")
        let first = try await store.appendUserMessage(to: session, content: "first")
        let fileURL = dir.appendingPathComponent("\(session.id).json")
        let tempURL = dir.appendingPathComponent("\(session.id).tmp")

        // A crash after the temp file is written but before the swap leaves a
        // torn temp file; the committed session must remain readable and the
        // torn file must not appear in listings.
        try Data("{\"torn\":".utf8).write(to: tempURL)
        #expect(try await store.load(id: session.id).messages.map(\.content) == ["first"])
        #expect(try await store.listSessions().map(\.id) == [session.id])

        // A subsequent save succeeds and replaces the stale temp file.
        let second = try await store.appendUserMessage(to: first, content: "second")
        #expect(second.messages.map(\.position) == [1, 2])
        #expect(!fm.fileExists(atPath: tempURL.path))

        // Force the next write to fail before the swap: block the fixed temp
        // path with a directory. The committed bytes must not change.
        let committed = try Data(contentsOf: fileURL)
        try fm.createDirectory(at: tempURL, withIntermediateDirectories: false)
        do {
            _ = try await store.appendUserMessage(to: second, content: "third")
            Issue.record("expected blocked temp write to fail")
        } catch {
            // expected
        }
        try? fm.removeItem(at: tempURL)
        #expect(try Data(contentsOf: fileURL) == committed)
        let recovered = try await store.load(id: session.id)
        #expect(recovered.messages.map(\.content) == ["first", "second"])

        let third = try await store.appendUserMessage(to: second, content: "third")
        #expect(third.messages.map(\.content) == ["first", "second", "third"])
    }

    @Test func legacyV0SessionMigratesAndPersistsStableMessageIDs() async throws {
        let (store, dir) = makeStore()
        defer { cleanup(dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let legacyID = "legacy-v0"
        let legacy = #"""
        {
          "id": "legacy-v0",
          "title": "Legacy",
          "model": "OldModel",
          "createdAt": "2025-12-20T10:00:00.123Z",
          "updatedAt": "2025-12-20T10:01:00.456Z",
          "nextEvent": 3,
          "messages": [
            {
              "position": 1,
              "role": "user",
              "content": "legacy prompt",
              "state": "complete",
              "at": "2025-12-20T10:00:01.111Z"
            },
            {
              "position": 2,
              "role": "assistant",
              "content": "legacy partial",
              "state": "interrupted",
              "at": "2025-12-20T10:00:02.222Z"
            }
          ]
        }
        """#
        let url = dir.appendingPathComponent("\(legacyID).json")
        try Data(legacy.utf8).write(to: url)

        let migrated = try await store.load(id: legacyID)
        #expect(migrated.schemaVersion == SessionStore.supportedSchemaVersion)
        #expect(migrated.title == "Legacy")
        #expect(migrated.model == "OldModel")
        #expect(migrated.messages.map(\.position) == [1, 2])
        #expect(migrated.messages.map(\.role) == [.user, .assistant])
        #expect(migrated.messages.map(\.state) == [.complete, .interrupted])
        #expect(migrated.messages.map(\.content) == ["legacy prompt", "legacy partial"])
        let originalUpdated = ISO8601DateFormatter()
        originalUpdated.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let expectedUpdated = try #require(originalUpdated.date(from: "2025-12-20T10:01:00.456Z"))
        #expect(abs(migrated.updatedAt.timeIntervalSince(expectedUpdated)) < 0.002)

        // The rewritten file is valid current schema and preserves the same
        // message identities across a fresh store instance.
        let reopened = SessionStore(directory: dir)
        let reloaded = try await reopened.load(id: legacyID)
        #expect(reloaded.schemaVersion == SessionStore.supportedSchemaVersion)
        #expect(reloaded.messages.map(\.id) == migrated.messages.map(\.id))
        let rewritten = try JSONSerialization.jsonObject(
            with: Data(contentsOf: url)
        ) as? [String: Any]
        #expect(rewritten?["schemaVersion"] as? Int == SessionStore.supportedSchemaVersion)
    }

    @Test func legacyV1WithoutMessageIDsMigrates() async throws {
        let (store, dir) = makeStore()
        defer { cleanup(dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let legacyID = "legacy-v1"
        let legacy = #"""
        {
          "id": "legacy-v1",
          "schemaVersion": 1,
          "title": "Prototype",
          "model": "Haiku:latest",
          "createdAt": "2026-12-20T03:28:40.889Z",
          "updatedAt": "2026-12-20T03:40:14.225Z",
          "nextEvent": 2,
          "messages": [
            {
              "position": 1,
              "role": "user",
              "content": "hello",
              "state": "complete",
              "at": "2026-12-20T03:28:40.889Z"
            }
          ]
        }
        """#
        try Data(legacy.utf8).write(to: dir.appendingPathComponent("\(legacyID).json"))

        let migrated = try await store.load(id: legacyID)
        #expect(migrated.messages.count == 1)
        #expect(migrated.messages.first?.content == "hello")
        #expect(migrated.messages.first?.id != nil)
        let reloaded = try await SessionStore(directory: dir).load(id: legacyID)
        #expect(reloaded.messages.first?.id == migrated.messages.first?.id)
    }

    @Test func duplicateMessageIDAppendIsIdempotentAndMismatchConflicts() async throws {
        let (store, dir) = makeStore()
        defer { cleanup(dir) }
        let session = try await store.create(title: "Duplicate", model: "Test")
        let message = ChatMessage(
            position: 1, role: .assistant, content: "reply", state: .complete
        )
        let first = try await store.appendMessage(message, to: session)
        let second = try await store.appendMessage(message, to: session)
        #expect(first.messages.count == 1)
        #expect(second.messages.count == 1)
        #expect(second.nextEvent == 2)
        #expect(second.messages.first?.id == message.id)

        var altered = message
        altered.content = "different"
        do {
            _ = try await store.appendMessage(altered, to: session)
            Issue.record("expected mismatched duplicate message ID to conflict")
        } catch let error as SessionStoreError {
            guard case .conflict = error else {
                Issue.record("wrong error: \(error)")
                return
            }
        }
        let loaded = try await store.load(id: session.id)
        #expect(loaded.messages.count == 1)
        #expect(loaded.messages.first?.content == "reply")
    }

    @Test func backupAndRestoreRoundTripFixtures() async throws {
        let (store, dir) = makeStore()
        defer { cleanup(dir) }
        let fm = FileManager.default
        let root = dir.deletingLastPathComponent()
        let backupURL = root.appendingPathComponent("chipmunk-backup-\(UUID().uuidString)")
        let restoredURL = root.appendingPathComponent("chipmunk-restored-\(UUID().uuidString)")
        defer {
            try? fm.removeItem(at: backupURL)
            try? fm.removeItem(at: restoredURL)
        }

        let alpha = try await store.create(title: "Alpha", model: "Model A")
        var alphaUpdated = try await store.appendUserMessage(to: alpha, content: "alpha prompt")
        alphaUpdated = try await store.appendAssistantMessage(
            to: alphaUpdated, content: "alpha partial", state: .interrupted
        )
        let beta = try await store.create(title: "Beta", model: "Model B")
        var betaUpdated = try await store.appendUserMessage(to: beta, content: "beta prompt")
        betaUpdated = try await store.appendAssistantMessage(
            to: betaUpdated, content: "beta answer", state: .complete
        )
        betaUpdated = try await store.appendAssistantMessage(
            to: betaUpdated, content: "beta failure", state: .failed
        )
        try Data("{\"torn\":".utf8).write(
            to: dir.appendingPathComponent("\(alpha.id).tmp")
        )

        try await store.backup(to: backupURL)
        #expect(fm.fileExists(atPath: backupURL.path))
        #expect(!fm.fileExists(atPath: backupURL.appendingPathComponent("\(alpha.id).tmp").path))
        #expect(
            try fm.contentsOfDirectory(atPath: backupURL.path).filter { $0.hasSuffix(".json") }.count == 2
        )

        let report = try SessionStore.restore(from: backupURL, to: restoredURL)
        #expect(Set(report.readableIDs) == Set([alpha.id, beta.id]))
        #expect(report.corruptIDs.isEmpty)
        #expect(report.identityMismatchIDs.isEmpty)
        #expect(report.unsupportedSchema.isEmpty)
        let restoredStore = SessionStore(directory: restoredURL)
        let summaries = try await restoredStore.listSessions()
        #expect(summaries.count == 2)
        #expect(Set(summaries.map(\.id)) == Set([alpha.id, beta.id]))

        let restoredAlpha = try await restoredStore.load(id: alpha.id)
        #expect(restoredAlpha.title == "Alpha")
        #expect(restoredAlpha.model == "Model A")
        #expect(restoredAlpha.messages.map(\.position) == [1, 2])
        #expect(restoredAlpha.messages.map(\.content) == ["alpha prompt", "alpha partial"])
        #expect(restoredAlpha.messages.map(\.state) == [.complete, .interrupted])

        let restoredBeta = try await restoredStore.load(id: beta.id)
        #expect(restoredBeta.title == "Beta")
        #expect(restoredBeta.model == "Model B")
        #expect(restoredBeta.messages.map(\.position) == [1, 2, 3])
        #expect(restoredBeta.messages.map(\.content) == [
            "beta prompt", "beta answer", "beta failure",
        ])
        #expect(restoredBeta.messages.map(\.state) == [.complete, .complete, .failed])

        // Existing destinations are never overwritten.
        do {
            try SessionStore.restore(from: backupURL, to: restoredURL)
            Issue.record("expected restore into existing directory to fail")
        } catch let error as SessionStoreError {
            guard case .restoreFailed = error else {
                Issue.record("wrong error: \(error)")
                return
            }
        }
        #expect(try await restoredStore.listSessions().count == 2)
    }

    @Test func backupRefusesExistingDestinationWithoutChangingIt() async throws {
        let (store, dir) = makeStore()
        defer { cleanup(dir) }
        let fm = FileManager.default
        let root = dir.deletingLastPathComponent()
        let backupURL = root.appendingPathComponent("chipmunk-existing-backup-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: backupURL) }
        _ = try await store.create(title: "Alpha", model: "Test")
        try fm.createDirectory(at: backupURL, withIntermediateDirectories: false)
        let marker = backupURL.appendingPathComponent("keep.txt")
        try Data("existing".utf8).write(to: marker)

        do {
            try await store.backup(to: backupURL)
            Issue.record("expected backup into existing directory to fail")
        } catch let error as SessionStoreError {
            guard case .backupFailed = error else {
                Issue.record("wrong error: \(error)")
                return
            }
        }
        #expect(try Data(contentsOf: marker) == Data("existing".utf8))
        #expect(
            try fm.contentsOfDirectory(atPath: backupURL.path) == ["keep.txt"]
        )
    }

    @Test func backupAndRestorePreserveValidCorruptAndNewerSchemaEntries() async throws {
        let (store, dir) = makeStore()
        defer { cleanup(dir) }
        let fm = FileManager.default
        let root = dir.deletingLastPathComponent()
        let backupURL = root.appendingPathComponent("chipmunk-mixed-backup-\(UUID().uuidString)")
        let restoredURL = root.appendingPathComponent("chipmunk-mixed-restore-\(UUID().uuidString)")
        defer {
            try? fm.removeItem(at: backupURL)
            try? fm.removeItem(at: restoredURL)
        }

        let valid = try await store.create(title: "Valid", model: "Model A")
        var validUpdated = try await store.appendUserMessage(to: valid, content: "hello")
        validUpdated = try await store.appendAssistantMessage(
            to: validUpdated, content: "partial", state: .interrupted
        )

        let future = try await store.create(title: "Future", model: "Model B")
        let futureURL = dir.appendingPathComponent("\(future.id).json")
        var futureObject = try #require(
            try JSONSerialization.jsonObject(with: Data(contentsOf: futureURL)) as? [String: Any]
        )
        let futureVersion = SessionStore.supportedSchemaVersion + 1
        futureObject["schemaVersion"] = futureVersion
        let futureBytes = try JSONSerialization.data(
            withJSONObject: futureObject, options: [.sortedKeys]
        )
        try futureBytes.write(to: futureURL)

        let corruptID = "corrupt-entry"
        let corruptURL = dir.appendingPathComponent("\(corruptID).json")
        let corruptBytes = Data("{truncated".utf8)
        try corruptBytes.write(to: corruptURL)
        try Data("{\"torn\":".utf8).write(
            to: dir.appendingPathComponent("\(valid.id).tmp")
        )

        try await store.backup(to: backupURL)
        #expect(Set(try fm.contentsOfDirectory(atPath: backupURL.path)) == Set([
            "\(valid.id).json", "\(future.id).json", "\(corruptID).json",
        ]))
        #expect(try Data(contentsOf: backupURL.appendingPathComponent("\(future.id).json")) == futureBytes)
        #expect(try Data(contentsOf: backupURL.appendingPathComponent("\(corruptID).json")) == corruptBytes)

        let report = try SessionStore.restore(from: backupURL, to: restoredURL)
        #expect(report.readableIDs == [valid.id])
        #expect(report.corruptIDs == [corruptID])
        #expect(report.identityMismatchIDs.isEmpty)
        #expect(report.unsupportedSchema == [future.id: futureVersion])

        let restored = SessionStore(directory: restoredURL)
        #expect(try await restored.listSessions().map(\.id) == [valid.id])
        let loadedValid = try await restored.load(id: valid.id)
        #expect(loadedValid.model == "Model A")
        #expect(loadedValid.messages.map(\.content) == ["hello", "partial"])
        #expect(loadedValid.messages.last?.state == .interrupted)

        let restoredCorruptURL = restoredURL.appendingPathComponent("\(corruptID).json")
        do {
            _ = try await restored.load(id: corruptID)
            Issue.record("expected restored corrupt entry to remain unreadable")
        } catch let error as SessionStoreError {
            guard case .corrupt(let id) = error, id == corruptID else {
                Issue.record("wrong error: \(error)")
                return
            }
        }
        #expect(try Data(contentsOf: restoredCorruptURL) == corruptBytes)

        let restoredFutureURL = restoredURL.appendingPathComponent("\(future.id).json")
        do {
            _ = try await restored.load(id: future.id)
            Issue.record("expected restored newer-schema entry to be refused")
        } catch let error as SessionStoreError {
            guard case .unsupportedSchema(let id, let version) = error,
                  id == future.id, version == futureVersion
            else {
                Issue.record("wrong error: \(error)")
                return
            }
        }
        #expect(try Data(contentsOf: restoredFutureURL) == futureBytes)

        let dirPerms = try fm.attributesOfItem(atPath: restoredURL.path)[.posixPermissions] as? NSNumber
        let filePerms = try fm.attributesOfItem(atPath: restoredCorruptURL.path)[.posixPermissions] as? NSNumber
        #expect(dirPerms?.intValue == 0o700)
        #expect(filePerms?.intValue == 0o600)
    }

    @Test func backupAndRestorePreservesHealthySessionAndIdentityMismatchedEntry() async throws {
        let (store, dir) = makeStore()
        defer { cleanup(dir) }
        let fm = FileManager.default
        let root = dir.deletingLastPathComponent()
        let backupURL = root.appendingPathComponent("chipmunk-mismatch-backup-\(UUID().uuidString)")
        let restoredURL = root.appendingPathComponent("chipmunk-mismatch-restore-\(UUID().uuidString)")
        defer {
            try? fm.removeItem(at: backupURL)
            try? fm.removeItem(at: restoredURL)
        }

        let healthy = try await store.create(title: "Healthy", model: "Model A")
        var healthyUpdated = try await store.appendUserMessage(to: healthy, content: "hello")
        healthyUpdated = try await store.appendAssistantMessage(
            to: healthyUpdated, content: "partial reply", state: .interrupted
        )
        let healthyURL = dir.appendingPathComponent("\(healthy.id).json")
        let healthyBytes = try Data(contentsOf: healthyURL)

        // An identity-mismatched JSON file is rejected by normal access but
        // must not block the healthy session or be lost during backup/restore.
        let mismatchID = "mismatched-entry"
        let mismatchURL = dir.appendingPathComponent("\(mismatchID).json")
        try healthyBytes.write(to: mismatchURL)
        #expect(try await store.listSessions().map(\.id) == [healthy.id])
        do {
            _ = try await store.load(id: mismatchID)
            Issue.record("expected identity-mismatched load to be corrupt")
        } catch let error as SessionStoreError {
            guard case .corrupt(let id) = error, id == mismatchID else {
                Issue.record("wrong error: \(error)")
                return
            }
        }

        try await store.backup(to: backupURL)
        #expect(Set(try fm.contentsOfDirectory(atPath: backupURL.path)) == Set([
            "\(healthy.id).json", "\(mismatchID).json",
        ]))

        let report = try SessionStore.restore(from: backupURL, to: restoredURL)
        #expect(report.readableIDs == [healthy.id])
        #expect(report.identityMismatchIDs == [mismatchID])
        #expect(report.corruptIDs.isEmpty)
        #expect(report.unsupportedSchema.isEmpty)

        let restored = SessionStore(directory: restoredURL)
        #expect(try await restored.listSessions().map(\.id) == [healthy.id])
        let loaded = try await restored.load(id: healthy.id)
        #expect(loaded.title == "Healthy")
        #expect(loaded.model == "Model A")
        #expect(loaded.messages.map(\.content) == ["hello", "partial reply"])
        #expect(loaded.messages.last?.state == .interrupted)

        let restoredHealthyURL = restoredURL.appendingPathComponent("\(healthy.id).json")
        let restoredMismatchURL = restoredURL.appendingPathComponent("\(mismatchID).json")
        #expect(try Data(contentsOf: restoredHealthyURL) == healthyBytes)
        #expect(try Data(contentsOf: restoredMismatchURL) == healthyBytes)
        do {
            _ = try await restored.load(id: mismatchID)
            Issue.record("expected restored identity-mismatched entry to stay unreadable")
        } catch let error as SessionStoreError {
            guard case .corrupt(let id) = error, id == mismatchID else {
                Issue.record("wrong error: \(error)")
                return
            }
        }

        let dirPerms = try fm.attributesOfItem(atPath: restoredURL.path)[.posixPermissions] as? NSNumber
        let healthyPerms = try fm.attributesOfItem(atPath: restoredHealthyURL.path)[.posixPermissions] as? NSNumber
        let mismatchPerms = try fm.attributesOfItem(atPath: restoredMismatchURL.path)[.posixPermissions] as? NSNumber
        #expect(dirPerms?.intValue == 0o700)
        #expect(healthyPerms?.intValue == 0o600)
        #expect(mismatchPerms?.intValue == 0o600)
    }

    @Test func backupAndRestoreQuarantinesInvalidlyNamedJSONWithoutBlockingHealthySession() async throws {
        let (store, dir) = makeStore()
        defer { cleanup(dir) }
        let fm = FileManager.default
        let root = dir.deletingLastPathComponent()
        let backupURL = root.appendingPathComponent("chipmunk-bad-name-\(UUID().uuidString)")
        let restoredURL = root.appendingPathComponent("chipmunk-bad-name-restore-\(UUID().uuidString)")
        let quarantineURL = root.appendingPathComponent(
            "\(restoredURL.lastPathComponent).quarantine", isDirectory: true
        )
        defer {
            try? fm.removeItem(at: backupURL)
            try? fm.removeItem(at: restoredURL)
            try? fm.removeItem(at: quarantineURL)
        }

        let healthy = try await store.create(title: "Healthy", model: "Test")
        let healthyUpdated = try await store.appendUserMessage(
            to: healthy, content: "still works"
        )
        let healthyBytes = try Data(
            contentsOf: dir.appendingPathComponent("\(healthy.id).json")
        )
        let invalidFilename = "bad name.json"
        let invalidURL = dir.appendingPathComponent(invalidFilename)
        let invalidBytes = Data("{\"note\":\"preserve for inspection\"}".utf8)
        try invalidBytes.write(to: invalidURL)
        #expect(healthyUpdated.messages.map(\.content) == ["still works"])
        #expect(try await store.listSessions().map(\.id) == [healthy.id])

        try await store.backup(to: backupURL)
        #expect(Set(try fm.contentsOfDirectory(atPath: backupURL.path)) == Set([
            "\(healthy.id).json", invalidFilename,
        ]))
        #expect(
            try Data(contentsOf: backupURL.appendingPathComponent(invalidFilename))
                == invalidBytes
        )

        let report = try SessionStore.restore(from: backupURL, to: restoredURL)
        #expect(report.readableIDs == [healthy.id])
        #expect(report.quarantinedFilenames == [invalidFilename])
        #expect(
            report.quarantineDirectory?.standardizedFileURL
                == quarantineURL.standardizedFileURL
        )
        #expect(report.corruptIDs.isEmpty)
        #expect(report.identityMismatchIDs.isEmpty)
        #expect(report.unsupportedSchema.isEmpty)

        // Only the healthy session is in the active session directory; the
        // invalidly named file is preserved in the sibling quarantine.
        #expect(
            try fm.contentsOfDirectory(atPath: restoredURL.path)
                == ["\(healthy.id).json"]
        )
        #expect(!fm.fileExists(atPath: restoredURL.appendingPathComponent(invalidFilename).path))
        let restored = SessionStore(directory: restoredURL)
        #expect(try await restored.listSessions().map(\.id) == [healthy.id])
        #expect(try await restored.load(id: healthy.id).messages.map(\.content) == ["still works"])
        #expect(
            try Data(contentsOf: restoredURL.appendingPathComponent("\(healthy.id).json"))
                == healthyBytes
        )

        #expect(try fm.contentsOfDirectory(atPath: quarantineURL.path) == [invalidFilename])
        let quarantinedFile = quarantineURL.appendingPathComponent(invalidFilename)
        #expect(try Data(contentsOf: quarantinedFile) == invalidBytes)

        let activePerms = try fm.attributesOfItem(atPath: restoredURL.path)[.posixPermissions] as? NSNumber
        let healthyPerms = try fm.attributesOfItem(
            atPath: restoredURL.appendingPathComponent("\(healthy.id).json").path
        )[.posixPermissions] as? NSNumber
        let quarantinePerms = try fm.attributesOfItem(atPath: quarantineURL.path)[.posixPermissions] as? NSNumber
        let quarantinedPerms = try fm.attributesOfItem(atPath: quarantinedFile.path)[.posixPermissions] as? NSNumber
        #expect(activePerms?.intValue == 0o700)
        #expect(healthyPerms?.intValue == 0o600)
        #expect(quarantinePerms?.intValue == 0o700)
        #expect(quarantinedPerms?.intValue == 0o600)
    }

    @Test func backupAndRestoreQuarantinesHiddenInvalidJSONFilename() async throws {
        let (store, dir) = makeStore()
        defer { cleanup(dir) }
        let fm = FileManager.default
        let root = dir.deletingLastPathComponent()
        let backupURL = root.appendingPathComponent("chipmunk-hidden-invalid-backup-\(UUID().uuidString)")
        let restoredURL = root.appendingPathComponent("chipmunk-hidden-invalid-restore-\(UUID().uuidString)")
        let quarantineURL = root.appendingPathComponent(
            "\(restoredURL.lastPathComponent).quarantine", isDirectory: true
        )
        defer {
            try? fm.removeItem(at: backupURL)
            try? fm.removeItem(at: restoredURL)
            try? fm.removeItem(at: quarantineURL)
        }

        let healthy = try await store.create(title: "Healthy", model: "Test")
        let healthyBytes = try Data(
            contentsOf: dir.appendingPathComponent("\(healthy.id).json")
        )
        let hiddenInvalidFilename = ".damaged.json"
        let hiddenBytes = Data("{\"note\":\"hidden invalid filename\"}".utf8)
        try hiddenBytes.write(to: dir.appendingPathComponent(hiddenInvalidFilename))

        try await store.backup(to: backupURL)
        #expect(Set(try fm.contentsOfDirectory(atPath: backupURL.path)) == Set([
            "\(healthy.id).json", hiddenInvalidFilename,
        ]))
        #expect(
            try Data(contentsOf: backupURL.appendingPathComponent(hiddenInvalidFilename))
                == hiddenBytes
        )

        let report = try SessionStore.restore(from: backupURL, to: restoredURL)
        #expect(report.readableIDs == [healthy.id])
        #expect(report.quarantinedFilenames == [hiddenInvalidFilename])
        #expect(
            report.quarantineDirectory?.standardizedFileURL
                == quarantineURL.standardizedFileURL
        )
        #expect(report.corruptIDs.isEmpty)
        #expect(report.identityMismatchIDs.isEmpty)
        #expect(report.unsupportedSchema.isEmpty)

        #expect(
            try fm.contentsOfDirectory(atPath: restoredURL.path)
                == ["\(healthy.id).json"]
        )
        #expect(
            !fm.fileExists(
                atPath: restoredURL.appendingPathComponent(hiddenInvalidFilename).path
            )
        )
        let restored = SessionStore(directory: restoredURL)
        #expect(try await restored.listSessions().map(\.id) == [healthy.id])
        #expect(try await restored.load(id: healthy.id).title == "Healthy")
        #expect(
            try Data(contentsOf: restoredURL.appendingPathComponent("\(healthy.id).json"))
                == healthyBytes
        )

        #expect(
            try fm.contentsOfDirectory(atPath: quarantineURL.path)
                == [hiddenInvalidFilename]
        )
        let quarantinedFile = quarantineURL.appendingPathComponent(hiddenInvalidFilename)
        #expect(try Data(contentsOf: quarantinedFile) == hiddenBytes)
        let quarantinePerms = try fm.attributesOfItem(
            atPath: quarantineURL.path
        )[.posixPermissions] as? NSNumber
        let quarantinedPerms = try fm.attributesOfItem(
            atPath: quarantinedFile.path
        )[.posixPermissions] as? NSNumber
        #expect(quarantinePerms?.intValue == 0o700)
        #expect(quarantinedPerms?.intValue == 0o600)
    }

    @Test func restoreRecoversAfterInterruptionBetweenQuarantineAndDestinationPublication() async throws {
        let (store, dir) = makeStore()
        defer { cleanup(dir) }
        let fm = FileManager.default
        let root = dir.deletingLastPathComponent()
        let backupURL = root.appendingPathComponent("chipmunk-interrupted-backup-\(UUID().uuidString)")
        let restoredURL = root.appendingPathComponent("chipmunk-interrupted-restore-\(UUID().uuidString)")
        let quarantineURL = root.appendingPathComponent(
            "\(restoredURL.lastPathComponent).quarantine", isDirectory: true
        )
        defer {
            try? fm.removeItem(at: backupURL)
            try? fm.removeItem(at: restoredURL)
            try? fm.removeItem(at: quarantineURL)
        }

        let healthy = try await store.create(title: "Healthy", model: "Test")
        let healthyURL = dir.appendingPathComponent("\(healthy.id).json")
        let healthyBytes = try Data(contentsOf: healthyURL)
        let invalidFilename = "bad name.json"
        let invalidBytes = Data("{\"preserve\":\"interrupted restore\"}".utf8)
        try invalidBytes.write(to: dir.appendingPathComponent(invalidFilename))
        try await store.backup(to: backupURL)
        let backupNames = try fm.contentsOfDirectory(atPath: backupURL.path).sorted()
        let backupHealthyBytes = try Data(
            contentsOf: backupURL.appendingPathComponent("\(healthy.id).json")
        )
        let backupInvalidBytes = try Data(
            contentsOf: backupURL.appendingPathComponent(invalidFilename)
        )

        // Fail specifically when publishing the active destination, after the
        // quarantine rename has already succeeded.
        let probe = MoveFailureProbe(failedDestination: restoredURL)
        do {
            _ = try SessionStore.restore(from: backupURL, to: restoredURL) {
                source, destination in
                try probe.move(source, to: destination)
            }
            Issue.record("expected interruption between publication moves")
        } catch let error as SessionStoreError {
            guard case .restoreFailed = error else {
                Issue.record("wrong error: \(error)")
                return
            }
        }
        #expect(probe.didFail)
        #expect(!fm.fileExists(atPath: restoredURL.path))
        #expect(try fm.contentsOfDirectory(atPath: quarantineURL.path) == [
            invalidFilename,
        ])
        #expect(
            try Data(contentsOf: quarantineURL.appendingPathComponent(invalidFilename))
                == invalidBytes
        )
        #expect(try fm.contentsOfDirectory(atPath: backupURL.path).sorted() == backupNames)

        // Retrying with the same backup recognizes the already-published
        // quarantine without modifying it and finishes the active restore.
        let report = try SessionStore.restore(from: backupURL, to: restoredURL)
        #expect(report.readableIDs == [healthy.id])
        #expect(report.quarantinedFilenames == [invalidFilename])
        #expect(
            report.quarantineDirectory?.standardizedFileURL
                == quarantineURL.standardizedFileURL
        )
        #expect(report.corruptIDs.isEmpty)
        #expect(report.identityMismatchIDs.isEmpty)
        #expect(report.unsupportedSchema.isEmpty)

        #expect(try fm.contentsOfDirectory(atPath: restoredURL.path) == [
            "\(healthy.id).json",
        ])
        let restored = SessionStore(directory: restoredURL)
        #expect(try await restored.listSessions().map(\.id) == [healthy.id])
        #expect(try await restored.load(id: healthy.id).title == "Healthy")
        #expect(
            try Data(contentsOf: restoredURL.appendingPathComponent("\(healthy.id).json"))
                == healthyBytes
        )

        #expect(try fm.contentsOfDirectory(atPath: quarantineURL.path) == [
            invalidFilename,
        ])
        let quarantinedFile = quarantineURL.appendingPathComponent(invalidFilename)
        #expect(try Data(contentsOf: quarantinedFile) == invalidBytes)
        let quarantinedPerms = try fm.attributesOfItem(
            atPath: quarantinedFile.path
        )[.posixPermissions] as? NSNumber
        #expect(quarantinedPerms?.intValue == 0o600)

        // Recovery never rewrites the original backup.
        #expect(try fm.contentsOfDirectory(atPath: backupURL.path).sorted() == backupNames)
        #expect(
            try Data(contentsOf: backupURL.appendingPathComponent("\(healthy.id).json"))
                == backupHealthyBytes
        )
        #expect(
            try Data(contentsOf: backupURL.appendingPathComponent(invalidFilename))
                == backupInvalidBytes
        )
    }

    @Test func restoreRefusesExistingQuarantineDestinationWithoutTouchingIt() async throws {
        let (store, dir) = makeStore()
        defer { cleanup(dir) }
        let fm = FileManager.default
        let root = dir.deletingLastPathComponent()
        let backupURL = root.appendingPathComponent("chipmunk-quarantine-collision-\(UUID().uuidString)")
        let restoredURL = root.appendingPathComponent("chipmunk-quarantine-collision-restore-\(UUID().uuidString)")
        let quarantineURL = root.appendingPathComponent(
            "\(restoredURL.lastPathComponent).quarantine", isDirectory: true
        )
        defer {
            try? fm.removeItem(at: backupURL)
            try? fm.removeItem(at: restoredURL)
            try? fm.removeItem(at: quarantineURL)
        }

        _ = try await store.create(title: "Healthy", model: "Test")
        try Data("{\"old\":true}".utf8).write(
            to: dir.appendingPathComponent("bad name.json")
        )
        try await store.backup(to: backupURL)

        try fm.createDirectory(at: quarantineURL, withIntermediateDirectories: false)
        let marker = quarantineURL.appendingPathComponent("keep.json")
        try Data("existing quarantine".utf8).write(to: marker)

        do {
            _ = try SessionStore.restore(from: backupURL, to: restoredURL)
            Issue.record("expected restore into existing quarantine destination to fail")
        } catch let error as SessionStoreError {
            guard case .restoreFailed(let reason) = error,
                  reason.contains("quarantine destination already exists")
            else {
                Issue.record("wrong error: \(error)")
                return
            }
        }
        #expect(!fm.fileExists(atPath: restoredURL.path))
        #expect(try Data(contentsOf: marker) == Data("existing quarantine".utf8))
        #expect(try fm.contentsOfDirectory(atPath: quarantineURL.path) == ["keep.json"])
        #expect(
            try fm.contentsOfDirectory(atPath: backupURL.path).contains("bad name.json")
        )
    }

    @Test func restoreRefusesQuarantineWithSameFilenameButDifferentBytesWithoutTouchingIt() async throws {
        let (store, dir) = makeStore()
        defer { cleanup(dir) }
        let fm = FileManager.default
        let root = dir.deletingLastPathComponent()
        let backupURL = root.appendingPathComponent("chipmunk-quarantine-bytes-\(UUID().uuidString)")
        let restoredURL = root.appendingPathComponent("chipmunk-quarantine-bytes-restore-\(UUID().uuidString)")
        let quarantineURL = root.appendingPathComponent(
            "\(restoredURL.lastPathComponent).quarantine", isDirectory: true
        )
        defer {
            try? fm.removeItem(at: backupURL)
            try? fm.removeItem(at: restoredURL)
            try? fm.removeItem(at: quarantineURL)
        }

        _ = try await store.create(title: "Healthy", model: "Test")
        let invalidFilename = "bad name.json"
        try Data("{\"backup\":true}".utf8).write(
            to: dir.appendingPathComponent(invalidFilename)
        )
        try await store.backup(to: backupURL)

        try fm.createDirectory(at: quarantineURL, withIntermediateDirectories: false)
        let existingFile = quarantineURL.appendingPathComponent(invalidFilename)
        let existingBytes = Data("{\"existing\":\"user data\"}".utf8)
        try existingBytes.write(to: existingFile)

        do {
            _ = try SessionStore.restore(from: backupURL, to: restoredURL)
            Issue.record("expected restore into mismatched quarantine to fail")
        } catch let error as SessionStoreError {
            guard case .restoreFailed(let reason) = error,
                  reason.contains("quarantine destination already exists")
            else {
                Issue.record("wrong error: \(error)")
                return
            }
        }
        #expect(!fm.fileExists(atPath: restoredURL.path))
        #expect(try Data(contentsOf: existingFile) == existingBytes)
        #expect(try fm.contentsOfDirectory(atPath: quarantineURL.path) == [
            invalidFilename,
        ])
        #expect(
            try Data(contentsOf: backupURL.appendingPathComponent(invalidFilename))
                == Data("{\"backup\":true}".utf8)
        )
    }

    @Test func permissionFailureAfterReplacementRollsBackExistingFile() async throws {
        let (store, dir) = makeStore()
        defer { cleanup(dir) }
        let fm = FileManager.default
        let session = try await store.create(title: "Before", model: "Test")
        let fileURL = dir.appendingPathComponent("\(session.id).json")
        let oldBytes = try Data(contentsOf: fileURL)

        let probe = PermissionFailureProbe(targetPath: fileURL.path)
        let failingStore = SessionStore(
            directory: dir,
            permissionSetter: { path, permissions in
                try probe.setPermissions(path: path, permissions: permissions)
            }
        )
        var updated = session
        updated.title = "After"
        do {
            try await failingStore.save(updated)
            Issue.record("expected post-replacement permission failure")
        } catch let error as SessionStoreError {
            guard case .permissionFailed(let path, _) = error,
                  path == fileURL.path
            else {
                Issue.record("wrong error: \(error)")
                return
            }
        }

        // The injected failure fired after replacement published the new bytes,
        // and the failed write rolled that replacement back on disk.
        #expect(probe.didFail)
        let contentsAtFailure = try #require(probe.contentsAtFailure)
        #expect(contentsAtFailure != oldBytes)
        #expect(try Data(contentsOf: fileURL) == oldBytes)
        let reloaded = try await SessionStore(directory: dir).load(id: session.id)
        #expect(reloaded.title == "Before")
        #expect(
            try fm.contentsOfDirectory(atPath: dir.path) == ["\(session.id).json"]
        )
    }

    @Test func permissionFailureAfterMovingNewFileRemovesIt() async throws {
        let (_, dir) = makeStore()
        defer { cleanup(dir) }
        let fm = FileManager.default
        let id = "new-session"
        let fileURL = dir.appendingPathComponent("\(id).json")
        let probe = PermissionFailureProbe(targetPath: fileURL.path)
        let failingStore = SessionStore(
            directory: dir,
            permissionSetter: { path, permissions in
                try probe.setPermissions(path: path, permissions: permissions)
            }
        )

        do {
            try await failingStore.save(Session(id: id, title: "New", model: "Test"))
            Issue.record("expected post-move permission failure")
        } catch let error as SessionStoreError {
            guard case .permissionFailed(let path, _) = error,
                  path == fileURL.path
            else {
                Issue.record("wrong error: \(error)")
                return
            }
        }
        #expect(probe.didFail)
        let atFailure = try #require(probe.contentsAtFailure)
        #expect(!atFailure.isEmpty)
        #expect(!fm.fileExists(atPath: fileURL.path))
        #expect(try fm.contentsOfDirectory(atPath: dir.path).isEmpty)
        #expect(try await failingStore.listSessions().isEmpty)
    }

    @Test func rollbackFailureReportsUncertainDiskStateAndRetainsRecoveryCopy() async throws {
        let (store, dir) = makeStore()
        defer { cleanup(dir) }
        let fm = FileManager.default
        let session = try await store.create(title: "Before", model: "Test")
        let fileURL = dir.appendingPathComponent("\(session.id).json")
        let oldBytes = try Data(contentsOf: fileURL)
        let permissionProbe = PermissionFailureProbe(targetPath: fileURL.path)
        let failingStore = SessionStore(
            directory: dir,
            replaceItem: { destination, replacement in
                if replacement.lastPathComponent.contains(".rollback-") {
                    throw CocoaError(.fileWriteNoPermission)
                }
                _ = try FileManager.default.replaceItemAt(
                    destination, withItemAt: replacement
                )
            },
            permissionSetter: { path, permissions in
                try permissionProbe.setPermissions(path: path, permissions: permissions)
            }
        )
        var updated = session
        updated.title = "After"
        do {
            try await failingStore.save(updated)
            Issue.record("expected rollback failure to be reported")
        } catch let error as SessionStoreError {
            guard case .writeOutcomeUncertain(let reason) = error else {
                Issue.record("wrong error: \(error)")
                return
            }
            #expect(reason.contains("rollback failed"))
            #expect(reason.contains(fileURL.path))
            #expect(reason.contains("previous copy retained at"))
            #expect(error.localizedDescription.contains("uncertain"))
        }

        #expect(permissionProbe.didFail)
        // Rollback did not complete: the new bytes remain on disk, and the old
        // contents are retained in a clearly named recovery copy.
        #expect(try Data(contentsOf: fileURL) != oldBytes)
        let names = try fm.contentsOfDirectory(atPath: dir.path)
        let rollbackNames = names.filter { $0.contains(".rollback-") }
        #expect(rollbackNames.count == 1)
        let rollbackBytes = try Data(
            contentsOf: dir.appendingPathComponent(try #require(rollbackNames.first))
        )
        #expect(rollbackBytes == oldBytes)
        let reloaded = try await SessionStore(directory: dir).load(id: session.id)
        #expect(reloaded.title == "After")
    }
}

/// Error thrown by an injected directory-listing seam.
private struct InjectedEnumerationError: Error {}

/// Move seam that fails once for a chosen destination after recording that
/// the interruption point was reached.
private final class MoveFailureProbe: @unchecked Sendable {
    private let lock = NSLock()
    private let failedDestination: URL
    private var failed = false

    init(failedDestination: URL) {
        self.failedDestination = failedDestination.standardizedFileURL
    }

    var didFail: Bool {
        lock.lock(); defer { lock.unlock() }
        return failed
    }

    func move(_ source: URL, to destination: URL) throws {
        var shouldFail = false
        lock.lock()
        if !failed, destination.standardizedFileURL == failedDestination {
            failed = true
            shouldFail = true
        }
        lock.unlock()
        if shouldFail {
            throw CocoaError(.fileWriteUnknown)
        }
        try FileManager.default.moveItem(at: source, to: destination)
    }
}

/// Permission-setter seam that fails once for a chosen path after recording
/// the contents present when the failure occurs.
private final class PermissionFailureProbe: @unchecked Sendable {
    private let lock = NSLock()
    private let targetPath: String
    private var failed = false
    private var capturedContents: Data?

    init(targetPath: String) {
        self.targetPath = targetPath
    }

    var didFail: Bool {
        lock.lock(); defer { lock.unlock() }
        return failed
    }

    var contentsAtFailure: Data? {
        lock.lock(); defer { lock.unlock() }
        return capturedContents
    }

    func setPermissions(path: String, permissions: Int) throws {
        var shouldFail = false
        lock.lock()
        if path == targetPath, !failed {
            failed = true
            capturedContents = try? Data(contentsOf: URL(fileURLWithPath: path))
            shouldFail = true
        }
        lock.unlock()
        if shouldFail {
            throw CocoaError(.fileWriteNoPermission)
        }
        try FileManager.default.setAttributes(
            [.posixPermissions: permissions], ofItemAtPath: path
        )
    }
}
