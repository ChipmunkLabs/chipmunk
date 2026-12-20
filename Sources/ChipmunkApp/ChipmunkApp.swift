import SwiftUI
import ChipmunkCore

@main
struct ChipmunkApp: App {
    @StateObject private var viewModel = ChatViewModel()

    var body: some Scene {
        WindowGroup("Chipmunk") {
            ContentView(viewModel: viewModel)
        }
        // No title-bar strip: the traffic lights float over the sidebar
        // and content runs full height. The window toolbar is hidden in
        // ContentView; window controls remain (red/yellow/green dots).
        .windowStyle(.hiddenTitleBar)
    }
}
