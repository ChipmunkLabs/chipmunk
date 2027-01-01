import Foundation
import Testing
@testable import ChipmunkApp

@MainActor
struct CodingCommandPaletteTests {
    @Test func catalogPreservesEveryWorkspaceCommandAndContextualSetup() {
        let context = CodingPaletteContext(hasIndex: true, hasSource: true, outlineAvailable: true,
                                           hasGit: true, sourcePreparationOK: true, hasProblems: true,
                                           canBack: true, canForward: true, hasTab: true, canPinTab: true,
                                           canPreviousTab: true, canNextTab: true, canReopenTab: true)
        let rows = PaletteCatalog.rows(context: context, workspaceBlocked: false, streaming: false, codeFirst: true)
        #expect(rows.count == WorkspaceCommand.allCases.count + CodingPaletteAction.allCases.count)
        #expect(Set(rows.map(\.id)).count == rows.count)
        #expect(rows.allSatisfy { $0.disabledReason == nil })
        #expect(rows.first?.id == .code(.quickOpen))
        #expect(PaletteCatalog.search(rows, query: " /QUICK open ", category: .all).first?.id == .code(.quickOpen))
        #expect(PaletteCatalog.search(rows, query: "grep", category: .code).first?.id == .code(.projectSearch))
        #expect(PaletteCatalog.search(rows, query: "run check", category: .code).first?.id == .code(.chooseChecks))
        #expect(PaletteCatalog.search(rows, query: "gtln", category: .code).first?.id == .code(.goToLine))
        #expect(PaletteCatalog.search(rows, query: "test", category: .templates).first?.id == .workspace(.tests))
        #expect(PaletteCatalog.search(rows, query: "qqqxxxyyy", category: .all).isEmpty)
        #expect(PaletteCatalog.search(rows, query: "", category: .workspace).allSatisfy { $0.category == .workspace })
    }

    @Test func exactDisabledActionRemainsVisibleAndExplainsPrerequisite() {
        let rows = PaletteCatalog.rows(context: CodingPaletteContext(), workspaceBlocked: false, streaming: true, codeFirst: false)
        let match = PaletteCatalog.search(rows, query: "Quick Open", category: .all).first
        #expect(match?.id == .code(.quickOpen) && match?.disabledReason?.contains("Open a project") == true)
        #expect(rows.first(where: { $0.id == .workspace(.new) })?.disabledReason != nil)
        #expect(rows.first(where: { $0.id == .workspace(.fix) })?.disabledReason != nil)
        #expect(rows.first(where: { $0.id == .workspace(.code) })?.disabledReason == nil)
        let busy = CodingPaletteContext(hasIndex: true, busy: true)
        #expect(busy.reason(for: .codingActivity) == nil)
        #expect(busy.reason(for: .chooseChecks) != nil)
        let review = CodingPaletteContext(hasIndex: true, waiting: true)
        #expect(review.reason(for: .codingActivity) != nil && review.reason(for: .quickOpen) != nil)
        let badSet = CodingPaletteContext(hasIndex: true, sourcePreparationOK: false)
        #expect(badSet.reason(for: .guided) != nil)
        #expect(badSet.reason(for: .workingSet) == nil)
        #expect(badSet.reason(for: .chooseChecks) == nil)
        let modal = CodingPaletteContext(hasIndex: true, surfaceBusy: true)
        #expect(modal.reason(for: .quickOpen) != nil)
    }

    @Test func shortcutLabelsUseActualWorkspaceDestinationsAndCodingBindings() {
        let rows = PaletteCatalog.rows(context: .init(), workspaceBlocked: false, streaming: false, codeFirst: false)
        for (offset, destination) in WorkspaceGuide.destinations.enumerated() {
            #expect(rows.first(where: { $0.id == .workspace(destination) })?.shortcut == "⌘\(offset + 1)")
        }
        #expect(rows.first(where: { $0.id == .code(.sourceFind) })?.shortcut == "⌘F")
        #expect(rows.first(where: { $0.id == .code(.problems) })?.shortcut == "⇧⌘P")
    }
}

@MainActor
struct CodingPaletteRouterTests {
    private func wait(_ work: CodingWorkspace) async throws {
        for _ in 0..<300 where work.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        try #require(!work.reading)
    }

