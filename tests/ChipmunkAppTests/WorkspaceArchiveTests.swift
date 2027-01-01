import Foundation
import Testing
@testable import ChipmunkApp

struct WorkspaceArchiveTests {
    @Test func unrelatedEntriesAreNeverTreatedAsMissingOrRemovedRecursively() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let file = root.appendingPathComponent("schedule.json")
        let other = root.appendingPathComponent("other")
        let disk = WorkspaceArchive(directory: root, filename: "schedule.json")
        func expectRefusal() {
            #expect(throws: (any Error).self) { _ = try disk.load([Int].self) }
            #expect(throws: (any Error).self) { try disk.save([2]) }
            #expect(throws: (any Error).self) { try disk.remove() }
        }
        #expect(try disk.load([Int].self) == nil)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: file, withDestinationURL: other)
        expectRefusal()
        #expect(try fm.destinationOfSymbolicLink(atPath: file.path) == other.path)
        try fm.removeItem(at: file)
        try Data("[1]".utf8).write(to: other)
        try fm.linkItem(at: other, to: file)
        expectRefusal()
        #expect(try Data(contentsOf: other) == Data("[1]".utf8))
        try fm.removeItem(at: file)
        try fm.createDirectory(at: file, withIntermediateDirectories: false)
        let unrelated = file.appendingPathComponent("unrelated.txt")
        try Data("keep".utf8).write(to: unrelated)
        expectRefusal()
        #expect(try Data(contentsOf: unrelated) == Data("keep".utf8))
    }

    @Test func sizeFailurePreservesPrivateBytes() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let file = root.appendingPathComponent("state.json")
        let disk = WorkspaceArchive(directory: root, filename: "state.json", limit: 4)
        try disk.save([1])
        #expect(throws: (any Error).self) { try disk.save([1, 2]) }
        #expect(try disk.load([Int].self) == [1])
        #expect(try fm.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
        #expect(try fm.attributesOfItem(atPath: root.path)[.posixPermissions] as? Int == 0o700)
    }
}
