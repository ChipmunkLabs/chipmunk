import AppKit
import SwiftUI
import Testing
import ChipmunkCore
@testable import ChipmunkApp

/// Actual compact share-center content rendered with a stopped synthetic
/// in-memory host. The real page controls hosting visibility separately;
/// this visual fixture never starts a listener, pairs, or accesses user data.
@MainActor
struct CodingShareCenterLayoutTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_PHONE_SHARE_LAYOUT"] == "1"))
    func actualShareCenterInCompactAndWideLightDark() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("chipmunk-share-render-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = ChatViewModel(store: SessionStore(directory: directory), autoLoad: false)
        let host = model.workspaceHost
        #expect(!host.transport.hosting)
        #expect(host.transport.devices.isEmpty)
        let destination = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".build/out/workspace-review")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        for width in [360, 580] {
            for scheme in [ColorScheme.light, .dark] {
                let content = WorkspaceCodingShareCenter(model: model, actions: model.projectActions,
                    coding: model.coding, host: host).padding(12).frame(width: CGFloat(width))
                    .background(WorkspaceBackground()).environment(\.colorScheme, scheme)
                let renderer = ImageRenderer(content: content)
                renderer.scale = 1
                let image = try #require(renderer.nsImage)
                let tiff = try #require(image.tiffRepresentation)
                let bitmap = try #require(NSBitmapImageRep(data: tiff))
                #expect(bitmap.pixelsWide == width)
                #expect((240...1100).contains(bitmap.pixelsHigh))
                let png = try #require(bitmap.representation(using: .png, properties: [:]))
                #expect(png.count > 4_000)
                try png.write(to: destination.appendingPathComponent("coding-share-center-\(width)-\(scheme == .dark ? "dark" : "light").png"))
            }
        }
    }
}
