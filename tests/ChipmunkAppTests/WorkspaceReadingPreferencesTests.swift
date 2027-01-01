import AppKit
import SwiftUI
import Testing
@testable import ChipmunkApp

@MainActor
struct WorkspaceReadingPreferencesTests {
    private static var retainedWindows: [NSWindow] = []

    @Test func readableRangeAndIsolatedPreferencesDoNotTouchContent() throws {
        let name = "ReadingFixture-" + UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: name))
        defer { prefs.removePersistentDomain(forName: name) }
        let size = AppStorage(wrappedValue: WorkspaceReadingSize.standard, WorkspaceReadingSize.key, store: prefs)
        let width = AppStorage(wrappedValue: WorkspaceReadingWidth.standard, WorkspaceReadingWidth.key, store: prefs)
        #expect(size.wrappedValue.pointSize == 15 && width.wrappedValue.column == 760)
        size.wrappedValue = .extraLarge; width.wrappedValue = .wide
        #expect(AppStorage(wrappedValue: WorkspaceReadingSize.standard, WorkspaceReadingSize.key, store: prefs).wrappedValue == .extraLarge)
        #expect(AppStorage(wrappedValue: WorkspaceReadingWidth.standard, WorkspaceReadingWidth.key, store: prefs).wrappedValue == .wide)
        #expect(WorkspaceReadingSize.compact.pointSize < WorkspaceReadingSize.standard.pointSize)
        #expect(WorkspaceReadingSize.extraLarge.scale > 1)
        #expect(WorkspaceReadingWidth.wide.userBubble < WorkspaceReadingWidth.wide.column)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_HOUR_SPRINT_LAYOUT"] == "1"))
    func actualMarkdownLayoutGrowsWithPreferenceAndPreservesRawSource() async throws {
        let name = "ReadingRender-" + UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: name))
        defer { prefs.removePersistentDomain(forName: name) }
        let original = """
            ## Clear reading
            Compare a repeatable task with the same inputs and check both correctness and runtime. The exact stored source remains unchanged.

            - First item
            - Second item

            `foo()` and $x^2$ are still displayed as code and math.
            """
        var measured = [CGFloat]()
        let out = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/out/hour-sprint-review")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        for selected in [WorkspaceReadingSize.compact, .extraLarge] {
            prefs.set(selected.rawValue, forKey: WorkspaceReadingSize.key)
            let view = MarkdownView(content: original)
                .padding(16).frame(width: 360, alignment: .leading)
                .background(WorkspaceBackground()).environment(\.colorScheme, .light).defaultAppStorage(prefs)
            let host = NSHostingView(rootView: view)
            let size = host.fittingSize
            measured.append(size.height)
            let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 360, height: size.height),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.appearance = NSAppearance(named: .aqua)
            window.contentView = host; window.orderBack(nil)
            try await Task.sleep(for: .milliseconds(200))
            host.layoutSubtreeIfNeeded()
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: out.appendingPathComponent(selected == .compact ? "reading-compact.png" : "reading-extra-large.png"))
            window.orderOut(nil); Self.retainedWindows.append(window)
        }
        #expect(measured.count == 2)
        #expect(measured[1] > measured[0] + 10)
        #expect(original.contains("$x^2$"))
    }
}
