import SwiftUI
import AppKit
import ChipmunkCore

private struct ShowChipPanelKey: EnvironmentKey {
    static let defaultValue: (() -> Void)? = nil
}

extension EnvironmentValues {
    var showChipPanel: (() -> Void)? {
        get { self[ShowChipPanelKey.self] }
        set { self[ShowChipPanelKey.self] = newValue }
    }
}

/// One floating view of the same in-memory conversation, never a second
/// session or network client. Closing the panel keeps Chip in the main app.
@MainActor
final class ChipCompanion {
    static let menuKey = "showChipInMenuBar"
    static let windowID = "workspace"
    private var panel: NSPanel?

    static func activate() {
        if #available(macOS 14, *) { NSApp.activate() }
        else { NSApp.activate(ignoringOtherApps: true) }
    }

    func show(model: ChatViewModel, navigate: @escaping (WorkspaceCommand) -> Void) {
        if panel == nil {
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 578),
                                styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                                backing: .buffered, defer: false)
            panel.title = "Chip"
            panel.titleVisibility = .hidden
            panel.titlebarAppearsTransparent = true
            panel.isMovableByWindowBackground = true
            panel.isFloatingPanel = true
            panel.level = .floating
            panel.hidesOnDeactivate = false
            panel.isReleasedWhenClosed = false
            panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            panel.contentMinSize = NSSize(width: 364, height: 490)
            panel.contentMaxSize = NSSize(width: 730, height: 1100)
            panel.contentView = NSHostingView(rootView: ChipCompanionView(model: model) { [weak panel] action in
                panel?.orderOut(nil)
                navigate(action)
            }.defaultAppStorage(model.libraries?.preferences ?? .standard))
            if let screen = NSScreen.main?.visibleFrame {
                panel.setFrameTopLeftPoint(CGPoint(x: screen.maxX - panel.frame.width - 24, y: screen.maxY - 24))
            } else { panel.center() }
            self.panel = panel
        }
        Self.activate()
        panel?.makeKeyAndOrderFront(nil)
    }
}

struct ChipCompanionView: View {
    @ObservedObject var model: ChatViewModel
    let navigate: (WorkspaceCommand) -> Void
    @AppStorage("accentTheme") private var theme = WorkspaceTheme.chipmunk

    var body: some View {
        ChipView(model: model, chip: model.chip, back: nil, settings: { navigate(.models) }, compact: true)
            .environment(\.runWorkspaceCommand, navigate)
            .environment(\.workspaceTheme, theme)
            .disabled(model.resetting)
            .tint(theme.tint)
            .background(WorkspaceBackground().ignoresSafeArea())
    }
}

/// A deliberately display-safe menu snapshot. A route/model selection is
/// not a claim about an active cloud request, nor does opening this panel
/// start a connection, model call or refresh.
struct ChipMenuStatus: Equatable {
    enum State: String, Equatable {
        case ready = "Ready", working = "Working", checking = "Connecting"
        case setup = "Model setup", offline = "Model offline", changing = "Please wait"

        var icon: String {
            switch self {
            case .ready: return "checkmark.circle.fill"
            case .working: return "waveform.circle.fill"
            case .checking, .changing: return "clock.fill"
            case .setup: return "gearshape.fill"
            case .offline: return "exclamationmark.circle.fill"
            }
        }

        var color: Color {
            switch self {
            case .ready: return .green
            case .working: return .blue
            case .offline: return .orange
            case .checking, .changing, .setup: return Color.readableSecondary
            }
        }
    }

    let state: State
    let route: String
    let selection: String?
    let detail: String

    init(connection: ConnectionState, endpointConfigured: Bool, onDevice: Bool, selectedModel: String,
         isGenerating: Bool, discovering: Bool, changing: Bool, resetting: Bool, credentialProblem: Bool) {
        route = onDevice ? "Apple on-device" : "Local model"
        // Model label only: never copy the user-configured endpoint URL,
        // API key, account identity or diagnostic message into the menu.
        let label = selectedModel.trimmingCharacters(in: .whitespacesAndNewlines)
        selection = label.isEmpty ? nil : label
        if resetting || changing {
            state = .changing
            detail = resetting ? "Updating the local workspace." : "Switching model provider."
        } else if isGenerating {
            state = .working
            detail = "An inference or workspace task is running."
        } else if credentialProblem {
            state = .offline
            detail = "Reconnect your local model in Settings."
        } else if !endpointConfigured && !connection.isConnected {
            state = .setup
            detail = "Choose a model provider in Settings."
        } else if discovering || connection == .checking {
            state = .checking
            detail = "Checking the model connection."
        } else if !connection.isConnected {
            state = .offline
            detail = onDevice ? "Apple model is unavailable on this Mac." : "The local model server is not reachable."
        } else if selection == nil {
            state = .setup
            detail = "Choose a model to start chatting."
        } else {
            state = .ready
            detail = "Selected local model is connected."
        }
    }

