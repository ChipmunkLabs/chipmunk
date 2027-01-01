import SwiftUI

/// A plain settings card; its rows keep their labels readable and only show
/// controls when relevant. No data access or model work happens on navigation.
struct SettingsCard<Content: View>: View {
    let title: String
    var detail: String = ""
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                if !detail.isEmpty {
                    Text(detail).font(.callout).foregroundStyle(Color.readableSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            content()
        }
        .padding(17).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.033), in: RoundedRectangle(cornerRadius: 13))
        .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(Color.primary.opacity(0.075)))
    }
}

struct SettingsExplanation: View {
    let title: String
    let detail: String
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.callout.weight(.semibold))
            Text(detail).font(.caption).foregroundStyle(Color.readableSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct GeneralWorkspaceSettings: View {
    @ObservedObject var model: ChatViewModel
    @AppStorage(WorkspaceReadingSize.key) private var reading = WorkspaceReadingSize.standard
    @AppStorage(WorkspaceReadingWidth.key) private var readingWidth = WorkspaceReadingWidth.standard

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SettingsCard(title: "Chat & keyboard", detail: "Changes apply immediately and are saved on this Mac.") {
                SettingsExplanation(title: "Send a message", detail: "Choose how to send in Chat and MiniChips. Return still selects open command or reference suggestions.")
                WorkspaceChoice(label: "Send shortcut", icon: "return", values: ComposerSendShortcut.allCases,
                                selection: $model.composerSendShortcut, title: { $0.rawValue }, summary: { $0.help })
                Divider()
                SettingsExplanation(title: "Default reply instructions", detail: "A saved preference added to every regular chat request, including reviewed cloud requests. Use an editable prompt or slash command to change an individual task. Chip and MiniChips have their own instructions.")
                WorkspaceChoice(label: "Default reply instructions", icon: "text.alignleft", values: ReplyStyle.allCases,
                                selection: $model.replyStyle, title: { $0.rawValue }, summary: { $0.detail })
                Text(model.replyStyle.instructions ?? "Default: no additional style instructions.")
                    .font(.caption).foregroundStyle(Color.readableSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Divider()
                Toggle(isOn: $model.followsLiveReply) {
                    SettingsExplanation(title: "Follow live replies", detail: "Automatically follow incoming text when you're at the bottom of a chat. Reading earlier messages never jumps you down.")
                }.toggleStyle(.switch)
            }
            SettingsCard(title: "Reading & layout", detail: "Choose a comfortable text size and conversation width for this Mac.") {
                WorkspaceChoice(label: "Text size", icon: "textformat.size", values: WorkspaceReadingSize.allCases,
                                selection: $reading, title: { $0.rawValue }, summary: { $0.summary })
                Text("Read the next step at a comfortable size.")
                    .font(.system(size: reading.pointSize)).lineSpacing(reading.lineSpacing)
                    .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
                WorkspaceChoice(label: "Chat width", icon: "rectangle.arrowtriangle.2.inward", values: WorkspaceReadingWidth.allCases,
                                selection: $readingWidth, title: { $0.rawValue }, summary: { $0.summary })
                Text("Text size applies to conversation text, Markdown and equations. Width changes main chat and team layouts.")
                    .font(.caption).foregroundStyle(Color.readableSecondary)
            }
            SettingsCard(title: "When you open Chipmunk") {
                SettingsExplanation(title: "Chat on launch", detail: "Pick up where you left off or open a new draft. Existing conversations and saved drafts are kept.")
                WorkspaceChoice(label: "Chat on launch", icon: "macwindow", values: ChatStartup.allCases,
                                selection: $model.chatStartup, title: { $0.rawValue })
            }
            HStack {
                Text("These choices do not change your model or account permissions.")
                    .font(.caption).foregroundStyle(Color.readableSecondary)
                Spacer()
                Button("Restore defaults") {
                    model.composerSendShortcut = .returnKey
                    model.replyStyle = .balanced
                    model.chatStartup = .continueLast
                    model.followsLiveReply = true
                    reading = .standard; readingWidth = .standard
                }.buttonStyle(ActionStyle(.secondary, compact: true))
            }
        }.disabled(model.resetting || model.changingProvider)
    }
}

