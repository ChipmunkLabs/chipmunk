import AppKit
import Combine
import SwiftUI

enum WorkspacePage: String, CaseIterable {
    case chat = "New chat", chip = "Chip", miniChips = "MiniChips", artifacts = "Artifacts"
    case plugins = "Plugins", review = "Code Review", schedule = "Schedule", settings = "Settings"
    case code = "Code", macLink = "Mac Link", scratch = "Scratchpad", stats = "Stats", activity = "Activity"

    @ViewBuilder var icon: some View {
        switch self {
        case .chat: Image(systemName: "square.and.pencil")
        case .chip: ChipmunkMark(size: 16, monochrome: true)
        case .miniChips: MiniChipsIcon()
        case .artifacts: Image(systemName: "square.on.square")
        case .plugins: Image(systemName: "puzzlepiece")
        case .review: PullRequestIcon()
        case .scratch: Image(systemName: "pencil.and.outline")
        case .macLink: Image(systemName: "laptopcomputer.and.arrow.down")
        case .code: Image(systemName: "chevron.left.forwardslash.chevron.right")
        case .schedule: Image(systemName: "calendar")
        case .settings: Image(systemName: "gearshape")
        case .stats: Image(systemName: "chart.bar.xaxis")
        case .activity: Image(systemName: "waveform.path")
        }
    }
}

/// Owns one window's workspace navigation. Each window gets its own router so
/// changing pages in one window never moves another window. Keeping this state
/// outside SwiftUI's focused values means ⌘N never depends on menu validation
/// or which child control currently has keyboard focus.
@MainActor
final class WorkspaceRouter: ObservableObject {
    @Published var showingCommands = false
    @Published private(set) var codePaletteRequest: CodingPaletteRequest?
    @Published var codePaletteIssue: String?
    @Published private(set) var codePaletteSurfaceBusy = false
    private var stagedCodePaletteRequest: CodingPaletteRequest?
    private var stagedCodePalettePage: WorkspacePage?

    func setCodePaletteSurfaceBusy(_ busy: Bool) {
        codePaletteSurfaceBusy = page == .code && busy
    }

    func stageCodePaletteAction(_ action: CodingPaletteAction, model: ChatViewModel) throws {
        guard showingCommands, stagedCodePaletteRequest == nil, codePaletteRequest == nil else {
            throw ProjectProblem("A command is already being opened. Close and reopen Search Commands.")
        }
        stagedCodePaletteRequest = try CodingPaletteRequest.capture(action, model: model,
            surfaceBusy: page == .code && codePaletteSurfaceBusy)
        stagedCodePalettePage = page
    }

    /// Called after the palette sheet actually dismisses. A setup sheet must
    /// not compete with it, and an old selection cannot move another window.
    func finishCodePaletteHandoff(model: ChatViewModel) {
        guard let staged = stagedCodePaletteRequest else { return }
        stagedCodePaletteRequest = nil
        let origin = stagedCodePalettePage; stagedCodePalettePage = nil
        do {
            guard page == origin else { throw ProjectProblem("The workspace page changed. Open Search Commands again.") }
            try staged.validate(model: model, surfaceBusy: page == .code && codePaletteSurfaceBusy)
            open(.code, model: model)
            guard page == .code else { throw ProjectProblem("Code is not available while the workspace changes.") }
            codePaletteRequest = staged
        } catch { codePaletteIssue = error.localizedDescription }
    }

    func consumeCodePaletteRequest(_ id: UUID) -> Bool {
        guard page == .code, codePaletteRequest?.id == id else { return false }
        codePaletteRequest = nil
        return true
    }
    @Published var showingWebSearch = false
    @Published var showingWorkspaceSearch = false
    @Published var scheduleLookup: ScheduleLookupTarget?
    @Published var pluginActivityTarget: UUID?
    @Published var scheduleSeed: String?
    @Published private(set) var page = WorkspacePage.chat
    @Published private(set) var settingsOrigin = WorkspacePage.chat
    @Published private(set) var settingsSection = SettingsSection.general
    @Published private(set) var settingsRequest = 0
    @Published private(set) var pluginsFromTeam = false
    var settingsFromChip: Bool { settingsOrigin == .chip }

    func canOpenSettings(in model: ChatViewModel) -> Bool {
        !model.resetting && !model.changingProvider && !model.branchingChat && page != .settings
    }

    func canStartNewChat(in model: ChatViewModel) -> Bool {
        !model.isStreaming && !model.resetting && !model.changingProvider && !model.branchingChat
    }

    func open(_ destination: WorkspacePage, model: ChatViewModel) {
        guard !model.resetting, !model.changingProvider, !model.branchingChat else { return }
        if destination == .settings, page != .settings {
            settingsOrigin = [.chip, .miniChips, .review, .artifacts, .schedule, .code, .macLink, .scratch, .stats, .activity].contains(page) ? page : .chat
            settingsSection = settingsOrigin == .stats ? .usage : settingsOrigin == .code ? .codeWorkspace : settingsOrigin == .chat ? .general : .api
        }
        if destination == .plugins, page != .plugins {
            pluginsFromTeam = page == .miniChips
        }
        if destination != .code {
            codePaletteSurfaceBusy = false
            codePaletteRequest = nil
        }
        page = destination
    }

