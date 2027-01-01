import Foundation
import Testing
@testable import ChipmunkApp

struct WorkspaceArchiveRawSeparatorTests {
    @Test func archiveRawSeparatorCannotBypassNoFollowAncestorCheckOrLeafValidation() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("ChipArchiveSlash-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let outside = base.appendingPathComponent("outside"), alias = base.appendingPathComponent("alias")
        let name = "\u{0301}store"
        let foreign = outside.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: foreign, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: outside)
        let marker = foreign.appendingPathComponent("preserve")
        try Data("untouched".utf8).write(to: marker)
        let archive = WorkspaceArchive(directory: alias.appendingPathComponent(name), filename: "state.json")
        #expect(throws: (any Error).self) { try archive.save([7]) }
        #expect(throws: (any Error).self) { try archive.load([Int].self) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: foreign.path) == ["preserve"])
        #expect(try Data(contentsOf: marker) == Data("untouched".utf8))
        #expect(throws: WorkspaceArchiveFailure.invalidPath) { try WorkspaceArchiveFilesystem.name("folder/\u{0301}leaf") }
        #expect(throws: WorkspaceArchiveFailure.invalidPath) { try WorkspaceArchiveFilesystem.name("folder\\\u{0301}leaf") }
        let valid = WorkspaceArchive(directory: base.appendingPathComponent("real").appendingPathComponent(name), filename: "state.json")
        try valid.save([1]); #expect(try valid.load([Int].self) == [1])
    }
}