    @Test func windowLocalOneShotHandoffOpensCodeOnlyAfterDismissal() async throws {
        let f = ScratchProject(), fixture = await WorkspaceModelFixture(persistWorkspace: true)
        defer { f.cleanup(); fixture.cleanup() }
        try f.write("main.swift", "let a = 1")
        let model = fixture.model, work = model.coding
        work.open(f.url)
        try await wait(work)
        let router = WorkspaceRouter(), other = WorkspaceRouter()
        let before = model.usage.snapshot().day.requests
        let beforeDraft = model.draftPrompt
        #expect(throws: ProjectProblem.self) { try router.stageCodePaletteAction(.quickOpen, model: model) }
        router.showingCommands = true
        try router.stageCodePaletteAction(.quickOpen, model: model)
        #expect(router.page == .chat && router.codePaletteRequest == nil)
        #expect(throws: ProjectProblem.self) { try router.stageCodePaletteAction(.guided, model: model) }
        router.showingCommands = false
        router.finishCodePaletteHandoff(model: model)
        let request = try #require(router.codePaletteRequest)
        try request.validate(model: model)
        #expect(request.action == .quickOpen && router.page == .code)
        #expect(other.page == .chat && other.codePaletteRequest == nil)
        #expect(!router.consumeCodePaletteRequest(UUID()))
        #expect(router.consumeCodePaletteRequest(request.id))
        #expect(!router.consumeCodePaletteRequest(request.id))
        router.finishCodePaletteHandoff(model: model)
        #expect(router.codePaletteRequest == nil)
        #expect(model.projectActions.pending == nil && model.draftPrompt == beforeDraft)
        #expect(model.usage.snapshot().day.requests == before && !model.isGenerating)
    }

    @Test func dismissalRejectsChangedIndexOrPreparedSourceSet() async throws {
        let f = ScratchProject(), fixture = await WorkspaceModelFixture(persistWorkspace: true)
        defer { f.cleanup(); fixture.cleanup() }
        try f.write("main.swift", "let a = 1")
        let model = fixture.model, work = model.coding, router = WorkspaceRouter()
        work.open(f.url)
        try await wait(work)
        router.showingCommands = true
        try router.stageCodePaletteAction(.guided, model: model)
        let index = try #require(work.index)
        try await work.addWorkingPath(try #require(index.entries.first), snapshot: index.snapshot)
        router.showingCommands = false
        router.finishCodePaletteHandoff(model: model)
        #expect(router.codePaletteRequest == nil && router.codePaletteIssue != nil && router.page == .chat)
        router.codePaletteIssue = nil; router.showingCommands = true
        try router.stageCodePaletteAction(.quickOpen, model: model)
        work.refresh()
        try await wait(work)
        router.showingCommands = false
        router.finishCodePaletteHandoff(model: model)
        #expect(router.codePaletteRequest == nil && router.codePaletteIssue != nil)
        #expect(model.projectActions.pending == nil)
        router.codePaletteIssue = nil; router.showingCommands = true
        try router.stageCodePaletteAction(.quickOpen, model: model)
        router.open(.artifacts, model: model)
        router.showingCommands = false
        router.finishCodePaletteHandoff(model: model)
        #expect(router.page == .artifacts && router.codePaletteRequest == nil && router.codePaletteIssue != nil)
    }

    @Test func readerStampRejectsAnotherFileSessionAndActiveSetup() async throws {
        let f = ScratchProject(), fixture = await WorkspaceModelFixture(persistWorkspace: true)
        defer { f.cleanup(); fixture.cleanup() }
        try f.write("a.swift", "let a = 1")
        try f.write("b.swift", "let b = 2")
        let model = fixture.model, work = model.coding
        await model.newSession()
        work.open(f.url)
        try await wait(work)
        let index = try #require(work.index)
        let a = try #require(index.entries.first { $0.id == "a.swift" }), b = try #require(index.entries.first { $0.id == "b.swift" })
        work.select(a); try await wait(work)
        let request = try CodingPaletteRequest.capture(.goToLine, model: model)
        try request.validate(model: model)
        #expect(throws: ProjectProblem.self) { try request.validate(model: model, surfaceBusy: true) }
        work.select(b); try await wait(work)
        #expect(throws: ProjectProblem.self) { try request.validate(model: model) }
        let next = try CodingPaletteRequest.capture(.sourceFind, model: model)
        await model.newSession()
        #expect(throws: ProjectProblem.self) { try next.validate(model: model) }
        #expect(model.projectActions.pending == nil)
    }
}
