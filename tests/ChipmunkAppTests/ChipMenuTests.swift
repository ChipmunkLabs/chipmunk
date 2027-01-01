import AppKit
import ChipmunkCore
import SwiftUI
import Testing
@testable import ChipmunkApp

@MainActor
struct ChipMenuTests {
    private func status(
        _ connection: ConnectionState, endpoint: Bool = true, apple: Bool = false,
        model: String = "demo-model", generating: Bool = false, discovering: Bool = false,
        changing: Bool = false, resetting: Bool = false, credentialProblem: Bool = false
    ) -> ChipMenuStatus {
        .init(connection: connection, endpointConfigured: endpoint, onDevice: apple,
              selectedModel: model, isGenerating: generating, discovering: discovering,
              changing: changing, resetting: resetting, credentialProblem: credentialProblem)
    }

    @Test func readinessShowsHonestSetupOfflineAndLocalModel() {
        #expect(status(.unavailable, endpoint: false, model: "").state == .setup)
        let offline = status(.unavailable, apple: true, model: "")
        #expect(offline.state == .offline && offline.route == "Apple on-device" && offline.selection == nil)
        #expect(status(.checking).state == .checking)
        #expect(status(.connected(model: ""), model: "  ").state == .setup)
        #expect(status(.connected(model: "demo-model"), credentialProblem: true).state == .offline)
        let ready = status(.connected(model: "demo-model"))
        #expect(ready.state == .ready && ready.selection == "demo-model" && ready.route == "Local model")
    }

    @Test func generationAndProviderChangesTakePrecedenceOverOldConnection() {
        #expect(status(.connected(model: "demo"), generating: true).state == .working)
        #expect(status(.unavailable, generating: true).state == .working)
        #expect(status(.connected(model: "demo"), generating: true, changing: true).state == .changing)
        #expect(status(.connected(model: "demo"), resetting: true).state == .changing)
        #expect(status(.connected(model: "demo"), discovering: true).state == .checking)
    }

    @Test func activityPrioritizesReviewOverErrorsAndDeduplicatesDestinations() {
        let grant = UUID()
        let waiting = PetSignal(.waiting, .code, request: grant)
        let error = PetSignal(.error, .schedule)
        let writing = PetSignal(.writing, .chat)
        let activity = ChipMenuActivity(signals: [writing, .init(.checking, .code), error, waiting,
                                                .init(.disconnected, .settings), .init(.idle, .chip)])
        #expect(activity.rows == [waiting, error, writing])
        #expect(activity.reviewCount == 1 && activity.attentionCount == 1)
        #expect(activity.stillCurrent(waiting))
        let newer = ChipMenuActivity(signals: [.init(.waiting, .code, request: UUID()), error])
        #expect(!newer.stillCurrent(waiting))
        #expect(newer.stillCurrent(error))
    }

    @Test func menuActivityReadsLiveReviewEvenWhenMascotDisabled() async throws {
        let fixture = await WorkspaceModelFixture()
        defer { fixture.cleanup() }
        let model = fixture.model
        model.scratch.document = "private example"
        model.scratch.selection = NSRange(location: 0, length: 7)
        model.scratch.instruction = "Uppercase"
        model.scratch.propose(window: 3, model: model)
        let proposal = try #require(model.scratch.preview)
        let activity = ChipMenuActivity(model: model, now: Date())
        #expect(!model.pet.options.enabled && !model.pet.visible)
        #expect(activity.rows.first == PetSignal(.waiting, .scratch, request: proposal.id))
        #expect(!String(describing: activity.rows).contains("private"))
        #expect(model.scratch.document == "private example")
        #expect(!model.isGenerating)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_MENU_LAYOUT"] == "1"))
    func renderActualMenuPanelAtReadyAndOffline() async throws {
        _ = NSApplication.shared
        let fixture = await WorkspaceModelFixture()
        defer { fixture.cleanup() }
        let model = fixture.model
        let first = try model.usage.begin(route: .apple, model: "fixture")
        model.usage.finish(first, outcome: .completed, inputTokens: 10, outputTokens: 20)
        try model.usage.setDailyRequestCap(5)
        let destination = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".build/out/workspace-review")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        for state in ["ready", "offline"] {
            model.connection = state == "ready" ? .connected(model: "fixture-model") : .unavailable
            model.selectedModel = state == "ready" ? "Qwen3.5-4B-local-example-with-long-model-identifier" : ""
            for scheme in [ColorScheme.light, .dark] {
                let content = ChipMenu(model: model, commands: WorkspaceCommandCenter())
                    .environment(\.colorScheme, scheme)
                let host = NSHostingView(rootView: content)
                let size = host.fittingSize
                #expect(size.width == 338)
                #expect((350...620).contains(size.height))
                host.frame = NSRect(origin: .zero, size: size)
                host.layoutSubtreeIfNeeded()
                let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: rep)
                let png = try #require(rep.representation(using: .png, properties: [:]))
                try png.write(to: destination.appendingPathComponent("chip-menu-\(state)-\(scheme == .dark ? "dark" : "light").png"))
            }
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_MENU_LAYOUT"] == "1"))
    func actualMenuPrimaryAndQuickLinkAreDeliberateNavigation() async throws {
        _ = NSApplication.shared
        let fixture = await WorkspaceModelFixture()
        defer { fixture.cleanup() }
        let model = fixture.model
        model.connection = .connected(model: "demo")
        model.selectedModel = "Qwen3.5-4B-local-example-with-long-model-identifier"
        var visits = [WorkspaceCommand]()
        let view = ChipMenu(model: model, commands: WorkspaceCommandCenter(),
                            navigationOverride: { visits.append($0) })
        let host = NSHostingView(rootView: view)
        let size = host.fittingSize
        let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: size.width, height: size.height),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        try await Task.sleep(nanoseconds: 200_000_000)
        func click(_ x: CGFloat, top: CGFloat) async throws {
            for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try #require(NSEvent.mouseEvent(with: kind,
                    location: NSPoint(x: x, y: host.bounds.height - top), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
                window.sendEvent(event)
            }
            try await Task.sleep(nanoseconds: 80_000_000)
        }
        #expect(visits.isEmpty && !model.isGenerating)
        // Tap actual hosted menu controls off-screen, with navigation
        // intercepted so the test never activates a real user workspace.
        try await click(90, top: 197)
        #expect(visits == [.chat])
        try await click(252, top: 264)
        #expect(visits == [.chat, .chip])
        #expect(!model.isGenerating && model.current == nil && model.sessions.isEmpty)
    }
}
