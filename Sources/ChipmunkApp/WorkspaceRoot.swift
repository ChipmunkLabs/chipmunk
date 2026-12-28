import AppKit
import Combine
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

/// Owns one window's workspace navigation. Each window gets its own router so
/// changing pages in one window never moves another window. Keeping this state
/// outside SwiftUI's focused values means ⌘N never depends on menu validation
/// or which child control currently has keyboard focus.
@MainActor
final class WorkspaceRouter: ObservableObject {
    @Published private(set) var page = WorkspacePage.chat
    @Published private(set) var settingsFromChip = false

    func canOpenSettings(in model: ChatViewModel) -> Bool {
        !model.resetting && !model.changingProvider && page != .settings
    }

    func canStartNewChat(in model: ChatViewModel) -> Bool {
        !model.isStreaming && !model.resetting && !model.changingProvider
    }

    func open(_ destination: WorkspacePage, model: ChatViewModel) {
        guard !model.resetting, !model.changingProvider else { return }
        if destination == .settings, page != .settings {
            settingsFromChip = page == .chip
        }
        page = destination
    }

    @discardableResult
    func newChat(in project: UUID? = nil, model: ChatViewModel) -> Task<Void, Never>? {
        guard canStartNewChat(in: model) else { return nil }
        open(.chat, model: model)
        return Task { await model.newSession(in: project) }
    }

    func back(in model: ChatViewModel) {
        open(page == .settings && settingsFromChip ? .chip : .chat, model: model)
    }
}

/// Routes app-menu commands to the router of the key window. Windows register
/// their own router while they are on screen; transient popover windows fall
/// back to their parent window, then to the last active workspace window.
@MainActor
final class WorkspaceCommandCenter: ObservableObject {
    private struct Entry {
        weak var window: NSWindow?
        weak var router: WorkspaceRouter?
    }

    private var entries: [ObjectIdentifier: Entry] = [:]
    private var routerObservations: [ObjectIdentifier: AnyCancellable] = [:]
    private var windowObservers: [NSObjectProtocol] = []
    private let keyWindowProvider: @MainActor () -> NSWindow?
    private let mainWindowProvider: @MainActor () -> NSWindow?
    @Published private(set) var activeRouter: WorkspaceRouter?

    init(
        keyWindow: @escaping @MainActor () -> NSWindow? = { NSApp.keyWindow },
        mainWindow: @escaping @MainActor () -> NSWindow? = { NSApp.mainWindow }
    ) {
        keyWindowProvider = keyWindow
        mainWindowProvider = mainWindow
        let names: [Notification.Name] = [
            NSWindow.didBecomeKeyNotification,
            NSWindow.didBecomeMainNotification,
            NSWindow.willCloseNotification
        ]
        for name in names {
            let token = NotificationCenter.default.addObserver(
                forName: name, object: nil, queue: .main
            ) { [weak self] notification in
                MainActor.assumeIsolated {
                    self?.handleWindowNotification(notification)
                }
            }
            windowObservers.append(token)
        }
    }

    deinit {
        for token in windowObservers {
            NotificationCenter.default.removeObserver(token)
        }
    }

    var currentRouter: WorkspaceRouter? {
        if let key = keyWindowProvider(), let router = router(for: key) {
            return router
        }
        if let main = mainWindowProvider(), let router = router(for: main) {
            return router
        }
        if let active = activeRouter, isRegistered(active) {
            return active
        }
        return nil
    }

    func canOpenSettings(in model: ChatViewModel) -> Bool {
        currentRouter?.canOpenSettings(in: model) ?? false
    }

    func openSettings(in model: ChatViewModel) {
        currentRouter?.open(.settings, model: model)
    }

    func canStartNewChat(in model: ChatViewModel) -> Bool {
        currentRouter?.canStartNewChat(in: model) ?? false
    }

    @discardableResult
    func newChat(in project: UUID? = nil, model: ChatViewModel) -> Task<Void, Never>? {
        currentRouter?.newChat(in: project, model: model)
    }

    func register(router: WorkspaceRouter, in window: NSWindow) {
        let id = ObjectIdentifier(window)
        let previous = entries[id]?.router
        entries[id] = Entry(window: window, router: router)
        if previous !== router {
            routerObservations[id]?.cancel()
            routerObservations[id] = router.objectWillChange.sink { [weak self] _ in
                Task { @MainActor in self?.objectWillChange.send() }
            }
        }
        if activeRouter == nil || window.isKeyWindow || window.isMainWindow {
            activeRouter = router
        }
        updateActiveRouter()
    }

    func unregister(router: WorkspaceRouter, from window: NSWindow) {
        let id = ObjectIdentifier(window)
        guard entries[id]?.router === router else { return }
        entries.removeValue(forKey: id)
        routerObservations.removeValue(forKey: id)?.cancel()
        if activeRouter === router {
            activeRouter = nil
            updateActiveRouter()
        }
    }

    private func router(for window: NSWindow?) -> WorkspaceRouter? {
        var current = window
        var seen = Set<ObjectIdentifier>()
        while let window = current {
            let id = ObjectIdentifier(window)
            guard seen.insert(id).inserted else { return nil }
            if let router = entries[id]?.router {
                return router
            }
            current = window.parent ?? window.sheetParent
        }
        return nil
    }

