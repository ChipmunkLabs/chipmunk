import SwiftUI

struct PluginConnectionView: View {
    @ObservedObject var library: PluginLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var input: PluginAccount
    @State private var remember = false
    @State private var task: Task<Void, Never>?
    @State private var issue: String?
    @State private var copied = false

    init(library: PluginLibrary, plugin: WorkspacePlugin) {
        self.library = library
        _input = State(initialValue: PluginAccount(plugin))
    }

    private var plugin: WorkspacePlugin { input.plugin }
    private var saved: Bool { library.isSaved(plugin) }

    private var action: String {
        if saved { return "Unlock and search" }
        if input.method == .browser { return plugin == .gmail ? "Sign in with Google" : "Sign in with Slack" }
        return "Connect \(plugin.name)"
    }

    private var guide: String {
        switch plugin {
        case .gmail:
            return input.method == .browser
                ? "Set up a Google OAuth client for an AI-powered agent. Enable Gmail and Gmail MCP, then register the redirect URL below. Chipmunk requests read-only Gmail access."
                : "Use a Google OAuth user token with Gmail MCP read permissions. Draft and send actions require existing compose or send permissions plus mailbox read access, and a separate project grant."
        case .slack:
            return input.method == .browser
                ? "Use a Slack app with MCP enabled. Add the redirect URL below and the search:read.public user scope. Your workspace may require approval."
                : "Use a Slack MCP user token with search:read.public. Channel posting requires existing chat:write, channel-read and matching history permissions (channels:history or groups:history), plus membership. Chipmunk requests no additional scopes."
        case .github:
            return input.method == .cli
                ? "Use the exact GitHub CLI account selected at connection. Searches, diffs and separately reviewed writes verify its stable user ID with a temporary non-refreshing credential; existing repository access is required."
                : "Use a personal access token with read access to issues and pull requests in the repositories you choose. Search and Code Review use GitHub’s read-only MCP server."
        case .linear:
            return "Use a Linear API key with read access to the teams you choose. Issue creation requires existing team issue-create and exact issue-read permissions, plus separate confirmation."
        case .brave:
            return "Use your Brave Search API key. You review each query before sending. Your plan may charge per request. Results are temporary and open in your browser."
        case .sentry:
            return "Enter the organization slug and a token with event:read. Comment creation also requires an identifiable user/service-account token with existing event:write/admin, exact issue readback and separate confirmation."
        case .context7:
            return "Create an API key in your Context7 dashboard to search documentation and code examples. Your first search checks the key."
        }
    }

    private var guideURL: URL {
        if input.method == .cli { return URL(string: "https://cli.github.com/manual/gh_auth_login")! }
        if plugin == .context7 { return URL(string: "https://context7.com/dashboard")! }
        return plugin.setupGuide
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                plugin.icon
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(saved ? "Unlock" : "Connect") \(plugin.name)")
                        .font(.system(size: 20, weight: .semibold, design: .rounded))
                    Text("Search connection · separately reviewed writes where supported").foregroundStyle(Color.readableSecondary)
                }
                Spacer()
                if !saved {
                    Link(destination: guideURL) { Label("Setup guide", systemImage: "arrow.up.right") }
                }
            }
            NetworkNotice("Connecting to \(plugin.name)")
            if saved {
                Text("Unlock this connection in macOS Keychain to search \(plugin.name) during this session.")
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    if plugin.methods.count > 1 {
                        CompactWorkspaceTabs(label: "Connection method", options: plugin.methods, selection: $input.method, title: { $0.rawValue })
                        .onChange(of: input.method) { method in
                            input = PluginAccount(plugin)
                            input.method = method
                            issue = nil
                            remember = false
                        }
                    }
                    Text(guide).fixedSize(horizontal: false, vertical: true)
                    fields
                    if plugin == .slack {
                        Toggle("Allow private channels and direct messages", isOn: $input.allowsPrivateSlack)
                        if input.allowsPrivateSlack {
                            Text("Add search:read.private, search:read.im and search:read.mpim. New queries start with public channels only.")
                                .font(.callout).foregroundStyle(Color.readableSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if input.method != .cli && library.canRemember {
                        Toggle("Remember this connection in Keychain", isOn: $remember)
                        Text(remember ? "You’ll unlock the saved connection when you need it." : "Credentials stay in memory until you disconnect or quit.")
                            .font(.callout).foregroundStyle(Color.readableSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .disabled(task != nil)
            }
            if let issue {
                Text(issue).foregroundStyle(Color.orange).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack {
                Button("Cancel") { task?.cancel(); dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet))
                Spacer()
                if task != nil {
                    ProgressView().controlSize(.small)
                    Text(input.method == .browser && !saved ? "Finish sign-in in your browser…" : "Connecting…")
                        .foregroundStyle(Color.readableSecondary)
                } else {
                    Button(action, action: connect)
                        .keyboardShortcut(.defaultAction).buttonStyle(ActionStyle(.primary))
                        .disabled(library.changing.contains(plugin) || (!saved && (try? input.validate()) == nil))
                }
            }
        }
        .padding(24).frame(width: 510)
        .onDisappear { task?.cancel() }
    }

    @ViewBuilder
    private var fields: some View {
        switch input.method {
        case .browser:
            HStack {
                Text(PluginSignIn.redirect).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                Spacer()
                Button(copied ? "Copied" : "Copy redirect URL") {
                    MessageClipboard.copy(PluginSignIn.redirect)
                    copied = true
                }
                .buttonStyle(ActionStyle(compact: true))
            }
            .padding(10).background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 9))
            TextField("Client ID", text: $input.clientID).disableAutocorrection(true).workspaceField()
            SecureField("Client secret", text: $input.clientSecret).workspaceField()
        case .token:
            if plugin == .sentry {
                TextField("Organization slug", text: $input.organization).disableAutocorrection(true).workspaceField()
            }
            SecureField(plugin.tokenLabel, text: $input.token).workspaceField()
        case .cli:
            Label("The exact selected CLI credential is held only during the approved request. It is never saved, shown, or passed to a model.", systemImage: "lock")
                .font(.callout).foregroundStyle(Color.readableSecondary)
        }
    }

    private func connect() {
        guard task == nil else { return }
        issue = nil
        task = Task {
            defer { task = nil }
            do {
                if saved { try await library.unlock(plugin) }
                else { try await library.connect(input, remember: remember) }
            } catch {
                if !Task.isCancelled { issue = error.localizedDescription }
            }
        }
    }
}
