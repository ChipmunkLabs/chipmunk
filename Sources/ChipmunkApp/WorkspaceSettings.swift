import SwiftUI
import ChipmunkCore

enum WorkspaceAppearance: String, CaseIterable {
    case system = "System", light = "Light", dark = "Dark"

    /// Apply one app-wide override, including inactive windows. Clearing it
    /// restores live system appearance changes without reopening the window.
    @MainActor func apply() {
        switch self {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }
}

enum WorkspaceTheme: String, CaseIterable {
    case chipmunk = "Chipmunk", claude = "Claude", chatGPT = "ChatGPT", cursor = "Cursor"

    var color: Color {
        switch self {
        case .chipmunk: return .warmAccent
        case .claude: return Color(red: 0.83, green: 0.45, blue: 0.32)
        case .chatGPT: return Color(nsColor: .labelColor)
        case .cursor: return Color(red: 0.47, green: 0.49, blue: 0.94)
        }
    }

    var tint: Color { self == .chipmunk ? .blue : color }
}

private struct ThemeKey: EnvironmentKey {
    static let defaultValue = WorkspaceTheme.chipmunk
}

extension EnvironmentValues {
    var workspaceTheme: WorkspaceTheme {
        get { self[ThemeKey.self] }
        set { self[ThemeKey.self] = newValue }
    }
}

struct WorkspaceSettings: View {
    @ObservedObject var model: ChatViewModel
    @Binding var appearance: WorkspaceAppearance
    @Binding var theme: WorkspaceTheme
    @Binding var automatic: Bool
    @Binding var manual: WorkspaceLogo
    let back: () -> Void
    var fromChip = false
    @State private var pane = Pane.appearance

    private enum Pane: String, CaseIterable {
        case appearance = "Appearance", api = "Local API", reset = "Data & reset"

        var symbol: String {
            switch self {
            case .appearance: return "paintpalette"
            case .api: return "server.rack"
            case .reset: return "externaldrive"
            }
        }
    }

    var body: some View {
        GeometryReader { bounds in
            let wide = bounds.size.width >= 780
            let compact = bounds.size.height < 660
            HStack(spacing: 0) {
                if wide {
                    navigation
                    Divider().ignoresSafeArea()
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if wide {
                            Text(pane.rawValue).font(.system(size: compact ? 24 : 28, weight: .semibold))
                                .accessibilityAddTraits(.isHeader)
                        } else {
                            HStack {
                                ChipmunkMark(size: 26)
                                Text("Settings").font(.title2.weight(.semibold))
                                    .accessibilityAddTraits(.isHeader)
                                Spacer()
                                backButton
                            }
                            .disabled(model.resetting || model.changingProvider)
                            Picker("Settings", selection: $pane) {
                                ForEach(Pane.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                            }
                            .labelsHidden().pickerStyle(.segmented)
                            .disabled(model.resetting || model.changingProvider)
                        }
                        switch pane {
                        case .api: LocalAPISettings(model: model).id(model.resetEpoch)
                        case .appearance:
                            AppearanceSettings(appearance: $appearance, theme: $theme,
                                               automatic: $automatic, manual: $manual, compact: compact)
                        case .reset: ResetSettings(model: model)
                        }
                    }
                    .frame(maxWidth: 660, alignment: .leading)
                    .padding(.horizontal, wide ? 36 : 16).padding(.vertical, compact ? 14 : 32)
                    .frame(maxWidth: .infinity)
                }
                .id(pane)
            }
        }
        .onAppear { if fromChip { pane = .api } }
    }

    private var backButton: some View {
        BackToChat(action: back, title: fromChip ? "Back to Chip" : "Back to chat")
            .foregroundStyle(Color.readableSecondary)
    }

