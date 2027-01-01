import Foundation
import AppKit
import SwiftUI
import Testing
import ChipmunkCore
@testable import ChipmunkApp

@MainActor
struct ModelDiscoveryStampTests {
    @Test func onlyAnExplicitKnownReadyRowWithNoConfiguredOrSavedRouteOffersConnect() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = ChatViewModel(store: SessionStore(directory: directory), autoLoad: false)
        let known = try #require(LocalServerPreset.allCases.first)
        let ready = LocalServerDiscovery.Item(presetName: known.rawValue, address: known.address, state: .catalog(2))
        let auth = LocalServerDiscovery.Item(presetName: known.rawValue, address: known.address, state: .authRequired)
        let unknown = LocalServerDiscovery.Item(presetName: "Unknown", address: "http://127.0.0.1:65534/v1", state: .catalog(1))
        let refused = LocalServerDiscovery.Item(presetName: known.rawValue, address: known.address, state: .redirect)
        let fresh = ModelDiscoveryStamp(model: model)
        #expect(fresh.current(model: model))
        let expected = try #require(LocalAPIEndpoint(known.address))
        #expect(fresh.selection(ready) == .connect(expected))
        #expect(fresh.selection(auth) == .settings(known.address))
        #expect(fresh.selection(unknown) == nil && fresh.selection(refused) == nil)
        #expect(model.endpoint == nil && !model.isGenerating)

        let fixture = await WorkspaceModelFixture()
        defer { fixture.cleanup() }
        let existing = ModelDiscoveryStamp(model: fixture.model)
        #expect(existing.current(model: fixture.model))
        #expect(existing.selection(ready) == .settings(known.address))
        let alternate = try #require(fixture.model.models.first(where: { $0.name != fixture.model.selectedModel }))
        fixture.model.selectedModel = alternate.name
        #expect(!existing.current(model: fixture.model))
        #expect(!fixture.model.isGenerating)
    }

    private static var retainedWindows: [NSWindow] = []
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_CODING_NAV_LAYOUT"] == "1"))
    func nativePickerSetupRowsFitNarrowPopoverBothAppearancesWithoutProbing() async throws {
        _ = NSApplication.shared
        let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/out/coding-nav-review")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        var chosen = 0
        for scheme in [ColorScheme.light, .dark] {
            let width: CGFloat = 290, height: CGFloat = 105
            let panel = ModelControlSetupRows(enabled: true, settings: { chosen += 1 }, discover: { chosen += 1 }).padding(12)
            let hosted = NSHostingView(rootView: panel.frame(width: width, height: height)
                .environment(\.workspaceTheme, WorkspaceTheme.chipmunk)
                .background(WorkspaceBackground()).environment(\.colorScheme, scheme))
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
            #expect(png.count > 2_000)
            try png.write(to: output.appendingPathComponent("model-picker-setup-" + (scheme == .dark ? "dark" : "light") + ".png"))
        }
        #expect(chosen == 0)
    }
}
