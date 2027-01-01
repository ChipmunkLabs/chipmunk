import Foundation
import Testing
import AppKit
import SwiftUI
import ChipmunkCore
@testable import ChipmunkApp

struct CodingStartModelGuideTests {
    @Test func readyModelDoesNotRequireSetupAndUnavailableAppleNeverPretendsReady() throws {
        let endpoint = try #require(LocalAPIEndpoint("http://localhost:1234/v1"))
        #expect(CodingStartModelGuide(endpoint: endpoint, connected: true, selected: true,
            checking: false, credentialIssue: false, availability: .needsOS) == nil)
        #expect(CodingStartModelGuide(endpoint: .onDevice, connected: true, selected: true,
            checking: false, credentialIssue: false, availability: .ready) == nil)
        let unavailable = try #require(CodingStartModelGuide(endpoint: .onDevice, connected: false, selected: false,
            checking: false, credentialIssue: false, availability: .needsEnablement))
        #expect(unavailable.primary == .settings && unavailable.canDiscover && unavailable.detail.contains("Enable Apple Intelligence"))
        let noRoute = try #require(CodingStartModelGuide(endpoint: nil, connected: false, selected: false,
            checking: false, credentialIssue: false, availability: .ready))
        #expect(noRoute.primary == .apple && noRoute.canDiscover && noRoute.detail.contains("Context and device limits"))
        let checking = try #require(CodingStartModelGuide(endpoint: endpoint, connected: false, selected: false,
            checking: true, credentialIssue: false, availability: .ready))
        #expect(checking.checking && checking.primary == nil && !checking.canDiscover)
    }

    @Test func configuredServerRetryOrCredentialReviewNeverSuggestsSeamlessProviderSubstitution() throws {
        let endpoint = try #require(LocalAPIEndpoint("http://localhost:1234/v1"))
        let retry = try #require(CodingStartModelGuide(endpoint: endpoint, connected: false, selected: false,
            checking: false, credentialIssue: false, availability: .ready))
        #expect(retry.primary == .retry && retry.detail.contains("No other provider is substituted"))
        let credential = try #require(CodingStartModelGuide(endpoint: endpoint, connected: false, selected: false,
            checking: false, credentialIssue: true, availability: .ready))
        #expect(credential.primary == .settings && credential.detail.contains("No other provider will be substituted"))
        let connectedNoModel = try #require(CodingStartModelGuide(endpoint: endpoint, connected: true, selected: false,
            checking: false, credentialIssue: false, availability: .ready))
        #expect(connectedNoModel.primary == .settings && !connectedNoModel.canDiscover && connectedNoModel.detail.contains("model picker"))
    }
}

@MainActor
struct CodingStartModelLayoutTests {
    private static var retainedWindows: [NSWindow] = []
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_CODING_NAV_LAYOUT"] == "1"))
    func actualEmptyCodeLandingShowsOfflineFirstActionsAndOptionalSetupInNarrowAndWideBothAppearances() throws {
        _ = NSApplication.shared
        let guide = try #require(CodingStartModelGuide(endpoint: nil, connected: false, selected: false,
            checking: false, credentialIssue: false, availability: .needsDevice))
        var actions = 0
        let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/out/coding-nav-review")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for scheme in [ColorScheme.light, .dark] {
            for width: CGFloat in [420, 800] {
                let height: CGFloat = 830
                let view = CodingLandingView(projectURL: URL(fileURLWithPath: "/synthetic/Example with a long project name"),
                    available: true, reading: false, issue: nil, openLinked: { _ in actions += 1 },
                    chooseFolder: { actions += 1 }, createPractice: { actions += 1 },
                    openSafety: { actions += 1 }, modelGuide: guide, modelActionsEnabled: true,
                    performModelAction: { _ in actions += 1 }, findModels: { actions += 1 }, bundledPythonIncluded: true)
                let hosted = NSHostingView(rootView: view.frame(width: width, height: height)
                    .environment(\.workspaceTheme, WorkspaceTheme.chipmunk)
                    .background(WorkspaceBackground()).environment(\.colorScheme, scheme))
                let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: width, height: height),
                                      styleMask: .borderless, backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false; window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                window.contentView = hosted; window.orderBack(nil)
                defer { window.orderOut(nil); Self.retainedWindows.append(window) }
                hosted.layoutSubtreeIfNeeded()
                let bitmap = try #require(hosted.bitmapImageRepForCachingDisplay(in: hosted.bounds))
                hosted.cacheDisplay(in: hosted.bounds, to: bitmap)
                let png = try #require(bitmap.representation(using: .png, properties: [:]))
                #expect(bitmap.pixelsWide >= Int(width) && png.count > 5_000)
                try png.write(to: output.appendingPathComponent("code-start-\(Int(width))-\(scheme == .dark ? "dark" : "light").png"))
            }
        }
        #expect(actions == 0) // Rendering never opens, connects, probes, executes or writes.
    }
}
