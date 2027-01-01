import Foundation
import Testing
@testable import ChipmunkApp

struct ProjectConventionsReviewTests {
    private func project(_ fixture: ScratchProject) -> ChatProjects.Project {
        .init(id: UUID(), name: "Synthetic", folder: .local(path: fixture.url.path), tint: nil, localOnly: true)
    }
    @Test func previewRetainsExactSelectedBytesIncludingCRLFAndDoesNotReadOtherFiles() throws {
        let f = ScratchProject(); defer { f.cleanup() }
        try f.write("AGENTS.md", "Header\r\nalpha\r\nβeta\r\nother")
        let p = project(f)
        let review = try ProjectConventionsReview(project: p, path: "AGENTS.md")
        #expect(try review.excerpt(first: 2, last: 3) == "alpha\r\nβeta")
        let appended = try review.append(to: "Existing owner preference", project: p, first: 2, last: 3)
        #expect(appended == "Existing owner preference\n\nReviewed excerpt from AGENTS.md, lines 2–3:\nalpha\r\nβeta")
        #expect(!appended.contains("Header") && !appended.contains("other"))
        #expect(throws: ProjectProblem.self) { try review.excerpt(first: 0, last: 2) }
        #expect(throws: ProjectProblem.self) { try ProjectConventionsReview(project: p, path: "../AGENTS.md") }
    }
    @Test func staleFolderRevisionSymlinkAndOversizedDraftNeverAppend() throws {
        let f = ScratchProject(); defer { f.cleanup() }
        try f.write("AGENTS.md", "alpha\nbeta")
        let p = project(f)
        let review = try ProjectConventionsReview(project: p, path: "AGENTS.md")
        let other = ChatProjects.Project(id: UUID(), name: "Other", folder: p.folder, tint: nil, localOnly: true)
        #expect(throws: ProjectProblem.self) { try review.append(to: "", project: other, first: 1, last: 1) }
        #expect(throws: ProjectProblem.self) { try review.append(to: String(repeating: "a", count: 4096), project: p, first: 1, last: 1) }
        try f.write("AGENTS.md", "changed")
        #expect(throws: ProjectProblem.self) { try review.append(to: "", project: p, first: 1, last: 1) }
        try FileManager.default.createSymbolicLink(at: f.url.appendingPathComponent("CLAUDE.md"),
                                                    withDestinationURL: f.url.appendingPathComponent("AGENTS.md"))
        #expect(throws: ProjectProblem.self) { try ProjectConventionsReview(project: p, path: "CLAUDE.md") }
    }
    @Test func onlyFirstBoundedLinesAreSelectable() throws {
        let f = ScratchProject(); defer { f.cleanup() }
        try f.write("README.md", (1...500).map(String.init).joined(separator: "\n"))
        let preview = try ProjectConventionsReview(project: project(f), path: "README.md")
        #expect(preview.lines.count == 300)
        #expect(throws: ProjectProblem.self) { try preview.excerpt(first: 301, last: 302) }
    }
}
