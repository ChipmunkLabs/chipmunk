import Foundation
import Testing
@testable import ChipmunkApp

struct CodingSourceReaderTests {
    private func file(_ text: String, inode: UInt64 = 1) -> ProjectFile {
        ProjectFile(id: "source.swift", text: text, device: 1, inode: inode, mode: 0,
                    modifiedSeconds: 1, modifiedNanos: 0)
    }

    @Test func literalMultipleMatchesHaveExactLineAndUnicodeRanges() throws {
        let sample = file("let café = \"😀 café CAFÉ\"\r\n// café [x] [x]\n")
        let insensitive = try CodingSourceSearch.Query(text: "café", matchCase: false)
        let result = try CodingSourceSearch.search(insensitive, in: sample)
        #expect(result.version == CodingSourceVersion(sample))
        #expect(result.matches.map(\.line) == [1, 1, 1, 2])
        #expect(result.matches.map(\.range.length) == [4, 4, 4, 4])
        let second = try #require(result.matches.dropFirst().first)
        let prefix = "let café = \"😀 "
        #expect(second.range.location == prefix.utf16.count && second.column == prefix.count + 1)
        let lines = CodingSourceSearch.lines(sample.text)
        #expect(lines.count == 3)
        for hit in result.matches {
            let line = lines[hit.line - 1]
            let range = try #require(Range(hit.range, in: line))
            #expect(String(line[range]).lowercased() == "café")
        }
        let sensitive = try CodingSourceSearch.search(.init(text: "café", matchCase: true), in: sample)
        #expect(sensitive.matches.count == 3)
        let brackets = try CodingSourceSearch.search(.init(text: "[x]", matchCase: true), in: sample)
        #expect(brackets.matches.map(\.line) == [2, 2]) // literal, not regex
        let whitespace = try CodingSourceSearch.search(.init(text: " ", matchCase: true), in: sample)
        #expect(!whitespace.matches.isEmpty)
    }

    @Test func boundedSearchDoesNotMisrepresentExactOrPartialCounts() throws {
        let query = try CodingSourceSearch.Query(text: "x", matchCase: true)
        let exact = try CodingSourceSearch.search(query, in: file(String(repeating: "x", count: CodingSourceSearch.maximumMatches)))
        #expect(exact.matches.count == CodingSourceSearch.maximumMatches && !exact.partial)
        let overflow = try CodingSourceSearch.search(query, in: file(String(repeating: "x", count: CodingSourceSearch.maximumMatches + 1)))
        #expect(overflow.matches.count == CodingSourceSearch.maximumMatches && overflow.partial)
        #expect(overflow.matches.last?.range.location == CodingSourceSearch.maximumMatches - 1)
        let none = try CodingSourceSearch.search(.init(text: "", matchCase: false), in: file("text"))
        #expect(none.matches.isEmpty && !none.partial)
        for invalid in ["x\ny", "x\r\ny", "\0", String(repeating: "x", count: CodingSourceSearch.maximumQueryBytes + 1)] {
            #expect(throws: ProjectProblem.self) { try CodingSourceSearch.Query(text: invalid, matchCase: false) }
        }
    }

    @Test func selectionWrapsSameLineMatchesAndRebindsToNewFileVersion() throws {
        let sample = file("hit\nnot a match\nhit hit\n")
        let query = try CodingSourceSearch.Query(text: "hit", matchCase: false)
        let found = try CodingSourceSearch.search(query, in: sample)
        var selection = CodingSourceSearch.Selection()
        selection.replace(found, near: 2)
        #expect(selection.position == 1 && selection.selected?.line == 3)
        let revision = selection.revision
        selection.move(forward: true)
        #expect(selection.position == 2 && selection.selected?.column == 5 && selection.revision != revision)
        selection.move(forward: true)
        #expect(selection.position == 0 && selection.selected?.line == 1)
        selection.move(forward: false)
        #expect(selection.position == 2)
        selection.replace(found, near: nil, preserve: true)
        #expect(selection.position == 2)
        let changed = try CodingSourceSearch.search(query, in: file("hit\n", inode: 2))
        #expect(changed.version != found.version)
        selection.replace(changed, near: 1)
        #expect(selection.position == 0 && selection.selected?.line == 1 && selection.results?.version == changed.version)
        selection.replace(nil, near: nil)
        #expect(selection.selected == nil)
    }

    @Test func boundedGoToLineHandlesEmptyAndMixedNewlineSource() throws {
        #expect(CodingSourceSearch.lines("") == [""])
        #expect(CodingSourceSearch.lines("one\r\ntwo\nthree\r") == ["one", "two", "three", ""])
        #expect(try CodingSourceSearch.lineNumber(" 3 ", lineCount: 3) == 3)
        #expect(try CodingSourceSearch.lineNumber("1", lineCount: 0) == 1)
        for invalid in ["", "0", "-1", "+1", "1.0", "4", "1 2", "9999999999999999999999999999"] {
            #expect(throws: ProjectProblem.self) { try CodingSourceSearch.lineNumber(invalid, lineCount: 3) }
        }
    }
}

@MainActor
struct CodingSourceReaderWorkspaceTests {
    @Test func actualLineJumpMaintainsHistoryAndRejectsChangedSourceOrIndex() async throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        try f.write("source.swift", "let a = 1\nlet b = 2\nlet c = 3\n")
        let work = CodingWorkspace()
        func finish() async throws {
            for _ in 0..<250 where work.reading { try await Task.sleep(nanoseconds: 10_000_000) }
            try #require(!work.reading)
        }
        work.open(f.url)
        try await finish()
        let index = try #require(work.index)
        work.select(try #require(index.entries.first))
        try await finish()
        let file = try #require(work.file)
        let request = CodingGoToLineRequest(snapshot: index.snapshot, version: CodingSourceVersion(file),
                                            path: file.id, lineCount: CodingSourceSearch.lines(file.text).count,
                                            initialLine: nil)
        try await work.jumpToLine(request, line: 3)
        #expect(work.line == 3 && work.file?.sameVersion(as: file) == true && work.canNavigateHistory(forward: false))
        work.navigateHistory(forward: false)
        try await finish()
        #expect(work.line == nil && work.canNavigateHistory(forward: true))
        work.navigateHistory(forward: true)
        try await finish()
        #expect(work.line == 3 && work.issue == nil)
        await #expect(throws: ProjectProblem.self) { try await work.jumpToLine(request, line: 999) }
        #expect(work.line == 3)
        try f.write("source.swift", "// shifted external edit\nlet a = 1\n")
        await #expect(throws: ProjectProblem.self) { try await work.jumpToLine(request, line: 2) }
        #expect(work.line == 3 && work.file?.sameVersion(as: file) == true)
        work.refresh()
        try await finish()
        await #expect(throws: ProjectProblem.self) { try await work.jumpToLine(request, line: 2) }
        let current = try #require(work.index)
        let reviewed = try #require(work.file)
        let fresh = CodingGoToLineRequest(snapshot: current.snapshot, version: CodingSourceVersion(reviewed),
                                          path: reviewed.id, lineCount: CodingSourceSearch.lines(reviewed.text).count,
                                          initialLine: work.line)
        try await work.jumpToLine(fresh, line: 2)
        #expect(work.line == 2 && work.issue == nil)
    }
}
