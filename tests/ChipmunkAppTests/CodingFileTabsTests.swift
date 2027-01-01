import Foundation
import Testing
@testable import ChipmunkApp

struct CodingFileTabsTests {
    @Test func boundedTabsPreservePinnedAndEvictLeastRecentlyUsed() throws {
        let f = ScratchProject(); defer { f.cleanup() }
        try f.write("fixture.txt", "fixture")
        let root = try ProjectFolderScope(f.url)
        let entries = (0..<20).map { ProjectEntry(id: "source\($0).swift") }
        let index = ProjectIndex(root: root, entries: entries)
        var tabs = CodingFileTabs(); tabs.reconcile(in: index)
        for entry in entries.prefix(CodingFileTabs.capacity) {
            try tabs.visit(entry, location: .init(path: entry.id, line: 2, changes: false), in: index)
        }
        try tabs.togglePin(entries[0].id, in: index)
        try tabs.visit(entries[1], location: .init(path: entries[1].id, line: 9, changes: true), in: index)
        try tabs.visit(entries[12], location: .init(path: entries[12].id, line: nil, changes: false), in: index)
        #expect(tabs.items.count == CodingFileTabs.capacity)
        #expect(tabs.item(entries[0].id)?.pinned == true && tabs.item(entries[1].id)?.location.line == 9)
        #expect(tabs.item(entries[2].id) == nil && tabs.reopenCandidate(in: index)?.path == entries[2].id)
        for item in tabs.items where item.id != entries[12].id && !item.pinned {
            try tabs.togglePin(item.id, in: index)
        }
        #expect(tabs.pinnedCount == CodingFileTabs.maxPinned)
        #expect(throws: ProjectProblem.self) { try tabs.togglePin(entries[12].id, in: index) }
        try tabs.visit(entries[13], location: .init(path: entries[13].id, line: nil, changes: false), in: index)
        #expect(tabs.items.count == CodingFileTabs.capacity && tabs.item(entries[12].id) == nil)
        #expect(tabs.pinnedCount == CodingFileTabs.maxPinned)
        #expect(throws: ProjectProblem.self) {
            try tabs.visit(ProjectEntry(id: ".env"), location: .init(path: ".env", line: nil, changes: false), in: index)
        }
    }

    @Test func navigationCloseOtherAndReopenUseExactCurrentScope() throws {
        let f = ScratchProject(), g = ScratchProject()
        defer { f.cleanup(); g.cleanup() }
        try f.write("fixture.txt", "fixture"); try g.write("fixture.txt", "other")
        let root = try ProjectFolderScope(f.url), other = try ProjectFolderScope(g.url)
        let a = ProjectEntry(id: "src/util/File.swift", change: .modified)
        let b = ProjectEntry(id: "test/util/File.swift")
        let c = ProjectEntry(id: "File.swift")
        let d = ProjectEntry(id: "Deleted.swift", change: .deleted, missing: true)
        let index = ProjectIndex(root: root, entries: [a, b, c, d])
        var tabs = CodingFileTabs(); tabs.reconcile(in: index)
        for entry in [a,b,c,d] { try tabs.visit(entry, location: .init(path: entry.id, line: nil, changes: entry.missing), in: index) }
        let first = try #require(tabs.item(a.id)), second = try #require(tabs.item(b.id)), third = try #require(tabs.item(c.id))
        #expect(tabs.label(first).parent == "src/util")
        #expect(tabs.label(second).parent == "test/util")
        #expect(tabs.label(third).parent == "Project root")
        #expect(tabs.destination(from: d.id, forward: true) == a.id)
        #expect(tabs.destination(from: a.id, forward: false) == d.id)
        try tabs.togglePin(a.id, in: index)
        try tabs.closeOtherUnpinned(keeping: c.id, in: index)
        #expect(tabs.items.map(\.id) == [a.id,c.id] && tabs.item(a.id)?.pinned == true)
        #expect(try tabs.close(c.id, active: c.id, in: index) == a.id)
        #expect(tabs.reopenCandidate(in: index)?.path == c.id)
        let refresh = ProjectIndex(root: root, entries: [b,c,d])
        tabs.reconcile(in: refresh)
        #expect(tabs.item(a.id)?.available == false && tabs.item(a.id)?.pinned == true)
        #expect(tabs.destination(from: a.id, forward: true) == nil)
        #expect(throws: ProjectProblem.self) { try tabs.close(a.id, active: a.id, in: index) }
        #expect(try tabs.close(a.id, active: a.id, in: refresh) == nil)
        #expect(tabs.reopenCandidate(in: refresh)?.path == c.id)
        let otherIndex = ProjectIndex(root: other, entries: [a,b,c,d])
        tabs.reconcile(in: otherIndex)
        #expect(tabs.items.isEmpty && tabs.recentlyClosed.isEmpty)
        #expect(throws: ProjectProblem.self) { try tabs.togglePin(a.id, in: refresh) }
    }
}

