import Darwin
import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

struct WorkspaceArchivePrivateStageTests {
    private func verify(_ url: URL) throws {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(.EIO) }; defer { close(fd) }
        try PrivateDescriptorACL.verifyOwnerOnly(fd, mode: 0o600)
    }
    @Test func newlyAllocatedArchiveStageAndCommittedReplacementRemainOwnerPrivate() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ChipArchivePrivateStage-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let archive = WorkspaceArchive(directory: directory, filename: "state.json")
        let leaf = directory.appendingPathComponent("state.json")
        try archive.save([1]) { phase in
            if phase == .beforePublish {
                let staged = try #require(FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).first { $0.lastPathComponent.hasPrefix(".chipmunk-archive-") })
                try verify(staged)
                #expect(try Data(contentsOf: staged) == Data("[1]".utf8))
            }
        }
        try verify(leaf)
        let previous = try WorkspaceArchiveStamp.read(directory: directory, filename: "state.json")
        let committed = try archive.saveStamped([2], expected: previous) { phase in
            if phase == .beforePublish {
                let staged = try #require(FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).first { $0.lastPathComponent.hasPrefix(".chipmunk-archive-") })
                try verify(staged)
                #expect(try Data(contentsOf: staged) == Data("[2]".utf8))
                #expect(try Data(contentsOf: leaf) == Data("[1]".utf8))
            }
        }
        try verify(leaf)
        #expect(try archive.loadReadOnly([Int].self) == [2])
        #expect(try WorkspaceArchiveStamp.read(directory: directory, filename: "state.json") == committed)
    }
}
