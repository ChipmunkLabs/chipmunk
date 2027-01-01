import Foundation
import Testing
@testable import ChipmunkApp

@MainActor
struct CodingOutlinePagingTests {
    @Test func allOutlinePagesAndFilteredTailRemainReachableAndOpenExactSourceLine() async throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        let declarations = (0..<630).map { "func helper\($0)() {}" } + ["func tailNeedle() {}"]
        try f.write("large.swift", declarations.joined(separator: "\n"))
        let work = CodingWorkspace()
        work.open(f.url)
        try await wait { !work.reading && work.index != nil }
        let index = try #require(work.index)
        work.select(try #require(index.entries.first))
        try await wait { !work.reading && work.file != nil }
        let file = try #require(work.file)
        #expect(CodingSymbols.outline(file).symbols.count == 500)
        var symbols: [CodingSymbol] = [], afterLine = 0
        for _ in 0..<10 {
            let page = CodingSymbols.matching(file, query: "", afterLine: afterLine, limit: 150)
            #expect(!page.incomplete)
            symbols += page.symbols
            if !page.more { break }
            afterLine = try #require(page.symbols.last).line
        }
        #expect(symbols.count == 631 && symbols.last?.name == "tailNeedle")
        #expect(Set(symbols.map(\.id)).count == symbols.count)
        let tail = try #require(CodingSymbols.matching(file, query: "tailNeedle", afterLine: 0, limit: 150).symbols.first)
        #expect(tail.line == 631)
        try work.openOutlineLocation(tail, file: file, indexID: index.snapshot)
        try await wait { !work.reading && work.line == 631 }
        #expect(work.file?.sameVersion(as: file) == true)
        let forged = CodingSymbol(name: tail.name, kind: tail.kind, line: 1, signature: tail.signature)
        #expect(throws: ProjectProblem.self) { try work.openOutlineLocation(forged, file: file, indexID: index.snapshot) }
    }
    private func wait(_ condition: () -> Bool) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        try #require(condition())
    }
}
