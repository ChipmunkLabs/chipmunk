import SwiftUI

@main
struct ChipmunkApp: App {
    @StateObject private var viewModel = ChatViewModel(preferences: .standard)

    var body: some Scene {
        WindowGroup("Chipmunk") {
            WorkspaceRoot(model: viewModel)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1120, height: 760)
        .commands { WorkspaceCommands() }
    }
}

private struct WorkspaceCommands: Commands {
    @FocusedValue(\.workspaceActions) private var actions

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { actions?.openSettings?() }
                .keyboardShortcut(",", modifiers: .command)
                .disabled(actions?.openSettings == nil)
        }
        CommandGroup(replacing: .newItem) {
            Button("New Chat") { actions?.newChat?() }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(actions?.newChat == nil)
        }
    }
}
