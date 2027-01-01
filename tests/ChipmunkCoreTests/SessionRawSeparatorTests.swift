import Foundation
import Testing
@testable import ChipmunkCore

struct SessionRawSeparatorTests {
    @Test func sessionRawSeparatorCannotBypassNoFollowAncestorCheckOrLeafValidation() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("ChipSessionSlash-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let outside = base.appendingPathComponent("outside"), alias = base.appendingPathComponent("alias")
        let name = "\u{0301}store"
        let foreign = outside.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: foreign, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: outside)
        let marker = foreign.appendingPathComponent("preserve")
        try Data("untouched".utf8).write(to: marker)
        let store = SessionStore(directory: alias.appendingPathComponent(name))
        await #expect(throws: SessionStoreError.self) { try await store.create(title: "Never create", model: nil) }
        await #expect(throws: SessionStoreError.self) { try await store.listSessions() }
        #expect(try FileManager.default.contentsOfDirectory(atPath: foreign.path) == ["preserve"])
        #expect(try Data(contentsOf: marker) == Data("untouched".utf8))
        #expect(throws: SessionRecordFailure.invalidPath) { try SessionRecordFilesystem.name("folder/\u{0301}leaf") }
        #expect(throws: SessionRecordFailure.invalidPath) { try SessionRecordFilesystem.name("folder\\\u{0301}leaf") }
        let valid = SessionStore(directory: base.appendingPathComponent("real").appendingPathComponent(name))
        let created = try await valid.create(title: "Exact Unicode path", model: nil)
        #expect(try await valid.load(id: created.id).title == "Exact Unicode path")
    }
}