    @MainActor init(_ model: ChatViewModel) {
        self.init(connection: model.connection, endpointConfigured: model.endpoint != nil,
                  onDevice: model.endpoint?.isOnDevice == true, selectedModel: model.selectedModel,
                  isGenerating: model.isGenerating, discovering: model.discoveringModels,
                  changing: model.changingProvider, resetting: model.resetting,
                  credentialProblem: model.credentialIssue != nil)
    }
}

/// A compact, redacted view of current work. Never use the pet's cached
/// animation state: the computer can be busy while its mascot is hidden.
struct ChipMenuActivity {
    let rows: [PetSignal]

    init(signals: [PetSignal]) {
        // One row for each destination, sorted by urgency, not by content.
        // Provider setup already has a dedicated card above Activity.
        let actionable = signals.enumerated().filter {
            $0.element.state.priority > 0 && $0.element.page != .settings
        }.sorted {
            if $0.element.state.priority == $1.element.state.priority { return $0.offset < $1.offset }
            return $0.element.state.priority > $1.element.state.priority
        }
        var seen = Set<WorkspaceCommand>()
        rows = actionable.map(\.element).filter { seen.insert($0.page).inserted }
    }

    @MainActor init(model: ChatViewModel, now: Date) {
        self.init(signals: PetSignal.read(model, now: now))
    }

    /// An old menu row may disappear or refer to a different review by
    /// the time the owner clicks. Re-read before routing; never auto-approve.
    func stillCurrent(_ signal: PetSignal) -> Bool { rows.contains(signal) }

    var reviewCount: Int { rows.filter { $0.state == .waiting }.count }
    var attentionCount: Int { rows.filter { $0.state == .error || $0.state == .disconnected }.count }
}

struct ChipMenu: View {
    @ObservedObject var model: ChatViewModel
    @ObservedObject var commands: WorkspaceCommandCenter
    var navigationOverride: ((WorkspaceCommand) -> Void)? = nil
    @Environment(\.openWindow) private var openWindow
    @Environment(\.colorScheme) private var scheme

