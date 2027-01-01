import AppKit
import SwiftUI
import Testing
@testable import ChipmunkApp

@MainActor
struct CodingCheckApprovalLayoutTests {
    private static var retainedWindows: [NSWindow] = []

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_CODING_NAV_LAYOUT"] == "1"))
    func actualCheckApprovalRendersLongExactArgumentsWithPinnedFooterAndNeverRunsFromRendering() async throws {
        _ = NSApplication.shared
        let wrapper = ProjectFile(id: "tools/mvnw", text: "#!/bin/sh\n" + (1...90).map { "# synthetic wrapper reviewed row \($0)\n" }.joined(),
                                  device: 1, inode: 2, mode: 33261, modifiedSeconds: 3, modifiedNanos: 4)
        let source = ProjectFile(id: "src/test/java/nested/SomeVeryLongReviewedTestDeclaration.java",
                                 text: "class Example {}", device: 1, inode: 4, mode: 33188, modifiedSeconds: 3, modifiedNanos: 4)
        let root = URL(fileURLWithPath: "/synthetic/Project with spaces and a long folder name")
        let process = ProjectProcess(executable: root.appendingPathComponent(wrapper.id).path,
            arguments: ["-o", "test", "-Dtest=Example#testSelected"], directory: root,
            reviewedWrapper: wrapper, javaHome: "/synthetic/jdk", reviewedCheckSource: source)
        let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/out/coding-nav-review")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        var declines = 0, runs = 0
        for scheme in [ColorScheme.light, .dark] {
            for width: CGFloat in [520, 760] {
                let height: CGFloat = 570
                let view = CodingPendingCheckPanel(process: process, rootPath: root.path, expires: Date().addingTimeInterval(300),
                    scopeBlocked: false, reading: false, validating: false,
                    decline: { declines += 1 }, approve: { runs += 1 }, showInvocation: true)
                let hosted = NSHostingView(rootView: view.padding(22).frame(width: width, height: height)
                    .environment(\.workspaceTheme, WorkspaceTheme.chipmunk)
                    .background(WorkspaceBackground()).environment(\.colorScheme, scheme))
                let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: width, height: height),
                                      styleMask: .titled, backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false; window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                window.contentView = hosted; window.orderBack(nil)
                defer { window.orderOut(nil); Self.retainedWindows.append(window) }
                try await Task.sleep(nanoseconds: 250_000_000)
                hosted.layoutSubtreeIfNeeded()
                try capture(hosted, output: output, name: "check-approval-\(Int(width))-\(scheme == .dark ? "dark" : "light")")
                if let scroll = scrollView(in: hosted), let document = scroll.documentView,
                   document.frame.height > scroll.contentView.bounds.height {
                    // Only the detail region scrolls. The actual warning and
                    // decision controls remain siblings outside this scroll.
                    scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, document.frame.height - scroll.contentView.bounds.height)))
                    scroll.reflectScrolledClipView(scroll.contentView)
                    hosted.layoutSubtreeIfNeeded()
                    try capture(hosted, output: output, name: "check-approval-\(Int(width))-\(scheme == .dark ? "dark" : "light")-scrolled")
                }
                let priorDeclines = declines
                let escape = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero,
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
                    charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
                #expect(hosted.performKeyEquivalent(with: escape))
                for _ in 0..<100 where declines == priorDeclines { try await Task.sleep(nanoseconds: 1_000_000) }
                #expect(runs == 0 && declines == priorDeclines + 1)
            }
        }
        #expect(runs == 0 && declines == 4)
    }

    private func capture<V: View>(_ view: NSHostingView<V>, output: URL, name: String) throws {
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        #expect(png.count > 5_000)
        try png.write(to: output.appendingPathComponent(name + ".png"))
    }
    private func scrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        for subview in view.subviews { if let scroll = scrollView(in: subview) { return scroll } }
        return nil
    }
}
