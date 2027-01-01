import AppKit
import SwiftUI
import Testing
@testable import ChipmunkApp
import ChipmunkCore

/// Temporary design-comparison captures: the CURRENT (working-tree) model
/// picker's three elements — model button, effort panel, model list — under
/// the same conditions as the prev-era showcase, for side-by-side review.
private let catalogJSON = """
{"data":[
    {"id":"Huihui-Qwen3.5-4B-Claude-4.6-Opus-abliterated-4bit",
     "reasoning_effort_levels":["low","medium","xhigh"],
     "default_reasoning_effort":"low"},
    {"id":"Huihui-Qwen3.5-4B-Claude-4.6-Opus-abliterated-8bit"},
    {"id":"Chip-Rehearsal-Alt"}
]}
"""

private final class CatalogStub: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(catalogJSON.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

struct ZZDesignCompareTests {
    private static var leakedWindows: [NSWindow] = []

    @MainActor
    private func click(_ window: NSWindow, at point: CGPoint) {
        for type in [NSEvent.EventType.leftMouseDown, NSEvent.EventType.leftMouseUp] {
            guard let event = NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1
            ) else { continue }
            window.sendEvent(event)
        }
    }

    @MainActor
    private func capture(region: NSRect, to path: String) {
        let screenH = NSScreen.main?.frame.height ?? 0
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        task.arguments = [
            "-x", "-o",
            "-R", "\(Int(region.minX)),\(Int(screenH - region.maxY)),\(Int(region.width)),\(Int(region.height))",
            path,
        ]
        try? task.run()
        task.waitUntilExit()
        print("ZZ captured \(path) exit=\(task.terminationStatus) region=\(region)")
    }

    /// Captures only this window's own content — no other app's windows
    /// composite over it, whatever the screen ordering.
    @MainActor
    private func captureWindow(_ window: NSWindow, to path: String) {
        guard let cg = CGWindowListCreateImage(.null, .optionIncludingWindow,
                                               UInt32(window.windowNumber), [.boundsIgnoreFraming]) else {
            Issue.record("window capture failed for \(path)")
            return
        }
        let rep = NSBitmapImageRep(cgImage: cg)
        guard let png = rep.representation(using: .png, properties: [:]) else {
            Issue.record("window capture failed for \(path)")
            return
        }
        try? png.write(to: URL(fileURLWithPath: path))
        print("ZZ captured \(path) \(rep.pixelsWide)x\(rep.pixelsHigh) window-only")
    }

    @MainActor
    private func popovers(excluding excluded: [NSWindow]) -> [NSWindow] {
        NSApp.windows.filter { candidate in
            !excluded.contains(where: { $0 === candidate })
                && candidate.isVisible
                && candidate.contentView != nil
                && candidate.styleMask.contains(.borderless)
        }
    }

    /// The rehearsal app's window otherwise composites over these captures.
    @MainActor
    private func hideRehearsalApps() {
        for running in NSWorkspace.shared.runningApplications
        where running.bundleURL?.path.contains("ChipmunkRehearsal") == true {
            running.hide()
        }
    }

    @MainActor
    private func raise(_ window: NSWindow) {
        NSApplication.shared.activate(ignoringOtherApps: true)
        window.orderFrontRegardless()
    }

    @MainActor
    @Test func captureCurrentButtonPanelAndList() async throws {
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.appearance = NSAppearance(named: .aqua)
        hideRehearsalApps()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = ChatViewModel(store: SessionStore(directory: directory), autoLoad: false)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CatalogStub.self]
        let session = URLSession(configuration: config)
        await model.applyEndpoint(LocalAPIEndpoint("http://localhost:1234/picker"), session: session)
        session.invalidateAndCancel()
        print("ZZ selected=\(model.selectedModel) effort=\(model.selectedEffort ?? "nil") levels=\(model.selectedModelInfo?.effortLevels ?? [])")

        let hosting = NSHostingView(rootView: ZStack {
            Color.white
            ModelControl(model: model).frame(width: 1920, height: 500)
        })
        let window = NSWindow(contentRect: NSRect(x: 0, y: 160, width: 1920, height: 500),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .aqua)
        window.backgroundColor = .white
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate(ignoringOtherApps: true)
        try await Task.sleep(nanoseconds: 500_000_000)

        // 1. The model button, collapsed.
        captureWindow(window, to: "/tmp/design-compare/cur-button-raw.png")

        // 2. Open the effort panel.
        click(window, at: CGPoint(x: 960, y: 250))
        try await Task.sleep(nanoseconds: 800_000_000)
        let panel = try #require(popovers(excluding: [window]).first, "no panel popover")
        panel.appearance = NSAppearance(named: .aqua)
        try await Task.sleep(nanoseconds: 400_000_000)
        print("ZZ panel frame=\(panel.frame)")
        raise(panel)
        capture(region: panel.frame, to: "/tmp/design-compare/cur-panel.png")

        // 3. Open the model list from the panel's model row.
        click(panel, at: CGPoint(x: panel.frame.width / 2, y: panel.frame.height - 28))
        try await Task.sleep(nanoseconds: 800_000_000)
        let list = try #require(popovers(excluding: [window, panel]).first, "no list popover")
        list.appearance = NSAppearance(named: .aqua)
        try await Task.sleep(nanoseconds: 400_000_000)
        print("ZZ list frame=\(list.frame)")
        raise(list)
        capture(region: list.frame, to: "/tmp/design-compare/cur-list.png")

        window.close()
        Self.leakedWindows.append(window)
    }
}
