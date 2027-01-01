import Foundation
import Darwin
import Testing
@testable import ChipmunkApp

@MainActor
struct DeviceSealedCacheTests {
    @Test func exclusivePeerLeaseExpectedCiphertextCASAndExactIndependentCleanup() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let directory = root.appendingPathComponent("drafts")
        let peer = UUID(), other = UUID()
        let store = try DeviceSealedCache(peerID: peer, directory: directory)
        defer { store.release() }
        #expect(throws: DeviceSealedCache.Problem.busy) { try DeviceSealedCache(peerID: peer, directory: directory) }
        let independent = try DeviceSealedCache(peerID: other, directory: directory)
        defer { independent.release() }
        let empty = try store.read()
        #expect(empty.ciphertext == nil && empty.stamp == .missing)
        let opaqueA = Data([51, 82, 100, 219, 3, 255])
        let opaqueB = Data([72, 204, 8, 21, 9, 0])
        let first = try store.write(opaqueA, expected: empty.stamp)
        #expect(try store.read().ciphertext == opaqueA)
        #expect(throws: DeviceSealedCache.Problem.changed) { try store.write(opaqueB, expected: .missing) }
        let second = try store.write(opaqueB, expected: first)
        #expect(try store.read().stamp == second)
        #expect(try store.read().ciphertext == opaqueB)
        let untouched = try independent.write(opaqueA, expected: .missing)
        let leaf = directory.appendingPathComponent(peer.uuidString + ".sealed")
        let mode = try fm.attributesOfItem(atPath: leaf.path)[.posixPermissions] as? NSNumber
        #expect(mode?.intValue == 0o600)
        // Exact bytes but new inode is not the reviewed sealed revision.
        try opaqueB.write(to: leaf, options: .atomic)
        #expect(throws: DeviceSealedCache.Problem.changed) { try store.write(opaqueA, expected: second) }
        #expect(try Data(contentsOf: leaf) == opaqueB)
        #expect(try independent.read().stamp == untouched)
        #expect(WorkspaceDeviceCacheCleanup.remove(peerID: peer, directory: directory) == .unconfirmed)
        store.release()
        #expect(WorkspaceDeviceCacheCleanup.remove(peerID: peer, directory: directory) == .removed)
        #expect(!fm.fileExists(atPath: leaf.path))
        #expect(try independent.read().ciphertext == opaqueA)
    }

    @Test func encryptedTransactionMarkerAndOwnedSiblingFailClosedUntilExplicitForget() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let directory = root.appendingPathComponent("drafts"), peer = UUID(), other = UUID()
        let store = try DeviceSealedCache(peerID: peer, directory: directory)
        let bytes = Data([1,2,3,4,5])
        let prior = try store.write(bytes, expected: .missing)
        store.release()
        let marker = directory.appendingPathComponent("." + peer.uuidString + ".sealed.transaction")
        let sibling = directory.appendingPathComponent(".chipmunk-sealed-" + peer.uuidString + "-" + UUID().uuidString + ".tmp")
        let unrelated = directory.appendingPathComponent(".chipmunk-sealed-" + other.uuidString + "-" + UUID().uuidString + ".tmp")
        try Data().write(to: marker); try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: marker.path)
        try bytes.write(to: sibling); try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: sibling.path)
        try bytes.write(to: unrelated)
        let reopened = try DeviceSealedCache(peerID: peer, directory: directory)
        #expect(throws: DeviceSealedCache.Problem.needsInspection) { try reopened.read() }
        #expect(throws: DeviceSealedCache.Problem.needsInspection) { try reopened.write(Data([9]), expected: prior) }
        #expect(try Data(contentsOf: sibling) == bytes)
        #expect(fm.fileExists(atPath: marker.path))
        reopened.release()
        #expect(WorkspaceDeviceCacheCleanup.remove(peerID: peer, directory: directory) == .removed)
        #expect(!fm.fileExists(atPath: marker.path) && !fm.fileExists(atPath: sibling.path))
        #expect(try Data(contentsOf: unrelated) == bytes)
        let fresh = try DeviceSealedCache(peerID: peer, directory: directory)
        defer { fresh.release() }
        #expect(try fresh.read().stamp == .missing)
    }

    @Test func temporaryDirectorySubstitutionDoesNotWriteElsewhereAndOriginalLeaseCanRecover() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let directory = root.appendingPathComponent("drafts"), held = root.appendingPathComponent("held"), peer = UUID()
        let store = try DeviceSealedCache(peerID: peer, directory: directory)
        defer { store.release() }
        let bytes = Data([42, 43, 44]), next = Data([51, 52, 53])
        let initial = try store.write(bytes, expected: .missing)
        try fm.moveItem(at: directory, to: held)
        try Data("disposable foreign file".utf8).write(to: directory)
        #expect(throws: DeviceSealedCache.Problem.unsafeEntry) { try store.write(next, expected: initial) }
        #expect(try Data(contentsOf: directory) == Data("disposable foreign file".utf8))
        try fm.removeItem(at: directory); try fm.moveItem(at: held, to: directory)
        #expect(try store.read().stamp == initial)
        let committed = try store.write(next, expected: initial)
        #expect(try store.read().stamp == committed && store.read().ciphertext == next)
    }

    @Test func actualPostRenameFaultRetainsBothEncryptedVersionsAndRefusesNextLaunch() throws {
        enum FixtureFault: Error { case interrupted }
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let directory = root.appendingPathComponent("drafts"), peer = UUID()
        let original = Data([11, 12, 13]), newer = Data([21, 22, 23])
        let store = try DeviceSealedCache(peerID: peer, directory: directory)
        let reviewed = try store.write(original, expected: .missing)
        #expect(throws: FixtureFault.interrupted) {
            try store.write(newer, expected: reviewed, testing: { if $0 == .afterRename { throw FixtureFault.interrupted } })
        }
        let leaf = directory.appendingPathComponent(peer.uuidString + ".sealed")
        let marker = directory.appendingPathComponent("." + peer.uuidString + ".sealed.transaction")
        #expect(fm.fileExists(atPath: marker.path))
        #expect(try Data(contentsOf: leaf) == newer)
        let siblings = try fm.contentsOfDirectory(atPath: directory.path).filter { $0.hasPrefix(".chipmunk-sealed-" + peer.uuidString + "-") }
        let sibling = try #require(siblings.first)
        let held = try Data(contentsOf: directory.appendingPathComponent(sibling))
        #expect(siblings.count == 1 && held == original)
        store.release()
        let reopened = try DeviceSealedCache(peerID: peer, directory: directory)
        #expect(throws: DeviceSealedCache.Problem.needsInspection) { try reopened.read() }
        reopened.release()
        #expect(WorkspaceDeviceCacheCleanup.remove(peerID: peer, directory: directory) == .removed)
        #expect(!fm.fileExists(atPath: marker.path) && !fm.fileExists(atPath: leaf.path))
    }


    @Test func macOSInheritedACLIsRemovedFromOwnedCacheBeforeCiphertext() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let parentFD = open(root.path, O_RDONLY | O_DIRECTORY)
        try #require(parentFD >= 0)
        defer { close(parentFD) }
        let acl = try #require(acl_from_text("!#acl 1\ngroup:ABCDEFAB-CDEF-ABCD-EFAB-CDEF0000000C:everyone:12:allow,file_inherit,directory_inherit:read\n"))
        defer { acl_free(UnsafeMutableRawPointer(acl)) }
        try #require(acl_set_fd_np(parentFD, acl, ACL_TYPE_EXTENDED) == 0)
        let directory = root.appendingPathComponent("private-drafts")
        try fm.createDirectory(at: directory, withIntermediateDirectories: false)
        let original = open(directory.path, O_RDONLY | O_DIRECTORY)
        try #require(original >= 0)
        let inherited = acl_get_fd_np(original, ACL_TYPE_EXTENDED)
        close(original)
        try #require(inherited != nil)
        if let inherited { acl_free(UnsafeMutableRawPointer(inherited)) }
        let peer = UUID(), store = try DeviceSealedCache(peerID: peer, directory: directory)
        defer { store.release() }
        let bytes = Data([44, 93, 10, 7])
        _ = try store.write(bytes, expected: .missing)
        for path in [directory, directory.appendingPathComponent(peer.uuidString + ".sealed"),
                     directory.appendingPathComponent("." + peer.uuidString + ".sealed.lock")] {
            let fd = open(path.path, O_RDONLY | O_NOFOLLOW)
            try #require(fd >= 0)
            errno = 0
            let remaining = acl_get_fd_np(fd, ACL_TYPE_EXTENDED), code = errno
            close(fd)
            if let remaining { acl_free(UnsafeMutableRawPointer(remaining)) }
            #expect(remaining == nil && code == ENOENT)
        }
        #expect(try store.read().ciphertext == bytes)
        // The caller's parent ACL was not changed; only app-owned child
        // directory and exact cache/lock descriptors were hardened.
        let existing = acl_get_fd_np(parentFD, ACL_TYPE_EXTENDED)
        #expect(existing != nil)
        if let existing { acl_free(UnsafeMutableRawPointer(existing)) }
    }

    @Test func rawCombiningBoundaryNeverPassesAnIntermediateSlashIntoOpenat() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let outside = root.appendingPathComponent("outside"), combining = "\u{0301}child"
        let child = outside.appendingPathComponent(combining)
        try fm.createDirectory(at: child, withIntermediateDirectories: true)
        let link = root.appendingPathComponent("link")
        try fm.createSymbolicLink(at: link, withDestinationURL: outside)
        let peer = UUID(), leaf = child.appendingPathComponent(peer.uuidString + ".sealed")
        let bytes = Data("synthetic outside bytes".utf8)
        try bytes.write(to: leaf)
        let candidate = link.appendingPathComponent(combining)
        #expect(throws: DeviceSealedCache.Problem.unsafeEntry) { try DeviceSealedCache(peerID: peer, directory: candidate) }
        #expect(WorkspaceDeviceCacheCleanup.remove(peerID: peer, directory: candidate) == .unsafeRetained)
        #expect(try Data(contentsOf: leaf) == bytes)
    }

}
