import SwiftUI

@main
struct ChipmunkPhone: App {
    @Environment(\.scenePhase) private var phase
    @StateObject private var client = WorkspaceClient()

    var body: some Scene {
        WindowGroup {
            CompanionView(client: client)
                .privacySensitive()
                .overlay {
                    // Keep conversations and one-time codes out of the switcher.
                    if phase != .active {
                        ZStack {
                            Color(uiColor: .systemBackground).ignoresSafeArea()
                            CompanionMark(size: 72)
                        }
                        .accessibilityHidden(true)
                    }
                }
        }
    }
}
