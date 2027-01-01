import AppKit
import SwiftUI
import Testing
@testable import ChipmunkApp

@MainActor
struct DeviceLinkDesignTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_DEVICE_LAYOUT"] == "1"))
    func renderAdaptiveDeviceLinkHeaderInLightAndDark() async throws {
        let fixture = await WorkspaceModelFixture()
        defer { fixture.cleanup() }
        let folder = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".build/out/workspace-review")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for width in [520, 950] {
            for scheme in [ColorScheme.light, .dark] {
                let content = WorkspaceDevicePage(model: fixture.model, host: fixture.model.workspaceHost, back: {})
                    .frame(width: CGFloat(width), height: 590)
                    .background(WorkspaceBackground())
                    .environment(\.colorScheme, scheme)
                let renderer = ImageRenderer(content: content)
                renderer.scale = 1
                let image = try #require(renderer.nsImage)
                let tiff = try #require(image.tiffRepresentation)
                let bitmap = try #require(NSBitmapImageRep(data: tiff))
                let png = try #require(bitmap.representation(using: .png, properties: [:]))
                try png.write(to: folder.appendingPathComponent("device-link-\(width)-\(scheme == .dark ? "dark" : "light").png"))
                #expect(bitmap.pixelsWide == width && bitmap.pixelsHigh == 590)
            }
        }
    }
}
