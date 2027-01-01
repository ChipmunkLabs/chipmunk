import AppKit
import SwiftUI
import Testing
import ChipmunkCore
@testable import ChipmunkApp

@MainActor
struct ProjectTaskBoardLayoutTests {
    private static var retainedWindows: [NSWindow] = []

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_CODING_NAV_LAYOUT"] == "1"))
    func nativeTaskBoardDisplaysScopedActualArchivesInBothAppearances() async throws {
        _ = NSApplication.shared
        let f = ScratchProject(), fixture = await WorkspaceModelFixture(persistWorkspace: true)
        defer { f.cleanup(); fixture.cleanup() }
        try f.write("src/parser.py", "def parse():\n    return []\n")
        try f.write("tests/test_parser.py", "def test_parse():\n    assert True\n")
        let model = fixture.model, work = model.coding
        work.open(f.url)
        for _ in 0..<300 where work.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        let index = try #require(work.index), endpoint = try #require(model.endpoint)
        let draft = try CodingWorkflowDraft(goal: "Handle an empty parser result without losing records", names: ["src/parser.py"],
                                            index: index, runner: .python, filter: "test_parse")
        let record = CodingWorkflowRecoveryRecord(draft: draft, runner: .python, filter: "test_parse")
        try model.workflowRecovery.begin(record)
        try model.workflowRecovery.checkpoint(record.id, root: index.root, step: .baselineStarted)
        try model.workflowRecovery.checkpoint(record.id, root: index.root, step: .baselineObserved, status: 1, execution: .positive(2))
        try model.workflowRecovery.close(record.id, root: index.root, completed: false)
        let scope = ProjectSubagentScope(root: index.root, endpoint: endpoint)
        let now = Date()
        var report = ProjectSubagentRecord(id: UUID(), scope: scope, created: now, updated: now,
                                          title: "Independent parser review", modelName: "Fixture", brief: "Inspect edge cases",
                                          paths: ["src/parser.py", "tests/test_parser.py"],
                                          results: [.init(role: .investigator), .init(role: .tester)], phase: .working)
        try model.subagentHistory.begin(report)
        report.results[0].state = .complete; report.results[0].text = "Synthetic complete report."
        report.results[1].state = .complete; report.results[1].text = "Synthetic test report."
        report.phase = .finished; report.updated = Date()
        try model.subagentHistory.checkpoint(report)
        let presentation = try #require(ProjectTaskBoardPresentation(model: model))
        let snapshot = ProjectTaskBoardSnapshot(model: model, root: index.root)
        #expect(snapshot.entries.count == 2 && snapshot.entries.first?.category == .attention)
        let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/out/coding-nav-review")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let before = model.usage.snapshot().day.requests
        for scheme in [ColorScheme.light, .dark] {
            let panel = ProjectTaskBoardView(model: model, presentation: presentation) { _ in
                Issue.record("Rendering the task board must not open a saved task.")
            }
            let hosted = NSHostingView(rootView: panel.environment(\.workspaceTheme, WorkspaceTheme.chipmunk)
                .background(WorkspaceBackground()).environment(\.colorScheme, scheme))
            let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 840, height: 600),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            window.contentView = hosted; window.orderBack(nil)
            defer { window.orderOut(nil); Self.retainedWindows.append(window) }
            try await Task.sleep(nanoseconds: 350_000_000)
            hosted.layoutSubtreeIfNeeded()
            let bitmap = try #require(hosted.bitmapImageRepForCachingDisplay(in: hosted.bounds))
            hosted.cacheDisplay(in: hosted.bounds, to: bitmap)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            #expect(bitmap.pixelsWide >= 840 && bitmap.pixelsHigh >= 600 && png.count > 5_000)
            try png.write(to: output.appendingPathComponent("task-board-" + (scheme == .dark ? "dark.png" : "light.png")))
        }
        #expect(model.usage.snapshot().day.requests == before && model.projectActions.pending == nil && !model.isGenerating)
    }
}
