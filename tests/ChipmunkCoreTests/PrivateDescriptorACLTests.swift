import Darwin
import Foundation
import Testing
@testable import ChipmunkCore

struct PrivateDescriptorACLTests {
    @Test func cacheDirectoryRequiresAnUninterruptedSecondLookupAfterMetadataChanges() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: root) }
        try withDescriptor(root, directory: true) { fd in
            try PrivateDescriptorACL.enforceOwnerOnly(fd, mode: 0o700)
            func mark(_ value: UInt8) throws {
                var byte = value
                try #require(fsetxattr(fd, "org.chipmunk.test.metadata", &byte, 1, 0, 0) == 0)
            }
            var attempts = 0
            try PrivateDescriptorACL.verifyPrivateDirectory(fd) {
                attempts += 1
                if attempts == 1 { try mark(1) }
            }
            #expect(attempts == 2)
            attempts = 0
            #expect(throws: PrivateDescriptorACL.Failure.changed) {
                try PrivateDescriptorACL.verifyPrivateDirectory(fd) {
                    attempts += 1
                    try mark(UInt8(attempts + 1))
                }
            }
            #expect(attempts == 2)
            attempts = 0
            #expect(throws: PrivateDescriptorACL.Failure.changed) {
                try PrivateDescriptorACL.verifyPrivateDirectory(fd) {
                    attempts += 1
                    try #require(fchmod(fd, 0o500) == 0)
                }
            }
            #expect(attempts == 1)
            #expect(throws: PrivateDescriptorACL.Failure.unsafeDescriptor) {
                try PrivateDescriptorACL.verifyPrivateDirectory(fd)
            }
        }
    }

    private func withDescriptor<T>(_ url: URL, directory: Bool, action: (Int32) throws -> T) throws -> T {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK | (directory ? O_DIRECTORY : 0))
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        return try action(fd)
    }
    @Test func inheritedACLRemainsAfterTraditionalModesAndIsRemovedBeforePrivatePublication() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ChipACLFixture-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        // Test-only fixed chmod on a disposable root, not an app runtime
        // shell command. The directory's inherited everyone ACE is actual.
        let inject = Process(); inject.executableURL = URL(fileURLWithPath: "/bin/chmod")
        inject.arguments = ["+a", "everyone allow list,search,readattr,readextattr,readsecurity,file_inherit,directory_inherit", root.path]
        try inject.run(); inject.waitUntilExit(); #expect(inject.terminationStatus == 0)
        let directory = root.appendingPathComponent("private")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let file = directory.appendingPathComponent("record.json")
        let bytes = Data("private fixture".utf8)
        try bytes.write(to: file)
        try withDescriptor(file, directory: false) { fd in
            #expect(fchmod(fd, 0o600) == 0)
            #expect(throws: PrivateDescriptorACL.Failure.unsafeDescriptor) { try PrivateDescriptorACL.verifyPrivateDirectory(fd) }
            #expect(throws: PrivateDescriptorACL.Failure.self) { try PrivateDescriptorACL.verifyOwnerOnly(fd, mode: 0o600) }
            #expect(try PrivateDescriptorACL.enforceOwnerOnly(fd, mode: 0o600))
            try PrivateDescriptorACL.verifyOwnerOnly(fd, mode: 0o600)
            #expect(try !PrivateDescriptorACL.enforceOwnerOnly(fd, mode: 0o600))
        }
        try withDescriptor(directory, directory: true) { fd in
            #expect(fchmod(fd, 0o700) == 0)
            #expect(throws: PrivateDescriptorACL.Failure.extendedACLPresent) { try PrivateDescriptorACL.verifyPrivateDirectory(fd) }
            #expect(throws: PrivateDescriptorACL.Failure.self) { try PrivateDescriptorACL.verifyOwnerOnly(fd, mode: 0o700) }
            #expect(try PrivateDescriptorACL.enforceOwnerOnly(fd, mode: 0o700))
            try PrivateDescriptorACL.verifyOwnerOnly(fd, mode: 0o700)
        }
        #expect(try Data(contentsOf: file) == bytes)
        let fresh = directory.appendingPathComponent("empty-stage")
        let fd = open(fresh.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { Issue.record("stage open failed"); return }; defer { close(fd) }
        // With the app-owned parent ACL removed, newly created stages no
        // longer inherit a grant. Verify before any content is written.
        #expect(try !PrivateDescriptorACL.enforceOwnerOnly(fd, mode: 0o600))
        try PrivateDescriptorACL.verifyOwnerOnly(fd, mode: 0o600)
    }
    @Test func wrongDescriptorTypeLinkedFileOrInvalidDescriptorNeverTightened() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ChipACLUnsafe-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("record"), alias = root.appendingPathComponent("alias")
        try Data("keep".utf8).write(to: file)
        #expect(link(file.path, alias.path) == 0)
        _ = try withDescriptor(file, directory: false) { fd in
            #expect(throws: PrivateDescriptorACL.Failure.self) { try PrivateDescriptorACL.enforceOwnerOnly(fd, mode: 0o600) }
        }
        try FileManager.default.removeItem(at: alias)
        _ = try withDescriptor(file, directory: false) { fd in
            #expect(throws: PrivateDescriptorACL.Failure.self) { try PrivateDescriptorACL.enforceOwnerOnly(fd, mode: 0o700) }
        }
        #expect(throws: PrivateDescriptorACL.Failure.self) { try PrivateDescriptorACL.verifyAbsent(-1) }
        #expect(try Data(contentsOf: file) == Data("keep".utf8))
    }
}
