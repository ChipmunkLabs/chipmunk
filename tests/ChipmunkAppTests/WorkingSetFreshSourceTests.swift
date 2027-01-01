import Foundation
import Testing
@testable import ChipmunkApp

@MainActor
struct WorkingSetFreshSourceTests {
    @Test func newlyIgnoredFileCannotEnterPreparedSetOrBeReopenedForQuoteOrEdit() async throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        try f.write("draft.swift", "let value = 1\n")
        _ = try await f.git(["init", "--quiet"])
        let work = CodingWorkspace()
        work.open(f.url)
        for _ in 0..<500 where work.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        let index = try #require(work.index)
        let entry = try #require(index.entries.first { $0.id == "draft.swift" })
        work.select(entry)
        for _ in 0..<500 where work.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        let source = try #require(work.file)
        try f.write(".gitignore", "draft.swift\n")
        await #expect(throws: ProjectProblem.self) { try await work.addWorkingPath(entry, snapshot: index.snapshot) }
        #expect(work.workingSet.items.isEmpty && work.workingSetIssue != nil && !work.workingSetChecking)
        await #expect(throws: ProjectProblem.self) {
            _ = try await work.reviewDisplayedFile(source, snapshot: index.snapshot)
        }
        #expect(work.file?.sameVersion(as: source) == true)
        #expect(try index.root.read(source.id).sameVersion(as: source))
    }

    @Test func freshExplicitReviewIsExactAndLargerSourceCannotExceedRemainingEstimate() async throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        try f.write("a.swift", "let value = 1\n")
        try f.write("large.txt", String(repeating: "z", count: CodingWorkingSet.maxBytes))
        let work = CodingWorkspace()
        work.open(f.url)
        for _ in 0..<500 where work.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        let index = try #require(work.index)
        let a = try #require(index.entries.first { $0.id == "a.swift" })
        let large = try #require(index.entries.first { $0.id == "large.txt" })
        work.select(a)
        for _ in 0..<500 where work.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        let file = try #require(work.file)
        let fresh = try await work.reviewDisplayedFile(file, snapshot: index.snapshot)
        #expect(fresh.sameVersion(as: file))
        try await work.addWorkingPath(a, snapshot: index.snapshot)
        await #expect(throws: ProjectProblem.self) { try await work.addWorkingPath(large, snapshot: index.snapshot) }
        #expect(work.workingSet.paths == [a.id] && !work.workingSetChecking)
        try f.write(a.id, "external change\n")
        await #expect(throws: ProjectProblem.self) { _ = try await work.reviewDisplayedFile(file, snapshot: index.snapshot) }
    }
    @Test func refreshKeepsLastSizesWithoutImplicitReadAndExplicitRecheckRejectsOversizeOrIgnored() async throws {
        let f = ScratchProject(); defer { f.cleanup() }
        try f.write("draft.swift", "small\n")
        _ = try await f.git(["init", "--quiet"])
        let work = CodingWorkspace()
        work.open(f.url)
        for _ in 0..<500 where work.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        let index = try #require(work.index), entry = try #require(index.entries.first { $0.id == "draft.swift" })
        try await work.addWorkingPath(entry, snapshot: index.snapshot)
        let old = work.workingSet.estimatedBytes
        try f.write("draft.swift", String(repeating: "a", count: CodingWorkingSet.maxBytes + 1))
        work.refresh()
        for _ in 0..<500 where work.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        let next = try #require(work.index)
        #expect(work.workingSet.staleEstimates && work.workingSet.estimatedBytes == old)
        await #expect(throws: ProjectProblem.self) { try await work.recheckWorkingSetSizes(snapshot: next.snapshot) }
        #expect(work.workingSet.staleEstimates && work.workingSet.estimatedBytes == old)
        try f.write("draft.swift", "new smaller size\n")
        try await work.recheckWorkingSetSizes(snapshot: next.snapshot)
        #expect(!work.workingSet.staleEstimates && work.workingSet.estimatedBytes != old)
        let freshBytes = work.workingSet.estimatedBytes
        try f.write(".gitignore", "draft.swift\n")
        await #expect(throws: ProjectProblem.self) { try await work.recheckWorkingSetSizes(snapshot: next.snapshot) }
        #expect(work.workingSet.estimatedBytes == freshBytes && work.workingSetIssue != nil && work.workingSet.staleEstimates)
    }
}
