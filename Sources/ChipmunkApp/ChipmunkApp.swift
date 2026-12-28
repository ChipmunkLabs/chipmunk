import SwiftUI

@main
struct ChipmunkApp: App {
    @StateObject private var viewModel = ChatViewModel(preferences: .standard)
    @StateObject private var commands = WorkspaceCommandCenter()

    var body: some Scene {
        WindowGroup("Chipmunk") {
            WorkspaceWindow(model: viewModel, commands: commands)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1120, height: 760)
        .commands { WorkspaceCommands(model: viewModel, commands: commands) }
    }
}

struct WorkspaceCommands: Commands {
    @ObservedObject var model: ChatViewModel
    @ObservedObject var commands: WorkspaceCommandCenter

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { commands.openSettings(in: model) }
                .keyboardShortcut(",", modifiers: .command)
                .disabled(!commands.canOpenSettings(in: model))
        }
        CommandGroup(replacing: .newItem) {
            Button("New Chat") { commands.newChat(in: nil, model: model) }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(!commands.canStartNewChat(in: model))
        }
    }
}
