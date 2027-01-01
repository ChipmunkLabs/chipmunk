import AppKit
import Foundation
import SwiftUI
import Testing
@testable import ChipmunkApp

@MainActor struct ProjectCreationRecoveryLayoutTests {
    private static var retainedWindows: [NSWindow] = []

    private func settled(_ model: ChatViewModel) async throws -> ProjectIndex {
        for _ in 0..<400 where model.coding.reading || model.projectActions.busy {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(!model.coding.reading && !model.projectActions.busy)
        return try #require(model.coding.index)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_HOUR_SPRINT_LAYOUT"] == "1"))
    func nativeCreationReceiptModalSelectsExactOlderRecordWithoutInspectingOrWritingInLightAndDark() async throws {
        _ = NSApplication.shared
        let disk = ScratchProject(), fixture = await WorkspaceModelFixture(persistWorkspace: true)
        defer { disk.cleanup(); fixture.cleanup() }
        try disk.write("original.txt", "untouched original\n")
        let model = fixture.model, actions = model.projectActions
        model.coding.open(disk.url)
        var index = try await settled(model)
        var records: [(UUID, ProjectFile)] = []
        for (path, text) in [("first-created.txt", "first exact approved bytes\n"), ("later-created.txt", "later exact approved bytes\n")] {
            let destination = try await index.reviewNewDestination(path)
            let plan = try ProjectNewFilePlan(root: index.root, session: model.current?.id, source: index.snapshot,
                path: path, text: text, destinationReceipt: destination)
            guard case .created(let file) = try await actions.createFile(plan, model: model) else {
                Issue.record("Actual fixture creation was not verified"); return
            }
            records.append((plan.id, file)); index = try await settled(model)
        }
        let target = records[0].0
        #expect(actions.creationRecords.first?.id == records[1].0)
        let beforeRecords = actions.creationRecords, beforeEvents = actions.events.map(\.id)
        let original = try index.root.read("original.txt")
        let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/out/hour-sprint-review")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for scheme in [ColorScheme.light, .dark] {
            let view = ProjectCreationRecoveryView(model: model, actions: actions, work: model.coding, root: index.root, initialRecordID: target)
                .environment(\.colorScheme, scheme).background(WorkspaceBackground())
            let host = NSHostingView(rootView: view)
            let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 790, height: 570),
                styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            window.contentView = host; window.orderBack(nil)
            defer { window.orderOut(nil); Self.retainedWindows.append(window) }
            try await Task.sleep(for: .milliseconds(250)); host.layoutSubtreeIfNeeded()
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            #expect(png.count > 10_000 && bitmap.pixelsWide >= 790 && bitmap.pixelsHigh >= 570)
            try png.write(to: output.appendingPathComponent("creation-recovery-\(scheme == .dark ? "dark" : "light").png"))
        }
        #expect(actions.creationRecords == beforeRecords && actions.events.map(\.id) == beforeEvents)
        #expect(try index.root.read("original.txt").sameVersion(as: original))
        for (_, file) in records { #expect(try index.root.read(file.id).sameVersion(as: file)) }
    }
}
