import SwiftUI
import ChipmunkCore

@main
struct ChipmunkApp: App {
    @StateObject private var viewModel = ChatViewModel(preferences: .standard)

    @State private var showingSettings = false
    @AppStorage("appearance") private var appearance = WorkspaceAppearance.system
    @AppStorage("accentTheme") private var theme = WorkspaceTheme.chipmunk

    var body: some Scene {
        WindowGroup("Chipmunk") {
            ContentView(viewModel: viewModel, openSettings: { showingSettings = true })
                .id(viewModel.resetEpoch)
                .disabled(viewModel.resetting)
                .onAppear { appearance.apply() }
                .onChange(of: appearance) { $0.apply() }
                .sheet(isPresented: $showingSettings) {
                    WorkspaceSettings(model: viewModel, appearance: $appearance, theme: $theme)
                        .interactiveDismissDisabled(viewModel.resetting || viewModel.changingProvider)
                }
                .environment(\.workspaceTheme, theme)
                .tint(theme.tint)
        }
        // No title-bar strip: the traffic lights float over the sidebar
        // and content runs full height. The window toolbar is hidden in
        // ContentView; window controls remain (red/yellow/green dots).
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1120, height: 760)
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { showingSettings = true }
                    .keyboardShortcut(",", modifiers: .command)
                    .disabled(showingSettings)
            }
            CommandGroup(replacing: .newItem) {
                Button("New Chat") {
                    Task { await viewModel.newSession() }
                }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(viewModel.isStreaming || viewModel.resetting || showingSettings)
            }
        }
    }
}
