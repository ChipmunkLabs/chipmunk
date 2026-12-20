import SwiftUI
import ChipmunkCore

@main
struct ChipmunkApp: App {
    @StateObject private var viewModel = ChatViewModel()

    var body: some Scene {
        WindowGroup("Chipmunk") {
            ContentView(viewModel: viewModel)
        }
    }
}
