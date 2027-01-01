import AppKit
import SwiftUI
import Testing
@testable import ChipmunkApp

@MainActor
struct ManualSuggestionReviewTests {
    private static var retainedWindows: [NSWindow] = []

    private func open(_ f: ScratchProject, model: ChatViewModel) async throws -> ProjectFile {
        let work = model.coding
        work.open(f.url)
        for _ in 0..<600 where work.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        let index = try #require(work.index)
        work.select(try #require(index.entries.first))
        for _ in 0..<600 where work.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        return try #require(work.file)
    }

    @Test func exactPromptAndRouteCannotBeRepurposedOrRetriedWithoutFreshReview() async throws {
        let f = ScratchProject(), fixture = await WorkspaceModelFixture()
        defer { f.cleanup(); fixture.cleanup() }
        try f.write("Fixture.swift", "let original = 1\r\n")
        let model = fixture.model, actions = model.projectActions
        model.selectedModel = try #require(model.models.first).name
        let file = try await open(f, model: model), root = try #require(model.coding.root)
        #expect(actions.beginEditing(file, root: root, session: model.current?.id))
        actions.instruction = "  Change one value.  "
        let first = try await actions.prepareSuggestion(file, model: model)
        #expect(first.request.prompt.utf8.elementsEqual(("Change one value.\n\nFile Fixture.swift\n\n" + file.text).utf8))
        #expect(first.request.effort == model.selectedEffort && first.request.clientID == model.reviewedLocalClientID)
        let before = model.usage.snapshot().day.requests
        actions.instruction = "Different request."
        actions.suggest(first, model: model)
        #expect(first.attempted && !model.isGenerating && actions.pending == nil)
        actions.instruction = "  Change one value.  "
        actions.suggest(first, model: model)
        #expect(!model.isGenerating && model.usage.snapshot().day.requests == before)
        let second = try await actions.prepareSuggestion(file, model: model)
        model.selectedModel = try #require(model.models.last).name
        actions.suggest(second, model: model)
        #expect(second.attempted && !model.isGenerating)
        model.selectedModel = first.request.model
        actions.suggest(second, model: model)
        #expect(!model.isGenerating && model.usage.snapshot().day.requests == before)
        let fresh = try await actions.prepareSuggestion(file, model: model)
        actions.suggest(fresh, model: model)
        try await fixture.finish()
        #expect(fresh.attempted && actions.pending?.name == file.id && actions.pending?.requiredEndpoint == fresh.request.endpoint)
        #expect(model.usage.snapshot().day.requests == before + 1)
        #expect(try root.read(file.id).sameVersion(as: file))
        actions.discard()
        #expect(actions.beginEditing(file, root: root, session: model.current?.id))
        actions.instruction = "  Change one value.  "
        actions.suggest(fresh, model: model)
        #expect(actions.pending == nil && !model.isGenerating && model.usage.snapshot().day.requests == before + 1)
    }

    @Test func malformedOrUnchangedResponsesNeverCreateAnEditAndValidReplyPreservesExactNewlines() throws {
        let file = ProjectFile(id: "fixture.swift", text: "let original = 1\r\n", device: 1, inode: 2,
                               mode: 33188, modifiedSeconds: 3, modifiedNanos: 4)
        #expect(throws: ProjectProblem.self) { _ = try ManualSuggestionReview.reviewedEdit(response: file.text, file: file) }
        #expect(throws: ProjectProblem.self) {
            _ = try ManualSuggestionReview.reviewedEdit(response: String(repeating: "a", count: ProjectFolderScope.maxBytes + 1), file: file)
        }
        #expect(throws: ProjectProblem.self) {
            _ = try ManualSuggestionReview.reviewedEdit(response: "bad\u{0}text", file: file)
        }
        let fenced = String(repeating: "\u{60}", count: 3) + "swift\nlet original = 2\n" + String(repeating: "\u{60}", count: 3)
        let valid = try ManualSuggestionReview.reviewedEdit(response: fenced, file: file)
        #expect(valid.replacement.utf8.elementsEqual("let original = 2\r\n".utf8))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_CODING_NAV_LAYOUT"] == "1"))
    func actualExactManualSuggestionPayloadNativeReviewDoesNotRunInEitherAppearance() async throws {
        _ = NSApplication.shared
        let f = ScratchProject(), fixture = await WorkspaceModelFixture()
        defer { f.cleanup(); fixture.cleanup() }
        try f.write("Fixture.swift", "func calculate(_ value: Int) -> Int {\n    value + 1\n}\n")
        let model = fixture.model, actions = model.projectActions
        model.selectedModel = try #require(model.models.first).name
        let file = try await open(f, model: model), root = try #require(model.coding.root)
        #expect(actions.beginEditing(file, root: root, session: model.current?.id))
        actions.instruction = "Explain and correct the off-by-one issue without changing the signature."
        let review = try await actions.prepareSuggestion(file, model: model)
        let before = model.usage.snapshot().day.requests
        let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/out/coding-nav-review")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for scheme in [ColorScheme.light, .dark] {
            let width: CGFloat = 820, height: CGFloat = 610
            let panel = ManualSuggestionPayloadPane(review: review).padding(22)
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
            try png.write(to: output.appendingPathComponent("manual-suggestion-review-" + (scheme == .dark ? "dark.png" : "light.png")))
        }
        #expect(!review.attempted && actions.pending == nil && !model.isGenerating && model.usage.snapshot().day.requests == before)
        #expect(try root.read(file.id).sameVersion(as: file))
    }
}
