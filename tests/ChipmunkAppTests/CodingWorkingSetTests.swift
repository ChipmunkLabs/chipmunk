import Foundation
import Testing
@testable import ChipmunkApp

struct CodingWorkingSetTests {
    @Test func explicitIndexedPathsOnlyAndCandidateBudgetWithoutImplicitCurrentFile() async throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        for number in 0..<7 { try f.write("file\(number).swift", "let x = \(number)\n") }
        try f.write("big.txt", String(repeating: "x", count: CodingWorkingSet.maxBytes + 1))
        try f.write(".env.local", "synthetic excluded text")
        try FileManager.default.createSymbolicLink(atPath: f.url.appendingPathComponent("link.swift").path, withDestinationPath: "file0.swift")
        let root = try ProjectFolderScope(f.url)
        let index = try await ProjectIndex.load(root)
        func entry(_ name: String) throws -> ProjectEntry { try #require(index.entries.first(where: { $0.id == name })) }
        var set = CodingWorkingSet()
        set.reconcile(in: index)
        #expect(set.isCurrent(index) && set.items.isEmpty)
        #expect(try set.sourceNames(in: index, current: entry("file6.swift")) == ["file6.swift"])
        try set.add(try entry("file2.swift"), in: index)
        try set.add(try entry("file0.swift"), in: index)
        #expect(set.paths == ["file2.swift", "file0.swift"])
        #expect(try set.sourceNames(in: index, current: entry("file6.swift")) == ["file2.swift", "file0.swift"])
        #expect(set.estimatedBytes == ("let x = 2\n".utf8.count + "file2.swift".utf8.count) +
                ("let x = 0\n".utf8.count + "file0.swift".utf8.count))
        #expect(throws: ProjectProblem.self) { try set.add(try entry("big.txt"), in: index) }
        #expect(throws: ProjectProblem.self) { try set.add(ProjectEntry(id: ".env.local"), in: index) }
        #expect(throws: ProjectProblem.self) { try set.add(ProjectEntry(id: "link.swift"), in: index) }
        try set.add(try entry("file2.swift"), in: index) // idempotent
        #expect(set.items.count == 2)
        for number in [1, 3, 4] { try set.add(try entry("file\(number).swift"), in: index) }
        #expect(set.items.count == CodingWorkingSet.maxFiles)
        #expect(set.additionHint(current: true, checking: false, canModify: true).contains("Set is full"))
        #expect(throws: ProjectProblem.self) { try set.add(try entry("file5.swift"), in: index) }
        try set.remove("file0.swift", in: index)
        #expect(!set.contains("file0.swift") && set.items.count == 4)
        try set.clear(in: index)
        #expect(set.items.isEmpty && set.estimatedBytes == 0 && set.issue == nil)
    }

    @Test func refreshRetainsUnavailableOrOverBudgetPathsAndRootChangeClears() async throws {
        let first = ScratchProject(), second = ScratchProject()
        defer { first.cleanup(); second.cleanup() }
        try first.write("a.swift", "synthetic a\n")
        try first.write("b.swift", "synthetic b\n")
        try second.write("a.swift", "different project\n")
        let root = try ProjectFolderScope(first.url)
        let old = try await ProjectIndex.load(root)
        var set = CodingWorkingSet()
        set.reconcile(in: old)
        for file in old.entries { try set.add(file, in: old) }
        let oldBytes = try #require(set.items.first(where: { $0.path == "a.swift" })?.estimatedBytes)
        try first.write("a.swift", String(repeating: "x", count: CodingWorkingSet.maxBytes + 5))
        try FileManager.default.removeItem(at: first.url.appendingPathComponent("b.swift"))
        let refreshed = try await ProjectIndex.load(root)
        set.reconcile(in: refreshed)
        #expect(set.isCurrent(refreshed) && !set.isCurrent(old))
        #expect(set.paths == ["a.swift", "b.swift"] && set.unavailableCount == 1)
        #expect(set.estimatedBytes == oldBytes && set.staleEstimates && set.issue != nil)
        #expect(throws: ProjectProblem.self) { try set.sourceNames(in: refreshed, current: nil) }
        #expect(throws: ProjectProblem.self) { try set.remove("a.swift", in: old) }
        try set.remove("b.swift", in: refreshed)
        #expect(set.unavailableCount == 0 && set.issue == nil && set.staleEstimates)
        #expect(set.additionHint(current: true, checking: false, canModify: true).contains("Recheck sizes"))
        #expect(!set.additionHint(current: true, checking: false, canModify: true).contains("Set is full"))
        #expect(set.additionHint(current: true, checking: true, canModify: false).contains("Checking"))
        #expect(set.additionHint(current: false, checking: false, canModify: false).contains("Reopen"))
        #expect(throws: ProjectProblem.self) { _ = try set.remeasured(in: refreshed) }
        #expect(set.estimatedBytes == oldBytes && set.staleEstimates)
        try first.write("a.swift", "small again\n")
        let shrunk = try await ProjectIndex.load(root)
        set.reconcile(in: shrunk)
        #expect(set.staleEstimates && set.estimatedBytes == oldBytes)
        set = try set.remeasured(in: shrunk)
        let names = try set.sourceNames(in: shrunk, current: nil)
        #expect(set.issue == nil && names == ["a.swift"] && !set.staleEstimates)
        #expect(set.estimatedBytes == "small again\n".utf8.count + "a.swift".utf8.count)
        let other = try await ProjectIndex.load(ProjectFolderScope(second.url))
        set.reconcile(in: other)
        #expect(set.items.isEmpty && set.isCurrent(other))
        #expect(throws: ProjectProblem.self) { try set.sourceNames(in: shrunk, current: nil) }
    }

    @Test func selectedPathsAlwaysVisibleEvenWhenFilteredAndPastDisplayLimit() throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        try f.write("fixture.txt", "fixture")
        let root = try ProjectFolderScope(f.url)
        let entries = (0..<220).map { ProjectEntry(id: String(format: "src/Foo%03d.swift", $0)) } +
            [ProjectEntry(id: "zzz.swift"), ProjectEntry(id: "old.swift", change: .deleted, missing: true), ProjectEntry(id: ".env")]
        let index = ProjectIndex(root: root, entries: entries)
        let choices = CodingWorkingSet.visibleChoices(index: index, selected: ["zzz.swift", "src/Foo211.swift", "old.swift", ".env"], query: "Foo00", limit: 8)
        #expect(choices.count == 8)
        #expect(choices.prefix(2).map(\.id) == ["src/Foo211.swift", "zzz.swift"])
        #expect(choices.dropFirst(2).allSatisfy { $0.id.contains("Foo00") })
        #expect(!choices.contains(where: { $0.id == "old.swift" || $0.id == ".env" }))
    }
}

