import XCTest
import CryptoKit
import UIKit
import SwiftUI
@testable import ChipmunkPhone

final class CompanionContractTests: XCTestCase {
    func testConnectionDeadlineSettlesMissingCallbackAndIgnoresLateReply() async throws {
        final class Fixture: @unchecked Sendable {
            let lock = NSLock()
            var callback: (@Sendable (Result<Int, Error>) -> Void)?
            var cancels = 0
            func capture(_ value: @escaping @Sendable (Result<Int, Error>) -> Void) { lock.lock(); callback = value; lock.unlock() }
            func fire() { lock.lock(); let f = callback; lock.unlock(); f?(.success(13)); f?(.success(99)) }
            func cancel() { lock.lock(); cancels += 1; lock.unlock() }
            var started: Bool { lock.lock(); defer { lock.unlock() }; return callback != nil }
            var count: Int { lock.lock(); defer { lock.unlock() }; return cancels }
        }
        let fixture = Fixture()
        let bridge = DeviceLinkCallbackBridge(cancelTransport: { fixture.cancel() })
        let task = Task<Int, Error> { try await bridge.wait { fixture.capture($0) } }
        defer { bridge.close(); task.cancel() }
        for _ in 0..<100 where !fixture.started { try await Task.sleep(for: .milliseconds(2)) }
        XCTAssertTrue(fixture.started)
        let deadline = bridge.deadline(after: .milliseconds(20))
        defer { deadline.cancel() }
        do { _ = try await task.value; XCTFail("Missing callback must time out") }
        catch { XCTAssertEqual(error as? DeviceLinkError, .offline) }
        fixture.fire()
        for _ in 0..<100 where fixture.count == 0 { try await Task.sleep(for: .milliseconds(2)) }
        XCTAssertFalse(bridge.isOpen)
        XCTAssertEqual(bridge.pendingCount, 0)
        XCTAssertEqual(fixture.count, 1)
    }

    func testConservativeThreeWayMergePreservesExactNonOverlappingBytesAndRejectsOverlap() throws {
        let base = "alpha=1\r\nbeta=café\r\ngamma=3\n"
        let mac = "alpha=10\r\nbeta=café\r\ngamma=3\n"
        let local = "alpha=1\r\nbeta=cafe\u{301}\r\ngamma=30"
        let outcome = CompanionThreeWayMerge.propose(base: base, mac: mac, local: local)
        guard case .proposal(let proposal) = outcome else { return XCTFail("Expected exact non-overlapping proposal") }
        XCTAssertEqual(proposal.bytes, Data("alpha=10\r\nbeta=cafe\u{301}\r\ngamma=30".utf8))
        XCTAssertEqual(Data(try XCTUnwrap(proposal.text).utf8), proposal.bytes)
        XCTAssertTrue(proposal.macEditCount > 0 && proposal.localEditCount > 0)
        let identical = CompanionThreeWayMerge.propose(base: "a\nb\n", mac: "a\nB\n", local: "a\nB\n")
        guard case .proposal(let same) = identical else { return XCTFail("Expected identical edit retained once") }
        XCTAssertEqual(same.bytes, Data("a\nB\n".utf8)); XCTAssertEqual(same.identicalEditCount, 1)
        let conflict = CompanionThreeWayMerge.propose(base: "a\nb\n", mac: "a\nB1\n", local: "a\nB2\n")
        guard case .conflict = conflict else { return XCTFail("Overlapping change must produce no candidate") }
        let boundary = CompanionThreeWayMerge.propose(base: "a\nb\nc\n", mac: "a\nB\nc\n", local: "a\ninsert\nb\nc\n")
        guard case .conflict = boundary else { return XCTFail("Insertion on replacement boundary must conflict") }
        let repeated = CompanionThreeWayMerge.propose(base: "x\nunique\nx\nlast\n", mac: "x\nunique\ny\nlast\n", local: "x\nunique\nx\nLAST\n")
        XCTAssertEqual(repeated, .unavailable)
        let tooLarge = String(repeating: "line\n", count: 7_000)
        XCTAssertEqual(CompanionThreeWayMerge.propose(base: tooLarge, mac: tooLarge, local: tooLarge + "other"), .unavailable)
    }

    func testLocalRecoveryBackupPreservesEveryUTF8ByteAcrossPreviewBoundaries() throws {
        let raw = "\u{FEFF}" + String(repeating: "a", count: 16_380) + "😀\r\ncafe\u{301}\r" + String(repeating: "한", count: 12_000) + "\u{0}\n"
        let snapshot = try XCTUnwrap(CompanionLocalRecoverySnapshot(origin: .draft(ref: SyncRef(area: .artifacts, id: "fixture"), baseRevision: "r1"), peerID: UUID(), clientGeneration: 1, text: raw))
        XCTAssertEqual(snapshot.bytes, Data(raw.utf8))
        XCTAssertEqual(Data(try XCTUnwrap(snapshot.exactText).utf8), snapshot.bytes)
        XCTAssertGreaterThan(snapshot.pages.count, 2)
        var joined = Data()
        for index in snapshot.pages.indices {
            let page = try XCTUnwrap(snapshot.page(index))
            XCTAssertLessThanOrEqual(page.utf8.count, CompanionLocalRecoverySnapshot.previewPageBytes)
            joined.append(Data(page.utf8))
        }
        XCTAssertEqual(joined, snapshot.bytes)
        XCTAssertNil(snapshot.page(snapshot.pages.count))
        let wrapper = CompanionLocalRecoveryFile(bytes: snapshot.bytes).exactFileWrapper()
        XCTAssertTrue(wrapper.isRegularFile)
        XCTAssertEqual(wrapper.regularFileContents, snapshot.bytes)
        let empty = try XCTUnwrap(CompanionLocalRecoverySnapshot(origin: .pending(id: UUID(), fingerprint: "fixture"), peerID: UUID(), clientGeneration: 1, text: ""))
        XCTAssertEqual(empty.pages, [0..<0]); XCTAssertEqual(empty.page(0), "")
        XCTAssertNil(CompanionLocalRecoverySnapshot(origin: snapshot.origin, peerID: UUID(), clientGeneration: 1, text: String(repeating: "x", count: CompanionLocalRecoverySnapshot.maximumBytes + 1)))
    }

    func testDeviceEncryptedCacheUsesExactCiphertextLeaseAndAvailableProtectionMetadata() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let directory = root.appendingPathComponent("sealed")
        let peer = UUID(), key = SymmetricKey(size: .bits256)
        let privateFixture = Data("isolated synthetic reply".utf8)
        let encrypted = try XCTUnwrap(AES.GCM.seal(privateFixture, using: key).combined)
        let store = try DeviceSealedCache(peerID: peer, directory: directory)
        defer { store.release() }
        XCTAssertThrowsError(try DeviceSealedCache(peerID: peer, directory: directory)) {
            XCTAssertEqual($0 as? DeviceSealedCache.Problem, .busy)
        }
        let committed = try store.write(encrypted, expected: .missing)
        let reopenedBytes = try XCTUnwrap(store.read().ciphertext)
        XCTAssertEqual(reopenedBytes, encrypted)
        XCTAssertNotEqual(reopenedBytes, privateFixture)
        XCTAssertEqual(try AES.GCM.open(AES.GCM.SealedBox(combined: reopenedBytes), using: key), privateFixture)
        XCTAssertEqual(try store.read().stamp, committed)
        let leaf = directory.appendingPathComponent(peer.uuidString + ".sealed")
        let attrs = try fm.attributesOfItem(atPath: leaf.path)
        let protection = (attrs[.protectionKey] as? FileProtectionType) ?? (attrs[.protectionKey] as? String).map(FileProtectionType.init(rawValue:))
        #if targetEnvironment(simulator)
        // Actual Foundation simulator diagnostic does not expose a
        // protection class even for documented complete-protection writes.
        XCTAssertTrue(protection == nil || protection == .complete)
        #else
        XCTAssertEqual(protection, .complete)
        #endif
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        XCTAssertEqual(try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        store.release()
        XCTAssertEqual(WorkspaceDeviceCacheCleanup.remove(peerID: peer, directory: directory), .removed)
        XCTAssertFalse(fm.fileExists(atPath: leaf.path))
    }

    func testBytePathSeparatorsNeverHideTraversalOrFollowCombiningBoundarySymlink() throws {
        let combining = "\u{0301}child"
        XCTAssertEqual(WorkspaceRawPath.components("/safe/" + combining).map { Data($0.utf8) }, [Data("safe".utf8), Data(combining.utf8)])
        XCTAssertFalse(SyncCodingSourceExcerpt.safeRelative("src/../" + combining))
        XCTAssertFalse(SyncCodingSourceExcerpt.safeRelative("/" + combining))
        XCTAssertFalse(SyncCodingSourceExcerpt.safeRelative("src/.\u{0301}hidden/file"))
        XCTAssertFalse(SyncCodingSourceExcerpt.safeRelative("src/bad\\\u{0301}name"))
        XCTAssertFalse(SyncCodingSourceExcerpt.safeRelative("src/bad:\u{0301}name"))
        XCTAssertFalse(SyncGitStatus.safeBranch("feature/../" + combining))
        XCTAssertFalse(SyncGitStatus.safeBranch("/" + combining))
        XCTAssertFalse(SyncGitStatus.safeBranch("feature/bad\\\u{0301}name"))
        XCTAssertTrue(SyncCodingSourceExcerpt.safeRelative("src/" + combining + "/file.swift"))
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let outside = root.appendingPathComponent("outside"), child = outside.appendingPathComponent(combining)
        try fm.createDirectory(at: child, withIntermediateDirectories: true)
        let linked = root.appendingPathComponent("link")
        try fm.createSymbolicLink(at: linked, withDestinationURL: outside)
        let peer = UUID(), leaf = child.appendingPathComponent(peer.uuidString + ".sealed")
        let sentinel = Data("synthetic outside bytes".utf8)
        try sentinel.write(to: leaf)
        let candidate = linked.appendingPathComponent(combining)
        XCTAssertEqual(WorkspaceDeviceCacheCleanup.remove(peerID: peer, directory: candidate), .unsafeRetained)
        XCTAssertEqual(try Data(contentsOf: leaf), sentinel)
        XCTAssertNil(WorkspaceRawPath.normalizedAbsolute("/safe/../" + combining))
    }

