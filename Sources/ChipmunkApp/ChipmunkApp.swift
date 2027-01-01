import SwiftUI
import ChipmunkCore
import Darwin

/// AppKit can echo the current visibility to the binding on every menu
/// refresh. Writing the same value to AppStorage invalidates other views
/// observing that defaults suite, which can trigger the next menu refresh.
enum ChipMenuVisibility {
    static func insertion(_ preference: Binding<Bool>, ready: Bool) -> Binding<Bool> {
        guard ready else { return .constant(false) }
        return Binding(get: { preference.wrappedValue }, set: { next in
            if preference.wrappedValue != next { preference.wrappedValue = next }
        })
    }
}

@main
struct ChipmunkApp: App {
    @StateObject private var launch: LibraryLaunch
    @StateObject private var commands = WorkspaceCommandCenter()
    @AppStorage private var showChipMenu: Bool
    private let preferences: UserDefaults
    private let isolatedDiagnostic: Bool
    private let localStartupArgs: (port: UInt16, token: String)?
    private var isDiagnostic: Bool { isolatedDiagnostic || localStartupArgs != nil }

    init() {
        let flags = Array(CommandLine.arguments.dropFirst())
        let isolated = flags.contains("--verify-isolated-python")
        isolatedDiagnostic = isolated
        var startup: (port: UInt16, token: String)?
        if let index = flags.firstIndex(of: "--verify-local-startup") {
            guard !isolated, index+2<flags.count, flags.filter({$0=="--verify-local-startup"}).count==1,
                  let port=UInt16(flags[index+1]), port>0,
                  LocalStartupDiagnostic.validToken(flags[index+2]) else {
                try? FileHandle.standardError.write(contentsOf:Data("Invalid local startup fixture arguments. No normal library was opened.\n".utf8))
                Darwin.exit(2)
            }
            startup=(port, flags[index+2])
        }
        localStartupArgs = startup
        let diagnostic = isolated || startup != nil
        if diagnostic && !flags.contains("--temporary-library") {
            try? FileHandle.standardError.write(contentsOf: Data("Use --temporary-library with verification diagnostics. No normal library was opened.\n".utf8))
            Darwin.exit(2)
        }
        let locations: LibraryLocations = flags.contains("--temporary-library") ? .temporary() : .standard
        preferences = locations.preferences
        _launch = StateObject(wrappedValue: LibraryLaunch(locations, autoLoad: !diagnostic))
        _showChipMenu = AppStorage(wrappedValue: true, ChipCompanion.menuKey, store: locations.preferences)
    }

    var body: some Scene {
        WindowGroup("Chipmunk", id: ChipCompanion.windowID) {
            if isolatedDiagnostic {
                IsolatedPythonDiagnosticView()
            } else if let args=localStartupArgs {
                LocalStartupDiagnosticView(locations:launch.locations,model:launch.model,port:args.port,token:args.token)
            } else if let model = launch.model {
                WorkspaceWindow(model: model, commands: commands)
                    .defaultAppStorage(preferences)
            } else {
                LibraryRecovery(locations: launch.locations, issue: launch.issue ?? .storage)
            }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1120, height: 760)
        .commands {
            if !isDiagnostic, let model = launch.model { WorkspaceCommands(model: model, commands: commands) }
        }

        WindowGroup("Chat reference", id: ReferenceChatWindow.windowID, for: String.self) { $sessionID in
            if let model = launch.model, let id = sessionID {
                ReferenceChatWindow(model: model, sessionID: id)
                    .id(id)
                    .defaultAppStorage(preferences)
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "rectangle.on.rectangle").font(.largeTitle)
                    Text("Open a saved chat from Chipmunk").font(.headline)
                    Text("Use a chat’s menu to open a separate read-only reference.")
                        .foregroundStyle(Color.readableSecondary)
                }.frame(minWidth: 380, minHeight: 340).padding(24)
            }
        }
        .defaultSize(width: 650, height: 690)

        Window("Chipmunk Help", id: WorkspaceGuide.windowID) {
            if let model = launch.model {
                WorkspaceGuide(model: model, commands: commands)
                    .defaultAppStorage(preferences)
            }
        }
        .defaultSize(width: 710, height: 495)

        MenuBarExtra(isInserted: ChipMenuVisibility.insertion($showChipMenu, ready: !isDiagnostic && launch.model != nil)) {
            if let model = launch.model {
                ChipMenu(model: model, commands: commands)
                    .defaultAppStorage(preferences)
            }
        } label: {
            if let icon = LogoArtwork.image(.original, pixels: 40, monochrome: true) {
                Image(nsImage: NSImage(cgImage: icon, size: NSSize(width: 19, height: 19)))
                    .renderingMode(.template).accessibilityLabel("Chipmunk menu")
            } else {
                Image(systemName: "bubble.left.and.bubble.right").accessibilityLabel("Chipmunk menu")
            }
        }.menuBarExtraStyle(.window)
    }
}