struct SidebarWorkspaceSettings: View {
    @AppStorage(SidebarPins.key) private var pins = SidebarPins()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SettingsCard(title: "Always visible", detail: "These three destinations stay at the top. Your pinned conversations are separate.") {
                ForEach(SidebarPins.fixed, id: \.self) { item in
                    HStack(spacing: 10) {
                        item.icon.frame(width: 20)
                        Text(item.rawValue).font(.callout.weight(.medium))
                        Spacer()
                        Image(systemName: "lock.fill").foregroundStyle(Color.readableSecondary).accessibilityLabel("Always visible")
                    }
                }
            }
            SettingsCard(title: "Workspace tools", detail: "Turn a tool on to pin it; otherwise it lives under More. Move tools using the up/down buttons, or drag them in More → Customize sidebar.") {
                ForEach(pins.order, id: \.self) { tool in
                    HStack(spacing: 8) {
                        Toggle(isOn: Binding(get: { pins.contains(tool) }, set: { value in
                            pins.setVisible(value, tool: tool)
                        })) {
                            HStack(spacing: 9) {
                                tool.page.icon.frame(width: 20)
                                SettingsExplanation(title: tool.page.rawValue, detail: tool.detail)
                            }
                        }.toggleStyle(.checkbox).accessibilityLabel("Show \(tool.page.rawValue) in sidebar")
                        Spacer(minLength: 0)
                        move(tool, by: -1)
                        move(tool, by: 1)
                    }
                    if tool != pins.order.last { Divider() }
                }
                HStack {
                    Text("\(pins.pinned.count) shown · \(pins.more.count) under More")
                        .font(.caption).foregroundStyle(Color.readableSecondary)
                    Spacer()
                    Button("Restore sidebar defaults") { pins = SidebarPins() }.buttonStyle(ActionStyle(.secondary, compact: true))
                }
            }
        }
    }

    private func move(_ tool: SidebarTool, by offset: Int) -> some View {
        Button {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) { pins.move(tool, by: offset) }
        } label: {
            Image(systemName: offset < 0 ? "chevron.up" : "chevron.down")
                .font(.system(size: 11, weight: .medium)).frame(width: 27, height: 29)
        }.buttonStyle(WorkspaceButtonStyle(radius: 7)).disabled(!pins.canMove(tool, by: offset))
            .accessibilityLabel("Move \(tool.page.rawValue) \(offset < 0 ? "up" : "down")")
    }
}

struct CompanionWorkspaceSettings: View {
    @ObservedObject var pet: DesktopPet
    @AppStorage(ChipCompanion.menuKey) private var showChipMenu = true

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SettingsCard(title: "Menu bar", detail: "Reach Chipmunk without searching for its main window.") {
                Toggle(isOn: $showChipMenu) {
                    SettingsExplanation(title: "Show Chipmunk in the menu bar", detail: "Show status and open workspace shortcuts in one click from your Mac’s menu bar.")
                }.toggleStyle(.switch)
                Label("You can reopen this setting anytime with Command–comma.", systemImage: "keyboard")
                    .font(.caption).foregroundStyle(Color.readableSecondary)
            }
            SettingsCard(title: "Desktop companion", detail: "Choose whether Chip appears and how it behaves on the desktop.") {
                PetControls(pet: pet)
            }
        }
    }
}

struct UsageWorkspaceSettings: View {
    @ObservedObject var model: ChatViewModel
    @ObservedObject var ledger: UsageLedger
    var body: some View {
        UsageStatsView(model: model, ledger: ledger, back: {}, embedded: true)
    }
}

