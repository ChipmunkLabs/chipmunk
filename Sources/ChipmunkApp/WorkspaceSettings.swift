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

    var selection: Color {
        switch self {
        case .chipmunk: return Color(red: 0.19, green: 0.29, blue: 0.41)
        case .claude: return Color(red: 0.57, green: 0.25, blue: 0.16)
        case .chatGPT: return Color(white: 0.22)
        case .cursor: return Color(red: 0.29, green: 0.30, blue: 0.65)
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

    @Environment(\.dismiss) private var dismiss
    @State private var pane = Pane.api

    private enum Pane: String, CaseIterable {
        case api = "Local API", appearance = "Appearance", reset = "Reset"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                ChipmunkMark().frame(width: 28, height: 28)
                Text("Settings").font(.title3.weight(.semibold))
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(model.resetting || model.changingProvider)
            }
            .padding(.bottom, 15)
            Picker("Settings", selection: $pane) {
                ForEach(Pane.allCases, id: \.self) { item in Text(item.rawValue).tag(item) }
            }
            .labelsHidden().pickerStyle(.segmented)
            .disabled(model.resetting || model.changingProvider)
            .padding(.bottom, 2)
            .frame(maxWidth: .infinity)
            Group {
                switch pane {
                case .api: LocalAPISettings(model: model).id(model.resetEpoch)
                case .appearance: appearancePane
                case .reset: ResetSettings(model: model)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .padding(.horizontal, 22).padding(.top, 20)
        .frame(width: 530, height: 455)
    }

    private var appearancePane: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Appearance").font(.headline)
            Picker("Appearance", selection: $appearance) {
                ForEach(WorkspaceAppearance.allCases, id: \.self) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }.pickerStyle(.segmented).labelsHidden()
            Divider().padding(.vertical, 4)
            Text("Accent theme").font(.headline)
            HStack(spacing: 8) {
                ForEach(WorkspaceTheme.allCases, id: \.self) { option in
                    Button { theme = option } label: {
                        VStack(spacing: 9) {
                            Circle().fill(option.color).frame(width: 24, height: 24)
                            Text(option.rawValue).font(.callout)
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 14)
                        .background(option.color.opacity(theme == option ? 0.12 : 0.04),
                                    in: RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12)
                            .strokeBorder(theme == option ? option.color : .primary.opacity(0.09),
                                          lineWidth: theme == option ? 2 : 1))
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(theme == option ? .isSelected : [])
                }
            }
            Spacer()
        }
        .padding(.vertical, 22)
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
        model.isStreaming || model.discoveringModels || model.changingProvider || model.resetting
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
        if model.isStreaming {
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
