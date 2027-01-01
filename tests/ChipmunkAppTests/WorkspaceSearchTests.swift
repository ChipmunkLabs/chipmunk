import Foundation
import AppKit
import SwiftUI
import Testing
@testable import ChipmunkApp

@MainActor
struct WorkspaceSearchTests {
    private static var retainedWindows: [NSWindow] = []
    @Test func candidateFindsCaseDiacriticAndReturnsBoundedSnippet() {
        let id = UUID()
        let candidate = WorkspaceSearchCandidate(destination: .artifact(id), scope: .artifacts, title: "Document",
            detail: "Memo", text: [String(repeating: "x", count: 100) + " Résumé plan\n next action " + String(repeating: "z", count: 200)])
        let found = candidate.result(for: "resume")
        #expect(found?.id == .artifact(id))
        #expect(found?.snippet.contains("Résumé") == true)
        #expect((found?.snippet.count ?? 999) <= 146)
        #expect(candidate.result(for: "missing") == nil)
    }

    @Test func realLocalWorkspaceSearchReturnsExactDestinationsNeverCallsModel() async throws {
        let f = await WorkspaceModelFixture(persistWorkspace: true)
        defer { f.cleanup() }
        let m = f.model
        let needle = "workspace synthetic needle"
        await m.newSession()
        let chat = try #require(m.current?.id)
        m.draftPrompt = needle
        m.sendDraft()
        try await f.finish()
        let artifact = try #require(m.artifacts.create(title: "Synthetic artifact", body: needle))
        let task = m.schedule.draft(model: m, prompt: needle, title: "Synthetic scheduled task")
        #expect(m.schedule.save(task))
        m.miniChips.draft = "@Scout " + needle
        try m.miniChips.send(using: m)
        try await f.finish()
        m.chip.draft = needle
        m.sendToChip()
        try await f.finish()
        _ = m.chip.flush()
        let chipID = m.chip.activeThreadID
        if let provider = m.chip.notesProvider {
            #expect(m.chip.savePersonalNotes("hidden preference-only note", for: provider))
        }
        let usage = m.usage.snapshot().day.requests
        let hits = await m.searchWorkspace(needle, scope: .all)
        #expect(hits.contains { if case .chat(let id, _) = $0.destination { return id == chat }; return false })
        #expect(hits.contains { $0.destination == .artifact(artifact) })
        #expect(hits.contains { $0.destination == .scheduleTask(task.id) })
        #expect(hits.contains { $0.destination == .team(MiniChipArchive.teamID) })
        #expect(hits.contains { $0.destination == .chip(chipID) })
        let artifacts = await m.searchWorkspace(needle, scope: .artifacts)
        #expect(artifacts.map(\.destination) == [.artifact(artifact)])
        let notes = await m.searchWorkspace("hidden preference-only note", scope: .chip)
        #expect(notes.isEmpty)
        #expect(m.usage.snapshot().day.requests == usage)
        let router = WorkspaceRouter()
        let hit = try #require(artifacts.first)
        #expect(await router.openSearchResult(hit, model: m))
        #expect(router.page == .artifacts && m.artifacts.selected?.id == artifact)
        let missing = WorkspaceSearchResult(destination: .artifact(UUID()), scope: .artifacts, title: "old", detail: "", snippet: "")
        #expect(!(await router.openSearchResult(missing, model: m)))
        let desired = try #require(hits.first(where: { $0.destination == .scheduleTask(task.id) }))
        #expect(await router.openSearchResult(desired, model: m))
        #expect(router.page == .schedule && router.scheduleLookup == .task(task.id))
    }
    @Test func keyboardSelectionWrapsWithoutChangingWorkspace() {
        let ids = (UUID(), UUID())
        let results = [WorkspaceSearchResult(destination: .artifact(ids.0), scope: .artifacts, title: "A", detail: "", snippet: ""),
                       WorkspaceSearchResult(destination: .artifact(ids.1), scope: .artifacts, title: "B", detail: "", snippet: "")]
        #expect(WorkspaceSearchView.movedSelection(in: results, current: nil, forward: true) == results[0].id)
        #expect(WorkspaceSearchView.movedSelection(in: results, current: results[0].id, forward: false) == results[1].id)
        #expect(WorkspaceSearchView.movedSelection(in: results, current: results[1].id, forward: true) == results[0].id)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_POLISH_RENDER"] == "1"))
    func nativeWorkspaceSearchShowsSyntheticResults() async throws {
        let f = await WorkspaceModelFixture()
        defer { f.cleanup() }
        _ = f.model.artifacts.create(title: "Release checklist fixture", body: "Fixture: verify the archived signature and clean launch.")
        let task = f.model.schedule.draft(model: f.model, prompt: "Review fixture evidence", title: "Daily review fixture")
        #expect(f.model.schedule.save(task))
        let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/out/workspace-review")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for scheme in [ColorScheme.dark, .light] {
            let content = WorkspaceSearchView(model: f.model, initialQuery: "fixture", open: { _ in true })
                .background(WorkspaceBackground()).environment(\.colorScheme, scheme)
            let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 720, height: 530), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            let host = NSHostingView(rootView: content.frame(width: 720, height: 530))
            window.contentView = host; window.orderBack(nil)
            try await Task.sleep(for: .milliseconds(1600))
            host.layoutSubtreeIfNeeded()
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: output.appendingPathComponent("workspace-search-\(scheme == .dark ? "dark" : "light").png"))
            window.orderOut(nil); Self.retainedWindows.append(window)
        }
    }

}