struct PrivacyWorkspaceSettings: View {
    @ObservedObject var model: ChatViewModel
    @Environment(\.runWorkspaceCommand) private var navigate
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SettingsCard(title: "Local by default", detail: "You're in control of which information leaves your Mac.") {
                SettingsExplanation(title: "Apple Intelligence and local servers", detail: "Apple's built-in model runs on-device. A local server must be configured explicitly. Cloud requests are separate and reviewed; there is no silent paid fallback.")
                Divider()
                SettingsExplanation(title: "Project files and commands", detail: "Select a project and review proposed changes and commands before applying or running them. Approved commands use your macOS permissions; Chipmunk is not an OS sandbox.")
            }
            SettingsCard(title: "Manage access") {
                accessRow(.plugins, title: "Plugins & project grants", detail: "Review service connections, search access and separately approved writes.")
                Divider()
                accessRow(.mac, title: "Paired devices", detail: "Check linked devices and revoke access when you no longer need it.")
                Divider()
                accessRow(.schedule, title: "Scheduled tasks", detail: "See tasks, source choices, and paused or active schedules.")
            }
            SettingsCard(title: "Data on this Mac", detail: "Chat history, workspace data and usage metadata stay in your library. Exported backups are not encrypted by Chipmunk. Store them privately.") {
                Text(model.libraries?.isTemporary == true ? "Current library: temporary isolated library" : "Use Data & backup to review library locations, backup and reset.")
                    .font(.callout).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
    private func accessRow(_ command: WorkspaceCommand, title: String, detail: String) -> some View {
        Button { navigate(command) } label: {
            HStack(spacing: 12) {
                Image(systemName: command.info.icon).font(.system(size: 17)).frame(width: 25)
                    .foregroundStyle(Color.readableSecondary)
                SettingsExplanation(title: title, detail: detail)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Color.readableSecondary)
            }.padding(4).contentShape(Rectangle())
        }.buttonStyle(WorkspaceButtonStyle(radius: 8))
    }
}

struct HelpWorkspaceSettings: View {
    @ObservedObject var model: ChatViewModel
    @Environment(\.openWindow) private var openWindow
    private var version: String {
        let info = Bundle.main.infoDictionary ?? [:]
        guard let version = info["CFBundleShortVersionString"] as? String else { return "Development build" }
        let build = info["CFBundleVersion"] as? String ?? ""
        return build.isEmpty ? "Version \(version)" : "Version \(version) (\(build))"
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SettingsCard(title: "Get started") {
                HStack(spacing: 12) {
                    ChipmunkMark(size: 58)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Chipmunk").font(.title2.weight(.semibold))
                        Text(version).font(.callout).foregroundStyle(Color.readableSecondary)
                        Text("Developed by Donghui Kim").font(.caption)
                        Text("Your models. Your workspace. Your decisions.").font(.caption)
                    }
                    Spacer(minLength: 0)
                }
                Button("Open Chipmunk Help") { openWindow(id: WorkspaceGuide.windowID) }
                    .buttonStyle(ActionStyle(.primary))
            }
            ReleaseUpdatesCard(installedVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
            SettingsCard(title: "Keyboard shortcuts", detail: "Use these anywhere in the workspace where the action is available.") {
                shortcut("New chat", "⌘ N")
                shortcut("Find in conversation", "⌘ F")
                shortcut("Next / previous match", "⌘ G / ⇧ ⌘ G")
                shortcut("Search workspace", "⌥ ⌘ F")
                shortcut("Search commands", "⌘ K")
                shortcut("Open Settings", "⌘ ,")
                shortcut("Open Stats", "⌥ ⌘ U")
                shortcut("Open Scratchpad", "⌥ ⌘ V")
                shortcut("Show floating Chip", "⌥ ⌘ C")
                shortcut("Send (Chat & MiniChips)", model.composerSendShortcut == .returnKey ? "↩ or ⌘ ↩" : "⌘ ↩")
                shortcut("New line", model.composerSendShortcut == .returnKey ? "⇧ ↩" : "↩")
            }
        }
    }
    private func shortcut(_ title: String, _ keys: String) -> some View {
        HStack {
            Text(title).font(.callout)
            Spacer()
            Text(keys).font(.system(size: 12, weight: .medium, design: .monospaced))
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(Color.primary.opacity(0.065), in: RoundedRectangle(cornerRadius: 6))
        }.accessibilityElement(children: .combine)
    }
}
