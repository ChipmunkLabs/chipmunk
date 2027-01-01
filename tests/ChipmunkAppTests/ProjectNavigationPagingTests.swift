import Foundation
import Testing
@testable import ChipmunkApp

@MainActor
struct ProjectNavigationPagingTests {
    @Test func queryFirstFindsSymbolBeyondOutlineLimitAndContinuesExactMatchingLines() async throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        let unrelated = (0..<610).map { "func helper\($0)() {}" }
        let matches = (0..<93).map { "func needle\($0)() {}" }
        let body = (unrelated + matches).joined(separator: "\n")
        try f.write("large.swift", body)
        let root = try ProjectFolderScope(f.url)
        let file = try root.read("large.swift")
        #expect(CodingSymbols.outline(file).symbols.count == CodingSymbols.maxSymbols)
        let index = ProjectIndex(root: root, entries: [.init(id: "large.swift")])
        let first = try await ProjectNavigationSearch.search("needle", mode: .symbols, changedOnly: false, index: index)
        #expect(first.hits.count == 40 && first.hits.first?.line == 611 && first.hits.first?.title == "needle0")
        let next = try #require(first.continuation)
        let middle = try await ProjectNavigationSearch.search("needle", mode: .symbols, changedOnly: false, index: index, cursor: next)
        #expect(middle.hits.count == 40 && middle.hits.first?.title == "needle40")
        let finalCursor = try #require(middle.continuation)
        let last = try await ProjectNavigationSearch.search("needle", mode: .symbols, changedOnly: false, index: index, cursor: finalCursor)
        #expect(last.hits.count == 13 && last.hits.last?.title == "needle92" && !last.partial)
        #expect(Set((first.hits + middle.hits + last.hits).map(\.id)).count == 93)
        let exact = try await ProjectNavigationSearch.search("needle92", mode: .symbols, changedOnly: false, index: index)
        #expect(exact.hits.map(\.line) == [703] && exact.continuation == nil)
        try f.write("large.swift", "// new version\n" + body)
        await #expect(throws: ProjectProblem.self) {
            try await ProjectNavigationSearch.search("needle", mode: .symbols, changedOnly: false, index: index, cursor: next)
        }
    }

    @Test func textPagesPreserveEveryLineAndRejectWrongScopeOrIndex() async throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        try f.write("first.txt", Array(repeating: "target", count: 95).joined(separator: "\n"))
        try f.write("last.txt", "target")
        let root = try ProjectFolderScope(f.url)
        let index = ProjectIndex(root: root, entries: [.init(id: "first.txt"), .init(id: "last.txt")])
        let first = try await ProjectNavigationSearch.search("target", mode: .text, changedOnly: false, index: index)
        let next = try #require(first.continuation)
        let second = try await ProjectNavigationSearch.search("target", mode: .text, changedOnly: false, index: index, cursor: next)
        let finalCursor = try #require(second.continuation)
        let last = try await ProjectNavigationSearch.search("target", mode: .text, changedOnly: false, index: index, cursor: finalCursor)
        #expect(first.hits.count == 40 && second.hits.count == 40 && last.hits.count == 16)
        #expect((first.hits + second.hits + last.hits).filter { $0.entry.id == "first.txt" }.map(\.line) == Array(1...95))
        #expect(last.hits.last?.entry.id == "last.txt" && last.continuation == nil)
        await #expect(throws: ProjectProblem.self) {
            try await ProjectNavigationSearch.search("other", mode: .text, changedOnly: false, index: index, cursor: next)
        }
        await #expect(throws: ProjectProblem.self) {
            try await ProjectNavigationSearch.search("target", mode: .text, changedOnly: false, index: index, path: "last.txt", cursor: next)
        }
        let newer = ProjectIndex(root: root, entries: index.entries)
        await #expect(throws: ProjectProblem.self) {
            try await ProjectNavigationSearch.search("target", mode: .text, changedOnly: false, index: newer, cursor: next)
        }
        #expect(try await ProjectNavigationSearch.search("target", mode: .text, changedOnly: false, index: index, path: "last.txt").hits.count == 1)
    }

    @Test func largeRealProjectTailIsReachableAfterFilePageLimit() async throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        let count = ProjectNavigationSearch.maxFiles + 3
        var paths: [String] = []
        for n in 0..<count {
            let path = String(format: "Sources/file_%04d.swift", n)
            try f.write(path, n == count - 1 ? "func soughtTail() {}\n" : "// unrelated\n")
            paths.append(path)
        }
        let root = try ProjectFolderScope(f.url)
        let index = ProjectIndex(root: root, entries: paths.map { .init(id: $0) })
        let first = try await ProjectNavigationSearch.search("soughtTail", mode: .symbols, changedOnly: false, index: index)
        #expect(first.hits.isEmpty && first.scannedFiles == ProjectNavigationSearch.maxFiles)
        #expect(first.totalFiles == count && first.partial && first.readBudgetBytes <= ProjectNavigationSearch.maxBytes)
        let next = try #require(first.continuation)
        let tail = try await ProjectNavigationSearch.search("soughtTail", mode: .symbols, changedOnly: false, index: index, cursor: next)
        #expect(tail.scannedFiles == 3 && tail.hits.first?.entry.id == paths.last && tail.continuation == nil)
        let scoped = try await ProjectNavigationSearch.search("soughtTail", mode: .symbols, changedOnly: false, index: index, path: "file_2002.swift")
        #expect(scoped.scannedFiles == 1 && scoped.totalFiles == 1 && scoped.hits.first?.title == "soughtTail")
    }

    @Test func lexicalScopeDoesNotInventDeclarationAfterOversizedLine() async throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        let huge = "/*" + String(repeating: "x", count: CodingSymbols.maxLineBytes + 1)
        try f.write("unsafe.swift", huge + "\nfunc fakeNeedle() {}\n")
        try f.write("valid.swift", "func realNeedle() {}\n")
        let root = try ProjectFolderScope(f.url)
        let index = ProjectIndex(root: root, entries: [.init(id: "unsafe.swift"), .init(id: "valid.swift")])
        let result = try await ProjectNavigationSearch.search("Needle", mode: .symbols, changedOnly: false, index: index)
        #expect(result.hits.map(\.title) == ["realNeedle"])
        #expect(result.partial && result.accumulatedSkippedFiles == 1 && result.continuation == nil)
    }
}
