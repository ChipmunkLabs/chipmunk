import AppKit
import SwiftUI
import Testing
@testable import ChipmunkApp

@MainActor
struct ReviewedFileQuestionLayoutTests {
    private static var retainedWindows: [NSWindow] = []

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_CODING_NAV_LAYOUT"] == "1"))
    func actualQuestionSetupAndExactPayloadNativeInBothAppearancesWithoutModelCall() async throws {
        _ = NSApplication.shared
        let f = ScratchProject(), fixture = await WorkspaceModelFixture()
        defer { f.cleanup(); fixture.cleanup() }
        try f.write("Sources/Parser.swift", "func parse(_ text: String) -> [String] {\n    text.split(separator: \";\").map(String.init)\n}\n")
        try f.write("Docs/Parser.md", "Parser assumptions\nBlank input produces no parts.\n")
        try f.write("Excluded.txt", "Unselected fixture text")
        let model = fixture.model, work = model.coding
        model.selectedModel = try #require(model.models.first).name
        work.open(f.url)
        for _ in 0..<500 where work.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        let index = try #require(work.index), selected: Set<String> = ["Sources/Parser.swift", "Docs/Parser.md"]
        let review = try await ReviewedFileQuestion.prepare(question: "Explain how this parser treats blank inputs and separators.",
            names: selected, index: index, session: model.current?.id, endpoint: try #require(model.endpoint),
            model: model.selectedModel, effort: model.selectedEffort, clientID: try #require(model.reviewedLocalClientID))
        #expect(!review.request.prompt.contains("Excluded.txt"))
        let before = model.usage.snapshot().day.requests
        let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/out/coding-nav-review")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for scheme in [ColorScheme.light, .dark] {
            let panels: [(String, AnyView)] = [
                ("setup", AnyView(ProjectQuestionView(model: model, index: index, names: selected))),
                ("payload", AnyView(FileQuestionPayloadPane(value: review, showInstructions: .constant(true), showPayload: .constant(true)).padding(22)))
            ]
            for (name, panel) in panels {
                let width: CGFloat = 740, height: CGFloat = 590
                let hosted = NSHostingView(rootView: panel.frame(width: width, height: height)
                    .environment(\.workspaceTheme, WorkspaceTheme.chipmunk)
                    .background(WorkspaceBackground()).environment(\.colorScheme, scheme))
                let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: width, height: height),
                                      styleMask: .borderless, backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                window.contentView = hosted; window.orderBack(nil)
                defer { window.orderOut(nil); Self.retainedWindows.append(window) }
                try await Task.sleep(nanoseconds: 300_000_000)
                hosted.layoutSubtreeIfNeeded()
                let bitmap = try #require(hosted.bitmapImageRepForCachingDisplay(in: hosted.bounds))
                hosted.cacheDisplay(in: hosted.bounds, to: bitmap)
                let png = try #require(bitmap.representation(using: .png, properties: [:]))
                #expect(bitmap.pixelsWide >= Int(width) && bitmap.pixelsHigh >= Int(height) && png.count > 5_000)
                try png.write(to: output.appendingPathComponent("file-question-" + name + (scheme == .dark ? "-dark.png" : "-light.png")))
            }
        }
        #expect(model.usage.snapshot().day.requests == before && model.projectActions.pending == nil && !model.isGenerating)
    }
}