@MainActor
struct CodingFileTabsWorkspaceTests {
    private func wait(_ work: CodingWorkspace) async throws {
        for _ in 0..<300 where work.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        try #require(!work.reading)
    }

    @Test func actualTabsReadFreshSourcePreserveLocationsAndNeverRestoreOldBytes() async throws {
        let f = ScratchProject(), g = ScratchProject()
        defer { f.cleanup(); g.cleanup() }
        try f.write("src/One.swift", "line one\nline two\nline three\n")
        try f.write("tests/One.swift", "test one\ntest two\n")
        try f.write("Three.swift", "third file\n")
        try g.write("src/One.swift", "unrelated project\n")
        let work = CodingWorkspace()
        work.open(f.url)
        try await wait(work)
        let index = try #require(work.index)
        let a = try #require(index.entries.first { $0.id == "src/One.swift" })
        let b = try #require(index.entries.first { $0.id == "tests/One.swift" })
        let c = try #require(index.entries.first { $0.id == "Three.swift" })
        work.select(a, line: 2); try await wait(work)
        try work.toggleFileTabPin(a.id, snapshot: index.snapshot)
        work.select(b, line: 1); try await wait(work)
        #expect(work.tabs.items.map(\.id) == [a.id,b.id] && work.tabs.item(a.id)?.pinned == true)
        try f.write(a.id, "line one updated\nline two updated\nline three\n")
        try work.switchFileTab(forward: false, snapshot: index.snapshot)
        try await wait(work)
        #expect(work.file?.text.contains("updated") == true && work.file?.id == a.id && work.line == 2)
        try work.closeFileTab(a.id, snapshot: index.snapshot)
        try await wait(work)
        #expect(work.file?.id == b.id && work.tabs.item(a.id) == nil && work.canReopenFileTab)
        try f.write(a.id, "new version one\nnew version two\n")
        try work.reopenLastFileTab(snapshot: index.snapshot)
        try await wait(work)
        #expect(work.file?.text.contains("new version") == true && work.file?.id == a.id && work.line == 2)
        #expect(work.tabs.item(a.id)?.pinned == false && !work.canReopenFileTab)
        let old = CodingSourceVersion(try index.root.read(c.id))
        try f.write(c.id, "different third file\n")
        work.select(c, expectedVersion: old); try await wait(work)
        #expect(work.issue != nil && work.tabs.item(c.id) == nil)
        try work.openFileTab(a.id, snapshot: index.snapshot); try await wait(work)
        try FileManager.default.removeItem(at: f.url.appendingPathComponent(b.id))
        work.refresh(); try await wait(work)
        let refreshed = try #require(work.index)
        #expect(work.tabs.item(b.id)?.available == false && work.tabs.item(a.id)?.available == true)
        #expect(throws: ProjectProblem.self) { try work.openFileTab(b.id, snapshot: index.snapshot) }
        #expect(throws: ProjectProblem.self) { try work.openFileTab(b.id, snapshot: refreshed.snapshot) }
        try work.closeFileTab(b.id, snapshot: refreshed.snapshot)
        #expect(work.tabs.items.map(\.id) == [a.id] && work.file?.id == a.id)
        work.open(g.url); try await wait(work)
        #expect(work.tabs.items.isEmpty && work.tabs.recentlyClosed.isEmpty)
    }
}
