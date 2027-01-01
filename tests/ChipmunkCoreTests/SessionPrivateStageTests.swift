#if os(macOS)
import Darwin
import Foundation
import Testing
@testable import ChipmunkCore

struct SessionPrivateStageTests {
    private static func verify(_ url: URL) throws {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(.EIO) }; defer { close(fd) }
        try PrivateDescriptorACL.verifyOwnerOnly(fd, mode: 0o600)
    }
    @Test func ordinaryNewAndUpdatedSessionStageAndPublishedRecordRemainOwnerPrivate() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ChipSessionPrivateStage-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SessionStore(directory: directory, recordCheckpoint: { phase in
            if phase == .beforePublish {
                let staged = try #require(FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).first {
                    $0.lastPathComponent.contains(".rollback-") && $0.lastPathComponent.hasSuffix(".tmp")
                })
                try Self.verify(staged)
                #expect(!(try Data(contentsOf: staged)).isEmpty)
            }
        }, permissionSetter: { path, mode in
            try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: path)
        })
        let first = try await store.create(title: "Private session", model: nil)
        let leaf = directory.appendingPathComponent(first.id + ".json")
        try Self.verify(leaf)
        let appended = try await store.appendUserMessage(to: first, content: "Saved private fixture")
        try Self.verify(leaf)
        let decoded = try await store.load(id: first.id)
        #expect(decoded.messages.count == 1 && decoded.messages.first?.content == appended.messages.first?.content)
    }
}

#endif