    private var status: ChipMenuStatus { ChipMenuStatus(model) }
    private var navigating: Bool { !model.resetting && !model.changingProvider }
    private let primaryCommands: [WorkspaceCommand] = [.new, .chip, .team, .code, .stats, .schedule]
    private let utilityCommands: [WorkspaceCommand] = [.scratch, .mac, .settings]

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            header
            modelCard
            HStack(spacing: 7) {
                Button { go(.chat) } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "macwindow")
                        Text("Open Chipmunk").fontWeight(.semibold)
                    }.font(.system(size: 13)).frame(maxWidth: .infinity, minHeight: 35)
                }.buttonStyle(ChipMenuPrimaryStyle()).disabled(!navigating)
                    .accessibilityIdentifier("chip-menu-open")
                Button {
                    commands.showChip(model: model, openWindow: openWindow)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "rectangle.on.rectangle")
                        Text("Floating Chip")
                    }.font(.system(size: 12, weight: .medium)).frame(minHeight: 35).padding(.horizontal, 9)
                        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 9))
                }.buttonStyle(WorkspaceButtonStyle(radius: 9)).disabled(!navigating)
                    .accessibilityIdentifier("chip-menu-floating")
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Workspace").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.readableSecondary)
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
                    ForEach(primaryCommands, id: \.rawValue) { command in
                        shortcut(command)
                    }
                }
            }
            ChipMenuUsage(usage: model.usage) { go(.stats) }
                .disabled(!navigating)
            ChipMenuActivityPanel(model: model, navigate: go)
                .disabled(!navigating)

            Divider().opacity(0.6)
            ChipMenuPetControls(pet: model.pet).disabled(!navigating)

            Divider().opacity(0.6)
            HStack(spacing: 5) {
                ForEach(utilityCommands, id: \.rawValue) { command in
                    Button { go(command) } label: {
                        VStack(spacing: 5) {
                            Image(systemName: command.info.icon).font(.system(size: 15, weight: .medium))
                            Text(command.info.title).font(.system(size: 10, weight: .medium)).lineLimit(1)
                        }.frame(maxWidth: .infinity, minHeight: 38)
                    }
                    .buttonStyle(WorkspaceButtonStyle(radius: 8)).disabled(!navigating)
                    .accessibilityLabel(command.info.title)
                    .accessibilityIdentifier("chip-menu-" + command.rawValue)
                    .help(command.info.detail)
                }
            }
            HStack {
                Text("Your workspace, at a glance.")
                    .font(.system(size: 10)).foregroundStyle(Color.readableSecondary)
                    .accessibilityHidden(true)
                Spacer()
                Button("Quit Chipmunk") { NSApp.terminate(nil) }
                    .font(.system(size: 11, weight: .medium))
                    .buttonStyle(WorkspaceButtonStyle(radius: 5)).foregroundStyle(Color.readableSecondary)
                    .accessibilityIdentifier("chip-menu-quit")
            }
        }
        .padding(15)
        .frame(width: 338)
        .background {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(scheme == .dark ? Color(white: 0.13) : Color(white: 0.985))
        }
        .accessibilityIdentifier("chip-menu-panel")
    }

    private var header: some View {
        HStack(spacing: 10) {
            ChipmunkMark(size: 36, logo: .original)
            VStack(alignment: .leading, spacing: 3) {
                Text("Chipmunk").font(.system(size: 20, weight: .semibold, design: .rounded))
                    .accessibilityAddTraits(.isHeader)
                Text("Your personal workspace").font(.system(size: 11)).foregroundStyle(Color.readableSecondary)
            }
            Spacer(minLength: 0)
            HStack(spacing: 4) {
                Image(systemName: status.state.icon).font(.system(size: 10, weight: .semibold))
                Text(status.state.rawValue).font(.system(size: 11, weight: .semibold)).lineLimit(1)
            }
            .foregroundStyle(status.state.color)
            .padding(.horizontal, 7).padding(.vertical, 5)
            .background(status.state.color.opacity(0.10), in: Capsule())
            .accessibilityLabel("Status: " + status.state.rawValue)
        }
    }

    private var modelCard: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: "cpu").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.warmAccent)
                Text(status.route).font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.readableSecondary)
                Spacer()
                if status.state == .setup || status.state == .offline {
                    Button("Model settings…") { go(.models) }
                        .font(.system(size: 11, weight: .medium)).buttonStyle(.link).disabled(!navigating)
                }
            }
            Text(verbatim: status.selection ?? "No model selected")
                .font(.system(size: 14, weight: .semibold))
                .lineLimit(2).truncationMode(.middle)
                .accessibilityLabel("Selected local model: " + (status.selection ?? "None"))
            Text(status.detail).font(.system(size: 11)).foregroundStyle(Color.readableSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(11).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
    }

    private func shortcut(_ command: WorkspaceCommand) -> some View {
        Button { go(command) } label: {
            HStack(spacing: 7) {
                Image(systemName: command.info.icon)
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 19).foregroundStyle(Color.warmAccent)
                Text(command.info.title).font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(Color.readableSecondary)
            }
            .padding(.horizontal, 8).frame(minHeight: 33)
            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(WorkspaceButtonStyle(radius: 8))
        .disabled(!navigating || (command == .new && model.isStreaming))
        .accessibilityIdentifier("chip-menu-" + command.rawValue)
        .help(command.info.detail)
    }

    private func go(_ command: WorkspaceCommand) {
        guard navigating, command != .new || !model.isStreaming else { return }
        if let navigationOverride { navigationOverride(command) }
        else { commands.showWorkspace(command, model: model, openWindow: openWindow) }
    }
}

private struct ChipMenuPrimaryStyle: ButtonStyle {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(scheme == .dark ? Color.black : Color.white)
            .background(scheme == .dark ? Color.white : Color(white: 0.15), in: RoundedRectangle(cornerRadius: 9))
            .opacity(enabled ? (configuration.isPressed ? 0.74 : 1) : 0.42)
    }
}

/// Request counts are owner-visible only inside the popup, not the menu
/// bar glyph. Unknown provider allowances are never displayed as a limit.
private struct ChipMenuUsage: View {
    @ObservedObject var usage: UsageLedger
    let navigate: () -> Void

    var body: some View {
        let current = usage.snapshot()
        Button(action: navigate) {
            HStack(spacing: 7) {
                Image(systemName: "chart.bar.xaxis").foregroundStyle(Color.warmAccent)
                    .font(.system(size: 12, weight: .semibold))
                if usage.issue != nil {
                    Text("Usage history unavailable")
                } else {
                    Text("\(current.day.requests) \(current.day.requests == 1 ? "request" : "requests") · last 24h")
                }
                Spacer(minLength: 0)
                if usage.issue == nil, let remaining = current.localCapRemaining {
                    Text("\(remaining) left").foregroundStyle(remaining == 0 ? Color.orange : Color.readableSecondary)
                }
                Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold))
            }
            .font(.system(size: 11, weight: .medium))
            .padding(.horizontal, 9).frame(minHeight: 28)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
        }.buttonStyle(WorkspaceButtonStyle(radius: 8))
            .accessibilityHint("Open usage and Chipmunk request cap settings")
            .accessibilityIdentifier("chip-menu-usage")
    }
}