    func openSettings(_ section: SettingsSection, model: ChatViewModel) {
        guard !model.resetting, !model.changingProvider, !model.branchingChat else { return }
        open(.settings, model: model)
        settingsSection = section
        settingsRequest &+= 1
    }

    @discardableResult
    func newChat(in project: UUID? = nil, model: ChatViewModel) -> Task<Void, Never>? {
        guard canStartNewChat(in: model) else { return nil }
        open(.chat, model: model)
        return Task { await model.newSession(in: project) }
    }

    func openSearchResult(_ result: WorkspaceSearchResult, model: ChatViewModel) async -> Bool {
        guard !model.resetting, !model.changingProvider, !model.branchingChat else { return false }
        switch result.destination {
        case .chat(let id, let message):
            guard !model.isGenerating, model.sessions.contains(where: { $0.id == id }) else { return false }
            await model.openSession(id: id, messageID: message)
            guard model.current?.id == id else { return false }
            open(.chat, model: model)
        case .artifact(let id):
            guard model.artifacts.items.contains(where: { $0.id == id }) else { return false }
            model.artifacts.select(id); open(.artifacts, model: model)
        case .chip(let id):
            guard !model.isChipStreaming, model.chip.openHistory(id) else { return false }
            open(.chip, model: model)
        case .team(let id):
            guard id == MiniChipArchive.teamID || model.miniChips.members.contains(where: { $0.id == id }) else { return false }
            model.miniChips.select(id); open(.miniChips, model: model)
        case .scheduleTask(let id):
            guard model.schedule.tasks.contains(where: { $0.id == id }) else { return false }
            scheduleLookup = .task(id); open(.schedule, model: model)
        case .scheduleRun(let id):
            guard model.schedule.runs.contains(where: { $0.id == id }) else { return false }
            scheduleLookup = .result(id); open(.schedule, model: model)
        }
        return true
    }

    func back(in model: ChatViewModel) {
        if page == .plugins && pluginsFromTeam {
            open(.miniChips, model: model)
        } else {
            open(page == .settings ? settingsOrigin : .chat, model: model)
        }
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
    private let companion = ChipCompanion()
    private var pending: WorkspaceCommand?
    private var routerObservations: [ObjectIdentifier: AnyCancellable] = [:]
    private var windowObservers: [NSObjectProtocol] = []
    private let keyWindowProvider: @MainActor () -> NSWindow?
    private let mainWindowProvider: @MainActor () -> NSWindow?
    // The AppKit bridge can register during a SwiftUI update. Change
    // command routing synchronously, then invalidate menu items on the next
    // main-actor turn, after view registration has finished.
    @Published private var menuRevision: UInt = 0
    private var refreshPending = false
    private(set) var activeRouter: WorkspaceRouter? {
        didSet { if activeRouter !== oldValue { refreshMenus() } }
    }

    private func refreshMenus() {
        guard !refreshPending else { return }
        refreshPending = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.refreshPending = false
            self.menuRevision &+= 1
        }
    }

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

    var canShowCommandPalette: Bool {
        guard let router = currentRouter, !router.showingCommands,
              let window = entries.values.first(where: { $0.router === router })?.window else { return false }
        return window.attachedSheet == nil
    }

    func openSettings(in model: ChatViewModel) {
        currentRouter?.open(.settings, model: model)
    }

    func showChip(model: ChatViewModel, openWindow: OpenWindowAction) {
        companion.show(model: model) { [weak self, weak model] command in
            guard let model else { return }
            self?.showWorkspace(command, model: model, openWindow: openWindow)
        }
    }

    func showWorkspace(_ command: WorkspaceCommand, model: ChatViewModel, openWindow: OpenWindowAction) {
        ChipCompanion.activate()
        if let router = currentRouter, let window = entries.values.first(where: { $0.router === router })?.window {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
            router.perform(command, model: model)
        } else {
            pending = command
            openWindow(id: ChipCompanion.windowID)
        }
    }