    private var navigation: some View {
        VStack(alignment: .leading, spacing: 4) {
            backButton
            Text("Settings").font(.system(size: 22, weight: .semibold))
                .padding(.leading, 10).padding(.top, 24).padding(.bottom, 12)
                .accessibilityAddTraits(.isHeader)
            ForEach(Pane.allCases, id: \.self) { item in
                Button { pane = item } label: {
                    HStack(spacing: 10) {
                        Image(systemName: item.symbol).frame(width: 18)
                        Text(item.rawValue)
                        Spacer()
                    }
                    .font(.system(size: 14, weight: item == pane ? .medium : .regular))
                    .padding(.horizontal, 12).frame(height: 36)
                    .background(Color.primary.opacity(item == pane ? 0.09 : 0),
                                in: RoundedRectangle(cornerRadius: 9))
                }
                .buttonStyle(WorkspaceButtonStyle())
                .accessibilityAddTraits(item == pane ? .isSelected : [])
            }
            Spacer()
            HStack(spacing: 10) {
                ChipmunkMark(size: 32)
                Text("Chipmunk").font(.headline)
            }
            .padding(10)
        }
        .disabled(model.resetting || model.changingProvider)
        .padding(.horizontal, 12).padding(.top, 6).padding(.bottom, 12)
        .frame(width: 206)
        .background(.regularMaterial, ignoresSafeAreaEdges: .vertical)
    }
}

private struct AppearanceSettings: View {
    @Binding var appearance: WorkspaceAppearance
    @Binding var theme: WorkspaceTheme
    @Binding var automatic: Bool
    @Binding var manual: WorkspaceLogo
    let compact: Bool
    @Environment(\.workspaceLogo) private var activeLogo

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 12 : 20) {
            HStack(spacing: 10) {
                ForEach(WorkspaceAppearance.allCases, id: \.self) { mode in
                    choice(mode.rawValue, selected: appearance == mode, select: { appearance = mode }) {
                        VStack(spacing: 9) {
                            ModePreview(mode: mode).frame(height: compact ? 46 : 64)
                            Text(mode.rawValue).font(.system(size: 13, weight: .medium))
                        }
                        .padding(10)
                    }
                }
            }
            VStack(alignment: .leading, spacing: 12) {
                Text("Accent theme").font(.headline)
                HStack(spacing: 10) {
                    ForEach(WorkspaceTheme.allCases, id: \.self) { option in
                        choice(option.rawValue, selected: theme == option, select: { theme = option }) {
                            HStack(spacing: 7) {
                                Circle().fill(option.color).frame(width: 13, height: 13)
                                Text(option.rawValue).lineLimit(1)
                            }
                            .frame(height: 38)
                        }
                    }
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("App logo").font(.headline)
                        Text(automatic ? "Showing \(activeLogo.name) · Pick a logo to turn off auto-switching."
                                       : "Used in Chipmunk and the Dock.")
                            .font(.callout).foregroundStyle(Color.readableSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 14)
                    Toggle("Auto-switch for holidays", isOn: $automatic)
                        .toggleStyle(.switch)
                        .help("Automatically switch logos on holidays using your Mac’s local date.")
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 10) {
                    ForEach(WorkspaceLogo.allCases, id: \.self) { logo in
                        choice(logo.name, selected: activeLogo == logo, select: {
                            manual = logo
                            automatic = false
                        }) {
                            VStack(spacing: compact ? 6 : 9) {
                                ChipmunkMark(size: compact ? 46 : 56, logo: logo)
                                Text(logo.name).lineLimit(1).minimumScaleFactor(0.85)
                            }
                            .padding(.vertical, compact ? 9 : 14)
                        }
                    }
                }
            }
        }
        .padding(.top, compact ? 2 : 12)
    }

    private func choice<Content: View>(_ name: String, selected: Bool, select: @escaping () -> Void,
                                        @ViewBuilder label: () -> Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return Button(action: select) {
            label()
                .frame(maxWidth: .infinity)
                .background(selected ? theme.color.opacity(0.07) : Color.primary.opacity(0.022), in: shape)
                .overlay(shape.strokeBorder(selected ? theme.color : Color.primary.opacity(0.11),
                                            lineWidth: selected ? 1.8 : 1))
        }
        .buttonStyle(WorkspaceButtonStyle(radius: 12))
        .accessibilityLabel(name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Small live previews use the current accent without changing the window.
private struct ModePreview: View {
    let mode: WorkspaceAppearance
    @Environment(\.workspaceTheme) private var theme

    var body: some View {
        ZStack {
            preview(dark: mode == .dark)
            if mode == .system {
                preview(dark: true)
                    .mask(HStack(spacing: 0) { Color.clear; Color.black })
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.primary.opacity(0.12)))
        .accessibilityHidden(true)
    }

    private func preview(dark: Bool) -> some View {
        HStack(spacing: 0) {
            Color.primary.opacity(0.07).frame(width: 28)
            VStack(alignment: .leading, spacing: 6) {
                Capsule().fill(theme.color).frame(width: 42, height: 9)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                Capsule().fill(Color.primary.opacity(0.3)).frame(height: 4)
                Capsule().fill(Color.primary.opacity(0.18)).frame(width: 48, height: 4)
            }
            .padding(.horizontal, 12)
        }
        .background(dark ? Color(white: 0.14) : .white)
        .environment(\.colorScheme, dark ? .dark : .light)
    }
}

private struct LocalAPISettings: View {
    @ObservedObject var model: ChatViewModel
    @State private var address = ""
    @State private var apiKey = ""
    @State private var folder: URL?
    @State private var picking = false

    private var parsed: LocalAPIEndpoint? { LocalAPIEndpoint(address) }
    private var sameEndpoint: Bool { parsed != nil && parsed == model.endpoint }
    private var busy: Bool {
        model.isGenerating || model.discoveringModels || model.changingProvider || model.resetting
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Local API endpoint").font(.headline)
                Spacer()
                if model.endpoint != nil {
                    Button("Disconnect") { connect(nil) }
                        .help("Forget the endpoint and its API key. Keep all chats.")
                }
            }
            TextField("http://localhost:1234/v1", text: $address)
                .accessibilityLabel("API base URL")
                .onChange(of: address) { _ in
                    apiKey = ""
                    folder = sameEndpoint ? model.keyFile?.directory : nil
                }
            if model.endpoint != nil && (!model.chip.messages.isEmpty || model.chip.hasDraft) {
                Text("Disconnecting or changing the address clears your temporary Chip chat and draft.")
                    .font(.callout).foregroundStyle(Color.readableSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let parsed {
                Text(verbatim: parsed.url.absoluteString)
                    .font(.callout.monospaced()).lineLimit(1).truncationMode(.middle)
                    .help(parsed.url.absoluteString)
            } else {
                Text("OpenAI-compatible server on localhost, 127.0.0.1 or [::1]. A bare address uses /v1.")
                    .font(.callout).foregroundStyle(Color.readableSecondary)
            }
            Divider().padding(.vertical, 3)
            HStack {
                Text("API key").font(.headline)
                Text("Optional").foregroundStyle(.secondary)
                Spacer()
                if sameEndpoint && model.hasAPIKey {
                    Button("Forget key") { connect(parsed, key: "") }
                }
            }
            SecureField(sameEndpoint && model.hasAPIKey ? "Key configured · Enter a replacement" : "Enter your API key", text: $apiKey)
                .accessibilityLabel("API key")
                .disabled(parsed == nil)
            HStack {
                Button(folder == nil ? "Choose save folder…" : "Change folder…") { picking = true }
                    .disabled(parsed == nil)
                if let folder {
                    Image(systemName: "lock.fill").foregroundStyle(.secondary)
                    Text(folder.path).lineLimit(1).truncationMode(.middle).help(folder.path)
                    Spacer()
                    Button { self.folder = nil } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).accessibilityLabel("Use only for this session")
                } else {
                    Text("In memory only").foregroundStyle(.secondary)
                }
            }
            Group {
                if sameEndpoint && model.hasAPIKey && folder != model.keyFile?.directory && apiKey.isEmpty {
                    Text("Re-enter the key to change how it’s saved.")
                } else if folder == nil {
                    Text("Without a save folder, the key is forgotten when you disconnect or quit.")
                } else {
                    Text("Chipmunk encrypts the key in this folder and keeps the encryption key in macOS Keychain.")
                }
            }
            .font(.callout).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Divider()
            HStack {
                status
                Spacer(minLength: 6)
                Button(sameEndpoint && apiKey.isEmpty ? "Refresh models" : "Save and connect") {
                    connect(parsed, key: apiKey.isEmpty ? nil : apiKey)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(parsed == nil || (sameEndpoint && model.hasAPIKey && apiKey.isEmpty && folder != model.keyFile?.directory))
            }.frame(minHeight: 36)
        }
        .textFieldStyle(.roundedBorder)
        .padding(.vertical, 20)
        .disabled(busy)
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
            if let url = try? result.get() { folder = url }
        }
        .onAppear { address = model.endpoint?.url.absoluteString ?? ""; folder = model.keyFile?.directory }
        .onDisappear { apiKey = "" }
    }

    private func connect(_ endpoint: LocalAPIEndpoint?, key: String? = nil) {
        let destination = folder
        apiKey = ""
        Task {
            await model.applyEndpoint(endpoint, apiKey: key, saveIn: destination)
            if model.credentialIssue == nil {
                address = model.endpoint?.url.absoluteString ?? ""
                folder = model.keyFile?.directory
            }
        }
    }

    @ViewBuilder private var status: some View {
        if model.isGenerating {
            Text("Finish or stop the reply before switching.")
        } else if model.discoveringModels || model.changingProvider {
            ProgressView().controlSize(.small)
            Text("Connecting…")
        } else if let issue = model.credentialIssue {
            Text(issue).font(.caption).foregroundStyle(.red).help(issue)
        } else if sameEndpoint {
            if let notice = model.errorNotice, notice.action == .retryConnection {
                Text(notice.message).font(.caption).lineLimit(3).help(notice.message)
            } else if model.connection.isConnected {
                Label(model.models.isEmpty ? "Connected · No models found" : "\(model.models.count) available", systemImage: "checkmark.circle")
            } else {
                Text("No connection")
            }
        }
    }
}

private struct ResetSettings: View {
    @ObservedObject var model: ChatViewModel
    @State private var confirming = false
    @State private var confirmation = ""
    @State private var result = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Full Reset", systemImage: "trash").font(.headline)
            Text("Delete all Chipmunk chats, drafts, project assignments, local API settings and saved keys. Restore the original appearance.")
                .fixedSize(horizontal: false, vertical: true)
            Text("Your project folders, connected devices and external backups stay untouched.")
                .foregroundStyle(Color.readableSecondary)
            Divider()
            if !model.canReset {
                Text("Finish the current operation before resetting.").font(.callout)
            }
            Button("Full Reset…", role: .destructive) {
                confirmation = ""
                result = ""
                confirming = true
            }.disabled(!model.canReset)
            Text(result).font(.callout)
            Spacer()
        }
        .padding(.vertical, 22)
        .sheet(isPresented: $confirming) {
            VStack(alignment: .leading, spacing: 14) {
                Text("Permanently reset Chipmunk?").font(.headline)
                Text("This deletes all local chats and settings. You can’t undo it. Type RESET to confirm.")
                    .fixedSize(horizontal: false, vertical: true)
                TextField("RESET", text: $confirmation).textFieldStyle(.roundedBorder)
                HStack {
                    Spacer()
                    Button("Cancel") { confirming = false }.keyboardShortcut(.cancelAction)
                    Button("Delete and reset", role: .destructive) {
                        Task {
                            do {
                                try await model.fullReset()
                                WorkspaceAppearance.system.apply()
                                result = "Chipmunk has been reset."
                            } catch {
                                result = "Reset didn’t finish. \(error.localizedDescription)"
                            }
                            confirmation = ""
                            confirming = false
                        }
                    }
                    .disabled(confirmation != "RESET" || !model.canReset)
                }
            }
            .padding(22).frame(width: 380)
            .disabled(model.resetting)
            .interactiveDismissDisabled(model.resetting)
        }
    }
}