private struct ChipMenuActivityPanel: View {
    @ObservedObject var model: ChatViewModel
    let navigate: (WorkspaceCommand) -> Void
    @State private var expanded = false

    var body: some View {
        // Observe nested task state even when Desktop Chip is switched off.
        // Rendering the popup is a read-only operation, never a network refresh.
        TimelineView(.periodic(from: .now, by: 1)) { timeline in
            let activity = ChipMenuActivity(model: model, now: timeline.date)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 5) {
                    Image(systemName: "waveform.path").foregroundStyle(Color.warmAccent)
                    Button { navigate(.activity) } label: {
                        Text("Activity").fontWeight(.semibold)
                    }.buttonStyle(.plain).accessibilityLabel("Open Activity workspace")
                    Spacer()
                    if activity.rows.isEmpty {
                        Text("No active tasks").foregroundStyle(Color.readableSecondary)
                    } else {
                        if activity.reviewCount > 0 {
                            Text("\(activity.reviewCount) to review").foregroundStyle(Color.orange)
                        } else if activity.attentionCount > 0 {
                            Text("\(activity.attentionCount) need attention").foregroundStyle(Color.orange)
                        } else {
                            Text("\(activity.rows.count) active").foregroundStyle(Color.readableSecondary)
                        }
                        if activity.rows.count > 1 {
                            Button {
                                expanded.toggle()
                            } label: {
                                Label(expanded ? "Show less" : "Show all", systemImage: expanded ? "chevron.up" : "chevron.down")
                                    .labelStyle(.iconOnly)
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel(expanded ? "Show less activity" : "Show all activity")
                            .accessibilityIdentifier("chip-menu-activity-expand")
                        }
                    }
                }.font(.system(size: 11))
                if !activity.rows.isEmpty {
                    if expanded && activity.rows.count > 1 {
                        ScrollView {
                            VStack(spacing: 3) {
                                ForEach(activity.rows, id: \.page.rawValue) { row in activityRow(row) }
                            }
                        }.frame(height: min(CGFloat(activity.rows.count * 29), 116))
                    } else if let row = activity.rows.first {
                        activityRow(row)
                    }
                }
            }
            .padding(.horizontal, 9).padding(.vertical, 7)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
            .accessibilityIdentifier("chip-menu-activity")
        }
    }

    private func activityRow(_ row: PetSignal) -> some View {
        Button {
            guard !model.resetting, !model.changingProvider,
                  ChipMenuActivity(model: model, now: Date()).stillCurrent(row) else { return }
            navigate(row.page)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: row.page.info.icon)
                    .frame(width: 15)
                Text(row.page.info.title).lineLimit(1)
                Spacer(minLength: 0)
                Text(row.state.rawValue).lineLimit(1)
                    .foregroundStyle(row.state == .waiting || row.state == .error || row.state == .disconnected
                                     ? Color.orange : Color.readableSecondary)
                Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold))
            }
            .font(.system(size: 11, weight: .medium))
            .padding(.horizontal, 4).frame(minHeight: 26)
            .contentShape(Rectangle())
        }.buttonStyle(WorkspaceButtonStyle(radius: 5))
            .accessibilityLabel(row.page.info.title + ": " + row.state.rawValue)
            .accessibilityHint("Open this workspace to inspect activity")
            .accessibilityIdentifier("chip-menu-activity-" + row.page.rawValue)
    }
}

private struct ChipMenuPetControls: View {
    @ObservedObject var pet: DesktopPet

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: $pet.options.enabled) {
                HStack(spacing: 6) {
                    Image(systemName: "pawprint.fill").foregroundStyle(Color.warmAccent)
                    Text("Desktop Chip").font(.system(size: 12, weight: .semibold))
                }
            }.toggleStyle(.switch).controlSize(.mini)
                .accessibilityIdentifier("chip-menu-pet")
            if pet.options.enabled {
                HStack(spacing: 8) {
                    if pet.snoozedUntil != nil {
                        Text("Hidden temporarily").font(.system(size: 11)).foregroundStyle(Color.readableSecondary)
                        Spacer()
                        Button("Show now") { pet.resume() }.buttonStyle(.link)
                    } else {
                        Button {
                            pet.openTask()
                        } label: {
                            Label(pet.signal.state.rawValue, systemImage: "circle.grid.2x2")
                                .lineLimit(1)
                        }.buttonStyle(.link)
                        Spacer()
                        Button("Hide 30 min") { pet.snooze() }.buttonStyle(.link)
                    }
                }.font(.system(size: 11))
            }
        }
    }
}
