import AppKit
import SwiftUI
import Testing
import ChipmunkCore
@testable import ChipmunkApp

/// Real native views over synthetic, local-only fixture content. Nothing is
/// imported, exported, saved in a user library, or sent to a model.
@MainActor
struct SecondPassPanelLayoutTests {
    private static var retainedWindows: [NSWindow] = []

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_DESKTOP_REFINEMENT_LAYOUT"] == "1"))
    func renderPacketReviewsAndProjectBriefInBothAppearances() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = ArtifactLibrary()
        let firstID = UUID(), secondID = UUID()
        var first = Artifact(id: firstID, title: "Release readiness memo",
                             body: "# Release plan\n\nReview the build and document the remaining risks.\n\n- Confirm smoke tests\n- Capture the final status",
                             kind: .document, language: "", projectID: nil,
                             sources: [MemoSource(title: "Test report", text: "All synthetic checks passed.", origin: .text)],
                             metadata: ArtifactMetadata(related: [secondID]))
        first.snapshot("Reviewed version")
        let second = Artifact(id: secondID, title: "Verification checklist",
                              body: "- [x] Local build\n- [ ] Package review",
                              kind: .checklist, language: "", projectID: nil,
                              metadata: ArtifactMetadata(related: [firstID]))
        let items = [first, second]
        let packet = try ArtifactPacket(items: items, includeHistory: true, includeSources: true, includeLinks: true)
        let model = ChatViewModel(store: SessionStore(directory: directory.appendingPathComponent("sessions")), autoLoad: false)
        let created = model.projects.create("Synthetic desktop project")
        let project = try #require(created)
        let saved = model.projects.setInstructionBrief(
            "Keep code reviews focused on correctness, accessibility, and reproducible tests.\nUse concise, actionable findings.",
            for: project, expectedRevision: nil
        )
        #expect(saved)
        let panels: [(String, AnyView)] = [
            ("packet-import", AnyView(ArtifactPacketImportSheet(packet: packet, library: library))),
            ("packet-export", AnyView(ArtifactPacketExportSheet(available: items, library: library, libraries: nil))),
            ("project-brief", AnyView(ProjectBriefEditorSheet(model: model, projectID: project)))
        ]
        let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".build/out/desktop-refinement-review")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for scheme in [ColorScheme.light, .dark] {
            for (name, panel) in panels {
                let hosted = NSHostingView(rootView: panel
                    .environment(\.workspaceTheme, WorkspaceTheme.chipmunk)
                    .tint(WorkspaceTheme.chipmunk.tint)
                    .background(WorkspaceBackground())
                    .environment(\.colorScheme, scheme))
                let size = hosted.fittingSize
                #expect(size.width >= 450 && size.width <= 820)
                #expect(size.height >= 250 && size.height <= 700)
                let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: size.width, height: size.height),
                                      styleMask: .borderless, backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                window.contentView = hosted
                window.orderBack(nil)
                defer { window.orderOut(nil); Self.retainedWindows.append(window) }
                try await Task.sleep(for: .milliseconds(250))
                hosted.layoutSubtreeIfNeeded()
                let bitmap = try #require(hosted.bitmapImageRepForCachingDisplay(in: hosted.bounds))
                hosted.cacheDisplay(in: hosted.bounds, to: bitmap)
                let png = try #require(bitmap.representation(using: .png, properties: [:]))
                let filename = "\(name)-\(scheme == .dark ? "dark" : "light").png"
                try png.write(to: output.appendingPathComponent(filename))
                #expect(png.count > 5_000)
                let corner = try #require(bitmap.colorAt(x: 2, y: 2)?.usingColorSpace(.sRGB))
                #expect(corner.alphaComponent > 0.95)
                #expect(scheme == .light ? corner.redComponent > 0.85 : corner.redComponent < 0.3)
            }
        }
        #expect(library.items.isEmpty)
        #expect(!model.isGenerating && model.current == nil)
    }
}