    func testOwnedDeviceCacheCleanupNeverFollowsLinksOrRecurses() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let directory = root.appendingPathComponent("device-drafts")
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let peerID = UUID(), leaf = directory.appendingPathComponent(peerID.uuidString + ".sealed")
        let unrelated = directory.appendingPathComponent(UUID().uuidString + ".sealed")
        let external = root.appendingPathComponent("other-private")
        let sentinel = Data("fixture sentinel".utf8)
        try sentinel.write(to: external); try sentinel.write(to: unrelated)
        XCTAssertEqual(WorkspaceDeviceCacheCleanup.remove(peerID: peerID, directory: directory), .absent)
        try sentinel.write(to: leaf)
        XCTAssertEqual(WorkspaceDeviceCacheCleanup.remove(peerID: peerID, directory: directory), .removed)
        XCTAssertFalse(fm.fileExists(atPath: leaf.path))
        XCTAssertEqual(try Data(contentsOf: unrelated), sentinel)
        try fm.createSymbolicLink(at: leaf, withDestinationURL: external)
        XCTAssertEqual(WorkspaceDeviceCacheCleanup.remove(peerID: peerID, directory: directory), .unsafeRetained)
        XCTAssertEqual(try leaf.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink, true)
        try fm.removeItem(at: leaf)
        try fm.linkItem(at: external, to: leaf)
        XCTAssertEqual(WorkspaceDeviceCacheCleanup.remove(peerID: peerID, directory: directory), .unsafeRetained)
        XCTAssertEqual(try Data(contentsOf: leaf), sentinel)
        try fm.removeItem(at: leaf)
        try fm.createDirectory(at: leaf, withIntermediateDirectories: false)
        try sentinel.write(to: leaf.appendingPathComponent("nested"))
        XCTAssertEqual(WorkspaceDeviceCacheCleanup.remove(peerID: peerID, directory: directory), .unsafeRetained)
        XCTAssertEqual(try Data(contentsOf: leaf.appendingPathComponent("nested")), sentinel)
        let linkedFolder = root.appendingPathComponent("linked-folder")
        try fm.createSymbolicLink(at: linkedFolder, withDestinationURL: directory)
        XCTAssertEqual(WorkspaceDeviceCacheCleanup.remove(peerID: peerID, directory: linkedFolder), .unsafeRetained)
        XCTAssertEqual(try Data(contentsOf: external), sentinel)
    }

    func testExactNonDispatchProofIsCapabilityAndOperationBound() throws {
        let command = SyncCommand(action: .newArtifact, text: "fixture", title: "Fixture")
        var request = SyncRequest(operation: .perform, command: command)
        request.outboxProofV2 = true
        let proof = SyncResponse(id: request.id, problem: .invalid, notDispatched: command.id)
        let bytes = try SyncCodec.encode(proof)
        XCTAssertThrowsError(try SyncCodec.response(bytes, for: request)) {
            XCTAssertEqual($0 as? SyncVerifiedNonDispatch, .init(commandID: command.id, problem: .invalid))
        }
        XCTAssertThrowsError(try SyncCodec.response(SyncCodec.encode(SyncResponse(id: request.id, problem: .busy)), for: request)) {
            XCTAssertEqual($0 as? SyncProblem, .busy)
        }
        var legacy = request; legacy.outboxProofV2 = nil
        XCTAssertThrowsError(try SyncCodec.response(bytes, for: legacy)) { XCTAssertEqual($0 as? SyncProblem, .invalid) }
        var wrong = proof; wrong.notDispatched = UUID()
        XCTAssertThrowsError(try SyncCodec.response(SyncCodec.encode(wrong), for: request)) { XCTAssertEqual($0 as? SyncProblem, .invalid) }
        var ambiguous = proof; ambiguous.receipt = SyncReceipt(id: command.id)
        XCTAssertThrowsError(try SyncCodec.response(SyncCodec.encode(ambiguous), for: request)) { XCTAssertEqual($0 as? SyncProblem, .invalid) }
        var unconfirmed = proof; unconfirmed.problem = .uncertain
        XCTAssertThrowsError(try SyncCodec.response(SyncCodec.encode(unconfirmed), for: request)) { XCTAssertEqual($0 as? SyncProblem, .invalid) }
        var query = request; query.operation = .receipt; query.receipt = command.id
        XCTAssertThrowsError(try SyncCodec.response(bytes, for: query)) { XCTAssertEqual($0 as? SyncProblem, .invalid) }
    }

    private let chat = SyncRef(area: .chats, id: "chat")
    private let patch = SyncRef(area: .code, id: "main")

    func testSensitiveSheetCoverAppliesToInactiveAndBackgroundNotActive() {
        XCTAssertFalse(CompanionPrivacyCoverPolicy.covers(.active))
        XCTAssertTrue(CompanionPrivacyCoverPolicy.covers(.inactive))
        XCTAssertTrue(CompanionPrivacyCoverPolicy.covers(.background))
    }

    func testNamedCompanionLogoIsPackagedInPhoneAppAssets() {
        let logo = UIImage(named: "Chipmunk", in: Bundle.main, compatibleWith: nil)
        XCTAssertNotNil(logo)
        XCTAssertEqual(logo?.size.width, 512)
        XCTAssertEqual(logo?.size.height, 512)
    }

    func testSendCannotTargetAnUnreviewedDocumentOrRevision() {
        let doc = SyncDocument(entry: .init(ref: chat, title: "Chat"), actions: [.send], revision: "v1")
        let send = doc.command(.send, text: "hello")
        XCTAssertTrue(send.matches(doc, catalog: .init()))
        var changed = doc
        changed.revision = "v2"
        XCTAssertFalse(send.matches(changed, catalog: .init()))
        changed = doc
        changed.entry = .init(ref: patch, title: "Other")
        XCTAssertFalse(send.matches(changed, catalog: .init()))
        changed = doc
        changed.actions = []
        XCTAssertFalse(send.matches(changed, catalog: .init()))
    }

    func testApprovalRequiresCompleteVisibleNonemptyDiffAndUnexpiredGrant() {
        let time = Date(timeIntervalSince1970: 1_000)
        let grant = UUID()
        let ref = SyncRef(area: .code, id: "offer:" + grant.uuidString)
        var doc = SyncDocument(entry: .init(ref: ref, title: "Edit"), actions: [.approve, .decline], revision: "v1")
        let approve = doc.command(.approve)
        let decline = doc.command(.decline)
        XCTAssertFalse(approve.matches(doc, catalog: .init(), at: time))
        doc.blocks = [.init(id: "diff", kind: .diff, text: "@@ -1 +1 @@\n-old\n+new")]
        XCTAssertFalse(approve.matches(doc, catalog: .init(), at: time))
        doc.blocks.append(.init(id: grant.uuidString, kind: .approval, date: time + 30))
        XCTAssertTrue(approve.matches(doc, catalog: .init(), at: time))
        XCTAssertTrue(decline.matches(doc, catalog: .init(), at: time))
        XCTAssertFalse(approve.matches(doc, catalog: .init(), at: time + 30))
        XCTAssertFalse(decline.matches(doc, catalog: .init(), at: time + 30))
        doc.blocks[1] = .init(id: UUID().uuidString, kind: .approval, date: time + 30)
        XCTAssertFalse(approve.matches(doc, catalog: .init(), at: time))
        XCTAssertFalse(decline.matches(doc, catalog: .init(), at: time))
        doc.blocks[1] = .init(id: grant.uuidString, kind: .approval, date: time + 30)
        doc.blocks[0].flags = [.partial]
        XCTAssertFalse(approve.matches(doc, catalog: .init(), at: time))
        XCTAssertTrue(decline.matches(doc, catalog: .init(), at: time))
        doc.blocks[0].flags = []
        // An unrelated read-only activity link may be partial; the exact
        // offered diff is still complete. A second ambiguous diff is not.
        doc.blocks.append(.init(id: "history", kind: .link, title: "Earlier result", flags: [.partial]))
        XCTAssertTrue(approve.matches(doc, catalog: .init(), at: time))
        doc.blocks.append(.init(id: "secondDiff", kind: .diff, text: "-x\n+y"))
        XCTAssertFalse(approve.matches(doc, catalog: .init(), at: time))
        doc.blocks.removeLast(2)
        doc.entry.flags = [.partial]
        XCTAssertFalse(approve.matches(doc, catalog: .init(), at: time))
        doc.entry.flags = []
        doc.blocks[0].text = ""
        XCTAssertFalse(approve.matches(doc, catalog: .init(), at: time))
        doc.blocks.append(.init(id: UUID().uuidString, kind: .approval, date: time + 30))
        XCTAssertFalse(decline.matches(doc, catalog: .init(), at: time))
    }

    func testPatchStatsIgnoreHeadersAndWithholdIncompleteCounts() {
        let patch = """
        diff --git a/file.swift b/file.swift
        --- a/file.swift
        +++ b/file.swift
        @@ -1,2 +1,3 @@
         stable
        ---removed text
        +++added text
        +added second
        \\ No newline at end of file
        @@ -10 +11 @@
        -old
        +new
        """
        let stats = CompanionPatchStats(patch)
        XCTAssertTrue(stats.hasExactCounts)
        XCTAssertEqual(stats.hunks, 2)
        XCTAssertEqual(stats.additions, 3)
        XCTAssertEqual(stats.removals, 2)
        XCTAssertEqual(CompanionPatchStats(patch.replacingOccurrences(of: "\n", with: "\r\n")), stats)
        let incomplete = CompanionPatchStats("@@ -1,2 +1,2 @@\n-old\n+new")
        XCTAssertFalse(incomplete.hasExactCounts)
        XCTAssertFalse(CompanionPatchStats("+++ file\n--- file").hasExactCounts)
        XCTAssertFalse(CompanionPatchStats("@@@ invalid combined hunk").hasExactCounts)
        XCTAssertFalse(CompanionPatchStats("@@ -1 +1 @@\n-old\n+new\n+stray").hasExactCounts)
        XCTAssertFalse(CompanionPatchStats("@@ -1 +1 @@\n-old\n+new\n+++ stray").hasExactCounts)
        XCTAssertFalse(CompanionPatchStats("@@ -1 +1 @@\n-old\n+new\n--- a/other\n+++ b/other").hasExactCounts)
        let multiple = CompanionPatchStats("--- a/one\n+++ b/one\n@@ -1 +1 @@\n-a\n+b\n--- a/two\n+++ b/two\n@@ -1 +1 @@\n-c\n+d")
        XCTAssertTrue(multiple.hasExactCounts)
        XCTAssertEqual(multiple.additions, 2)
        XCTAssertEqual(multiple.removals, 2)
    }

    func testPatchNavigatorUsesExactFileAndHunkLineNumbersAndRejectsOverflow() throws {
        let patch = """
        diff --git a/One.swift b/One.swift
        --- a/One.swift
        +++ b/One.swift
        @@ -10,2 +20,3 @@ section
         same
        -old
        +new
        +third
        \\ No newline at end of file
        diff --git a/Two.swift b/Two.swift
        --- a/Two.swift
        +++ /dev/null
        @@ -5 +0,0 @@
        -removed
        """
        let index = try XCTUnwrap(CompanionPatchIndex.parse(patch))
        XCTAssertEqual(index.hunks.count, 2)
        XCTAssertEqual(index.additions, 2); XCTAssertEqual(index.removals, 2)
        let first = index.hunks[0]
        XCTAssertEqual(first.fileLabel, "b/One.swift")
        XCTAssertEqual(first.header, "@@ -10,2 +20,3 @@ section")
        XCTAssertEqual(first.rows.map(\.oldLine), [10, 11, nil, nil, nil])
        XCTAssertEqual(first.rows.map(\.newLine), [20, nil, 21, 22, nil])
        XCTAssertEqual(first.rows.map(\.text), [" same", "-old", "+new", "+third", "\\ No newline at end of file"])
        XCTAssertEqual(index.hunks[1].fileLabel, "a/Two.swift")
        XCTAssertEqual(index.hunks[1].rows.first?.oldLine, 5)
        XCTAssertEqual(CompanionPatchIndex.parse(patch.replacingOccurrences(of: "\n", with: "\r\n")), index)
        XCTAssertNil(CompanionPatchIndex.parse("@@ -9223372036854775807,2 +1 @@\n-a\n-b\n+c"))
        XCTAssertNil(CompanionPatchIndex.parse("@@ -1 +1 @@\n-old\n+new\n+extra"))
        XCTAssertNil(CompanionPatchIndex.parse("@@ -1,2 +1 @@\n-old\n+new"))
    }

    func testPatchNavigatorSnapshotNeverSurvivesExpiredOrDifferentReview() throws {
        let now = Date(timeIntervalSince1970: 1000), grant = UUID()
        let ref = SyncRef(area: .code, id: "offer:" + grant.uuidString)
        let text = "@@ -1 +1 @@\n-old\n+new"
        var doc = SyncDocument(entry: .init(ref: ref, title: "Offered patch"),
            blocks: [.init(id: grant.uuidString, kind: .approval, date: now + 30),
                     .init(id: "diff", kind: .diff, text: text)], actions: [.approve], revision: "exact-v1")
        let snapshot = try XCTUnwrap(CompanionPatchNavigatorSnapshot.capture(document: doc, blockID: "diff", exactText: text, online: true, at: now))
        XCTAssertTrue(snapshot.available(document: doc, connected: true, online: true, at: now))
        XCTAssertFalse(snapshot.available(document: doc, connected: true, online: true, at: now + 30))
        XCTAssertFalse(snapshot.available(document: doc, connected: true, online: false, at: now))
        doc.revision = "exact-v2"
        XCTAssertFalse(snapshot.available(document: doc, connected: true, online: true, at: now))
        doc.revision = "exact-v1"; doc.blocks[1].flags = [.partial]
        XCTAssertNil(CompanionPatchNavigatorSnapshot.capture(document: doc, blockID: "diff", exactText: text, online: true, at: now))
        doc.blocks[1].flags = []; doc.blocks[1].text = "@@ -1 +1 @@\n-old\n+different"
        XCTAssertFalse(snapshot.available(document: doc, connected: true, online: true, at: now))
    }

    func testHistoricalLineComparisonUsesExactUTF8AndBoundedChangeRanges() throws {
        let simple = try XCTUnwrap(CompanionTextDelta.compare(current: "a\nb\nc\n", selected: "a\nx\nc\n"))
        XCTAssertEqual(simple.additions, 1); XCTAssertEqual(simple.removals, 1)
        XCTAssertEqual(simple.rows.map(\.kind), [.unchanged, .removed, .added, .unchanged])
        XCTAssertEqual(simple.rows.map(\.oldLine), [1, 2, nil, 3])
        XCTAssertEqual(simple.rows.map(\.newLine), [1, nil, 2, 3])
        let exact = try XCTUnwrap(CompanionTextDelta.compare(current: "a\r\ncaf\u{e9}\nlast", selected: "a\ncafe\u{301}\nlast\n"))
        XCTAssertFalse(exact.exactMatch); XCTAssertEqual(exact.additions, 3); XCTAssertEqual(exact.removals, 3)
        XCTAssertEqual(exact.rows.filter { $0.kind == .removed }.map(\.line.ending), [.crlf, .lf, .none])
        XCTAssertTrue(try XCTUnwrap(CompanionTextDelta.compare(current: "\n", selected: "\n")).exactMatch)
        let old = (0..<1_100).map { "old \($0)" }.joined(separator: "\n")
        let new = (0..<1_100).map { "new \($0)" }.joined(separator: "\n")
        XCTAssertNil(CompanionTextDelta.compare(current: old, selected: new))
        let prefix = (0..<20).map { "line \($0)\n" }
        var changed = prefix; changed[10] = "changed\n"
        let focused = try XCTUnwrap(CompanionTextDelta.compare(current: prefix.joined(), selected: changed.joined()))
        XCTAssertLessThan(focused.visibleRows(showUnchanged: false).count, focused.rows.count)
        XCTAssertEqual(focused.visibleRows(showUnchanged: true), focused.rows)
        XCTAssertEqual(focused.visibleRows(showUnchanged: false).filter { $0.kind != .unchanged }.count, 2)
    }

    func testHistoricalVersionComparisonIsReadOnlyExactAndWithholdsIncompleteBodies() throws {
        let ref = SyncRef(area: .artifacts, id: "artifact")
        var doc = SyncDocument(entry: .init(ref: ref, title: "Artifact"),
            blocks: [.init(id: "body", kind: .body, text: "current caf\u{e9}"),
                     .init(id: "old", kind: .version, title: "Saved", text: "old cafe\u{301}")],
            actions: [], revision: "v1")
        let capture = try XCTUnwrap(CompanionVersionComparisonSnapshot.capture(document: doc, blockID: "old"))
        XCTAssertEqual(capture.availability(document: doc, connected: true, online: true, cachedAt: nil), .live)
        XCTAssertEqual(capture.availability(document: doc, connected: true, online: false, cachedAt: Date()), .cached)
        XCTAssertEqual(capture.availability(document: doc, connected: false, online: false, cachedAt: nil), .unavailable)
        XCTAssertTrue(capture.current.utf8.elementsEqual("current caf\u{e9}".utf8))
        XCTAssertTrue(capture.historical.utf8.elementsEqual("old cafe\u{301}".utf8))
        XCTAssertFalse(doc.command(.restoreVersion, option: "old").matches(doc, catalog: .init()))
        doc.blocks[0].text = "current cafe\u{301}" // String == equivalent, bytes changed
        XCTAssertEqual(capture.availability(document: doc, connected: true, online: true, cachedAt: nil), .changed)
        doc.blocks[0].flags = [.partial]
        XCTAssertFalse(CompanionVersionComparisonSnapshot.canCompare(document: doc, blockID: "old"))
        doc.blocks[0].flags = []; doc.blocks.append(.init(id: "another-body", kind: .body, text: "duplicate"))
        XCTAssertNil(CompanionVersionComparisonSnapshot.capture(document: doc, blockID: "old"))
        doc.blocks.removeLast(); doc.blocks.removeLast()
        XCTAssertEqual(capture.availability(document: doc, connected: true, online: true, cachedAt: nil), .unavailable)
    }

    func testEditingRequiresTheEntireCurrentBody() {
        let ref = SyncRef(area: .artifacts, id: "note")
        var doc = SyncDocument(entry: .init(ref: ref, title: "Note"), actions: [.edit], revision: "v1")
        let edit = doc.command(.edit, text: "Replacement")
        XCTAssertFalse(edit.matches(doc, catalog: .init()))
        doc.blocks = [.init(id: "body", kind: .body, text: "Original")]
        XCTAssertTrue(edit.matches(doc, catalog: .init()))
        doc.blocks[0].flags = [.partial]
        XCTAssertFalse(edit.matches(doc, catalog: .init()))
        doc.blocks[0].flags = []
        doc.entry.flags = [.partial]
        XCTAssertFalse(edit.matches(doc, catalog: .init()))
    }

    func testRestoreRequiresExactCompleteVersion() {
        let ref = SyncRef(area: .artifacts, id: "note")
        var doc = SyncDocument(entry: .init(ref: ref, title: "Note"), actions: [.restoreVersion], revision: "v1")
        let restore = doc.command(.restoreVersion, option: "historical")
        doc.blocks = [.init(id: "other", kind: .version, text: "Another version")]
        XCTAssertFalse(restore.matches(doc, catalog: .init()))
        doc.blocks.append(.init(id: "historical", kind: .version, text: "Original", flags: [.partial]))
        XCTAssertFalse(restore.matches(doc, catalog: .init()))
        doc.blocks[1].flags = []
        XCTAssertTrue(restore.matches(doc, catalog: .init()))
        doc.entry.flags = [.partial]
        XCTAssertFalse(restore.matches(doc, catalog: .init()))
    }

    func testCreationUsesCatalogPermissionRatherThanCurrentDocument() {
        let allowed = SyncCatalog(actions: [.newChat])
        let create = SyncCommand(action: .newChat)
        XCTAssertTrue(create.matches(nil, catalog: allowed))
        XCTAssertFalse(create.matches(nil, catalog: .init()))
        var invalid = create
        invalid.target = chat
        XCTAssertFalse(invalid.matches(nil, catalog: allowed))
    }

    func testDraftKeyKeepsOpaqueIDAndRejectsUnknownArea() {
        let ref = SyncRef(area: .chats, id: "chat:opaque")
        XCTAssertEqual(SyncRef(draftKey: ref.key), ref)
        XCTAssertNil(SyncRef(draftKey: "unknown:chat"))
        XCTAssertNil(SyncRef(draftKey: "chats:"))
        XCTAssertNil(SyncRef(draftKey: "chats"))
    }

    func testInboxLiveSharesAreNeverFakeUnreadRunningOrLocalDrafts() {
        let report = SyncEntry(ref: .init(area: .code, id: "report:r"), title: "Review progress", flags: [.running])
        let diagnostics = SyncEntry(ref: .init(area: .code, id: "diagnostics:d"), title: "Diagnostics", flags: [.unread])
        let guided = SyncEntry(ref: .init(area: .code, id: "guided:g"), title: "Guided")
        let source = SyncEntry(ref: .init(area: .code, id: "source:s"), title: "Source excerpt", flags: [.waiting])
        let offer = SyncEntry(ref: .init(area: .code, id: "offer:e"), title: "Exact edit offer", flags: [.waiting])
        let check = SyncEntry(ref: .init(area: .code, id: "activity:c"), title: "Running check", flags: [.running])
        let result = SyncEntry(ref: .init(area: .inbox, id: "result"), title: "Unread task result", flags: [.unread])
        let chat = SyncRef(area: .chats, id: "draft-chat")
        let catalog = SyncCatalog(entries: [report, diagnostics, guided, source, offer, check, result, source])
        let index = CompanionInboxIndex(catalog: catalog, drafts: [chat, source.ref, report.ref])
        XCTAssertEqual(Set(index.visible(.shared).map { $0.entry.ref }), Set([report, diagnostics, guided, source].map(\.ref)))
        XCTAssertTrue(index.visible(.shared).allSatisfy { $0.primaryGroup == .shared && !$0.draft && !$0.requiresAttention })
        XCTAssertEqual(index.visible(.running).map { $0.entry.ref }, [check.ref])
        XCTAssertEqual(index.visible(.attention).map { $0.entry.ref }, [offer.ref])
        XCTAssertEqual(index.visible(.unread).map { $0.entry.ref }, [result.ref])
        XCTAssertEqual(index.visible(.drafts).map { $0.entry.ref }, [chat])
        XCTAssertEqual(index.badgeCount, 2)
        let offline = CompanionInboxIndex(catalog: .init(entries: WorkspaceClient.offlineEntries(catalog.entries)), drafts: [chat, source.ref])
        XCTAssertTrue(offline.visible(.shared).isEmpty)
        XCTAssertEqual(offline.visible(.drafts).map { $0.entry.ref }, [chat])
        for ref in [report.ref, diagnostics.ref, guided.ref, source.ref, offer.ref, check.ref, .init(area: .code, id: "main"),
                    .init(area: .reviews, id: "main"), .init(area: .plugins, id: "github")] {
            XCTAssertFalse(ref.acceptsLocalDraft)
        }
        for area in [SyncArea.chats, .artifacts, .scratchpad, .miniChips, .chip] {
            XCTAssertTrue(SyncRef(area: area, id: "fixture").acceptsLocalDraft)
        }
    }

    func testSelectedGitStatusIsLiveReadOnlyRedactedAndNeverAnOfflineDraft() throws {
        let observed = Date(), reviewed = observed + 1, expiry = reviewed + 900
        let row = SyncGitStatus.Row(id: 0, path: "Sources/Fixture.swift", layer: .unstaged, kind: .modified)
        let status = SyncGitStatus(grantID: UUID(), observedAt: observed, reviewedAt: reviewed, expires: expiry,
                                   branch: "fixture/branch", partial: true, rows: [row])
        XCTAssertTrue(status.valid)
        XCTAssertNotEqual(SyncGitStatus.Row(id: 0, path: "café.swift", layer: .staged, kind: .modified),
                          SyncGitStatus.Row(id: 0, path: "cafe\u{301}.swift", layer: .staged, kind: .modified))
        XCTAssertFalse(SyncGitStatus.sameBranch("café", "cafe\u{301}"))
        XCTAssertTrue(status.available(at: reviewed))
        XCTAssertFalse(status.available(at: expiry))
        XCTAssertTrue(status.ref.isLiveCodingDetail && status.ref.isCodingMonitorAllowed)
        XCTAssertTrue(status.ref.isReadOnlyCodingShare)
        XCTAssertFalse(status.ref.acceptsLocalDraft)
        let doc = SyncDocument(entry: status.entry, blocks: status.blocks, revision: "fixture", gitStatus: status)
        XCTAssertTrue(WorkspaceClient.monitorDocumentValid(doc))
        var forged = doc
        forged.actions = [.edit]
        XCTAssertFalse(WorkspaceClient.monitorDocumentValid(forged))
        XCTAssertTrue(WorkspaceClient.offlineEntries([status.entry]).isEmpty)
        var unsafe = SyncGitStatus(grantID: UUID(), observedAt: observed, reviewedAt: reviewed, expires: expiry,
                                   branch: nil, partial: false, rows: [.init(id: 0, path: "../outside", layer: .staged, kind: .added)])
        XCTAssertFalse(unsafe.valid)
        unsafe = SyncGitStatus(grantID: UUID(), observedAt: observed, reviewedAt: reviewed, expires: expiry,
                               branch: nil, partial: false, rows: [.init(id: 0, path: "Fixture.swift", layer: .conflict, kind: .modified)])
        XCTAssertFalse(unsafe.valid)
        unsafe = SyncGitStatus(grantID: UUID(), observedAt: observed, reviewedAt: reviewed, expires: expiry,
                               branch: "/absolute/branch", partial: false, rows: [row])
        XCTAssertFalse(unsafe.valid)
        let inbox = CompanionInboxIndex(catalog: SyncCatalog(entries: [status.entry]), drafts: [])
        XCTAssertEqual(inbox.badgeCount, 0)
        XCTAssertEqual(inbox.visible(.shared).map(\.entry.ref), [status.ref])
        let index = CompanionCodingIndex(entries: [status.entry])
        XCTAssertEqual(index.visible(.shared).map(\.ref), [status.ref])
        XCTAssertEqual(index.activityCount, 0)
        let wire = String(decoding: try SyncCodec.encode(status), as: UTF8.self)
        for excluded in ["snapshotID", "objectFormat", "before", "after", "oid", "workingVersion"] {
            XCTAssertFalse(wire.contains(excluded))
        }
    }

    func testInboxFiltersPrioritizeAndDeduplicateExactReferences() {
        let review = SyncEntry(ref: .init(area: .code, id: "offer:exact"), title: "Review shared edit", flags: [.waiting])
        let failure = SyncEntry(ref: .init(area: .inbox, id: "failure"), title: "Failed task", flags: [.failed, .unread])
        let result = SyncEntry(ref: .init(area: .inbox, id: "result"), title: "Daily results", flags: [.unread])
        let work = SyncEntry(ref: .init(area: .miniChips, id: "work"), title: "Team", flags: [.running])
        let history = SyncEntry(ref: .init(area: .inbox, id: "history"), title: "Old error", flags: [.failed])
        let draftOnly = SyncRef(area: .artifacts, id: "result")
        let index = CompanionInboxIndex(catalog: .init(entries: [work, history, result, review, failure, review]),
                                        drafts: [draftOnly, work.ref])
        XCTAssertEqual(index.rows.count, 6)
        XCTAssertEqual(Set(index.visible(.attention).map(\.entry.ref)), Set([review.ref, failure.ref]))
        XCTAssertEqual(index.badgeCount, 3)
        XCTAssertEqual(Set(index.visible(.unread).map(\.entry.ref)), Set([result.ref, failure.ref]))
        XCTAssertEqual(index.visible(.running).map(\.entry.ref), [work.ref])
        XCTAssertEqual(Set(index.visible(.drafts).map(\.entry.ref)), Set([work.ref, draftOnly]))
        XCTAssertEqual(index.visible(.history).count, 3)
        XCTAssertEqual(index.visible(.all, query: "ARTIFACTS").map(\.entry.ref), [draftOnly])
        XCTAssertEqual(index.visible(.attention, query: "shared").map(\.entry.ref), [review.ref])
        XCTAssertFalse(index.visible(.all).first?.entry.flags.contains(.running) ?? true)
    }

    func testOfflineMetadataIsBoundedAndOmitsTransientOfferIdentity() {
        let now = Date()
        let offer = SyncEntry(ref: .init(area: .code, id: "offer:private"), title: "Review", flags: [.waiting])
        let result = SyncEntry(ref: .init(area: .inbox, id: "result"), title: "Result", flags: [.unread])
        let artifact = SyncEntry(ref: .init(area: .artifacts, id: "doc"), title: "Artifact")
        var entries = (0..<90).map { i in
            SyncEntry(ref: .init(area: .chats, id: "chat-\(i)"), title: "Chat", date: now.addingTimeInterval(Double(i)))
        }
        entries += [offer, result, artifact]
        let selected = WorkspaceClient.offlineEntries(entries)
        XCTAssertEqual(selected.count, 40)
        XCTAssertTrue(selected.contains(result))
        XCTAssertTrue(selected.contains(artifact))
        XCTAssertFalse(selected.contains(offer))
        XCTAssertTrue(selected.contains { $0.ref.id == "chat-89" })
        XCTAssertEqual(Set(selected.map(\.id)).count, selected.count)
    }

    func testReadbackCacheContainsOnlyBoundedCompletedReadOnlyCopies() throws {
        var cache = SyncReadbackCache()
        let start = Date(timeIntervalSinceReferenceDate: 100)
        func doc(_ id: String, area: SyncArea = .chats) -> SyncDocument {
            .init(entry: .init(ref: .init(area: area, id: id), title: id),
                  blocks: [.init(id: "body", kind: .assistant, text: "sample")],
                  actions: [.send, .selectMode], modes: [.init(id: "mode", title: "Mode")], revision: "v1", older: "cursor")
        }
        for i in 0..<4 { cache.remember(doc("chat-\(i)"), at: start + Double(i)) }
        let first = doc("chat-0")
        let cached = try XCTUnwrap(cache.open(first.ref, at: start + 10))
        XCTAssertEqual(cached.viewedAt, start)
        XCTAssertEqual(cached.document.blocks, first.blocks)
        XCTAssertTrue(cached.document.actions.isEmpty)
        XCTAssertTrue(cached.document.modes.isEmpty)
        XCTAssertNil(cached.document.older)
        XCTAssertFalse(first.command(.send, text: "test").matches(cached.document, catalog: .init()))
        cache.remember(doc("chat-4"), at: start + 11)
        XCTAssertEqual(cache.copies.count, SyncReadbackCache.maximumCount)
        XCTAssertNil(cache.copies[doc("chat-1").ref])
        XCTAssertNotNil(cache.copies[first.ref])
        let patch = doc("offer:private", area: .code)
        cache.remember(patch, at: start + 12)
        XCTAssertNil(cache.copies[patch.ref])
        var partial = first
        partial.blocks[0].flags = [.partial]
        cache.remember(partial, at: start + 13)
        XCTAssertNil(cache.copies[first.ref])
        var oversized = doc("oversized", area: .artifacts)
        oversized.blocks[0].text = String(repeating: "x", count: SyncReadbackCache.maximumBytes + 1)
        cache.remember(oversized, at: start + 14)
        XCTAssertNil(cache.copies[oversized.ref])
        cache.retain(Set([doc("chat-4").ref]))
        XCTAssertEqual(cache.copies.count, 1)
        cache.clear()
        XCTAssertTrue(cache.copies.isEmpty)
    }

    func testDeviceSearchUsesOnlyExactPreviouslyOpenedContentAndAnchors() throws {
        var cache = SyncReadbackCache()
        let time = Date(timeIntervalSinceReferenceDate: 100)
        let ref = SyncRef(area: .chats, id: "chat:opaque")
        let block = "message:opaque/日本"
        let text = String(repeating: "prefix ", count: 100) + "Café marker" + String(repeating: " suffix", count: 100)
        let opened = SyncDocument(entry: .init(ref: ref, title: "Conversation"),
                                  blocks: [.init(id: block, kind: .assistant, text: text)],
                                  actions: [.send], revision: "v1")
        cache.remember(opened, at: time)
        let patch = SyncDocument(entry: .init(ref: .init(area: .code, id: "offer:secret"), title: "Review"),
                                 blocks: [.init(id: "diff", kind: .diff, text: "PRIVATE NEEDLE")],
                                 actions: [.approve], revision: "v2")
        cache.remember(patch, at: time)
        let result = try XCTUnwrap(cache.search("cafe marker").first)
        XCTAssertEqual(result.entry.ref, ref)
        XCTAssertEqual(result.blockID, block)
        XCTAssertEqual(result.revision, "v1")
        XCTAssertTrue(result.excerpt.contains("Café marker"))
        XCTAssertTrue(result.excerpt.hasPrefix("…") && result.excerpt.hasSuffix("…"))
        XCTAssertLessThan(result.excerpt.count, text.count)
        XCTAssertTrue(cache.search("PRIVATE NEEDLE").isEmpty)
        XCTAssertTrue(cache.search(String(repeating: "x", count: 257)).isEmpty)
        let route = CompanionPage.match(result.entry.ref, block, result.revision)
        XCTAssertEqual(route.target, ref)
        XCTAssertNotEqual(route, .match(ref, block, "new-revision"))
        cache.clear()
        XCTAssertTrue(cache.search("Café").isEmpty)
    }

    func testWorkspaceSearchDeduplicatesRefsAndDoesNotInventRemoteAnchor() {
        let ref = SyncRef(area: .chats, id: "same")
        let localEntry = SyncEntry(ref: ref, title: "Needle chat")
        let remoteEntry = SyncEntry(ref: .init(area: .chats, id: "remote"), title: "Different title", subtitle: "Needle in chat message")
        let artifact = SyncEntry(ref: .init(area: .artifacts, id: "same"), title: "Needle artifact")
        let unrelated = SyncEntry(ref: .init(area: .projects, id: "other"), title: "Elsewhere")
        let opened = SyncReadbackMatch(entry: localEntry, blockID: "block:exact", revision: "reviewed", excerpt: "Needle from cache")
        let index = CompanionSearchIndex(query: "needle", catalog: .init(entries: [localEntry, artifact, unrelated]),
                                         opened: [opened], remote: [localEntry, remoteEntry])
        XCTAssertEqual(index.hits.map(\.entry.ref), [ref, remoteEntry.ref, artifact.ref])
        XCTAssertEqual(index.hits.map(\.source), [.openedCopy, .mac, .catalog])
        XCTAssertEqual(index.hits.first?.blockID, "block:exact")
        XCTAssertEqual(index.hits.first?.revision, "reviewed")
        XCTAssertNil(index.hits[1].blockID)
        XCTAssertNil(index.hits[1].revision)
        XCTAssertEqual(CompanionSearchIndex(query: "", catalog: .init(entries: [localEntry]),
                                            opened: [opened], remote: [remoteEntry]).hits.count, 0)
    }

    func testConnectionDiagnosticCategorizesOnlyConnectionFailures() {
        XCTAssertEqual(LinkDiagnosticIssue(error: DeviceLinkError.offline), .unreachable)
        XCTAssertEqual(LinkDiagnosticIssue(error: DeviceLinkError.denied), .accessDenied)
        XCTAssertEqual(LinkDiagnosticIssue(error: DeviceLinkError.expired), .expired)
        XCTAssertEqual(LinkDiagnosticIssue(error: DeviceLinkError.invalid), .verificationFailed)
        XCTAssertEqual(LinkDiagnosticIssue(error: DeviceLinkError.storage), .localStorage)
        XCTAssertEqual(LinkDiagnosticIssue(error: SyncProblem.incompatible), .incompatible)
        XCTAssertNil(LinkDiagnosticIssue(error: SyncProblem.denied))
        XCTAssertNil(LinkDiagnosticIssue(error: SyncProblem.stale))
        XCTAssertNil(LinkDiagnosticIssue(error: CancellationError()))
    }

    func testDiagnosticSummaryUsesOnlyAllowListedSupportFields() {
        let time = Date(timeIntervalSince1970: 1000)
        let snapshot = CompanionLinkDiagnosticSnapshot(version: "1.0.0", build: "2", platform: "iOS", osVersion: "18.0.1",
                                                       protocolVersion: 1, pairing: .remembered, reachability: .notCurrent,
                                                       access: .read, model: .unknown, lastAttempt: time, lastResponse: nil,
                                                       problem: .unreachable, pending: true)
        XCTAssertEqual(snapshot.report, [
            "Chipmunk 1.0.0 (2)", "Platform: iOS 18.0.1", "Link protocol: 1",
            "Pairing: Saved", "Connection: Not currently reachable or verified", "Access: Read only",
            "Mac model readiness: Unknown", "Last check: " + time.ISO8601Format(),
            "Last authenticated response: None", "Diagnostic category: Mac not reachable",
            "Unconfirmed action: Yes"
        ].joined(separator: "\n"))
        XCTAssertFalse(snapshot.report.contains("127.0.0.1"))
        XCTAssertFalse(snapshot.report.localizedCaseInsensitiveContains("fingerprint"))
        XCTAssertFalse(snapshot.report.localizedCaseInsensitiveContains("invitation"))
    }

    func testInvitationQRCodecRejectsRoutesAndExpiryWithoutAutomaticallyPairing() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let code = "0011-2233-4455-6677-8899-AABB-CCDD-EEFF"
        let payload = try DeviceLinkInvitationPayload(address: "100.64.2.8", port: 52783,
            code: code, expires: now + 240, now: now)
        let decoded = try DeviceLinkInvitationPayload.decode(payload.encoded, now: now)
        XCTAssertEqual(decoded, payload)
        XCTAssertEqual(decoded.code, code)
        XCTAssertTrue(decoded.current(at: now + 1))
        XCTAssertFalse(decoded.current(at: now + 240))
        XCTAssertTrue(decoded.matches(code: code, expiry: now + 240.9))
        XCTAssertFalse(decoded.matches(code: String(repeating: "A", count: 32), expiry: now + 240))
        XCTAssertFalse(decoded.matches(code: code, expiry: now + 241))
        XCTAssertThrowsError(try DeviceLinkInvitationPayload.decode(payload.encoded, now: now + 240))
        let invalid = [
            payload.encoded.replacingOccurrences(of: "100.64.2.8", with: "8.8.8.8"),
            payload.encoded.replacingOccurrences(of: "100.64.2.8", with: "example.com"),
            payload.encoded.replacingOccurrences(of: "100.64.2.8", with: "100.63.2.8"),
            payload.encoded.replacingOccurrences(of: "/52783/", with: "/0/"),
            payload.encoded.replacingOccurrences(of: "/52783/", with: "/052783/"),
            payload.encoded.replacingOccurrences(of: "/52783/", with: "/65536/"),
            payload.encoded.replacingOccurrences(of: "/1/", with: "/2/"),
            payload.encoded + "/unexpected", payload.encoded + "?open=1",
            payload.encoded.replacingOccurrences(of: "00112233445566778899AABBCCDDEEFF", with: "G0112233445566778899AABBCCDDEEFF"),
            payload.encoded.replacingOccurrences(of: "00112233445566778899AABBCCDDEEFF", with: "00112233445566778899aabbccddeeff"),
            "https://example.com/" + payload.encoded, String(repeating: "A", count: 10_000)
        ]
        for value in invalid { XCTAssertThrowsError(try DeviceLinkInvitationPayload.decode(value, now: now)) }
        XCTAssertThrowsError(try DeviceLinkInvitationPayload(address: "10.0.0.2", port: 1, code: code,
            expires: now + 361, now: now))
        XCTAssertThrowsError(try DeviceLinkInvitationPayload(address: "10.0.0.2", port: 1, code: code,
            expires: now, now: now))
        XCTAssertThrowsError(try DeviceLinkInvitationPayload(address: "10.0.0.2", port: 1, code: code,
            expires: Date(timeIntervalSince1970: .infinity), now: now))

        var invitation = CompanionInvitation()
        invitation.name = "Fixture phone"; invitation.remember = true
        try invitation.useImported(decoded, now: now)
        XCTAssertEqual(invitation.name, "Fixture phone"); XCTAssertTrue(invitation.remember)
        XCTAssertEqual(invitation.host, "100.64.2.8"); XCTAssertEqual(invitation.port, "52783")
        XCTAssertEqual(invitation.code, code); XCTAssertEqual(invitation.importedExpiry, now + 240)
        XCTAssertNil(invitation.problem(at: now))
        XCTAssertNotNil(invitation.problem(at: now + 240))
        // Editing the form is still allowed and does not carry the previous
        // import deadline into a separately typed manual invitation.
        invitation.code = String(repeating: "F", count: 32)
        XCTAssertNil(invitation.importedExpiry)
        XCTAssertNil(invitation.problem(at: now + 240))
        invitation.clearCode()
        XCTAssertTrue(invitation.code.isEmpty); XCTAssertNil(invitation.importedExpiry)
        XCTAssertThrowsError(try invitation.useImported(decoded, now: now + 240))
        XCTAssertTrue(invitation.code.isEmpty)
    }

    func testInvitationQRImageRendersSyntheticPayloadAndCodecRoundTripsWithoutACamera() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let payload = try DeviceLinkInvitationPayload(address: "10.1.2.3", port: 12345,
            code: String(repeating: "C", count: 32), expires: now + 200, now: now)
        let image = try XCTUnwrap(DeviceLinkInvitationQR.image(payload, now: now))
        XCTAssertGreaterThan(image.width, 200)
        XCTAssertEqual(image.width, image.height)
        XCTAssertEqual(image.width % 8, 0)
        // The simulator has no reliable Vision barcode/XPC runtime. The
        // Mac integration independently decodes the rendered image with
        // Vision before pairing. Keep this simulator fixture deterministic.
        let decoded = try DeviceLinkInvitationPayload.decode(payload.encoded, now: now)
        XCTAssertEqual(decoded, payload)
        XCTAssertTrue(decoded.encoded.utf8.elementsEqual(payload.encoded.utf8))
        XCTAssertNil(DeviceLinkInvitationQR.image(payload, now: now + 200))
    }

    func testSharedSourceExcerptPreservesPhysicalLineBytesAndFailsClosedOnMalformedRows() throws {
        let now = Date(timeIntervalSince1970: 1000)
        let first = try XCTUnwrap(SyncCodingSourceExcerpt.Line(number: 12, bytes: Data("let café = 2\r\n".utf8)))
        let second = try XCTUnwrap(SyncCodingSourceExcerpt.Line(number: 13, bytes: Data("let cafe\u{301} = 3\r".utf8)))
        let blank = try XCTUnwrap(SyncCodingSourceExcerpt.Line(number: 14, bytes: Data("\r\n".utf8)))
        let last = try XCTUnwrap(SyncCodingSourceExcerpt.Line(number: 15, bytes: Data("last".utf8)))
        let expected = "let café = 2\r\nlet cafe\u{301} = 3\r\r\nlast"
        let excerpt = SyncCodingSourceExcerpt(grantID: UUID(), path: "src/Main.swift", reviewedAt: now,
            expires: now + 60, lines: [first, second, blank, last])
        XCTAssertTrue(excerpt.valid && excerpt.available(at: now))
        XCTAssertFalse(excerpt.available(at: now + 60))
        XCTAssertTrue(excerpt.exactText.utf8.elementsEqual(expected.utf8))
        XCTAssertEqual(excerpt.lines.map(\.ending), [.crlf, .cr, .crlf, .none])
        XCTAssertEqual(excerpt.firstLine, 12); XCTAssertEqual(excerpt.lastLine, 15)
        XCTAssertTrue(excerpt.ref.isLiveCodingDetail && excerpt.ref.isCodingMonitorAllowed)
        XCTAssertNil(SyncCodingSourceExcerpt.Line(number: 1, bytes: Data([0xC3])))
        XCTAssertNil(SyncCodingSourceExcerpt.Line(number: 1, bytes: Data()))
        XCTAssertNil(SyncCodingSourceExcerpt.Line(number: 1, bytes: Data("hidden\u{1B}\n".utf8)))
        XCTAssertNil(SyncCodingSourceExcerpt.Line(number: 1, bytes: Data("unusual\u{2028}\n".utf8)))
        let invalidPath = SyncCodingSourceExcerpt(grantID: UUID(), path: "../secret.swift", reviewedAt: now,
            expires: now + 60, lines: [first])
        XCTAssertFalse(invalidPath.valid)
        let gap = SyncCodingSourceExcerpt(grantID: UUID(), path: "Main.swift", reviewedAt: now, expires: now + 60,
            lines: [first, last])
        XCTAssertFalse(gap.valid)
        let separateLF = try XCTUnwrap(SyncCodingSourceExcerpt.Line(number: 14, bytes: Data("\n".utf8)))
        let ambiguous = SyncCodingSourceExcerpt(grantID: UUID(), path: "Main.swift", reviewedAt: now, expires: now + 60,
            lines: [second, separateLF])
        // CR immediately followed by LF is a single physical CRLF terminator,
        // not two separate line records.
        XCTAssertFalse(ambiguous.valid)
        let artificial = SyncCodingSourceExcerpt.Line(number: 16, text: "after", ending: .lf)
        let incomplete = SyncCodingSourceExcerpt(grantID: UUID(), path: "Main.swift", reviewedAt: now,
            expires: now + 60, lines: [last, artificial])
        XCTAssertFalse(incomplete.valid)
        var doc = SyncDocument(entry: excerpt.entry, blocks: excerpt.blocks, revision: "source")
        doc.sourceExcerpt = excerpt
        XCTAssertTrue(WorkspaceClient.monitorDocumentValid(doc))
        XCTAssertTrue(doc.actions.isEmpty)
        XCTAssertFalse(doc.command(.edit, text: "new").matches(doc, catalog: .init()))
        let encoded = try SyncCodec.encode(doc)
        let decoded = try JSONDecoder().decode(SyncDocument.self, from: encoded)
        XCTAssertTrue(try XCTUnwrap(decoded.sourceExcerpt).exactText.utf8.elementsEqual(expected.utf8))
        doc.actions = [.openOnMac]
        XCTAssertFalse(WorkspaceClient.monitorDocumentValid(doc))
        let index = CompanionCodingIndex(entries: [excerpt.entry])
        XCTAssertEqual(index.sharedSources, [excerpt.entry])
    }

    func testCodingMonitorPersistenceFailsClosedForOlderHostAndWireRemainsOlderClientCompatible() throws {
        enum OldAccess: String, Codable { case read, control }
        struct OldPeer: Codable {
            let id: UUID
            let name: String
            let access: OldAccess
            let expires: Date
            let lastSeen: Date
            let generation: UUID
        }
        let now = Date(timeIntervalSince1970: 1_000)
        let internalPeer = DeviceLinkPeer(id: UUID(), name: "Synthetic monitor", access: .codingMonitor,
            expires: now + 900, lastSeen: now)
        XCTAssertTrue(internalPeer.hostGrantValid && internalPeer.isCodingMonitor)
        XCTAssertFalse(internalPeer.clientGrantValid)
        // Old Mac binaries decode their own Keychain roster with this old
        // access enum. A monitor grant must never silently widen to .read.
        let persisted = try JSONEncoder().encode(internalPeer)
        XCTAssertThrowsError(try JSONDecoder().decode(OldPeer.self, from: persisted))
        let projected = try XCTUnwrap(internalPeer.clientProjection())
        XCTAssertTrue(projected.clientGrantValid && projected.isCodingMonitor)
        XCTAssertFalse(projected.hostGrantValid)
        XCTAssertEqual(projected.access, .read); XCTAssertEqual(projected.scope, .codingMonitor)
        XCTAssertEqual(projected.generation, internalPeer.generation)
        let wire = try JSONEncoder().encode(projected)
        let legacy = try JSONDecoder().decode(OldPeer.self, from: wire)
        XCTAssertEqual(legacy.access, .read)
        XCTAssertEqual(legacy.id, internalPeer.id)
        let legacyFull = try JSONEncoder().encode(OldPeer(id: UUID(), name: "Synthetic legacy", access: .control,
            expires: now + 900, lastSeen: now, generation: UUID()))
        let decoded = try JSONDecoder().decode(DeviceLinkPeer.self, from: legacyFull)
        XCTAssertTrue(decoded.clientGrantValid && decoded.hostGrantValid)
        XCTAssertFalse(decoded.isCodingMonitor); XCTAssertNil(decoded.scope)
        let impossible = DeviceLinkPeer(id: UUID(), name: "Synthetic invalid", access: .control,
            expires: now + 900, lastSeen: now, scope: .codingMonitor)
        XCTAssertFalse(impossible.clientGrantValid); XCTAssertFalse(impossible.hostGrantValid)
        XCTAssertTrue(SyncRef(area: .code, id: "main").isCodingMonitorAllowed)
        for prefix in ["activity:", "report:", "diagnostics:", "guided:"] {
            XCTAssertTrue(SyncRef(area: .code, id: prefix + UUID().uuidString).isCodingMonitorAllowed)
        }
        XCTAssertFalse(SyncRef(area: .code, id: "offer:" + UUID().uuidString).isCodingMonitorAllowed)
        for area in SyncArea.allCases where area != .code {
            XCTAssertFalse(SyncRef(area: area, id: "main").isCodingMonitorAllowed)
        }
    }

    func testInvitationRequiresPrivateNumericAddressAndHexCode() {
        var invitation = CompanionInvitation()
        invitation.name = "Fixture phone"
        invitation.host = "100.64.0.15"
        invitation.port = "65535"
        invitation.code = "0011-2233-4455-6677-8899-AABB-CCDD-EEFF"
        XCTAssertNil(invitation.problem)
        invitation.host = "8.8.8.8"
        XCTAssertNotNil(invitation.problem)
        invitation.host = "example.com"
        XCTAssertNotNil(invitation.problem)
        invitation.host = "127.0.0.1"
        invitation.port = "0"
        XCTAssertNotNil(invitation.problem)
        invitation.port = "10000"
        invitation.code = String(repeating: "G", count: 32)
        XCTAssertNotNil(invitation.problem)
    }

    func testExportCapturesOnlyExactCompleteVisibleTextWithoutHostMetadata() throws {
        let ref = SyncRef(area: .chats, id: "chat:private")
        let content = "  exact café text\nwith another line  "
        let complete = SyncBlock(id: "message:exact", kind: .assistant, text: content)
        let live = SyncBlock(id: "live", kind: .assistant, text: "unfinished", flags: [.partial, .running])
        var doc = SyncDocument(entry: .init(ref: ref, title: "Private title", subtitle: "Private model", flags: [.running]),
                               blocks: [complete, live], actions: [], revision: "v1")
        let date = Date(timeIntervalSince1970: 1000)
        let snapshot = try XCTUnwrap(CompanionExportSnapshot.capture(document: doc, blockID: complete.id,
                                                                     online: true, cachedAt: nil, at: date))
        XCTAssertEqual(snapshot.text, content)
        XCTAssertEqual(snapshot.kind, .reply)
        XCTAssertEqual(snapshot.revision, "v1")
        XCTAssertEqual(snapshot.blockID, complete.id)
        XCTAssertEqual(snapshot.viewedAt, date)
        XCTAssertFalse(snapshot.text.contains(ref.id))
        XCTAssertFalse(snapshot.text.contains(doc.entry.title))
        XCTAssertFalse(snapshot.text.contains(live.text))
        XCTAssertNil(CompanionExportSnapshot.capture(document: doc, blockID: live.id, online: true, cachedAt: nil))
        doc.blocks[0].text += "\n[Excerpt truncated; open on Mac for full text.]"
        XCTAssertFalse(CompanionExportSnapshot.canReview(document: doc, blockID: complete.id))
        doc.blocks[0] = complete
        doc.blocks.append(complete)
        XCTAssertFalse(CompanionExportSnapshot.canReview(document: doc, blockID: complete.id))
    }

    func testExportReadbackStatesKeepImmutableSelectionAndRejectLostAccess() throws {
        let ref = SyncRef(area: .artifacts, id: "artifact")
        let date = Date(timeIntervalSince1970: 1000)
        let body = SyncBlock(id: "body", kind: .body, text: "old exact body")
        var doc = SyncDocument(entry: .init(ref: ref, title: "Artifact"), blocks: [body],
                               actions: [.edit], revision: "v1")
        let snapshot = try XCTUnwrap(CompanionExportSnapshot.capture(document: doc, blockID: "body",
                                                                     online: false, cachedAt: date, at: date + 1))
        XCTAssertEqual(snapshot.kind, .artifact)
        XCTAssertEqual(snapshot.cachedAt, date)
        XCTAssertEqual(snapshot.availability(connected: true, online: false, current: doc, currentCachedAt: date), .lastKnown)
        let live = try XCTUnwrap(CompanionExportSnapshot.capture(document: doc, blockID: "body", online: true, cachedAt: nil))
        XCTAssertEqual(live.availability(connected: true, online: true, current: doc, currentCachedAt: nil), .current)
        doc.revision = "v2"
        doc.blocks[0].text = "new body"
        XCTAssertEqual(snapshot.availability(connected: true, online: true, current: doc, currentCachedAt: nil), .changed)
        XCTAssertEqual(snapshot.text, "old exact body")
        XCTAssertEqual(snapshot.availability(connected: false, online: false, current: doc, currentCachedAt: nil), .unavailable)
        doc.blocks[0].flags = [.partial]
        XCTAssertEqual(snapshot.availability(connected: true, online: true, current: doc, currentCachedAt: nil), .unavailable)
        doc.blocks = []
        XCTAssertEqual(snapshot.availability(connected: true, online: true, current: doc, currentCachedAt: nil), .unavailable)
        XCTAssertFalse(CompanionExportSnapshot.Availability.unavailable.mayExport)
    }

    func testExportAllowsCompleteHistoricalVersionAndResultButNeverDiffOrFailedRun() throws {
        let artifact = SyncRef(area: .artifacts, id: "artifact")
        let version = SyncBlock(id: "version", kind: .version, text: "historic body")
        let partial = SyncBlock(id: "partial", kind: .version, text: "part", flags: [.partial])
        let source = SyncBlock(id: "source", kind: .source, text: "source content")
        let doc = SyncDocument(entry: .init(ref: artifact, title: "Artifact"), blocks: [version, partial, source],
                               revision: "v1")
        let old = try XCTUnwrap(CompanionExportSnapshot.capture(document: doc, blockID: version.id, online: true, cachedAt: nil))
        XCTAssertEqual(old.kind, .version)
        XCTAssertEqual(old.text, version.text)
        XCTAssertFalse(CompanionExportSnapshot.canReview(document: doc, blockID: partial.id))
        XCTAssertFalse(CompanionExportSnapshot.canReview(document: doc, blockID: source.id))
        let diff = SyncDocument(entry: .init(ref: .init(area: .code, id: "offer:private"), title: "Approval"),
                                blocks: [.init(id: "patch", kind: .diff, text: "-old\n+new")], actions: [.approve], revision: "v1")
        XCTAssertFalse(CompanionExportSnapshot.canReview(document: diff, blockID: "patch"))
        var run = SyncDocument(entry: .init(ref: .init(area: .inbox, id: "run"), title: "Result", subtitle: "Completed"),
                               blocks: [.init(id: "result", kind: .output, title: "Completed", text: "exact result"),
                                        .init(id: "prompt", kind: .user, text: "private prompt")], revision: "v1")
        let result = try XCTUnwrap(CompanionExportSnapshot.capture(document: run, blockID: "result", online: true, cachedAt: nil))
        XCTAssertEqual(result.kind, .result)
        XCTAssertEqual(result.text, "exact result")
        XCTAssertFalse(CompanionExportSnapshot.canReview(document: run, blockID: "prompt"))
        run.entry.subtitle = "Failed"
        run.blocks[0].title = "Failed"
        XCTAssertFalse(CompanionExportSnapshot.canReview(document: run, blockID: "result"))
        run.entry.subtitle = "Completed"
        run.blocks[0].title = "Completed"
        run.blocks[0].flags = [.partial]
        XCTAssertFalse(CompanionExportSnapshot.canReview(document: run, blockID: "result"))
    }

    func testLinkBodyLimitsUseBytesNotCharacters() {
        XCTAssertEqual(SyncAction.send.textByteLimit, 96 * 1024)
        XCTAssertEqual(SyncAction.newSchedule.textByteLimit, SyncAction.send.textByteLimit)
        XCTAssertEqual(SyncAction.edit.textByteLimit, 256 * 1024)
        XCTAssertEqual(SyncAction.newArtifact.textByteLimit, SyncAction.edit.textByteLimit)
        let unicode = String(repeating: "🙂", count: SyncAction.send.textByteLimit / 4 + 1)
        XCTAssertLessThan(unicode.count, SyncAction.send.textByteLimit)
        XCTAssertGreaterThan(unicode.utf8.count, SyncAction.send.textByteLimit)
    }

    func testGuidedProgressReportsRecordedAttemptAndTypedEvidenceWithoutGrantingActions() throws {
        let now = Date(timeIntervalSince1970: 1_000)
        let initial = SyncGuidedProgress.Event(id: 0, step: .prepared, date: now, actualExit: nil,
            execution: nil, observedCount: nil, additionalSlot: nil)
        let attempted = SyncGuidedProgress.Event(id: 1, step: .baselineStarted, date: now + 1, actualExit: nil,
            execution: nil, observedCount: nil, additionalSlot: nil)
        let failure = SyncGuidedProgress.Event(id: 2, step: .baselineObserved, date: now + 2, actualExit: 1,
            execution: .testsObserved, observedCount: 1, additionalSlot: nil)
        let sourceChanged = SyncGuidedProgress.Event(id: 2, step: .baselineObserved, date: now + 2, actualExit: 0,
            execution: .reviewedSourceChanged, observedCount: nil, additionalSlot: nil)
        XCTAssertTrue(initial.valid && attempted.valid && failure.valid && sourceChanged.valid)
        XCTAssertNil(attempted.actualExit)
        let forged = SyncGuidedProgress.Event(id: 1, step: .baselineStarted, date: now + 1, actualExit: 0,
            execution: .testsObserved, observedCount: 1, additionalSlot: nil)
        XCTAssertFalse(forged.valid)
        let unknown = SyncGuidedProgress.Event(id: 2, step: .baselineObserved, date: now + 2, actualExit: 0,
            execution: .unconfirmed, observedCount: 1, additionalSlot: nil)
        XCTAssertFalse(unknown.valid)
        let progress = SyncGuidedProgress(grantID: UUID(), phase: .paused, created: now, updated: now + 2,
            expires: now + 60, additionalCount: 0, terminalKnown: false, events: [initial, attempted, sourceChanged])
        XCTAssertTrue(progress.valid && progress.available(at: now + 2))
        XCTAssertFalse(progress.available(at: now + 60))
        XCTAssertTrue(progress.ref.isLiveCodingDetail)
        var doc = SyncDocument(entry: progress.entry, blocks: progress.blocks, revision: "guided")
        doc.guidedProgress = progress
        XCTAssertTrue(doc.actions.isEmpty)
        XCTAssertFalse(doc.command(.retry).matches(doc, catalog: .init()))
        XCTAssertFalse(doc.command(.openOnMac).matches(doc, catalog: .init()))
        let index = CompanionCodingIndex(entries: [progress.entry])
        XCTAssertEqual(index.sharedGuided, [progress.entry])
        XCTAssertTrue(index.running.isEmpty && index.history.isEmpty)
        let encoded = try SyncCodec.encode(doc)
        let decoded = try JSONDecoder().decode(SyncDocument.self, from: encoded)
        XCTAssertEqual(decoded.guidedProgress, progress)
        let gap = SyncGuidedProgress(grantID: UUID(), phase: .active, created: now, updated: now + 2,
            expires: now + 60, additionalCount: 0, terminalKnown: false, events: [initial, failure])
        XCTAssertFalse(gap.valid)
    }

    func testDiagnosticSnapshotIsBoundedReadOnlyAndLiveOnly() throws {
        let row = SyncCodingDiagnostics.Row(id: 1, source: "src/main.swift", line: 9, column: 2,
            severity: .error, format: .compiler, message: "Reviewed café", context: ["Context"], occurrences: 2)
        let now = Date(timeIntervalSince1970: 1_000), id = UUID()
        let evidence = SyncCodingCheckEvidence(runner: .swift, actualExit: 1, observation: .unconfirmed, observedCount: nil)
        let snapshot = SyncCodingDiagnostics(grantID: id, requestID: UUID(), evidence: evidence, observedAt: now,
            expires: now + 60, parserLimited: true, rows: [row])
        XCTAssertTrue(snapshot.valid)
        XCTAssertTrue(snapshot.ref.isLiveCodingDetail)
        XCTAssertTrue(snapshot.available(at: now))
        XCTAssertFalse(snapshot.available(at: now + 60))
        XCTAssertEqual(row.location, "src/main.swift:9:2")
        XCTAssertTrue(row.exactText.utf8.elementsEqual("Error · Compiler location\nsrc/main.swift:9:2\nReviewed café\nContext\nOccurrences: 2".utf8))
        var doc = SyncDocument(entry: snapshot.entry, blocks: snapshot.blocks, revision: "diag")
        doc.codingDiagnostics = snapshot
        XCTAssertFalse(doc.command(.openOnMac).matches(doc, catalog: .init()))
        XCTAssertTrue(doc.actions.isEmpty)
        XCTAssertTrue(doc.blocks.allSatisfy { $0.link == nil && $0.kind == .status })
        let index = CompanionCodingIndex(entries: [snapshot.entry])
        XCTAssertEqual(index.sharedDiagnostics, [snapshot.entry])
        XCTAssertTrue(index.sharedReports.isEmpty && index.history.isEmpty)
        let encoded = try SyncCodec.encode(doc)
        let decoded = try JSONDecoder().decode(SyncDocument.self, from: encoded)
        XCTAssertEqual(decoded.codingDiagnostics, snapshot)
        let absolute = SyncCodingDiagnostics.Row(id: 2, source: "/private/example.swift", line: 1, column: nil,
            severity: .warning, format: .compiler, message: "message", context: [], occurrences: 1)
        let traversal = SyncCodingDiagnostics.Row(id: 2, source: "src/../secret.swift", line: 1, column: nil,
            severity: .warning, format: .compiler, message: "message", context: [], occurrences: 1)
        let hiddenControls = SyncCodingDiagnostics.Row(id: 3, source: nil, line: 1, column: nil,
            severity: .error, format: .compiler, message: "invalid\u{1B}", context: [], occurrences: 1)
        XCTAssertFalse(absolute.valid); XCTAssertFalse(traversal.valid); XCTAssertFalse(hiddenControls.valid)
        let changed = SyncCodingCheckEvidence(runner: .swift, actualExit: 0, observation: .unconfirmed,
            observedCount: nil, reviewedSourceChanged: true)
        XCTAssertTrue(changed.valid); XCTAssertEqual(SyncCodingReceipt.checkState(changed), .checkUnconfirmed)
        XCTAssertFalse(SyncCodingCheckEvidence(runner: .swift, actualExit: 0, observation: .testsObserved,
            observedCount: 1, reviewedSourceChanged: true).valid)
        let invalid = SyncCodingDiagnostics(grantID: id, requestID: snapshot.requestID, evidence: evidence,
            observedAt: now, expires: now + 60, parserLimited: false, rows: [row, row])
        XCTAssertFalse(invalid.valid)
    }

    func testStaticRunnerEvidenceNegotiationWithholdsNewEnumsFromEarlierPeers() throws {
        let evidence = SyncCodingCheckEvidence(runner: .rustClippy, actualExit: 0, observation: .qualityOnly, observedCount: nil)
        XCTAssertTrue(evidence.valid)
        XCTAssertFalse(evidence.supported(evidenceV2: false))
        XCTAssertTrue(evidence.supported(evidenceV2: true))
        XCTAssertFalse(SyncCodingCheckEvidence(runner: .rustClippy, actualExit: 0, observation: .testsObserved,
            observedCount: 1).valid)
        XCTAssertFalse(SyncCodingCheckEvidence(runner: .rustClippy, actualExit: 0, observation: .buildOnly,
            observedCount: nil).valid)
        let now = Date(timeIntervalSince1970: 1_000)
        let id = UUID(), event = SyncCodingReceipt.Event(id: UUID(), date: now, kind: .finished)
        let receipt = SyncCodingReceipt(requestID: id, state: .completedQualityCheck, latest: now, check: evidence, events: [event])
        XCTAssertFalse(receipt.supportsTestPass)
        XCTAssertEqual(receipt.forPeer(evidenceV2: true), receipt)
        let previous = receipt.forPeer(evidenceV2: false)
        XCTAssertNil(previous.check)
        XCTAssertEqual(previous.displayState, .finishedUnknown)
        XCTAssertEqual(previous.events, receipt.events)
        XCTAssertEqual(previous.ref, receipt.ref)
        let oldWire = String(decoding: try SyncCodec.encode(previous), as: UTF8.self)
        XCTAssertFalse(oldWire.contains("Rust Clippy")); XCTAssertFalse(oldWire.contains("qualityOnly"))
        XCTAssertFalse(oldWire.contains("completedQualityCheck"))
        let oldRunner = SyncCodingCheckEvidence(runner: .python, actualExit: 0, observation: .testsObserved, observedCount: 1)
        XCTAssertTrue(oldRunner.supported(evidenceV2: false))
        let oldCheck = SyncCodingReceipt(requestID: id, state: .observedTestsPassed, latest: now, check: oldRunner, events: [event])
        XCTAssertEqual(oldCheck.forPeer(evidenceV2: false), oldCheck)
        let oldBuild = SyncCodingCheckEvidence(runner: .dotnetBuild, actualExit: 0, observation: .buildOnly, observedCount: nil)
        XCTAssertTrue(oldBuild.supported(evidenceV2: false))
        let currentNode = SyncCodingCheckEvidence(runner: .nodeTest, actualExit: 0, observation: .testsObserved, observedCount: 1)
        XCTAssertFalse(currentNode.supported(evidenceV2: false))
        let failure = SyncCodingCheckEvidence(runner: .rustClippy, actualExit: 101, observation: .qualityOnly, observedCount: nil)
        let failed = SyncCodingReceipt(requestID: id, state: .failed, latest: now, check: failure, events: [])
        XCTAssertEqual(failed.forPeer(evidenceV2: false).displayState, .failed)
        XCTAssertNil(failed.forPeer(evidenceV2: false).check)
    }

    func testCodingFollowUpDraftRedactsReceiptAndPreservesExactExistingDraftBytes() throws {
        let now = Date(timeIntervalSince1970: 1000), request = UUID(), event = UUID()
        let evidence = SyncCodingCheckEvidence(runner: .rustClippy, actualExit: 101, observation: .qualityOnly, observedCount: nil)
        let receipt = SyncCodingReceipt(requestID: request, state: .failed, latest: now, check: evidence,
            events: [.init(id: event, date: now, kind: .failed)])
        var doc = SyncDocument(entry: receipt.entry, blocks: receipt.blocks, revision: "exact-receipt")
        doc.codingReceipt = receipt
        XCTAssertNil(CompanionCodingFollowUpOrigin.capture(document: doc, online: false, control: true))
        XCTAssertNil(CompanionCodingFollowUpOrigin.capture(document: doc, online: true, control: false))
        let origin = try XCTUnwrap(CompanionCodingFollowUpOrigin.capture(document: doc, online: true, control: true))
        XCTAssertTrue(origin.redactedSummary.contains("Rust Clippy"))
        XCTAssertTrue(origin.redactedSummary.contains("Actual process exit: 101"))
        XCTAssertTrue(origin.redactedSummary.contains("no unit-test execution"))
        XCTAssertFalse(origin.redactedSummary.contains(request.uuidString))
        XCTAssertFalse(origin.redactedSummary.contains(event.uuidString))
        XCTAssertFalse(origin.redactedSummary.contains("activity:"))

        let chat = SyncEntry(ref: .init(area: .chats, id: "synthetic-chat"), title: "Current project", projectID: "synthetic-project")
        let catalog = SyncCatalog(entries: [chat])
        let previous = "Keep café\r\n"
        let review = try XCTUnwrap(CompanionCodingFollowUpReview.prepare(origin, target: chat,
            question: "Find a safe next verification step.", existingDraft: previous))
        XCTAssertTrue(review.appends)
        XCTAssertTrue(review.combined.utf8.elementsEqual((previous + "\n\n" + review.proposed).utf8))
        XCTAssertTrue(review.matches(document: doc, catalog: catalog, currentDraft: previous, online: true, control: true, pending: false))
        XCTAssertFalse(review.matches(document: doc, catalog: catalog, currentDraft: "Keep cafe\u{301}\r\n",
                                     online: true, control: true, pending: false))
        XCTAssertFalse(review.matches(document: doc, catalog: catalog, currentDraft: previous,
                                     online: false, control: true, pending: false))
        XCTAssertFalse(review.matches(document: doc, catalog: catalog, currentDraft: previous,
                                     online: true, control: false, pending: false))
        XCTAssertFalse(review.matches(document: doc, catalog: catalog, currentDraft: previous,
                                     online: true, control: true, pending: true))
        var changed = chat; changed.projectID = "different-project"
        XCTAssertFalse(review.matches(document: doc, catalog: .init(entries: [changed]), currentDraft: previous,
                                     online: true, control: true, pending: false))
        changed = chat; changed.flags = [.archived]
        XCTAssertFalse(review.matches(document: doc, catalog: .init(entries: [changed]), currentDraft: previous,
                                     online: true, control: true, pending: false))
        doc.revision = "different-receipt"
        XCTAssertFalse(review.matches(document: doc, catalog: catalog, currentDraft: previous,
                                     online: true, control: true, pending: false))
        XCTAssertNil(CompanionCodingFollowUpReview.prepare(origin, target: chat, question: " ", existingDraft: ""))
        XCTAssertNil(CompanionCodingFollowUpReview.prepare(origin, target: chat, question: "Question", existingDraft: "null\u{0}"))
        XCTAssertNil(CompanionCodingFollowUpReview.prepare(origin, target: chat,
            question: String(repeating: "a", count: SyncAction.send.textByteLimit), existingDraft: ""))
        XCTAssertNil(CompanionCodingFollowUpReview.prepare(origin, target: receipt.entry, question: "Question", existingDraft: ""))
    }

    func testCodingReceiptRequiresTypedExitAndExecutionEvidence() throws {
        let id = UUID(), now = Date(timeIntervalSince1970: 1000)
        let observed = SyncCodingCheckEvidence(runner: .python, actualExit: 0, observation: .testsObserved, observedCount: 1)
        let noTests = SyncCodingCheckEvidence(runner: .swift, actualExit: 0, observation: .noTests, observedCount: nil)
        let unconfirmed = SyncCodingCheckEvidence(runner: .rust, actualExit: 0, observation: .unconfirmed, observedCount: nil)
        let build = SyncCodingCheckEvidence(runner: .dotnetBuild, actualExit: 0, observation: .buildOnly, observedCount: nil)
        let swiftBuild = SyncCodingCheckEvidence(runner: .swiftBuild, actualExit: 0, observation: .buildOnly, observedCount: nil)
        let quality = SyncCodingCheckEvidence(runner: .rustCheck, actualExit: 0, observation: .qualityOnly, observedCount: nil)
        let vet = SyncCodingCheckEvidence(runner: .goVet, actualExit: 1, observation: .qualityOnly, observedCount: nil)
        let invalid = SyncCodingCheckEvidence(runner: .swift, actualExit: 0, observation: .testsObserved, observedCount: 0)
        XCTAssertTrue(observed.valid)
        XCTAssertFalse(invalid.valid)
        XCTAssertFalse(SyncCodingCheckEvidence(runner: .dotnetBuild, actualExit: 0, observation: .testsObserved, observedCount: 2).valid)
        XCTAssertEqual(SyncCodingReceipt.checkState(observed), .observedTestsPassed)
        XCTAssertEqual(SyncCodingReceipt.checkState(noTests), .noTests)
        XCTAssertEqual(SyncCodingReceipt.checkState(unconfirmed), .checkUnconfirmed)
        XCTAssertEqual(SyncCodingReceipt.checkState(build), .completedBuild)
        XCTAssertEqual(SyncCodingReceipt.checkState(swiftBuild), .completedBuild)
        XCTAssertEqual(SyncCodingReceipt.checkState(quality), .completedQualityCheck)
        XCTAssertEqual(SyncCodingReceipt.checkState(vet), .failed)
        XCTAssertFalse(SyncCodingCheckEvidence(runner: .rustCheck, actualExit: 0, observation: .testsObserved, observedCount: 1).valid)
        XCTAssertFalse(SyncCodingCheckEvidence(runner: .swiftBuild, actualExit: 0, observation: .qualityOnly, observedCount: nil).valid)
        XCTAssertEqual(SyncCodingReceipt.checkState(.init(runner: .gradle, actualExit: 1, observation: .testsObserved, observedCount: 2)), .failed)
        func receipt(_ state: SyncCodingReceipt.State, _ evidence: SyncCodingCheckEvidence?) -> SyncCodingReceipt {
            .init(requestID: id, state: state, latest: now, check: evidence,
                  events: [.init(id: UUID(), date: now, kind: .finished)])
        }
        XCTAssertTrue(receipt(.observedTestsPassed, observed).supportsTestPass)
        XCTAssertFalse(receipt(.completedBuild, swiftBuild).supportsTestPass)
        XCTAssertFalse(receipt(.completedQualityCheck, quality).supportsTestPass)
        for inconsistent in [receipt(.observedTestsPassed, nil), receipt(.observedTestsPassed, noTests), receipt(.observedTestsPassed, invalid)] {
            XCTAssertFalse(inconsistent.supportsTestPass)
            XCTAssertEqual(inconsistent.displayState, .finishedUnknown)
        }
        let exact = receipt(.noTests, noTests)
        var doc = SyncDocument(entry: exact.entry, blocks: exact.blocks, revision: "v1")
        doc.codingReceipt = exact
        let decoded = try JSONDecoder().decode(SyncDocument.self, from: SyncCodec.encode(doc))
        XCTAssertEqual(decoded, doc)
        XCTAssertEqual(decoded.ref, .init(area: .code, id: "activity:" + id.uuidString))
        XCTAssertFalse(decoded.command(.approve).matches(decoded, catalog: .init()))
        XCTAssertFalse(decoded.command(.openOnMac).matches(decoded, catalog: .init()))
        var cache = SyncReadbackCache(); cache.remember(decoded, at: now)
        XCTAssertNil(cache.open(decoded.ref, at: now))
        let olderDocument = SyncDocument(entry: .init(ref: chat, title: "Legacy chat"), revision: "v1")
        XCTAssertNil(try JSONDecoder().decode(SyncDocument.self, from: SyncCodec.encode(olderDocument)).codingReceipt)
    }

    func testCodingDashboardFiltersKeepLiveSharesAndRecordedActivityDistinct() {
        let main = SyncEntry(ref: .init(area: .code, id: "main"), title: "Code")
        let offer = SyncEntry(ref: .init(area: .code, id: "offer:e"), title: "Offer", flags: [.waiting])
        let report = SyncEntry(ref: .init(area: .code, id: "report:r"), title: "Report progress", flags: [.running])
        let diagnostics = SyncEntry(ref: .init(area: .code, id: "diagnostics:d"), title: "Diagnostics")
        let guided = SyncEntry(ref: .init(area: .code, id: "guided:g"), title: "Guided")
        let source = SyncEntry(ref: .init(area: .code, id: "source:s"), title: "Source excerpt")
        let running = SyncEntry(ref: .init(area: .code, id: "activity:c"), title: "Check running", flags: [.running])
        let awaiting = SyncEntry(ref: .init(area: .code, id: "activity:a"), title: "Review on Mac", flags: [.locked])
        let history = SyncEntry(ref: .init(area: .code, id: "activity:h"), title: "Exit recorded")
        let unrelated = SyncEntry(ref: .init(area: .reviews, id: "main"), title: "Private active diff")
        let index = CompanionCodingIndex(entries: [main, offer, report, diagnostics, guided, source, running, awaiting, history, report, unrelated])
        XCTAssertEqual(index.sharedCount, 5)
        XCTAssertEqual(index.activityCount, 3)
        XCTAssertEqual(Set(index.visible(.shared).map(\.ref)), Set([offer, report, diagnostics, guided, source].map(\.ref)))
        XCTAssertEqual(Set(index.visible(.activity).map(\.ref)), Set([running, awaiting, history].map(\.ref)))
        XCTAssertEqual(index.running, [running])
        XCTAssertEqual(index.visible(.overview).count, 9)
        XCTAssertEqual(index.visible(.overview).first, main)
        XCTAssertFalse(index.visible(.shared).contains(running))
        XCTAssertFalse(index.visible(.activity).contains(report))
        XCTAssertFalse(index.visible(.overview).contains(unrelated))
    }

    func testCodingDashboardSeparatesOffersFromOrdinaryMacReviewsAndLiveReceipts() {
        let now = Date(timeIntervalSince1970: 1000)
        let main = SyncEntry(ref: patch, title: "Code", flags: [.running])
        let offer = SyncEntry(ref: .init(area: .code, id: "offer:grant"), title: "Offered edit", flags: [.waiting])
        let running = SyncEntry(ref: .init(area: .code, id: "activity:running"), title: "Running", flags: [.running], date: now)
        let review = SyncEntry(ref: .init(area: .code, id: "activity:review"), title: "Mac review", flags: [.locked], date: now)
        let history = SyncEntry(ref: .init(area: .code, id: "activity:history"), title: "No tests", flags: [.partial], date: now)
        let report = SyncEntry(ref: .init(area: .code, id: "report:grant"), title: "Shared report")
        let all = [main, offer, running, running, review, history, report]
        let index = CompanionCodingIndex(entries: all)
        XCTAssertEqual(index.workspace, [main]); XCTAssertEqual(index.offered, [offer])
        XCTAssertEqual(index.sharedReports, [report]); XCTAssertEqual(index.running, [running])
        XCTAssertEqual(index.awaitingMac, [review]); XCTAssertEqual(index.history, [history])
        let inbox = CompanionInboxIndex(catalog: .init(entries: all), drafts: [])
        XCTAssertEqual(inbox.visible(.running).map(\.entry), [running])
        XCTAssertEqual(inbox.visible(.attention).map(\.entry), [offer])
        let cached = WorkspaceClient.offlineEntries(all)
        XCTAssertEqual(cached.map(\.ref), [main.ref])
        XCTAssertFalse(cached[0].flags.contains(.running))
        XCTAssertEqual(cached[0].subtitle, "Reconnect for current coding activity")
    }

    func testLiveCodingCapabilityIsBackwardCompatibleAndRequiresExplicitOptIn() throws {
        let legacy = SyncRequest(operation: .catalog)
        XCTAssertNil(try SyncCodec.request(SyncCodec.encode(legacy)).liveCodingShares)
        var optedIn = legacy; optedIn.liveCodingShares = true
        XCTAssertEqual(try SyncCodec.request(SyncCodec.encode(optedIn)).liveCodingShares, true)
        let explicitNo = SyncRequest(operation: .catalog, liveCodingShares: false)
        XCTAssertEqual(try SyncCodec.request(SyncCodec.encode(explicitNo)).liveCodingShares, false)
    }

    func testSharedCodingReportProgressCannotCarrySnapshotAndSnapshotCannotBeOfflineOrActionable() throws {
        let now = Date(timeIntervalSince1970: 1000), id = UUID()
        let progress = SyncCodingReport(grantID: id, mode: .progressOnly, phase: .working, updated: now,
            expires: now + 30, workers: [.init(role: .reviewer, state: .complete), .init(role: .tester, state: .running)],
            snapshotTitle: nil, snapshot: nil)
        XCTAssertTrue(progress.available(at: now))
        XCTAssertFalse(progress.available(at: now + 30))
        XCTAssertEqual(progress.completedCount, 1)
        XCTAssertEqual(progress.entry.flags, [.running])
        XCTAssertEqual(progress.entry.ref, .init(area: .code, id: "report:" + id.uuidString))
        XCTAssertFalse(SyncCodingReport(grantID: id, mode: .progressOnly, phase: .working, updated: now,
            expires: now + 30, workers: progress.workers, snapshotTitle: "secret", snapshot: "secret").valid)
        XCTAssertFalse(SyncCodingReport(grantID: id, mode: .exactSnapshot, phase: .working, updated: now,
            expires: now + 30, workers: progress.workers, snapshotTitle: "Review", snapshot: "text").valid)
        let body = "  exact reviewed text café\nsecond line  "
        let snapshot = SyncCodingReport(grantID: UUID(), mode: .exactSnapshot, phase: .partial, updated: now,
            expires: now + 30, workers: [.init(role: .reviewer, state: .complete), .init(role: .tester, state: .failed)],
            snapshotTitle: "Synthetic snapshot", snapshot: body)
        XCTAssertTrue(snapshot.available(at: now)); XCTAssertEqual(snapshot.entry.flags, [.partial])
        XCTAssertEqual(snapshot.blocks.first { $0.id == "report-snapshot" }?.text, body)
        XCTAssertFalse(SyncCodingReport(grantID: UUID(), mode: .exactSnapshot, phase: .complete, updated: now,
            expires: now + 30, workers: snapshot.workers, snapshotTitle: "Synthetic", snapshot: body).valid)
        var doc = SyncDocument(entry: snapshot.entry, blocks: snapshot.blocks, revision: "synthetic-current")
        doc.codingReport = snapshot
        let decoded = try JSONDecoder().decode(SyncDocument.self, from: SyncCodec.encode(doc))
        XCTAssertEqual(decoded, doc)
        XCTAssertFalse(decoded.command(.approve).matches(decoded, catalog: .init()))
        XCTAssertFalse(decoded.command(.openOnMac).matches(decoded, catalog: .init()))
        XCTAssertFalse(CompanionExportSnapshot.canReview(document: decoded, blockID: "report-snapshot"))
        var cache = SyncReadbackCache(); cache.remember(doc, at: now)
        XCTAssertNil(cache.open(doc.ref, at: now))
        XCTAssertTrue(WorkspaceClient.offlineEntries([snapshot.entry, progress.entry]).isEmpty)
    }

    func testPendingRecoveryDetailsUseOriginalOperationNotFocusedDocument() {
        let command = SyncCommand(action: .edit, target: .init(area: .artifacts, id: "exact-target"),
                                  revision: "reviewed-revision", text: "replacement")
        let fields = Dictionary(uniqueKeysWithValues: command.recoveryFields.map { ($0.label, $0.value) })
        XCTAssertEqual(fields["Operation ID"], command.id.uuidString)
        XCTAssertEqual(fields["Target ID"], "exact-target")
        XCTAssertEqual(fields["Reviewed revision"], "reviewed-revision")
        XCTAssertEqual(command.text, "replacement")
        let creation = SyncCommand(action: .newProject, title: "New project")
        XCTAssertTrue(creation.recoveryFields.contains(.init(label: "Target", value: "New item")))
        XCTAssertTrue(creation.recoveryFields.contains(.init(label: "Title", value: "New project")))
    }

}
