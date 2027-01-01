import AppKit
import SwiftUI
import Testing
import UserNotifications
@testable import ChipmunkApp

@MainActor
private final class LayoutNoticeCenter: ScheduleNoticeCenter {
    func authorization() async -> UNAuthorizationStatus { .notDetermined }
    func requestAuthorization() async throws -> Bool { false }
    func add(_ notice: ScheduleNotice) async throws {}
    func clear(prefix: String) async {}
    func clear(id: String) {}
}

@MainActor
struct HourSprintLayoutTests {
    private static var retainedWindows: [NSWindow] = []

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_HOUR_SPRINT_LAYOUT"] == "1"))
    func nativeActivitySchedulerAndParallelPlanAreReadableInBothAppearances() async throws {
        _ = NSApplication.shared
        let f = await WorkspaceModelFixture(persistWorkspace: true)
        defer { f.cleanup() }
        let model = f.model
        let task = model.schedule.draft(model: model, prompt: "Synthetic daily check", title: "Morning release review")
        #expect(model.schedule.save(task))
        #expect(model.schedule.run(task.id, using: model))
        try await f.finish()
        model.miniChips.draft = "@Scout synthetic plan"
        try model.miniChips.send(using: model)
        try await f.finish()
        model.scratch.document = "synthetic draft"
        model.scratch.selection = NSRange(location: 0, length: 9)
        model.scratch.instruction = "Uppercase"
        model.scratch.propose(window: 3, model: model)
        let relay = MiniChip(name: "Relay", role: "Coordinator")
        try model.miniChips.save(relay)
        let plan = MiniTaskPlan(contributors: model.miniChips.members.prefix(2).map(\.id), synthesizer: relay.id, execution: .two)
        let notices = ScheduleNotifications(directory: f.directory.appendingPathComponent("fixture-notices"), center: LayoutNoticeCenter())
        let out = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/out/hour-sprint-review")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let panels: [(String, CGFloat, CGFloat, AnyView)] = [
            ("activity", 820, 560, AnyView(WorkspaceActivityView(model: model, back: {}, navigate: { _ in true }))),
            ("schedule-control", 480, 435, AnyView(ScheduleQueueControlView(book: model.schedule, model: model))),
            ("schedule-notifications", 480, 460, AnyView(ScheduleNotificationsView(notifications: notices))),
            ("parallel-team-plan", 520, 560, AnyView(MiniTaskPlanEditor(members: model.miniChips.members, existing: plan,
                                                                      allowsParallel: true, apply: { _ in }))),
            ("local-discovery", 545, 390, AnyView(LocalServerDiscoveryView(selectionLabel: { _ in "Use address" }, select: { _ in }))),
            ("activity-snapshot", 710, 490, AnyView(WorkspaceActivityDigestView(
                request: WorkspaceActivityDigestRequest(rows: WorkspaceActivitySnapshot(model: model).entries, at: Date(), model: model),
                model: model, openChip: {})))
        ]
        let before = model.usage.snapshot().day.requests
        for (name, width, height, inner) in panels {
            for scheme in [ColorScheme.light, .dark] {
                let view = inner.frame(width: width, height: height)
                    .background(WorkspaceBackground()).environment(\.colorScheme, scheme)
                let host = NSHostingView(rootView: view)
                let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: width, height: height),
                                      styleMask: .borderless, backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                window.contentView = host; window.orderBack(nil)
                try await Task.sleep(for: .milliseconds(250))
                host.layoutSubtreeIfNeeded()
                let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let png = try #require(bitmap.representation(using: .png, properties: [:]))
                #expect(bitmap.pixelsWide >= Int(width) && bitmap.pixelsHigh >= Int(height))
                try png.write(to: out.appendingPathComponent(name + (scheme == .dark ? "-dark.png" : "-light.png")))
                window.orderOut(nil); Self.retainedWindows.append(window)
            }
        }
        #expect(model.usage.snapshot().day.requests == before)
        #expect(notices.mode == .off)
    }
}
