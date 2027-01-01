import AppKit
import SwiftUI
import Testing
@testable import ChipmunkApp

/// Opt-in screenshots of native SwiftUI views using disposable synthetic data.
/// Window-local bitmap capture cannot include another application's content.
@Suite(.serialized)
struct ZZPolishRenderTests {
    private static var retainedWindows: [NSWindow] = []

    @MainActor
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_POLISH_RENDER"] == "1"))
    func captureStatsInLightDarkNarrowAndWide() async throws {
        let fixture = await WorkspaceModelFixture(persistWorkspace: true)
        defer { fixture.cleanup() }
        let model = fixture.model
        let usage = model.usage
        let now = Date()
        let records: [(UsageRoute, UsageOutcome, Int?, Int?, TimeInterval)] = [
            (.apple, .completed, nil, nil, 240),
            (.local, .completed, 2_048, 320, 200),
            (.openAI, .completed, 768, 145, 180),
            (.local, .failed, nil, nil, 120),
            (.apple, .cancelled, nil, nil, 60),
            (.anthropic, .completed, 512, 219, 20)
        ]
        for (route, outcome, input, output, ago) in records {
            let start = now.addingTimeInterval(-ago)
            let id = try usage.begin(route: route, now: start)
            usage.finish(id, outcome: outcome, inputTokens: input, outputTokens: output, now: start.addingTimeInterval(3))
        }
        try usage.setDailyRequestCap(records.count)
        let snapshot = usage.snapshot(now: now)
        #expect(snapshot.day.requests == records.count && snapshot.localCapRemaining == 0)
        #expect(snapshot.day.knownInputTokens == 3328 && snapshot.day.unknownInputRequests == 3)
        #expect(snapshot.nextLocalSlotAt != nil)

        let router = WorkspaceRouter()
        router.open(.stats, model: model)
        let suite = "PolishRender-" + UUID().uuidString
        let preferences = try #require(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".build/out/workspace-review", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for (label, scheme, appearance) in [("light", ColorScheme.light, NSAppearance.Name.aqua),
                                            ("dark", ColorScheme.dark, NSAppearance.Name.darkAqua)] {
            for (sizeLabel, width) in [("wide", 1260.0), ("narrow", 800.0)] {
                let view = WorkspaceRoot(model: model, router: router)
                    .defaultAppStorage(preferences).environment(\.colorScheme, scheme)
                try await capture(view, size: NSSize(width: width, height: 820), appearance: appearance,
                                  to: output.appendingPathComponent("polish-stats-\(label)-\(sizeLabel).png"))
            }
            let embedded = ScrollView { UsageStatsView(model: model, ledger: usage, back: {}, embedded: true).padding(18) }
                .background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, scheme)
            try await capture(embedded, size: NSSize(width: 470, height: 730), appearance: appearance,
                              to: output.appendingPathComponent("polish-usage-settings-\(label).png"))
        }
    }

    @MainActor
    private func capture<Content: View>(_ content: Content, size: NSSize, appearance: NSAppearance.Name,
                                       to url: URL) async throws {
        _ = NSApplication.shared
        let rect = NSRect(x: -12000, y: -12000, width: size.width, height: size.height)
        let window = NSWindow(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        let host = NSHostingView(rootView: content.frame(width: size.width, height: size.height))
        window.contentView = host
        window.orderBack(nil)
        defer { window.orderOut(nil); Self.retainedWindows.append(window) }
        try await Task.sleep(nanoseconds: 350_000_000)
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        #expect(bitmap.pixelsWide >= Int(size.width) && bitmap.pixelsHigh >= Int(size.height))
        #expect(png.count > 5_000, "Native view capture must contain actual rendered content")
        try png.write(to: url)
        print("POLISH_RENDER \(url.lastPathComponent) \(bitmap.pixelsWide)x\(bitmap.pixelsHigh) \(png.count) bytes")
    }
}
