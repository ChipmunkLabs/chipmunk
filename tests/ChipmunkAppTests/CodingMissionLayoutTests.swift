import AppKit
import SwiftUI
import Testing
@testable import ChipmunkApp

@MainActor struct CodingMissionLayoutTests {
    private static var retainedWindows: [NSWindow] = []

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_HOUR_SPRINT_LAYOUT"] == "1"))
    func nativeMissionWithHistoricalLinkRendersLightAndDarkWithoutOpeningTasks() async throws {
        _ = NSApplication.shared
        let disk = ScratchProject(), workspace = await WorkspaceModelFixture(persistWorkspace: true)
        defer { disk.cleanup(); workspace.cleanup() }
        try disk.write("Sources/Arithmetic.swift", "func add(_ x: Int, _ y: Int) -> Int { x + y }\n")
        try disk.write("Tests/ArithmeticTests.swift", "// synthetic fixture\n")
        let model = workspace.model, work = model.coding
        work.open(disk.url)
        for _ in 0..<300 where work.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        let index = try #require(work.index), root = index.root
        let store = CodingMissionStore(directory: nil)
        let history = CodingWorkflowRecovery(directory: nil)
        let goal = "Verify arithmetic boundary cases"
        let id = try store.create(root: root, title: "Arithmetic release checks", objective: "Review the core implementation and then run the remaining independent checks.", goals: [goal, "Review edge cases and candidate alternatives", "Confirm final build"])
        let mission = try #require(store.reports(in: root).first)
        let step = mission.steps[0].id
        try store.configure(id, step: step, index: index, goal: goal, paths: ["Sources/Arithmetic.swift"])
        // A prepared but closed synthetic checkpoint is deliberately unconfirmed.
        try disk.write("main.py", "value = 1\n")
        let pythonIndex = ProjectIndex(root: root, entries: [ProjectEntry(id: "main.py"), ProjectEntry(id: "Sources/Arithmetic.swift")])
        let draft = try CodingWorkflowDraft(goal: goal, names: ["Sources/Arithmetic.swift"], index: pythonIndex, runner: .python, filter: "test_arithmetic")
        let record = CodingWorkflowRecoveryRecord(draft: draft, runner: .python, filter: "test_arithmetic")
        try history.begin(record); try history.close(record.id, root: root, completed: false)
        try store.attachGuided(id, step: step, checkpointID: record.id, root: root, history: history)
        #expect(store.reports(in: root).first?.verifiedCount(guided: history.records) == 0)
        let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/out/hour-sprint-review")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for scheme in [ColorScheme.light, .dark] {
            let view = CodingMissionView(model: model, work: work, store: store, history: history, subagents: model.subagentHistory,
                index: index, openGuided: { _ in throw ProjectProblem("Layout must not open Guided") },
                openCandidate: { _ in throw ProjectProblem("Layout must not open candidates") },
                openRecovery: { _ in throw ProjectProblem("Layout must not open recovery") },
                openCandidateHistory: { _,_ in throw ProjectProblem("Layout must not open candidate history") })
                .environment(\.colorScheme, scheme).background(WorkspaceBackground())
            let host = NSHostingView(rootView: view)
            let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 900, height: 680),
                styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            window.contentView = host; window.orderBack(nil)
            defer { window.orderOut(nil); Self.retainedWindows.append(window) }
            try await Task.sleep(for: .milliseconds(250))
            host.layoutSubtreeIfNeeded()
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            #expect(png.count > 10_000 && bitmap.pixelsWide >= 900 && bitmap.pixelsHigh >= 680)
            try png.write(to: output.appendingPathComponent("coding-mission-\(scheme == .dark ? "dark" : "light").png"))
        }
        #expect(!model.projectActions.busy && model.projectActions.pending == nil)
    }
}
