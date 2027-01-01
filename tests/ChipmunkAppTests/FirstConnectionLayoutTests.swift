import AppKit
import SwiftUI
import Testing
import ChipmunkCore
@testable import ChipmunkApp

/// Render the actual onboarding views with deterministic availability and
/// isolated model data. No external providers, real library or app settings.
@MainActor
struct FirstConnectionLayoutTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_POLISH_LAYOUT"] == "1"))
    func renderGuideAndReadinessAtWideAndCompactWidths() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = ChatViewModel(store: SessionStore(directory: directory), autoLoad: false)
        let destination = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".build/out/workspace-review")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)

        let states: [(String, FirstConnectionAvailability)] = [("ready", .ready), ("unsupported", .needsDevice),
                                                                ("enablement", .needsEnablement)]
        for (name, availability) in states {
            for width in [380, 580] {
                for scheme in [ColorScheme.light, .dark] {
                    let content = VStack(spacing: 10) {
                        FirstConnection(model: model, setup: {}, join: {}, availabilityOverride: availability)
                        WorkspaceReadinessView(model: model, setup: {}, open: { _ in })
                    }
                    .padding(12).frame(width: CGFloat(width))
                    .background(WorkspaceBackground()).environment(\.colorScheme, scheme)
                    let renderer = ImageRenderer(content: content)
                    renderer.scale = 1
                    let image = try #require(renderer.nsImage)
                    let tiff = try #require(image.tiffRepresentation)
                    let bitmap = try #require(NSBitmapImageRep(data: tiff))
                    #expect(bitmap.pixelsWide == width)
                    // Explicit local-server discovery adds one compact
                    // action row in unavailable states. Earlier full native
                    // renders were 521/531 at 380 and 489/499 at 580; keep
                    // content intrinsically sized and bounded, and verify
                    // the actual compact welcome scroll separately below.
                    let maximum = width == 380 ? 540 : 505
                    #expect((180...maximum).contains(bitmap.pixelsHigh))
                    let png = try #require(bitmap.representation(using: .png, properties: [:]))
                    try png.write(to: destination.appendingPathComponent("first-connection-\(name)-\(width)-\(scheme == .dark ? "dark" : "light").png"))
                }
            }
        }
    }


    private static var retainedWindows: [NSWindow] = []

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_POLISH_LAYOUT"] == "1"))
    func actualCompactWelcomeRetainsARealScrollableParent() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = ChatViewModel(store: SessionStore(directory: directory), autoLoad: false)
        let width: CGFloat = 740, height: CGFloat = 430
        let hosted = NSHostingView(rootView: ContentView(viewModel: model, page: .chat, open: { _ in }, newChat: { _ in }) { EmptyView() }
            .frame(width: width, height: height).environment(\.workspaceTheme, WorkspaceTheme.chipmunk)
            .background(WorkspaceBackground()))
        let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: width, height: height),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = hosted; window.orderBack(nil)
        defer { window.orderOut(nil); Self.retainedWindows.append(window) }
        try await Task.sleep(nanoseconds: 350_000_000)
        hosted.layoutSubtreeIfNeeded()
        func scrolls(_ view: NSView) -> [NSScrollView] {
            (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrolls)
        }
        let candidates = scrolls(hosted)
        let candidate = candidates.first { scroll in
            let documentHeight: CGFloat = scroll.documentView?.frame.height ?? 0
            return scroll.frame.width > 300 && documentHeight > scroll.contentSize.height + 10
        }
        let actual = try #require(candidate)
        #expect(actual.contentSize.height < (actual.documentView?.frame.height ?? 0))
        #expect(!model.isGenerating && model.endpoint == nil)
    }
}
