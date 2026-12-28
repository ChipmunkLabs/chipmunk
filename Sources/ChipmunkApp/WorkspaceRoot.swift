import SwiftUI

enum WorkspacePage: String {
    case chat = "New chat", chip = "Chip", artifacts = "Artifacts"
    case plugins = "Plugins", review = "Code Review", schedule = "Schedule", settings = "Settings"

    @ViewBuilder var icon: some View {
        switch self {
        case .chat: Image(systemName: "square.and.pencil")
        case .chip: ChipmunkMark(size: 16, monochrome: true)
        case .artifacts: Image(systemName: "square.on.square")
        case .plugins: Image(systemName: "puzzlepiece")
        case .review: PullRequestIcon()
        case .schedule: Image(systemName: "calendar")
        case .settings: Image(systemName: "gearshape")
        }
    }
}

struct WorkspaceActions: FocusedValueKey {
    typealias Value = WorkspaceActions
    var openSettings: (() -> Void)?
    var newChat: (() -> Void)?
}

extension FocusedValues {
    var workspaceActions: WorkspaceActions? {
        get { self[WorkspaceActions.self] }
        set { self[WorkspaceActions.self] = newValue }
    }
}

struct WorkspaceRoot: View {
    @ObservedObject var model: ChatViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var page = WorkspacePage.chat
    @State private var settingsFromChip = false
    @State private var holiday = WorkspaceLogo.holiday(on: Date())
    @AppStorage("appearance") private var appearance = WorkspaceAppearance.system
    @AppStorage("accentTheme") private var theme = WorkspaceTheme.chipmunk
    @AppStorage(WorkspaceLogo.manualKey) private var manual = WorkspaceLogo.original
    @AppStorage(WorkspaceLogo.automaticKey) private var automatic = false

    private var actions: WorkspaceActions {
        var actions = WorkspaceActions()
        if !model.resetting && !model.changingProvider {
            if page != .settings { actions.openSettings = { open(.settings) } }
            if !model.isStreaming { actions.newChat = { newChat(nil) } }
        }
        return actions
    }

    var body: some View {
        let logo = automatic ? holiday : manual
        ContentView(viewModel: model, page: page, open: open, newChat: newChat) {
            switch page {
            case .chat: EmptyView()
            case .chip:
                ChipView(model: model, chip: model.chip, back: back, settings: { open(.settings) })
            case .settings:
                WorkspaceSettings(model: model, appearance: $appearance, theme: $theme,
                                  automatic: $automatic, manual: $manual, back: back,
                                  fromChip: settingsFromChip)
            case .review:
                CodeReviewPreview(back: back)
            case .artifacts, .plugins, .schedule:
                WorkspaceDestination(page: page, model: model, back: back)
            }
        }
        .background(WorkspaceBackground())
        .disabled(model.resetting)
        .focusedSceneValue(\.workspaceActions, actions)
        .environment(\.workspaceTheme, theme)
        .environment(\.workspaceLogo, logo)
        .tint(theme.tint)
        .onAppear {
            appearance.apply()
            LogoArtwork.applyAppIcon(logo)
        }
        .onChange(of: appearance) { $0.apply() }
        .onChange(of: logo) { LogoArtwork.applyAppIcon($0) }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in refreshHoliday() }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in refreshHoliday() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshHoliday()
        }
    }

    private func refreshHoliday() {
        holiday = WorkspaceLogo.holiday(on: Date())
    }

    private func open(_ destination: WorkspacePage) {
        guard !model.resetting, !model.changingProvider else { return }
        if destination == .settings { settingsFromChip = page == .chip }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { page = destination }
    }

    private func newChat(_ project: UUID?) {
        guard !model.isStreaming, !model.resetting, !model.changingProvider else { return }
        open(.chat)
        Task { await model.newSession(in: project) }
    }

    private func back() { open(page == .settings && settingsFromChip ? .chip : .chat) }
}

struct BackToChat: View {
    let action: () -> Void
    var title = "Back to chat"
    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "chevron.left").font(.system(size: 12, weight: .semibold))
                Text(title).fontWeight(.medium)
            }
            .padding(.horizontal, 10).frame(height: 32)
        }
        .buttonStyle(WorkspaceButtonStyle())
        .keyboardShortcut(.cancelAction)
        .help("\(title) (Esc)")
    }
}