    private func isRegistered(_ router: WorkspaceRouter) -> Bool {
        entries.values.contains { $0.router === router }
    }

    private func updateActiveRouter() {
        let next = router(for: keyWindowProvider())
            ?? router(for: mainWindowProvider())
            ?? activeRouter.flatMap { isRegistered($0) ? $0 : nil }
            ?? entries.values.compactMap(\.router).first
        if activeRouter !== next {
            activeRouter = next
        }
    }

    private func handleWindowNotification(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        let id = ObjectIdentifier(window)
        if notification.name == NSWindow.willCloseNotification {
            if let router = entries[id]?.router {
                unregister(router: router, from: window)
            }
            return
        }
        if notification.name == NSWindow.didBecomeKeyNotification
            || notification.name == NSWindow.didBecomeMainNotification {
            if let router = router(for: window) {
                if activeRouter !== router {
                    activeRouter = router
                }
            }
        }
    }
}

/// Owns the per-window router and connects it to the app-menu command center.
struct WorkspaceWindow: View {
    @ObservedObject var model: ChatViewModel
    @ObservedObject var commands: WorkspaceCommandCenter
    @StateObject private var router = WorkspaceRouter()

    init(model: ChatViewModel, commands: WorkspaceCommandCenter) {
        self.model = model
        self.commands = commands
    }

    @MainActor
    init(model: ChatViewModel, commands: WorkspaceCommandCenter, router: WorkspaceRouter) {
        self.model = model
        self.commands = commands
        _router = StateObject(wrappedValue: router)
    }

    var body: some View {
        WorkspaceRoot(model: model, router: router)
            .background(WorkspaceWindowRegistration(router: router, center: commands))
    }
}

/// Reports the hosting window to the command center as SwiftUI moves the view
/// into and out of windows.
private struct WorkspaceWindowRegistration: NSViewRepresentable {
    let router: WorkspaceRouter
    let center: WorkspaceCommandCenter

    func makeNSView(context: Context) -> RegistrationView {
        let view = RegistrationView()
        view.configure(router: router, center: center)
        return view
    }

    func updateNSView(_ nsView: RegistrationView, context: Context) {
        nsView.configure(router: router, center: center)
    }

    static func dismantleNSView(_ nsView: RegistrationView, coordinator: ()) {
        nsView.detach()
    }

    @MainActor
    final class RegistrationView: NSView {
        private var router: WorkspaceRouter?
        private var center: WorkspaceCommandCenter?
        private weak var registeredWindow: NSWindow?
        private weak var registeredRouter: WorkspaceRouter?

        func configure(router: WorkspaceRouter, center: WorkspaceCommandCenter) {
            if self.router !== router || self.center !== center {
                detach()
                self.router = router
                self.center = center
            }
            attachIfNeeded()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            attachIfNeeded()
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override var acceptsFirstResponder: Bool { false }

        private func attachIfNeeded() {
            guard let window, let router, let center else {
                detach()
                return
            }
            if registeredWindow !== window || registeredRouter !== router {
                detach()
                registeredWindow = window
                registeredRouter = router
                center.register(router: router, in: window)
            }
        }

        func detach() {
            if let registeredWindow, let registeredRouter {
                center?.unregister(router: registeredRouter, from: registeredWindow)
            }
            registeredWindow = nil
            registeredRouter = nil
        }
    }
}

struct WorkspaceRoot: View {
    @ObservedObject var model: ChatViewModel
    @ObservedObject var router: WorkspaceRouter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var holiday = WorkspaceLogo.holiday(on: Date())
    @AppStorage("appearance") private var appearance = WorkspaceAppearance.system
    @AppStorage("accentTheme") private var theme = WorkspaceTheme.chipmunk
    @AppStorage(WorkspaceLogo.manualKey) private var manual = WorkspaceLogo.original
    @AppStorage(WorkspaceLogo.automaticKey) private var automatic = false

    init(model: ChatViewModel, router: WorkspaceRouter) {
        self.model = model
        self.router = router
    }

    var body: some View {
        let logo = automatic ? holiday : manual
        ContentView(viewModel: model, page: router.page, open: open, newChat: newChat) {
            switch router.page {
            case .chat: EmptyView()
            case .chip:
                ChipView(model: model, chip: model.chip, back: back, settings: { open(.settings) })
            case .settings:
                WorkspaceSettings(model: model, appearance: $appearance, theme: $theme,
                                  automatic: $automatic, manual: $manual, back: back,
                                  fromChip: router.settingsFromChip)
            case .review:
                CodeReviewPreview(back: back)
            case .artifacts, .plugins, .schedule:
                WorkspaceDestination(page: router.page, model: model, back: back)
            }
        }
        .background(WorkspaceBackground())
        .disabled(model.resetting)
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
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
            router.open(destination, model: model)
        }
    }

    private func newChat(_ project: UUID?) {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
            _ = router.newChat(in: project, model: model)
        }
    }

    private func back() {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
            router.back(in: model)
        }
    }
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