@MainActor
struct CodingWorkingSetWorkspaceTests {
    @Test func actualWorkspacePrefillsExactPreparedPathsAndRequiresRefreshAfterRemoval() async throws {
        let f = ScratchProject(), other = ScratchProject()
        defer { f.cleanup(); other.cleanup() }
        try f.write("a.swift", "let a = 1\n")
        try f.write("b.swift", "let b = 2\n")
        try f.write("c.swift", "let c = 3\n")
        try other.write("a.swift", "different folder\n")
        let work = CodingWorkspace()
        func finish() async throws {
            for _ in 0..<250 where work.reading { try await Task.sleep(nanoseconds: 10_000_000) }
            try #require(!work.reading)
        }
        work.open(f.url)
        try await finish()
        let index = try #require(work.index)
        let a = try #require(index.entries.first(where: { $0.id == "a.swift" }))
        let b = try #require(index.entries.first(where: { $0.id == "b.swift" }))
        let c = try #require(index.entries.first(where: { $0.id == "c.swift" }))
        try await work.addWorkingPath(a, snapshot: index.snapshot)
        try await work.addWorkingPath(b, snapshot: index.snapshot)
        work.select(c)
        try await finish()
        #expect(work.canPrepareSources && work.file?.id == "c.swift")
        #expect(try work.actionSourceNames(in: index) == ["a.swift", "b.swift"])
        try FileManager.default.removeItem(at: f.url.appendingPathComponent("a.swift"))
        work.refresh()
        try await finish()
        let refreshed = try #require(work.index)
        #expect(!work.canPrepareSources && work.workingSet.paths == ["a.swift", "b.swift"])
        #expect(work.workingSet.unavailableCount == 1)
        #expect(throws: ProjectProblem.self) { try work.actionSourceNames(in: refreshed) }
        #expect(throws: ProjectProblem.self) { try work.removeWorkingPath("a.swift", snapshot: index.snapshot) }
        try work.removeWorkingPath("a.swift", snapshot: refreshed.snapshot)
        #expect(work.canPrepareSources)
        #expect(try work.actionSourceNames(in: refreshed) == ["b.swift"])
        try work.clearWorkingSet(snapshot: refreshed.snapshot)
        #expect(try work.actionSourceNames(in: refreshed) == ["c.swift"])
        let selectedAgain = try #require(refreshed.entries.first(where: { $0.id == "b.swift" }))
        try await work.addWorkingPath(selectedAgain, snapshot: refreshed.snapshot)
        work.open(other.url)
        try await finish()
        let otherIndex = try #require(work.index)
        #expect(work.workingSet.items.isEmpty && work.workingSetIssue == nil)
        #expect(try work.actionSourceNames(in: otherIndex).isEmpty)
    }
}
