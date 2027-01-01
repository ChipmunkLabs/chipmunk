import AppKit
import Foundation
import SwiftUI
import Testing
@testable import ChipmunkApp

@MainActor
struct ProjectCreationTaskBoardTests {
    private static var retainedWindows: [NSWindow] = []

    @Test func creationReceiptActivityAndBoardBindExactRootRecordEventAndSessionWithoutReplay() async throws {
        let f = ScratchProject(), fixture = await WorkspaceModelFixture(persistWorkspace: true)
        defer { f.cleanup(); fixture.cleanup() }
        try f.write("existing.py", "value = 1\n")
        let model = fixture.model, work = model.coding, actions = model.projectActions
        await model.newSession()
        work.open(f.url); try await settled(work)
        let index = try #require(work.index)
        let destination = try await index.reviewNewDestination("created.py")
        let plan = try ProjectNewFilePlan(root: index.root, session: model.current?.id, source: index.snapshot,
            path: "created.py", text: "PRIVATE_FIXTURE_CREATION = 42\n", destinationReceipt: destination)
        guard case .created(let file) = try await actions.createFile(plan, model: model) else {
            throw ProjectProblem("Expected actual synthetic creation receipt")
        }
        try await settled(work)
        let record = try #require(actions.creationRecords.first { $0.id == plan.id })
        let event = try #require(actions.events.first { $0.requestID == plan.id && $0.label == "Applied" })
        #expect(event.transactionRecordID == plan.id && record.written == ProjectSubagentSourceReceipt(file))
        let target = try ProjectActivityRecoveryTarget(event: event, model: model, root: index.root)
        #expect(target.kind == .creation && target.eventID == event.id && target.recordID == plan.id)
        try target.validate(model: model)
        var forged = event; forged.requestID = UUID()
        #expect(ProjectActivityRecoveryTarget.linkedKind(event: forged, model: model, root: index.root) == nil)
        #expect(ProjectActivityRecoveryTarget.linkedKind(event: event, rootIdentity: Data(repeating: 0, count: 32), batches: [], creations: [record]) == nil)
        #expect(ProjectActivityRecoveryTarget.linkedKind(event: event, rootIdentity: index.root.identity, batches: [], creations: [record, record]) == nil)
        let board = ProjectTaskBoardSnapshot(model: model, root: index.root)
        let row = try #require(board.entries.first { $0.id.record == plan.id })
        #expect(row.id.kind == .creation && row.category == .history && row.paths == [file.id])
        #expect(board.rows(query: "PRIVATE_FIXTURE_CREATION", filter: .all).isEmpty)
        let ambiguousBoard = ProjectTaskBoardSnapshot(root: index.root, route: nil, workflows: [], subagents: [], batches: [], creations: [record, record])
        #expect(ambiguousBoard.entries.isEmpty)
        let presentation = try #require(ProjectTaskBoardPresentation(model: model))
        let request = try ProjectTaskBoardRequest(entry: row, presentation: presentation, model: model)
        try request.validate(model: model)
        #expect(actions.pending == nil && !model.isGenerating)
        await model.newSession()
        #expect(throws: ProjectProblem.self) { try target.validate(model: model) }
        #expect(throws: ProjectProblem.self) { try request.validate(model: model) }
        #expect(try index.root.read(file.id).sameVersion(as: file))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_CODING_NAV_LAYOUT"] == "1"))
    func nativeTaskBoardShowsCreationReceiptWithoutInspectingOrRunningAnotherAction() async throws {
        _ = NSApplication.shared
        let f = ScratchProject(), fixture = await WorkspaceModelFixture(persistWorkspace: true)
        defer { f.cleanup(); fixture.cleanup() }
        try f.write("README.md", "Synthetic project")
        let model = fixture.model, work = model.coding, actions = model.projectActions
        work.open(f.url); try await settled(work)
        let index = try #require(work.index)
        let destination = try await index.reviewNewDestination("created.py")
        let plan = try ProjectNewFilePlan(root: index.root, session: model.current?.id, source: index.snapshot,
            path: "created.py", text: "value = 4\n", destinationReceipt: destination)
        guard case .created(let file) = try await actions.createFile(plan, model: model) else { throw ProjectProblem("Creation fixture failed") }
        try await settled(work)
        let presentation = try #require(ProjectTaskBoardPresentation(model: model))
        let before = model.usage.snapshot().day.requests, eventCount = actions.events.count
        var opened = 0
        let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/out/coding-nav-review")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for scheme in [ColorScheme.light, .dark] {
            let hosted = NSHostingView(rootView: ProjectTaskBoardView(model: model, presentation: presentation, open: { _ in opened += 1 })
                .environment(\.workspaceTheme, WorkspaceTheme.chipmunk).background(WorkspaceBackground()).environment(\.colorScheme, scheme))
            let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 840, height: 600), styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            window.contentView = hosted; window.orderBack(nil)
            defer { window.orderOut(nil); Self.retainedWindows.append(window) }
            try await Task.sleep(nanoseconds: 150_000_000); hosted.layoutSubtreeIfNeeded()
            let bitmap = try #require(hosted.bitmapImageRepForCachingDisplay(in: hosted.bounds))
            hosted.cacheDisplay(in: hosted.bounds, to: bitmap)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            #expect(png.count > 5_000 && bitmap.pixelsWide >= 840)
            try png.write(to: output.appendingPathComponent(scheme == .dark ? "task-board-creation-dark.png" : "task-board-creation-light.png"))
        }
        #expect(opened == 0 && actions.events.count == eventCount && actions.pending == nil && model.usage.snapshot().day.requests == before)
        #expect(try index.root.read(file.id).sameVersion(as: file))
    }

    private func settled(_ work: CodingWorkspace) async throws {
        for _ in 0..<500 where work.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        try #require(!work.reading)
    }
}
