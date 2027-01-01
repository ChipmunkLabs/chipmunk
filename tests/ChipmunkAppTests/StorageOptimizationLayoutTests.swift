import Foundation
import AppKit
import SwiftUI
import Testing
@testable import ChipmunkApp

@MainActor
struct StorageOptimizationLayoutTests {
    private static var retainedWindows: [NSWindow] = []

    @Test func optimizeSearchFindsStorageAndPreviewRowsMatchOnlyExactRemovedIDs() throws {
        #expect(SettingsSection.matches("optimize library storage").contains(.storage))
        #expect(SettingsSection.matches("artifact versions cleanup").contains(.storage))
        let now = Date(), task = ScheduledPrompt(title: "Synthetic cleanup", prompt: "Synthetic", modelID: "fixture",
            endpoint: "http://localhost:1234/v1", start: now)
        func run(_ days: Double, unread: Bool = false) -> ScheduleRun {
            let at = now.addingTimeInterval(-days * 86_400)
            var result = ScheduleRun(task, scheduledFor: nil, now: at)
            result.finished = at; result.state = .complete; result.unread = unread; result.output = "synthetic"
            return result
        }
        let newest = run(95), eligible = run(100), unread = run(120, unread: true)
        let archive = ScheduleArchive(tasks: [task], runs: [newest, eligible, unread])
        let preview = try StorageCleanupPlan(archive: archive, days: 90, now: now)
        #expect(StorageOptimizationPreview.removedRuns(preview).map(\.id) == [eligible.id])
        #expect(preview.before == archive && preview.after.runs.map(\.id) == [newest.id, unread.id])
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_CODING_NAV_LAYOUT"] == "1"))
    func nativeOptimizeEntryAndExactPreviewRenderBothAppearancesAndWidthsWithoutRemovingAnyBytes() async throws {
        _ = NSApplication.shared
        let fixture = await WorkspaceModelFixture(persistWorkspace: true)
        defer { fixture.cleanup() }
        let dir = fixture.directory.appendingPathComponent("storage-review")
        let now = Date(), task = ScheduledPrompt(title: "Synthetic old weekly result", prompt: "Synthetic", modelID: "fixture",
            endpoint: "http://localhost:1234/v1", start: now)
        func run(_ days: Double, unread: Bool = false) -> ScheduleRun {
            let at = now.addingTimeInterval(-days * 86_400)
            var result = ScheduleRun(task, scheduledFor: nil, now: at)
            result.finished = at; result.state = .complete; result.unread = unread
            result.output = String(repeating: "x", count: 256)
            return result
        }
        let archive = ScheduleArchive(tasks: [task], runs: [run(95), run(110), run(130, unread: true)])
        let disk = WorkspaceArchive(directory: dir, filename: "schedule.json")
        try disk.save(archive)
        let book = ScheduleBook(directory: dir)
        let preview = try StorageCleanupPlan(archive: book.archive, days: 90, now: now)
        #expect(preview.count == 1)
        let path = dir.appendingPathComponent("schedule.json"), bytesBefore = try Data(contentsOf: path)
        let usage = fixture.model.usage.snapshot().day.requests
        var entryOpened = 0, refreshes = 0
        let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/out/coding-nav-review")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for scheme in [ColorScheme.light, .dark] {
            for width: CGFloat in [420, 690] {
                let panels: [(String, CGFloat, AnyView)] = [
                    ("entry", 220, AnyView(StorageOptimizationEntry(enabled: true, open: { entryOpened += 1 }).padding(12))),
                    ("sheet", 660, AnyView(StorageOptimizationSheet(model: fixture.model, schedule: book,
                        libraryLabel: "Synthetic test library", initialPlan: preview, refreshed: { refreshes += 1 })))
                ]
                for (name, height, pane) in panels {
                    let hosted = NSHostingView(rootView: pane.frame(width: width, height: height)
                        .environment(\.workspaceTheme, WorkspaceTheme.chipmunk)
                        .environment(\.colorScheme, scheme).background(WorkspaceBackground()))
                    let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: width, height: height),
                                          styleMask: .borderless, backing: .buffered, defer: false)
                    window.isReleasedWhenClosed = false; window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                    window.contentView = hosted; window.orderBack(nil)
                    defer { window.orderOut(nil); Self.retainedWindows.append(window) }
                    try await Task.sleep(nanoseconds: 250_000_000)
                    hosted.layoutSubtreeIfNeeded()
                    let bitmap = try #require(hosted.bitmapImageRepForCachingDisplay(in: hosted.bounds))
                    hosted.cacheDisplay(in: hosted.bounds, to: bitmap)
                    let png = try #require(bitmap.representation(using: .png, properties: [:]))
                    #expect(png.count > 5_000)
                    try png.write(to: output.appendingPathComponent("storage-optimize-\(name)-\(Int(width))-\(scheme == .dark ? "dark" : "light").png"))
                }
            }
        }
        #expect(entryOpened == 0 && refreshes == 0 && book.archive == archive)
        #expect(try Data(contentsOf: path) == bytesBefore)
        #expect(fixture.model.usage.snapshot().day.requests == usage)
    }
}
