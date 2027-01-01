import SwiftUI

/// A local description of the capabilities Chipmunk implements. Remote
/// discovery can make one unavailable, but can never register a new action.
struct PluginManifest: Equatable, Sendable {
    struct Tool: Identifiable, Equatable, Sendable {
        let id: String
        let title: String
        let input: String
        let output: String
        init(_ id: String, _ title: String, input: String = "Search terms", output: String = "Up to eight results") {
            self.id = id
            self.title = title
            self.input = input
            self.output = output
        }
    }

    static let queryBytes = 512
    static let searchSeconds = 60
    static let resultCount = 8
    let plugin: WorkspacePlugin
    let revision: Int
    let destination: String
    let transport: String
    let tools: [Tool]
    var id: String { "chipmunk." + plugin.rawValue.filter(\.isLetter).lowercased() }
    var minimumHostVersion: Int { 1 }

    init(_ plugin: WorkspacePlugin, method: PluginMethod? = nil, privateSlack: Bool = false) {
        self.plugin = plugin
        revision = plugin.manifestRevision
        let cli = plugin == .github && method == .cli
        destination = cli ? "api.github.com" : plugin.destination
        switch plugin {
        case .brave, .context7, .sentry: transport = "HTTPS"
        default: transport = cli ? "Account-bound HTTPS · GitHub CLI credential" : "MCP over HTTPS"
        }
        switch plugin {
        case .gmail: tools = [Tool("search_threads", "Find thread summaries")]
        case .slack:
            tools = [Tool("slack_search_public", "Search public messages")] +
                (privateSlack ? [Tool("slack_search_public_and_private", "Include private messages when selected")] : [])
        case .github:
            tools = cli
                ? [Tool("rest_search_pull_requests", "Find pull requests"), Tool("rest_search_issues", "Find issues"),
                   Tool("rest_pull_request_diff", "Read a pull request diff", input: "Owner, repository and PR number", output: "One size-limited diff")]
                : [Tool("search_pull_requests", "Find pull requests"), Tool("search_issues", "Find issues"),
                   Tool("pull_request_read", "Read a pull request diff", input: "Owner, repository and PR number", output: "One size-limited diff")]
        case .linear: tools = [Tool("list_issues", "Find project issues")]
        case .sentry: tools = [Tool("issues", "Find errors", input: "Organization and search terms")]
        case .context7: tools = [Tool("search", "Find documentation")]
        case .brave: tools = [Tool("web", "Search the web", output: "Up to eight temporary links")]
        }
    }

    func accepts(_ input: PluginInput) -> Bool {
        let query = input.query.trimmingCharacters(in: .whitespacesAndNewlines)
        return !query.isEmpty && query.utf8.count <= Self.queryBytes
            && query.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
            && (!input.includePrivate || tools.contains { $0.id == "slack_search_public_and_private" })
    }
}

struct PluginPermissionsView: View {
    let plugin: WorkspacePlugin
    @ObservedObject var library: PluginLibrary
    @ObservedObject var model: ChatViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let manifest = library.manifest(for: plugin)
        let allowed = library.allowedProjects(for: plugin)
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                plugin.icon
                VStack(alignment: .leading, spacing: 3) {
                    Text(plugin.name).font(.title2.bold())
                    Text("Built into Chipmunk · Revision \(manifest.revision) · Search read only")
                        .font(.callout).foregroundStyle(Color.readableSecondary)
                }
                Spacer()
                Button("Done") { dismiss() }.buttonStyle(ActionStyle(.secondary, compact: true))
                    .keyboardShortcut(.cancelAction)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Data sent to \(manifest.destination)").font(.headline).textSelection(.enabled)
                    Text("\(manifest.transport) · \(PluginManifest.queryBytes) bytes per query · \(PluginManifest.searchSeconds) seconds per search")
                        .font(.callout).foregroundStyle(Color.readableSecondary)
                    ForEach(manifest.tools) { tool in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(tool.title).font(.body.weight(.medium))
                            Text("\(tool.input) → \(tool.output)").font(.callout).foregroundStyle(Color.readableSecondary)
                            Text(tool.id).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                                .foregroundStyle(Color.readableSecondary)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12).background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
                    }
                    Divider()
                    Text("Project access").font(.headline)
                    if allowed.isEmpty {
                        Text("No projects have access. Open a project and choose Allow to grant access for this connection.")
                    } else {
                        ForEach(allowed.sorted(by: { $0.uuidString < $1.uuidString }), id: \.self) { id in
                            HStack {
                                Text(model.projects.folders.first { $0.id == id }?.name ?? "Removed project").lineLimit(1)
                                Spacer()
                                Button("Revoke") { library.revoke(plugin, project: id) }
                                    .buttonStyle(ActionStyle(.secondary, compact: true))
                            }
                        }
                    }
                    if plugin == .github {
                        Divider()
                        Text("GitHub issue creation").font(.headline)
                        Text("Separate opt-in for a connected GitHub CLI account. Each exact issue draft requires confirmation before dispatch. Comments have their own separate permission below.")
                        ForEach(library.issueAccessProjects().sorted(by: { $0.uuidString < $1.uuidString }), id: \.self) { id in
                            HStack {
                                Text(model.projects.folders.first { $0.id == id }?.name ?? "Removed project")
                                Spacer()
                                Button("Revoke issue access") { library.setIssueAllowed(false, project: id) }
                                    .buttonStyle(ActionStyle(.secondary, compact: true))
                            }
                        }
                    }
                    if plugin == .gmail {
                        Divider()
                        Text("Gmail draft creation").font(.headline)
                        Text("Separate project opt-in for a user token with existing compose permission. Each exact draft requires confirmation; This draft action only writes to Drafts. Sending has its own separate permission below.")
                        ForEach(library.gmailDraftAccessProjects().sorted(by: { $0.uuidString < $1.uuidString }), id: \.self) { id in
                            HStack {
                                Text(model.projects.folders.first { $0.id == id }?.name ?? "Removed project")
                                Spacer()
                                Button("Revoke draft access") { library.setGmailDraftAllowed(false, project: id) }
                                    .buttonStyle(ActionStyle(.secondary, compact: true))
                            }
                        }
                    }
                    ForEach(PluginWriteKind.allCases.filter { $0.plugin == plugin }) { kind in
                        Divider()
                        Text(kind.title).font(.headline)
                        Text(kind.permission + ". Separate project opt-in and one exact confirmation are required; no scope changes.")
                        if !library.supportsExpandedWrite(kind) {
                            Text("Unavailable with the current connection method.").foregroundStyle(Color.readableSecondary)
                        }
                        ForEach(library.expandedAccessProjects(kind).sorted(by: { $0.uuidString < $1.uuidString }), id: \.self) { id in
                            HStack {
                                Text(model.projects.folders.first { $0.id == id }?.name ?? "Removed project")
                                Spacer()
                                Button("Revoke") { library.setExpandedWriteAllowed(false, kind: kind, project: id) }
                                    .buttonStyle(ActionStyle(.secondary, compact: true))
                            }
                        }
                    }
                    Text("Outside a project you can search manually while connected. Pause or disconnect to stop searches everywhere. No folder access. Only the separately listed write actions are supported.")
                        .foregroundStyle(Color.readableSecondary)
                }
                .font(.callout).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }.padding(22).frame(width: 470, height: 457)
    }
}
