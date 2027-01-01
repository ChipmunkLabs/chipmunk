import Foundation
import Testing
@testable import ChipmunkApp

struct WorkspaceArchiveStorageTests {
    @Test func advisoryLockFilesDoNotInventStorageCategoryAndUncertainBytesRemainCounted() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ChipArchiveStorage-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appendingPathComponent("Workspace")
        let archive = WorkspaceArchive(directory: directory, filename: "artifacts.json")
        try archive.save([1])
        let initial = StorageSummary.scan(root)
        #expect(initial.total == 3 && initial.bytes[.artifacts] == 3 && initial.bytes[.other] == nil)
        let uncertain = directory.appendingPathComponent(".chipmunk-archive-uncertain-fixture.tmp")
        try Data("keep displaced".utf8).write(to: uncertain)
        let pending = StorageSummary.scan(root)
        #expect(pending.bytes[.other] == 14 && pending.total == 17)
        try archive.remove()
        let reset = StorageSummary.scan(root)
        #expect(reset.bytes[.artifacts] == nil && reset.bytes[.other] == 14 && reset.total == 14)
        let lock = directory.appendingPathComponent(".artifacts.json.lock")
        #expect(Data() == (try Data(contentsOf: lock)))
        // Don't hide unexpected nonempty lock bytes from storage accounting.
        try Data("fixture".utf8).write(to: lock)
        let unexpected = StorageSummary.scan(root)
        #expect(unexpected.bytes[.other] == 21 && unexpected.total == 21)
    }
}
