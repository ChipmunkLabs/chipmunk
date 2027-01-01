import Foundation
import Testing
@testable import ChipmunkApp

struct ProjectRawSeparatorTests {
    @Test func rawSlashAndHiddenPrefixesRemainSecurityDelimitersDespiteCombiningMarks() {
        let value = "folder/\u{0301}letter.txt"
        #expect(ProjectFolderScope.rawPathParts(value).map { Data($0.utf8) } == [Data("folder".utf8), Data("\u{0301}letter.txt".utf8)])
        #expect(ProjectFolderScope.permitted(value))
        for forbidden in ["/\u{0301}absolute.txt", "folder//\u{0301}file.txt", "folder/../\u{0301}file.txt", ".\u{0301}hidden.txt", "id_rsa\u{0301}.txt", "x\\\u{0301}.txt", "x:\u{0301}.txt", "x\u{0000}.txt"] {
            #expect(!ProjectFolderScope.permitted(forbidden))
        }
    }
    @Test func combiningMarkAfterSlashCannotMakeNoFollowReadTraverseIntermediateSymlink() throws {
        let fixture = ScratchProject(); defer { fixture.cleanup() }
        let outside = fixture.parent.appendingPathComponent("outside")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let leaf = "\u{0301}private.txt"
        let secret = Data("outside fixture must not be read".utf8)
        try secret.write(to: outside.appendingPathComponent(leaf))
        try fixture.write("safe/" + leaf, "inside fixture")
        let link = fixture.url.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        let root = try ProjectFolderScope(fixture.url)
        let alias = "alias/" + leaf
        #expect(throws: ProjectProblem.self) { try root.read(alias) }
        #expect(try !ProjectGitIgnorePolicy.permitsNestedBoundary(root: root, path: alias))
        #expect(!root.missing(alias))
        let valid = try root.read("safe/" + leaf)
        #expect(valid.text == "inside fixture")
        #expect(valid.id.utf8.elementsEqual(("safe/" + leaf).utf8))
        #expect(try Data(contentsOf: outside.appendingPathComponent(leaf)) == secret)
    }
}
