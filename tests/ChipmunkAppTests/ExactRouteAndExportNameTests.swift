import Foundation
import Testing
@testable import ChipmunkCore
@testable import ChipmunkApp

struct ExactRouteAndExportNameTests {
    @Test func everyAcceptedLocalRootRoundTripsThroughStoredRepresentation() throws {
        for input in ["http://localhost:1234/", "http://127.0.0.1:8000/api/v1/",
                      "https://[::1]:443/v1", "http://localhost/my.service/v1"] {
            let route = try #require(LocalAPIEndpoint(input))
            #expect(LocalAPIEndpoint.stored(route.url.absoluteString) == route)
        }
        for input in ["http://localhost/my service/v1", "http://localhost/새로/v1",
                      "http://localhost/%25/v1", "http://localhost/a\\b/v1"] {
            #expect(LocalAPIEndpoint(input) == nil)
        }
    }
    @Test func reviewedExportPreservesValidUnicodeAndRejectsHiddenOrAmbiguousNames() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let bytes = Data("synthetic receipt".utf8)
        let output = root.appendingPathComponent("기록.json")
        let review = try ReviewedPrivateExportDestination.prepare(output, bytes: bytes, fileExtension: "json", limit: 64)
        try review.publish(bytes)
        #expect(try Data(contentsOf: output) == bytes)
        for name in [".\u{0301}hidden.json", "label\\\u{0301}.json", ".hidden.json", "label:note.json"] {
            let url = root.appendingPathComponent(name)
            #expect(throws: ReviewedPrivateExportIssue.self) {
                try ReviewedPrivateExportDestination.prepare(url, bytes: bytes, fileExtension: "json", limit: 64)
            }
            #expect(!FileManager.default.fileExists(atPath: url.path))
        }
    }
}
