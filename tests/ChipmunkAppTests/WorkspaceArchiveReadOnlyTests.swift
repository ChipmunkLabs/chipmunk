import Foundation
import Testing
@testable import ChipmunkApp

struct WorkspaceArchiveReadOnlyTests {
    @Test func readOnlyObserverCanReadCommittedValueUnderOtherOwnerWithoutChangingPermissions() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ChipArchiveObserver-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let owner = WorkspaceArchive(directory: directory, filename: "state.json")
        try owner.save([1, 2])
        let leaf = directory.appendingPathComponent("state.json")
        let lock = directory.appendingPathComponent(".state.json.lock")
        // A valid older/imported record can have a different existing mode.
        // A separate read-only observer should not silently tighten it.
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: leaf.path)
        let lease = try owner.acquireWriter()
        defer { WorkspaceArchiveStamp.releaseWriter(lease) }
        let before = try WorkspaceArchiveStamp.read(directory: directory, filename: "state.json")
        let raw = try Data(contentsOf: leaf)
        func mode(_ url: URL) throws -> Int? {
            (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue
        }
        let leafMode = try mode(leaf), folderMode = try mode(directory), lockMode = try mode(lock)
        let observer = WorkspaceArchive(directory: directory, filename: "state.json")
        #expect(try observer.loadReadOnly([Int].self) == [1, 2])
        #expect(try mode(leaf) == leafMode && leafMode == 0o644)
        #expect(try mode(directory) == folderMode)
        #expect(try mode(lock) == lockMode)
        #expect(try Data(contentsOf: leaf) == raw)
        #expect(try WorkspaceArchiveStamp.read(directory: directory, filename: "state.json") == before)
        // The ordinary owning read retains its pre-existing permission policy.
        #expect(try owner.load([Int].self) == [1, 2])
        #expect(try mode(leaf) == 0o600)
    }

    @Test func missingReadOnlyObservationDoesNotCreateFolderOrLock() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ChipArchiveNoObservation-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let observer = WorkspaceArchive(directory: directory, filename: "state.json")
        #expect(try observer.loadReadOnly([Int].self) == nil)
        #expect(!FileManager.default.fileExists(atPath: directory.path))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o755])
        #expect(try observer.loadReadOnly([Int].self) == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
        #expect((try FileManager.default.attributesOfItem(atPath: directory.path)[.posixPermissions] as? NSNumber)?.intValue == 0o755)
    }
}
