import Foundation
import Testing
@testable import ChipmunkApp

@MainActor
struct ProjectFreshEligibilityNavigationTests {
    @Test func ignoredAfterIndexCannotOpenOrAppearInSourceAndTestSearch() async throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        try f.write("tracked.py", "def needle_tracked(): pass\n")
        try f.write("test_later_ignored.py", "def test_needle_hidden(): pass\n")
        try f.write("README.md", "local fixture\n")
        _ = try await f.git(["init", "--quiet", "--initial-branch=fixture"])
        _ = try await f.git(["add", "--", "tracked.py"])
        _ = try await f.git(["-c", "user.name=Local fixture", "-c", "user.email=fixture@example.invalid",
                             "commit", "--quiet", "--no-gpg-sign", "-m", "Tracked fixture"])
        let work = CodingWorkspace()
        work.open(f.url)
        try await wait { !work.reading && work.index != nil }
        let index = try #require(work.index)
        let hidden = try #require(index.entries.first { $0.id == "test_later_ignored.py" })
        let tracked = try #require(index.entries.first { $0.id == "tracked.py" })
        let quick = try CodingQuickOpen.search("test_later_ignored", index: index, recentPaths: [], currentPath: nil, changedOnly: false)
        let hit = try #require(quick.hits.first)
        let catalog = try await ProjectTestCatalog.loadReviewed(index: index, scope: .init(path: hidden.id))
        #expect(catalog.entries.map(\.name) == ["test_needle_hidden"])
        try f.write(".gitignore", "test_later_ignored.py\ntracked.py\n")
        // Tracked files remain eligible even if the ignore text now matches.
        try await index.validateCurrentEligibility([tracked])
        await #expect(throws: ProjectProblem.self) { try await index.validateCurrentEligibility([hidden]) }
        await #expect(throws: ProjectProblem.self) { try await work.openQuickFile(hit, results: quick) }
        await #expect(throws: ProjectProblem.self) {
            try await ProjectNavigationSearch.search("needle_hidden", mode: .text, changedOnly: false,
                                                     index: index, path: hidden.id)
        }
        await #expect(throws: ProjectProblem.self) {
            try await ProjectTestCatalog.loadReviewed(index: index, scope: .init(path: hidden.id))
        }
        let safe = try await ProjectNavigationSearch.search("needle_tracked", mode: .symbols,
                                                              changedOnly: false, index: index, path: tracked.id)
        #expect(safe.hits.first?.entry.id == tracked.id)
        work.select(hidden)
        try await wait { !work.reading }
        #expect(work.file == nil && work.issue != nil)
        work.select(tracked)
        try await wait { !work.reading && work.file?.id == tracked.id }
        #expect(work.issue == nil)
    }

    @Test func nestedRepositoryCreatedAfterPlainIndexBlocksSelectedRead() async throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        try f.write("Nested/source.swift", "func localNeedle() {}\n")
        try f.write("Top.swift", "func safe() {}\n")
        let work = CodingWorkspace()
        work.open(f.url)
        try await wait { !work.reading && work.index != nil }
        let index = try #require(work.index)
        let nested = try #require(index.entries.first { $0.id == "Nested/source.swift" })
        try f.write("Nested/.git", "gitdir: unrelated\n")
        await #expect(throws: ProjectProblem.self) { try await index.validateCurrentEligibility([nested]) }
        work.select(nested)
        try await wait { !work.reading }
        #expect(work.file == nil && work.issue != nil)
    }

    @Test func ignoredDisplayedSourceCannotJumpOrReachManualSuggestProvider() async throws {
        let f = ScratchProject(), fixture = await WorkspaceModelFixture()
        defer { f.cleanup(); fixture.cleanup() }
        try f.write("draft.swift", "let original = 1\nlet next = 2\n")
        _ = try await f.git(["init", "--quiet"])
        let model = fixture.model, work = model.coding, actions = model.projectActions
        await model.newSession()
        model.selectedModel = try #require(model.models.first).name
        work.open(f.url)
        try await wait { !work.reading && work.index != nil }
        let index = try #require(work.index)
        let entry = try #require(index.entries.first { $0.id == "draft.swift" })
        work.select(entry)
        try await wait { !work.reading && work.file?.id == entry.id }
        let file = try #require(work.file)
        let jump = CodingGoToLineRequest(snapshot: index.snapshot, version: CodingSourceVersion(file), path: file.id,
                                         lineCount: CodingSourceSearch.lines(file.text).count, initialLine: nil)
        #expect(actions.beginEditing(file, root: index.root, session: model.current?.id))
        actions.instruction = "Change the value"
        let review = try await actions.prepareSuggestion(file, model: model)
        let before = model.usage.snapshot().day.requests
        try f.write(".gitignore", "draft.swift\n")
        await #expect(throws: ProjectProblem.self) { try await work.jumpToLine(jump, line: 2) }
        #expect(work.line == nil && work.file?.sameVersion(as: file) == true)
        actions.suggest(review, model: model)
        try await fixture.finish()
        #expect(!model.isGenerating && !actions.editing && actions.pending == nil && actions.issue != nil)
        #expect(model.usage.snapshot().day.requests == before)
        #expect(try index.root.read(file.id).sameVersion(as: file))
    }

    @Test func staleGitComparisonNeverHidesOtherwiseEligibleExactWorkingSource() async throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        try f.write("source.swift", "let original = 1\n")
        _ = try await f.git(["init", "--quiet"])
        _ = try await f.git(["add", "--", "source.swift"])
        _ = try await f.git(["-c", "user.name=Local fixture", "-c", "user.email=fixture@example.invalid",
                             "commit", "--quiet", "--no-gpg-sign", "-m", "Fixture baseline"])
        try f.write("source.swift", "let original = 2\n")
        let work = CodingWorkspace()
        work.open(f.url)
        try await wait { !work.reading && work.index != nil }
        let index = try #require(work.index)
        let entry = try #require(index.entries.first { $0.id == "source.swift" })
        #expect(entry.change != nil)
        // External index metadata changes after the exact index snapshot.
        // It remains tracked/eligible and source bytes are unchanged.
        _ = try await f.git(["add", "--", "source.swift"])
        work.select(entry, changes: true)
        try await wait { !work.reading }
        #expect(work.file?.text == "let original = 2\n" && work.diff == nil && !work.showDiff)
        #expect(work.issue?.contains("Git diff unavailable") == true)
    }

    private func wait(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        for _ in 0..<750 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        try #require(condition(), "Fresh eligibility source operation did not settle", sourceLocation: sourceLocation)
    }
}