struct WorkspaceCommands: Commands {
    @Environment(\.openWindow) private var openWindow
    @FocusedValue(\.transcriptFindCommands) private var transcriptFind
    @FocusedValue(\.codingSourceFind) private var sourceFind
    @FocusedValue(\.codingDiffFind) private var diffFind
    @FocusedValue(\.codingDraftFind) private var draftFind
    @FocusedValue(\.isReferenceChatWindow) private var referenceWindow
    @FocusedValue(\.quickChatSwitch) private var quickChatSwitch
    @ObservedObject var model: ChatViewModel
    @ObservedObject var commands: WorkspaceCommandCenter

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { commands.openSettings(in: model) }
                .keyboardShortcut(",", modifiers: .command)
                .disabled(!commands.canOpenSettings(in: model))
        }
        CommandGroup(replacing: .help) {
            Button("Chipmunk Help") { openWindow(id: WorkspaceGuide.windowID) }
                .keyboardShortcut("?", modifiers: .command)
        }
        CommandMenu("Workspace") {
            ForEach(Array(WorkspaceGuide.destinations.enumerated()), id: \.element.rawValue) { index, command in
                if index == 4 || index == 8 { Divider() }
                Button(command.info.title) {
                    commands.showWorkspace(command, model: model, openWindow: openWindow)
                }.keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
                    .disabled(model.resetting || model.changingProvider)
            }
            Divider()
            Button("Activity") { commands.showWorkspace(.activity, model: model, openWindow: openWindow) }
                .disabled(model.resetting || model.changingProvider || model.branchingChat)
            Button("Stats") { commands.showWorkspace(.stats, model: model, openWindow: openWindow) }
                .keyboardShortcut("u", modifiers: [.command, .option])
                .disabled(model.resetting || model.changingProvider)
        }
        CommandGroup(after: .textEditing) {
            Menu("Find") {
                let findSurface = WorkspaceFindSurface.resolve(hasDraftEditor: draftFind != nil, hasDiff: diffFind != nil,
                                                              hasSource: sourceFind != nil, conversationReady: transcriptFind?.canFind == true)
                if findSurface == .draftEditor, let draftFind {
                    Button("Find in Working Copy…") { draftFind.find() }
                        .keyboardShortcut("f", modifiers: .command)
                        .disabled(!draftFind.canFind)
                    Button("Find Next") { draftFind.next() }
                        .keyboardShortcut("g", modifiers: .command)
                        .disabled(!draftFind.canNavigate)
                    Button("Find Previous") { draftFind.previous() }
                        .keyboardShortcut("g", modifiers: [.shift, .command])
                        .disabled(!draftFind.canNavigate)
                } else if findSurface == .diff, let diffFind {
                    Button("Find in Diff…") { diffFind.find() }
                        .keyboardShortcut("f", modifiers: .command)
                        .disabled(!diffFind.canFind)
                    Button("Next Diff Change or Match") { diffFind.next() }
                        .keyboardShortcut("g", modifiers: .command)
                        .disabled(!diffFind.canNavigate)
                    Button("Previous Diff Change or Match") { diffFind.previous() }
                        .keyboardShortcut("g", modifiers: [.shift, .command])
                        .disabled(!diffFind.canNavigate)
                } else if findSurface == .source, let sourceFind {
                    Button("Find in Source…") { sourceFind.find() }
                        .keyboardShortcut("f", modifiers: .command)
                        .disabled(!sourceFind.canFind)
                    Button("Find Next") { sourceFind.next() }
                        .keyboardShortcut("g", modifiers: .command)
                        .disabled(!sourceFind.canNavigate)
                    Button("Find Previous") { sourceFind.previous() }
                        .keyboardShortcut("g", modifiers: [.shift, .command])
                        .disabled(!sourceFind.canNavigate)
                    Divider()
                    Button("Go to Line…") { sourceFind.goToLine() }
                        .keyboardShortcut("l", modifiers: .command)
                        .disabled(!sourceFind.canFind)
                } else {
                    Button("Find in Conversation…") { if findSurface == .conversation { transcriptFind?.find() } }
                        .keyboardShortcut("f", modifiers: .command)
                        .disabled(findSurface != .conversation || transcriptFind?.canFind != true)
                    Button("Find Next") { if findSurface == .conversation { transcriptFind?.next() } }
                        .keyboardShortcut("g", modifiers: .command)
                        .disabled(findSurface != .conversation || transcriptFind?.canNavigate != true)
                    Button("Find Previous") { if findSurface == .conversation { transcriptFind?.previous() } }
                        .keyboardShortcut("g", modifiers: [.shift, .command])
                        .disabled(findSurface != .conversation || transcriptFind?.canNavigate != true)
                }
            }
        }
        CommandGroup(replacing: .newItem) {
            Button("New Chat") { commands.newChat(in: nil, model: model) }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(referenceWindow == true || !commands.canStartNewChat(in: model))
            Button("Switch Chat…") { quickChatSwitch?.show() }
                .keyboardShortcut("j", modifiers: [.command, .option])
                .disabled(referenceWindow == true || quickChatSwitch?.available != true)
            Button("Search Workspace…") { commands.showWorkspace(.find, model: model, openWindow: openWindow) }
                .keyboardShortcut("f", modifiers: [.command, .option])
                .disabled(model.resetting || model.changingProvider)
            Button("Search Commands…") { commands.currentRouter?.showingCommands = true }
                .keyboardShortcut("k", modifiers: .command)
                .disabled(referenceWindow == true || !commands.canShowCommandPalette || model.resetting || model.changingProvider || model.branchingChat)
            Button("Open Scratchpad") { commands.showWorkspace(.scratch, model: model, openWindow: openWindow) }
                .keyboardShortcut("v", modifiers: [.command, .option])
            Button("Show Floating Chip") { commands.showChip(model: model, openWindow: openWindow) }
                .keyboardShortcut("c", modifiers: [.command, .option])
                .disabled(model.resetting)
        }
    }
}