    func resumeNavigation(in router: WorkspaceRouter, model: ChatViewModel) {
        guard let command = pending else { return }
        pending = nil
        router.perform(command, model: model)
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
                self?.refreshMenus()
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
    @Environment(\.openWindow) private var openWindow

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
            .environment(\.showChipPanel, { commands.showChip(model: model, openWindow: openWindow) })
            .onAppear {
                commands.resumeNavigation(in: router, model: model)
                model.pet.bind(model) { [weak owner = model, weak center = commands, openWindow] command in
                    guard let owner else { return }
                    center?.showWorkspace(command, model: owner, openWindow: openWindow)
                }
            }
            .background(WorkspaceWindowRegistration(router: router, center: commands))
            .onReceive(model.workspaceHost.$destination) { ref in
                guard let ref, commands.currentRouter === router else { return }
                // Consume only in the active window; another window should not jump.
                Task { @MainActor in
                    guard model.workspaceHost.destination == ref, commands.currentRouter === router else { return }
                    model.workspaceHost.dismissDestination()
                    switch ref.area {
                    case .chats:
                        router.open(.chat, model: model)
                        await model.openSession(id: ref.id)
                    case .artifacts:
                        model.artifacts.select(UUID(uuidString: ref.id))
                        router.open(.artifacts, model: model)
                    case .chip: router.open(.chip, model: model)
                    case .miniChips:
                        if let id = UUID(uuidString: ref.id) { model.miniChips.select(id) }
                        router.open(.miniChips, model: model)
                    case .code: router.open(.code, model: model)
                    case .reviews: router.open(.review, model: model)
                    case .schedules, .inbox: router.open(.schedule, model: model)
                    case .plugins: router.open(.plugins, model: model)
                    case .scratchpad: router.open(.scratch, model: model)
                    case .settings: router.open(.settings, model: model)
                    case .projects: router.open(.chat, model: model)
                    }
                }
            }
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
            case .miniChips:
                MiniChipsView(model: model, team: model.miniChips, back: back,
                              settings: { open(.settings) }, plugins: { open(.plugins) })
            case .settings:
                WorkspaceSettings(model: model, appearance: $appearance, theme: $theme,
                                  automatic: $automatic, manual: $manual, back: back,
                                  origin: router.settingsOrigin, preferredSection: router.settingsSection)
                    .id(router.settingsRequest)
            case .review:
                CodeReviewView(model: model, review: model.codeReview, library: model.plugins, back: back, settings: { open(.settings) })
            case .scratch:
                ScratchView(model: model, pad: model.scratch, audio: model.scratch.audio, back: back)
            case .macLink:
                WorkspaceDevicePage(model: model, host: model.workspaceHost, back: back)
            case .code:
                CodeWorkspaceView(model: model, work: model.coding, actions: model.projectActions, back: back,
                                  requestedAction: router.codePaletteRequest,
                                  claimAction: router.consumeCodePaletteRequest,
                                  reportActionIssue: { router.codePaletteIssue = $0 },
                                  reportSurfaceBusy: router.setCodePaletteSurfaceBusy)
            case .plugins:
                PluginsView(model: model, library: model.plugins, fromTeam: router.pluginsFromTeam, back: back, activityTarget: $router.pluginActivityTarget)
            case .artifacts:
                ArtifactsView(model: model, library: model.artifacts, back: back, settings: { open(.settings) })
            case .stats:
                UsageStatsView(model: model, ledger: model.usage, back: back)
            case .activity:
                WorkspaceActivityView(model: model, back: back, navigate: { router.openActivity($0, model: model) })
            case .schedule:
                ScheduleView(model: model, book: model.schedule, seed: $router.scheduleSeed, searchTarget: $router.scheduleLookup,
                             back: back, settings: { open(.settings) })
            }
        }
        .background(WorkspaceBackground())
        .disabled(model.resetting)
        .environment(\.workspaceTheme, theme)
        .environment(\.workspaceLogo, logo)
        .environment(\.runWorkspaceCommand, { router.perform($0, model: model) })
        .environment(\.schedulePrompt, { prompt in
            guard !model.changingProvider, !model.resetting, !model.branchingChat else { return }
            router.scheduleSeed = prompt
            open(.schedule)
        })
        .sheet(isPresented: $router.showingWebSearch) {
            PluginSheet(model: model, library: model.plugins, plugin: .brave, toTeam: false, didInsert: {})
        }
        .sheet(isPresented: $router.showingWorkspaceSearch) {
            WorkspaceSearchView(model: model) { result in await router.openSearchResult(result, model: model) }
        }
        .sheet(isPresented: $router.showingCommands, onDismiss: { router.finishCodePaletteHandoff(model: model) }) {
            CommandPalette(model: model, codeFirst: router.page == .code,
                           surfaceBusy: router.page == .code && router.codePaletteSurfaceBusy,
                           prepareCode: { try router.stageCodePaletteAction($0, model: model) }) {
                router.perform($0, model: model)
            }
        }
        .alert("Couldn’t open command", isPresented: Binding(get: { router.codePaletteIssue != nil },
                 set: { if !$0 { router.codePaletteIssue = nil } })) {
            Button("OK") { router.codePaletteIssue = nil }
        } message: { Text(router.codePaletteIssue ?? "") }

        .environment(\.openReview, { pull in
            guard !model.codeReview.reviewing, model.plugins.canUse(.github) else { return }
            open(.review)
            model.codeReview.open(pull, using: model.plugins)
        })
        .tint(theme.tint)
        .onAppear {
            appearance.apply()
            LogoArtwork.applyAppIcon(logo, updateFinder: model.libraries?.isTemporary != true)
        }
        .onChange(of: appearance) { $0.apply() }
        .onChange(of: logo) { LogoArtwork.applyAppIcon($0, updateFinder: model.libraries?.isTemporary != true) }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in refreshHoliday() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            model.history.flush()
            _ = model.chip.flush()
            model.miniChips.flushDrafts()
            model.artifacts.flush()
            if model.schedule.needsFlush { model.schedule.retryStorage() }
        }
        .onChange(of: model.resetEpoch) { _ in router.scheduleSeed = nil; router.scheduleLookup = nil }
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
