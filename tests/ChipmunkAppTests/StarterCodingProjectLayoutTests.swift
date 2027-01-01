import AppKit
import SwiftUI
import Testing
@testable import ChipmunkApp

@MainActor
struct StarterCodingProjectLayoutTests {
    private static var retainedWindows: [NSWindow] = []

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_CODING_NAV_LAYOUT"] == "1"))
    func nativeEmptyCodeAndExactStarterReviewBothAppearancesWithoutCreation() async throws {
        _ = NSApplication.shared
        let f = ScratchProject(), fixture = await WorkspaceModelFixture(persistWorkspace: true)
        defer { f.cleanup(); fixture.cleanup() }
        try f.write("parent-marker.txt", "fixture")
        let plan = try StarterCodingProject(parent: f.url), model = fixture.model
        let before = model.usage.snapshot().day.requests
        let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/out/coding-nav-review")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        #expect(!FileManager.default.fileExists(atPath: plan.destination.path))
        for scheme in [ColorScheme.light, .dark] {
            for (name, width, height, panel) in [
                ("code-welcome", CGFloat(540), CGFloat(620), AnyView(CodeWorkspaceView(model: model, work: model.coding, actions: model.projectActions, back: {}))),
                ("practice-picker", CGFloat(730), CGFloat(540), AnyView(StarterCodingProjectView(model: model) { _, _ in
                    Issue.record("Rendering the picker must not create or open a project.")
                })),
                ("starter-review", CGFloat(730), CGFloat(540), AnyView(StarterCodingProjectView(model: model, initialPlan: plan) { _, _ in
                    Issue.record("Rendering the starter review must not create or open a project.")
                }))
            ] {
                try await capture(panel, as: name, width: width, height: height, scheme: scheme, in: output)
            }
        }
        #expect(!FileManager.default.fileExists(atPath: plan.destination.path))
        #expect(model.coding.root == nil && model.projectActions.pending == nil && !model.isGenerating)
        #expect(model.usage.snapshot().day.requests == before)
    }

    private func capture(_ panel: AnyView, as name: String, width: CGFloat, height: CGFloat,
                         scheme: ColorScheme, in output: URL) async throws {
        let hosted = NSHostingView(rootView: panel.frame(width: width, height: height).environment(\.workspaceTheme, WorkspaceTheme.chipmunk)
            .background(WorkspaceBackground()).environment(\.colorScheme, scheme))
        let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: width, height: height),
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
        #expect(bitmap.pixelsWide >= Int(width) && bitmap.pixelsHigh >= Int(height) && png.count > 5_000)
        try png.write(to: output.appendingPathComponent(name + (scheme == .dark ? "-dark.png" : "-light.png")))
    }

    /// Render the native surfaces using a real failing run, a local edit and
    /// a fresh passing run. No model is consulted and no receipt is fabricated.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_CODING_NAV_LAYOUT"] == "1"))
    func practiceRepairNativeSourceAndResultPanels() async throws {
        _ = NSApplication.shared
        let f = ScratchProject(), fixture = await WorkspaceModelFixture(persistWorkspace: true)
        defer { f.cleanup(); fixture.cleanup() }
        let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/out/coding-nav-review")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try f.write("parent-marker.txt", "fixture")
        let example = StarterRepair.pages, model = fixture.model, actions = model.projectActions
        let before = model.usage.snapshot().day.requests
        let root = try StarterCodingProject(parent: f.url, repair: example).create()
        try model.coding.openStarterProject(root, repair: example)
        func settled() async throws -> ProjectIndex {
            for _ in 0..<800 where model.coding.reading || actions.busy { try await Task.sleep(for: .milliseconds(10)) }
            try #require(!model.coding.reading && !actions.busy)
            return try #require(model.coding.index)
        }
        let index = try await settled()
        let draft = try await CodingWorkflowDraft.prepare(goal: example.goal, names: [example.source], index: index,
            runner: .python, filter: example.filter, additionalChecks: [], protectedNames: [example.tests],
            primaryDeclaration: nil, mode: .repair)
        try example.validate(draft, in: index)
        func check() async throws -> CodingWorkflowEvidence {
            try actions.request(.check(draft.command), root: root, session: model.current?.id)
            let id = try #require(actions.pending?.id)
            try #require(await actions.approve(id, model: model))
            _ = try await settled()
            return try #require(CodingWorkflowEvidence.capture(request: id, command: draft.command, events: actions.events,
                status: actions.status, output: actions.output, observation: actions.lastTestObservation, runner: .python))
        }
        let panels: [(String, CGFloat, CGFloat)] = [("compact", 540, 678), ("wide", 945, 673)]
        for scheme in [ColorScheme.light, .dark] {
            for (name, width, height) in panels {
                try await capture(AnyView(ScrollView {
                    CodingReviewedFiles(draft: draft, practice: example).padding(20)
                }), as: "scope-" + name, width: width, height: name == "wide" ? 412 : height, scheme: scheme, in: output)
            }
        }
        let failure = try await check()
        try #require(failure.status == 1 && failure.execution == .positive(3))
        let replacement = """
            def page_count(records, capacity):
                if records < 0 or capacity <= 0:
                    raise ValueError("invalid size")
                return (records + capacity - 1) // capacity

            """
        let plan = try draft.reviewedTransaction([example.source: replacement], index: try await settled(), session: model.current?.id)
        try #require(try await actions.applyBatch(plan, reviewed: [example.source], model: model) == .applied([example.source]))
        let applied = try draft.observedTransactionWrites(plan, records: actions.batchRecords, journalIssue: actions.batchJournalIssue)
        _ = try await settled()
        let verification = try await check()
        try #require(verification.confirmedSuccess && verification.execution == .positive(3))
        try draft.validateVerificationSources(applied: applied)
        let edit = try #require(plan.edits.first)
        for scheme in [ColorScheme.light, .dark] {
            for (name, width, height) in panels {
                let panel = VStack(alignment: .leading, spacing: 14) {
                    CodingResultView(draft: draft, baseline: failure, verification: verification, additional: [], fresh: true, changes: [edit])
                    CodingAppliedDiff(edit: edit, onlyEdit: true)
                    Spacer(minLength: 0)
                }.padding(20)
                try await capture(AnyView(panel), as: "result-" + name, width: width, height: height,
                                  scheme: scheme, in: output)
            }
        }
        try draft.validateVerificationSources(applied: applied)
        #expect(model.usage.snapshot().day.requests == before)
    }

    @Test func verifiedStarterScopeOpensExampleWithoutAutomaticCheckOrInference() async throws {
        let f = ScratchProject(), fixture = await WorkspaceModelFixture(persistWorkspace: true)
        defer { f.cleanup(); fixture.cleanup() }
        try f.write("parent-marker.txt", "fixture")
        let plan = try StarterCodingProject(parent: f.url), model = fixture.model
        let before = model.usage.snapshot().day.requests
        let scope = try plan.create()
        let work = model.coding
        try work.openStarterProject(scope)
        for _ in 0..<300 where work.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        let index = try #require(work.index)
        #expect(index.root == scope && index.entries.map(\.id).sorted() == StarterCodingProject.files.map(\.id).sorted())
        #expect(work.file?.id == "math_demo.py" && work.file?.text.contains("Practice bug") == true)
        #expect(work.tabs.item("math_demo.py") != nil)
        #expect(throws: ProjectProblem.self) { try work.openStarterProject(scope) }
        #expect(model.projectActions.pending == nil && !model.projectActions.busy && model.projectActions.events.isEmpty)
        #expect(model.usage.snapshot().day.requests == before && !model.isGenerating)
    }
}
