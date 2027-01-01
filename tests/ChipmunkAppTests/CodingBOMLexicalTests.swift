import Foundation
import Testing
@testable import ChipmunkApp

@MainActor
struct CodingBOMLexicalTests {
    @Test func firstLineBOMDoesNotHideSymbolOrTestButSourceVersionRetainsIt() async throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        let swift = "\u{FEFF}func firstNeedle() {}\n"
        let python = "\u{FEFF}def test_first_needle(): pass\n"
        try f.write("source.swift", swift)
        try f.write("test_bom.py", python)
        let index = try await ProjectIndex.load(ProjectFolderScope(f.url))
        let source = try index.root.read("source.swift")
        #expect(Array(source.text.utf8.prefix(3)) == [0xEF, 0xBB, 0xBF])
        #expect(source.text.utf8.elementsEqual(swift.utf8))
        #expect(CodingSymbols.outline(source).symbols.first?.name == "firstNeedle")
        let found = try await ProjectNavigationSearch.search("firstNeedle", mode: .symbols, changedOnly: false, index: index)
        #expect(found.hits.first?.line == 1 && found.hits.first?.version == CodingSourceVersion(source))
        let catalog = try await ProjectTestCatalog.loadReviewed(index: index, scope: .init(path: "test_bom.py"))
        let candidate = try #require(catalog.entries.first)
        #expect(candidate.name == "test_first_needle" && candidate.line == 1)
        let exact = try catalog.reviewedDeclaration(candidate, index: index)
        #expect(exact.text.utf8.elementsEqual(python.utf8))
    }
}
