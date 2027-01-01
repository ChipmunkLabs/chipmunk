import Foundation
import Testing
@testable import ChipmunkApp

@MainActor
struct CodingExactReaderPathTests {
    private let composed = "Café.swift"
    private let decomposed = "Cafe\u{301}.swift"

    @Test func quickOpenPreservesVisibleDistinctRawPathsAndCurrentLineCannotAlias() throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        try f.write("marker.txt", "fixture")
        let root = try ProjectFolderScope(f.url)
        #expect(composed == decomposed && !CodingExactPath.same(composed, decomposed))
        let old = ProjectEntry(id: composed), alternative = ProjectEntry(id: decomposed)
        let index = ProjectIndex(root: root, entries: [old, alternative], partial: false)
        let all = try CodingQuickOpen.search("cafe", index: index, recentPaths: [decomposed], currentPath: composed, changedOnly: false)
        #expect(all.hits.count == 2 && Set(all.hits.map(\.pathKey)).count == 2)
        #expect(all.hits.first?.pathKey == CodingExactPath.key(decomposed))
        let line = try CodingQuickOpen.search(":2", index: index, recentPaths: [], currentPath: composed, changedOnly: false)
        let exact = try #require(line.hits.first)
        #expect(line.hits.count == 1 && exact.pathKey == CodingExactPath.key(composed))
        let alias = CodingQuickOpen.Hit(entry: alternative, line: 2, recent: false)
        #expect(!CodingQuickOpen.permitted(alias, in: line, current: index, currentPath: composed))
        #expect(!CodingQuickOpen.permitted(exact, in: line, current: index, currentPath: decomposed))
        #expect(CodingQuickOpen.permitted(exact, in: line, current: index, currentPath: composed))
    }

    @Test func oldTabsAndHistoryCannotAliasNewCurrentSpellingAndWorkingSetUsesExactNames() throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        try f.write("marker.txt", "fixture")
        let root = try ProjectFolderScope(f.url), first = ProjectEntry(id: composed), second = ProjectEntry(id: decomposed)
        let old = ProjectIndex(root: root, entries: [first], partial: false)
        let next = ProjectIndex(root: root, entries: [second], partial: false)
        let a = CodingNavigationTrail.Location(path: composed, line: 3, changes: false)
        let b = CodingNavigationTrail.Location(path: decomposed, line: 3, changes: false)
        #expect(a != b)
        var tabs = CodingFileTabs()
        tabs.reconcile(in: old)
        try tabs.visit(first, location: a, in: old)
        try tabs.togglePin(composed, in: old)
        tabs.reconcile(in: next)
        #expect(tabs.item(composed)?.available == false && tabs.item(composed)?.pinned == true)
        #expect(tabs.item(decomposed) == nil)
        try tabs.visit(second, location: b, in: next)
        #expect(tabs.items.count == 2 && tabs.item(decomposed)?.available == true && tabs.item(composed)?.available == false)
        #expect(tabs.label(try #require(tabs.item(composed))).parent != tabs.label(try #require(tabs.item(decomposed))).parent)
        var history = CodingNavigationTrail()
        history.record(a); history.record(b)
        #expect(history.locations.count == 2 && history.recentPaths.count == 2)
        #expect(history.destination(forward: false, availableExact: [CodingExactPath.key(decomposed)]) == nil)
        #expect(history.destination(forward: false, availableExact: [CodingExactPath.key(composed)]) == 0)
        let choices = CodingWorkingSet.visibleChoices(index: next, selected: [composed], query: "")
        #expect(choices.isEmpty) // cannot show the new spelling as selected
    }

    @Test func sourceVersionDistinctRawRelativePathWithIdenticalMetadataAndBytes() {
        let a = ProjectFile(id: composed, text: "let value = 1\n", device: 1, inode: 2, mode: 33188,
                            modifiedSeconds: 3, modifiedNanos: 4)
        let b = ProjectFile(id: decomposed, text: a.text, device: a.device, inode: a.inode, mode: a.mode,
                            modifiedSeconds: a.modifiedSeconds, modifiedNanos: a.modifiedNanos)
        #expect(CodingSourceVersion(a) != CodingSourceVersion(b))
    }

    @Test func projectSearchResultCannotSubstituteCanonicallyEqualPath() throws {
        let f = ScratchProject(); defer { f.cleanup() }
        try f.write("marker.txt", "fixture")
        let root = try ProjectFolderScope(f.url), entry = ProjectEntry(id: composed), alias = ProjectEntry(id: decomposed)
        let index = ProjectIndex(root: root, entries: [entry, alias], partial: false)
        let file = ProjectFile(id: composed, text: "let value = 1", device: 1, inode: 2, mode: 33188, modifiedSeconds: 3, modifiedNanos: 4)
        let version = CodingSourceVersion(file)
        let original = ProjectNavigationSearch.Hit(entry: entry, line: 1, title: "value", sample: file.text, symbol: nil, version: version)
        let forged = ProjectNavigationSearch.Hit(entry: alias, line: 1, title: "value", sample: file.text, symbol: nil, version: version)
        let results = ProjectNavigationSearch.Results(indexID: index.snapshot, root: root, hits: [original], scannedFiles: 1, partial: false,
            scope: .init(query: "value", mode: .text, changedOnly: false), startFile: 0, endFile: 1, totalFiles: 2,
            readBudgetBytes: file.byteCount, skippedFiles: 0, skippedBefore: 0, indexPartial: false, continuation: nil)
        #expect(original.id == forged.id && original.identityKey != forged.identityKey)
        #expect(ProjectNavigationSearch.permitted(original, in: results, current: index))
        #expect(!ProjectNavigationSearch.permitted(forged, in: results, current: index))
    }

    @Test func actualNormalizationOnlyRenameIfFilesystemPreservesTheNewRawSpellingNeverAutoReopens() async throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        try f.write(composed, "let value = 1\n")
        let work = CodingWorkspace()
        work.open(f.url)
        try await wait { !work.reading && work.index != nil }
        let originalIndex = try #require(work.index), original = try #require(originalIndex.entries.first)
        work.select(original, line: 1)
        try await wait { !work.reading && work.file != nil }
        let originalSpelling = original.id
        let alternate = CodingExactPath.same(originalSpelling, composed) ? decomposed : composed
        let fm = FileManager.default, temp = f.url.appendingPathComponent("temporary.swift")
        try fm.moveItem(at: f.url.appendingPathComponent(originalSpelling), to: temp)
        try fm.moveItem(at: temp, to: f.url.appendingPathComponent(alternate))
        work.refresh()
        try await wait { !work.reading && work.index?.snapshot != originalIndex.snapshot }
        let current = try #require(work.index), renamed = try #require(current.entries.first)
        // Some local volumes canonicalize both spellings. Pure fixtures above
        // always cover distinct raw metadata; this branch tests real rename
        // behavior when the volume actually preserves the new spelling.
        guard !CodingExactPath.same(renamed.id, originalSpelling) else { return }
        #expect(work.file == nil && work.tabs.item(originalSpelling)?.available == false)
        #expect(throws: ProjectProblem.self) { try work.openFileTab(originalSpelling, snapshot: current.snapshot) }
        work.select(renamed)
        try await wait { !work.reading && work.file != nil }
        #expect(CodingExactPath.same(work.file?.id, renamed.id))
    }

    private func wait(_ condition: () -> Bool) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        try #require(condition())
    }
}
