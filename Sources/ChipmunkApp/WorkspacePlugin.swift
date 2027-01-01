import Foundation

/// The catalogue is compiled into the app. A chat cannot add an endpoint,
/// choose a tool, initiate authentication or submit a search.
enum WorkspacePlugin: String, Codable, CaseIterable, Identifiable, Sendable {
    case gmail = "Gmail", slack = "Slack", github = "GitHub"
    case linear = "Linear", sentry = "Sentry", context7 = "Context7", brave = "Brave Search"

    /// Increase when the read tools, destinations or data scope change.
    var manifestRevision: Int { self == .github ? 2 : 1 }
    var id: String { rawValue }
    var name: String { rawValue }

    var summary: String {
        switch self {
        case .gmail: return "Find email threads and preview the latest message."
        case .slack: return "Find messages and open the conversation in Slack."
        case .github: return "Search issues and open pull requests in Code Review."
        case .linear: return "Find issues, their status and project details."
        case .sentry: return "Look up production errors and where they occurred."
        case .brave: return "Search the public web and open sources in your browser."
        case .context7: return "Look up library documentation and code examples."
        }
    }

    var placeholder: String {
        switch self {
        case .gmail: return "from:me newer_than:7d release"
        case .slack: return "in:engineering deploy"
        case .github: return "repo:owner/repo is:open"
        case .linear: return "Search by issue ID or keywords"
        case .sentry: return "is:unresolved level:error"
        case .brave: return "What changed in the latest Swift release?"
        case .context7: return "How do I stream a response in Next.js?"
        }
    }

    var setupGuide: URL {
        switch self {
        case .gmail: return URL(string: "https://developers.google.com/workspace/gmail/api/guides/configure-mcp-server")!
        case .slack: return URL(string: "https://docs.slack.dev/ai/slack-mcp-server/connect-to-harnesses/")!
        case .github: return URL(string: "https://github.com/github/github-mcp-server/blob/main/docs/remote-server.md")!
        case .linear: return URL(string: "https://linear.app/docs/mcp")!
        case .sentry: return URL(string: "https://docs.sentry.io/api/events/list-an-organizations-issues/")!
        case .brave: return URL(string: "https://api-dashboard.search.brave.com/documentation/services/web-search")!
        case .context7: return URL(string: "https://context7.com/docs/search-api")!
        }
    }

    /// The destination is part of the reviewed, built-in adapter. Do not
    /// accept a host or alternate tool name from a model or search result.
    var destination: String {
        switch self {
        case .gmail: return "gmailmcp.googleapis.com"
        case .slack: return "mcp.slack.com"
        case .github: return "api.githubcopilot.com"
        case .linear: return "mcp.linear.app"
        case .sentry: return "sentry.io"
        case .context7: return "context7.com"
        case .brave: return "api.search.brave.com"
        }
    }

    var methods: [PluginMethod] {
        switch self {
        case .gmail, .slack: return [.browser, .token]
        case .github: return [.cli, .token]
        case .linear, .sentry, .context7, .brave: return [.token]
        }
    }

    var tokenLabel: String {
        switch self {
        case .gmail, .slack: return "User access token"
        case .github: return "Personal access token"
        case .linear, .context7, .brave: return "API key"
        case .sentry: return "Auth token"
        }
    }
}

enum PluginMethod: String, Codable, Sendable {
    case browser = "Browser sign-in"
    case cli = "GitHub CLI"
    case token = "Access token"
}

struct PluginInput: Sendable {
    enum GitHubKind: String, CaseIterable, Sendable {
        case pulls = "Pull requests", issues = "Issues"
    }
    var query: String
    var kind: GitHubKind = .pulls
    var includePrivate = false
}

struct PluginResult: Sendable {
    struct Item: Sendable {
        let title: String
        var detail = ""
        var link: URL?
        var writeTarget: PluginSearchWriteTarget? = nil
    }
    let items: [Item]

    /// Quote every line, including lines that look like MiniChips mentions.
    /// Keep the user's private search terms out of the shared excerpt.
    func quotedText(plugin: WorkspacePlugin, selection: Set<Int>) -> String? {
        // Brave's web results are transient, for reading in this sheet.
        guard plugin != .brave else { return nil }
        let selected = items.indices.filter(selection.contains)
        guard !selected.isEmpty else { return nil }
        var lines = [plugin.name]
        for index in selected {
            let item = items[index]
            lines.append(item.title)
            if !item.detail.isEmpty { lines.append(item.detail) }
            if let link = item.link { lines.append(link.absoluteString) }
        }
        return lines.joined(separator: "\n").split(whereSeparator: \.isNewline)
            .map { "> \($0)" }.joined(separator: "\n")
    }
}

struct PluginIssue: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }

    static let invalidResponse = PluginIssue("The service returned an unexpected response. Try a different search or reconnect.")
    static let expired = PluginIssue("Access expired or was denied. Disconnect this plugin and sign in again.")
    static let oversized = PluginIssue("This response is too large to preview. Try a narrower search.")
    static let busy = PluginIssue("This connection is in use. Try again when it finishes.")
}
