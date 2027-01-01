import Foundation
import Testing
@testable import ChipmunkApp

struct ProjectEditNormalizationTests {
    @Test func newlineNormalizationCannotExceedReviewedFileReadLimit() throws {
        let fixture = ScratchProject(); defer { fixture.cleanup() }
        try fixture.write("crlf.txt", "original\r\n")
        let root = try ProjectFolderScope(fixture.url)
        let before = try root.read("crlf.txt")
        let raw = String(repeating: "a\n", count: 100_000)
        #expect(raw.utf8.count < ProjectFolderScope.maxBytes)
        #expect(raw.replacingOccurrences(of: "\n", with: "\r\n").utf8.count > ProjectFolderScope.maxBytes)
        #expect(throws: ProjectProblem.self) { try ProjectEdit(file: before, replacement: raw) }
        #expect(try root.read("crlf.txt").sameVersion(as: before))
        let allowed = try ProjectEdit(file: before, replacement: "updated\n")
        #expect(allowed.replacement == "updated\r\n")
        #expect(try root.replace(allowed).text == "updated\r\n")
    }
}
