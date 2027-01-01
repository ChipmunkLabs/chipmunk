import AppKit
import SwiftUI
import ChipmunkCore
import Testing
@testable import ChipmunkApp

@MainActor
struct CodingWorkspaceStatusTests {
    @Test func routeReadinessUsesKnownAvailabilityNotFallbackOrReadinessClaim() throws {
        func state(_ endpoint: LocalAPIEndpoint?, connected: Bool, selected: Bool, checking: Bool = false,
                   credential: Bool = false, available: Bool = true, active: Bool = false) -> CodingRouteReadiness {
            .init(endpoint: endpoint, connected: connected, selectedModelAvailable: selected, checking: checking,
                  credentialIssue: credential, appleAvailable: available, activeTask: active)
        }
        let server = try #require(LocalAPIEndpoint("http://localhost:1234/v1"))
        #expect(state(nil, connected: false, selected: false).modelState == .needsModel)
        #expect(state(server, connected: false, selected: true).modelState == .unavailable)
        #expect(state(server, connected: true, selected: false).modelState == .needsModel)
        #expect(state(server, connected: true, selected: true).modelState == .serverSelected)
        #expect(state(server, connected: true, selected: true, active: true).title == "Model in use")
        #expect(state(server, connected: false, selected: false, checking: true).modelState == .checking)
        #expect(state(server, connected: false, selected: false, credential: true).modelState == .credentialBlocked)
        #expect(state(.onDevice, connected: false, selected: true, available: false).modelState == .unavailable)
        #expect(state(.onDevice, connected: true, selected: true, available: true).modelState == .localReady)
        #expect(state(nil, connected: false, selected: false).detail.contains("without a model"))
    }

    @Test func executionDisclosureExplicitlyMatchesActualUnsandboxedRunner() {
        #expect(CodingExecutionSafety.title.localizedCaseInsensitiveContains("not OS-sandboxed"))
        #expect(CodingExecutionSafety.trustedTitle.localizedCaseInsensitiveContains("trusted projects only"))
        #expect(CodingExecutionSafety.detail.contains("Mac account’s permissions"))
        #expect(CodingExecutionSafety.detail.contains("outside this folder") && CodingExecutionSafety.detail.contains("network"))
        #expect(CodingExecutionSafety.limits.contains("own approval") && CodingExecutionSafety.limits.contains("do not isolate"))
    }

    private static var retainedWindows: [NSWindow] = []
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_CODING_NAV_LAYOUT"] == "1"))
    func nativeReadyOfflineAndSafetyPanelsReadableInBothAppearances() async throws {
        _ = NSApplication.shared
        let fixture = await WorkspaceModelFixture()
        defer { fixture.cleanup() }
        let freshDirectory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: freshDirectory) }
        let offline = ChatViewModel(store: SessionStore(directory: freshDirectory), autoLoad: false)
        let destination = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".build/out/coding-nav-review")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        for scheme in [ColorScheme.light, .dark] {
            for (name, width, height, panel) in [
                ("route-ready", CGFloat(880), CGFloat(62), AnyView(CodingWorkspaceStatusBar(model: fixture.model, canChangeModel: true, showModelSettings: {}, showSafety: {}))),
                ("route-offline-narrow", CGFloat(450), CGFloat(92), AnyView(CodingWorkspaceStatusBar(model: offline, canChangeModel: true, showModelSettings: {}, showSafety: {}))),
                ("execution-safety", CGFloat(620), CGFloat(575), AnyView(CodingExecutionSafetyView()))
            ] {
                let hosted = NSHostingView(rootView: panel.frame(width: width, height: height)
                    .environment(\.workspaceTheme, WorkspaceTheme.chipmunk)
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
                #expect(bitmap.pixelsWide >= Int(width) && bitmap.pixelsHigh >= Int(height) && png.count > 2_000)
                try png.write(to: destination.appendingPathComponent(name + (scheme == .dark ? "-dark.png" : "-light.png")))
            }
        }
        #expect(!fixture.model.isGenerating && !offline.isGenerating)
    }
}
